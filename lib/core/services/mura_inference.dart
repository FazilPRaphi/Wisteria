part of 'onnx_inference_service.dart';

class MuraInferenceResult {
  final double normalProbability;
  final double abnormalProbability;
  final DateTime executedAt;

  MuraInferenceResult._(this.normalProbability, this.abnormalProbability)
    : executedAt = DateTime.now();

  // The notebook uses a 0.5 threshold for the positive class.
  String get prediction => abnormalProbability >= .5 ? 'Abnormal' : 'Normal';
  double get confidence => math.max(normalProbability, abnormalProbability);
  Map<String, double> get scores => {
    'Normal': normalProbability,
    'Abnormal': abnormalProbability,
  };
}

class MuraInferenceService {
  MuraInferenceService._();
  static final instance = MuraInferenceService._();
  static const modelAsset = SystemModelCatalog.muraAsset;
  static const classLabels = SystemModelCatalog.muraClasses;
  static const inputSize = OnnxInferenceService.inputSize;
  static const mean = OnnxInferenceService.mean;
  static const std = OnnxInferenceService.std;
  static const inputShape = [1, 3, inputSize, inputSize];
  static const outputShape = [1, 2];

  static MuraInferenceResult fromLogits(List<double> logits) {
    if (logits.length != classLabels.length) {
      throw const FormatException('MURA requires exactly two logits.');
    }
    final scores = _stableSoftmax(logits);
    return MuraInferenceResult._(scores[0], scores[1]);
  }

  static Float32List preprocessImageBytes(Uint8List bytes) {
    final decoded = _decodeMedicalImage(bytes);
    final rgb = decoded.convert(numChannels: 3, format: img.Format.uint8);
    // The 8-bit intermediate makes pass order observable on tall X-rays.
    // Match Pillow's ImagingResampleInner when shrinking to a square.
    final shrinkY = rgb.height - inputSize;
    final verticalFirst = shrinkY > 0 && shrinkY > 2 * (rgb.width - inputSize);
    final first = _resizeAxis(rgb, horizontal: !verticalFirst);
    final resized = _resizeAxis(first, horizontal: verticalFirst);
    const plane = inputSize * inputSize;
    final tensor = Float32List(3 * plane);
    final means = Float32List.fromList(mean);
    final scales = Float32List.fromList(std);
    for (final pixel in resized) {
      for (var c = 0; c < 3; c++) {
        final i = c * plane + pixel.y * inputSize + pixel.x;
        // Round at the same steps as ToTensor and Normalize in Float32.
        tensor[i] = pixel[c] / 255;
        tensor[i] -= means[c];
        tensor[i] /= scales[c];
      }
    }
    return tensor;
  }

  // torchvision Resize on PIL RGB uses a pixel-centered triangle filter.
  // Downsampling widens the support, unlike a four-neighbour interpolation.
  // PIL rounds each separable pass to 8 bits with 22-bit fixed-point weights.
  static img.Image _resizeAxis(img.Image source, {required bool horizontal}) {
    final size = horizontal ? source.width : source.height;
    if (size == inputSize) return source;
    final target = img.Image(
      width: horizontal ? inputSize : source.width,
      height: horizontal ? source.height : inputSize,
      numChannels: 3,
    );
    final scale = size / inputSize;
    final support = math.max(1.0, scale);
    const precision = 1 << 22;
    for (var i = 0; i < inputSize; i++) {
      final center = (i + .5) * scale;
      final start = math.max(0, (center - support + .5).floor());
      final end = math.min(size, (center + support + .5).floor());
      final weights = [
        for (int k = start; k < end; k++)
          math.max(0.0, 1 - ((k + .5 - center) * (1 / support)).abs()),
      ];
      final sum = weights.reduce((a, b) => a + b);
      final coeff = [for (final w in weights) (w / sum * precision).round()];
      for (var j = 0; j < (horizontal ? source.height : source.width); j++) {
        int red = precision ~/ 2, green = red, blue = red;
        for (int k = start; k < end; k++) {
          final pixel = horizontal
              ? source.getPixel(k, j)
              : source.getPixel(j, k);
          final w = coeff[k - start];
          red += w * pixel.r.toInt();
          green += w * pixel.g.toInt();
          blue += w * pixel.b.toInt();
        }
        target.setPixelRgb(
          horizontal ? i : j,
          horizontal ? j : i,
          red >> 22,
          green >> 22,
          blue >> 22,
        );
      }
    }
    return target;
  }

  static void _validate(
    List<Map<String, dynamic>> info,
    String name,
    List<int> shape,
  ) {
    if (info.length != 1 ||
        info.single['name'] != name ||
        info.single['type'] != 'float32' ||
        !listEquals(info.single['shape'] as List?, shape)) {
      throw StateError(
        'Incompatible MURA tensor. Expected $name Float32 $shape.',
      );
    }
  }

  static Future<Float32List> _prepare(String imagePath, String modelPath) =>
      Isolate.run(() async {
        final model = File(modelPath);
        const metadata = SystemModelCatalog.muraDenseNet121;
        if (!await model.exists() ||
            await model.length() != metadata.fileSize ||
            (await sha256.bind(model.openRead()).first).toString() !=
                metadata.sha256) {
          throw const FormatException(
            'MURA is missing or damaged. Restore the bundled model and retry.',
          );
        }
        return preprocessImageBytes(await File(imagePath).readAsBytes());
      });

  Future<MuraInferenceResult> analyzeImage(File imageFile) async {
    if (!await imageFile.exists()) {
      throw const FormatException('The selected X-ray is unavailable.');
    }
    // Open the verified Windows bundle directly so an old temporary model
    // with the same filename cannot silently override the registered version.
    final path = p.join(
      p.dirname(Platform.resolvedExecutable),
      'data',
      'flutter_assets',
      modelAsset,
    );
    final data = await _prepare(imageFile.path, path);
    final session = await OnnxRuntime().createSession(path);
    try {
      _validate(await session.getInputInfo(), 'input', inputShape);
      _validate(await session.getOutputInfo(), 'output', outputShape);
      final input = await OrtValue.fromList(data, inputShape);
      try {
        final outputs = await session.run({'input': input});
        try {
          final output = outputs['output'];
          if (output == null || !listEquals(output.shape, outputShape)) {
            throw StateError('MURA returned an invalid output tensor.');
          }
          final logits = await output.asFlattenedList();
          return fromLogits(
            logits.cast<num>().map((n) => n.toDouble()).toList(),
          );
        } finally {
          await Future.wait(outputs.values.map((tensor) => tensor.dispose()));
        }
      } finally {
        await input.dispose();
      }
    } finally {
      await session.close();
    }
  }
}
