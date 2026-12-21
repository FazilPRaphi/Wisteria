import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';
import 'package:pp_ocr/pp_ocr.dart';

typedef Json = Map<String, dynamic>;

class ImportJob {
  final _stop = Completer<void>();
  final void Function(String) progress;
  ImportJob(this.progress);
  Future<void> get cancelled => _stop.future;
  bool get stopped => _stop.isCompleted;
  void cancel() {
    if (!stopped) _stop.complete();
  }

  void check() {
    if (stopped) throw const FormatException('Processing cancelled.');
  }

  void stage(String message) {
    check();
    progress(message);
  }
}

// Pass only owned pixel buffers into the worker. Native PDF handles must stay
// on the isolate which opened the file.
Future<List<Json>> _recognize(
  String dir,
  Uint8List bytes,
  int width,
  int height,
) async {
  final paths = [
    for (final name in ['det.onnx', 'inference.onnx', 'ppocr_v6_dict.txt'])
      p.join(dir, name),
  ];
  for (final path in paths) {
    if (!await File(path).exists() || await File(path).length() == 0) {
      throw FormatException('Missing OCR asset: ${p.basename(path)}.');
    }
  }
  final dictionary = await File(paths.last).readAsLines();
  // pp_ocr does not append the recognizer's final space class itself.
  if (dictionary.length != 18709 || dictionary.last != ' ') {
    throw const FormatException('Incompatible PP-OCRv6 dictionary.');
  }
  final ocr = PaddleOcr();
  try {
    if (!await ocr.initialize(
      detModelPath: paths[0],
      recModelPath: paths[1],
      dictPath: paths[2],
    )) {
      throw const FormatException('PaddleOCR models could not be initialized.');
    }
    final encoded = width == 0
        ? bytes
        : img.encodePng(
            img.Image.fromBytes(
              width: width,
              height: height,
              bytes: bytes.buffer,
              bytesOffset: bytes.offsetInBytes,
              order: img.ChannelOrder.bgra,
              numChannels: 4,
            ),
            level: 1,
          );
    final regions = await ocr.recognizeImageBytes(encoded);
    return [
      for (final r in regions)
        if (r.text.trim().isNotEmpty)
          {
            'text': r.text.trim(),
            'confidence': r.confidence,
            'box': [
              for (final pt in r.box) [pt.dx, pt.dy],
            ],
          },
    ];
  } on FormatException {
    rethrow;
  } catch (_) {
    throw const FormatException(
      'OCR failed. Check the image, OpenCV, ONNX Runtime and OCR model installation.',
    );
  } finally {
    ocr.dispose();
  }
}

Future<List<Json>> _scanWorker(
  String dir,
  Uint8List bytes,
  int width,
  int height,
) => Isolate.run(() => _recognize(dir, bytes, width, height));

class DocumentExtraction {
  final String modelDir;
  DocumentExtraction({String? modelDir})
    : modelDir =
          modelDir ??
          p.join(
            p.dirname(Platform.resolvedExecutable),
            'data',
            'flutter_assets',
            'assets',
            'ocr',
          );

  Future<List<Json>> extract(String path, ImportJob job) async {
    job.stage('Extracting text');
    final dir = modelDir;
    Future<Json> scan(
      int number,
      Uint8List bytes, {
      int width = 0,
      int height = 0,
      String native = '',
    }) async {
      job.stage('Recognizing scanned content · page $number');
      final blocks = await _scanWorker(dir, bytes, width, height);
      job.check();
      final recognized = blocks.map((r) => r['text']).join('\n');
      // Use one transcript per page. Keep sparse embedded text separately
      // for review when an OCR pass covers the same content.
      return {
        'page': number,
        'text': recognized.length >= native.length ? recognized : native,
        'method': 'OCR',
        'blocks': blocks,
        if (native.isNotEmpty) 'embedded': native,
      };
    }

    final pages = <Json>[];
    if (p.extension(path).toLowerCase() == '.pdf') {
      await pdfrxFlutterInitialize();
      try {
        final pdf = await PdfDocument.openFile(path);
        try {
          for (final page in pdf.pages) {
            final number = page.pageNumber;
            job.stage('Extracting text · page $number of ${pdf.pages.length}');
            final embedded = (await page.loadText())?.fullText.trim() ?? '';
            if (embedded.replaceAll(RegExp(r'\s+'), '').length >= 45 &&
                !embedded.contains('\uFFFD')) {
              pages.add({'page': number, 'text': embedded, 'method': 'PDF'});
              continue;
            }
            final scale = math.min(
              4.0,
              3400 / math.max(page.width, page.height),
            );
            final raster = await page.render(
              fullWidth: page.width * scale,
              fullHeight: page.height * scale,
              backgroundColor: 0xffffffff,
            );
            if (raster == null) {
              throw FormatException('Could not render page $number.');
            }
            try {
              pages.add(
                await scan(
                  number,
                  Uint8List.fromList(raster.pixels),
                  width: raster.width,
                  height: raster.height,
                  native: embedded,
                ),
              );
            } finally {
              raster.dispose();
            }
          }
        } finally {
          await pdf.dispose();
        }
      } on PdfPasswordException {
        throw const FormatException(
          'Password protected PDF. Import an unlocked copy.',
        );
      } on PdfException {
        throw const FormatException(
          'Cannot read this PDF. Check for file corruption.',
        );
      }
    } else {
      pages.add(await scan(1, await File(path).readAsBytes()));
    }
    if (!pages.any((page) => (page['text'] as String).trim().isNotEmpty)) {
      throw const FormatException('No readable text was found.');
    }
    return pages;
  }
}
