import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter_onnxruntime/flutter_onnxruntime.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

import '../models/system_model_catalog.dart';

part 'mura_inference.dart';

img.Image _decodeMedicalImage(Uint8List bytes) {
  if (bytes.isEmpty) throw const FormatException('The selected image is empty.');
  try {
    final image = img.decodeImage(bytes);
    if (image != null && image.width > 0 && image.height > 0) return image;
  } catch (_) {
    // Some decoders throw RangeError while probing truncated files.
  }
  throw const FormatException('Could not decode the selected image.');
}

List<double> _stableSoftmax(List<double> logits) {
    if (logits.isEmpty) {
      throw ArgumentError('Cannot apply softmax to empty logits.');
    }

    for (final v in logits) {
      if (v.isNaN || v.isInfinite) {
        throw StateError(
          'model produced invalid output values (NaN or Infinity). '
          'The model output is rejected.',
        );
      }
    }

    final maxLogit = logits.reduce(math.max);
    final exponentials = logits.map((v) => math.exp(v - maxLogit)).toList();
    final sum = exponentials.reduce((a, b) => a + b);

    if (sum == 0 || sum.isNaN || sum.isInfinite) {
      throw StateError(
        'softmax normalization failed due to invalid sum: $sum.',
      );
    }

    return exponentials.map((v) => v / sum).toList();
  }


class PneumoniaInferenceResult {
  final String prediction;
  final double confidence;
  final double normalProbability;
  final double pneumoniaProbability;
  final DateTime executedAt;

  const PneumoniaInferenceResult({
    required this.prediction,
    required this.confidence,
    required this.normalProbability,
    required this.pneumoniaProbability,
    required this.executedAt,
  });
}

/// Inference result from the Brain Tumor ResNet18 model.
///
/// Class order matches training (PyTorch ImageFolder alphabetical order):
///   index 0 = glioma
///   index 1 = meningioma
///   index 2 = notumor
///   index 3 = pituitary
class BrainTumorInferenceResult {
  final String prediction;
  final double confidence;
  final double gliomaScore;
  final double meningiomaScore;
  final double noTumorScore;
  final double pituitaryScore;
  final DateTime executedAt;

  const BrainTumorInferenceResult({
    required this.prediction,
    required this.confidence,
    required this.gliomaScore,
    required this.meningiomaScore,
    required this.noTumorScore,
    required this.pituitaryScore,
    required this.executedAt,
  });
}

/// Inference result from the Diabetic Retinopathy ResNet18 model.
///
/// Class order matches training (PyTorch ImageFolder alphabetical order):
///   index 0 = Mild
///   index 1 = Moderate
///   index 2 = No_DR
///   index 3 = Proliferate_DR
///   index 4 = Severe
class DiabeticRetinopathyInferenceResult {
  final String prediction;
  final double confidence;
  final double mildScore;
  final double moderateScore;
  final double noDrScore;
  final double proliferateDrScore;
  final double severeScore;
  final DateTime executedAt;

  const DiabeticRetinopathyInferenceResult({
    required this.prediction,
    required this.confidence,
    required this.mildScore,
    required this.moderateScore,
    required this.noDrScore,
    required this.proliferateDrScore,
    required this.severeScore,
    required this.executedAt,
  });

  /// Returns the scores mapped by the canonical class names.
  Map<String, double> get scores => {
        'Mild': mildScore,
        'Moderate': moderateScore,
        'No_DR': noDrScore,
        'Proliferate_DR': proliferateDrScore,
        'Severe': severeScore,
      };
}

/// Inference result from the Skin Lesion ResNet18 V5 model.
///
/// Experimental AI-assisted finding requiring doctor review; not a definitive diagnosis.
///
/// Class order matches training notebook exactly:
///   index 0 = akiec — Actinic Keratoses and Intraepithelial Carcinoma
///   index 1 = bcc   — Basal Cell Carcinoma
///   index 2 = bkl   — Benign Keratosis-like Lesions
///   index 3 = df    — Dermatofibroma
///   index 4 = mel   — Melanoma
///   index 5 = nv    — Melanocytic Nevi
///   index 6 = vasc  — Vascular Lesions
class SkinLesionInferenceResult {
  final String prediction;
  final double confidence;
  final double akiecScore;
  final double bccScore;
  final double bklScore;
  final double dfScore;
  final double melScore;
  final double nvScore;
  final double vascScore;
  final DateTime executedAt;

  const SkinLesionInferenceResult({
    required this.prediction,
    required this.confidence,
    required this.akiecScore,
    required this.bccScore,
    required this.bklScore,
    required this.dfScore,
    required this.melScore,
    required this.nvScore,
    required this.vascScore,
    required this.executedAt,
  });

  /// Returns all 7 class probabilities mapped by canonical class code in training order.
  Map<String, double> get scores => {
        'akiec': akiecScore,
        'bcc': bccScore,
        'bkl': bklScore,
        'df': dfScore,
        'mel': melScore,
        'nv': nvScore,
        'vasc': vascScore,
      };

  /// Returns the full clinical display name for the predicted class.
  String get displayName {
    final idx = SkinLesionInferenceService.classLabels.indexOf(prediction);
    if (idx < 0) return prediction;
    return SkinLesionInferenceService.classDisplayNames[idx];
  }
}

class OnnxInferenceService {
  OnnxInferenceService._();

  static final OnnxInferenceService instance = OnnxInferenceService._();

  static const String modelAsset = 'assets/models/pneumonia_resnet18.onnx';

  static const int inputSize = 224;

  static const List<double> mean = [0.485, 0.456, 0.406];

  static const List<double> std = [0.229, 0.224, 0.225];

  final OnnxRuntime _runtime = OnnxRuntime();

  OrtSession? _session;
  bool _isInitializing = false;

  bool get isInitialized => _session != null;

  Future<void> initialize() async {
    if (_session != null) return;

    if (_isInitializing) {
      // Avoid accidentally creating two sessions.
      while (_isInitializing) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }

      if (_session != null) return;
    }

    _isInitializing = true;

    try {
      final session = await _runtime.createSessionFromAsset(modelAsset);

      if (session.inputNames.isEmpty || session.outputNames.isEmpty) {
        await session.close();
        throw StateError('The ONNX model has no input or output tensors.');
      }

      _session = session;
    } finally {
      _isInitializing = false;
    }
  }

  Future<PneumoniaInferenceResult> analyzeImage(File imageFile) async {
    await initialize();

    final session = _session!;

    if (!await imageFile.exists()) {
      throw ArgumentError('The selected image does not exist.');
    }

    final bytes = await imageFile.readAsBytes();
    final decoded = img.decodeImage(bytes);

    if (decoded == null) {
      throw const FormatException('Could not decode the selected image.');
    }

    final resized = img.copyResize(
      decoded,
      width: inputSize,
      height: inputSize,
    );

    final inputData = Float32List(3 * inputSize * inputSize);

    final planeSize = inputSize * inputSize;

    // NCHW layout: [1, 3, 224, 224].
    for (var y = 0; y < inputSize; y++) {
      for (var x = 0; x < inputSize; x++) {
        final pixel = resized.getPixel(x, y);
        final index = y * inputSize + x;

        final red = pixel.r.toDouble() / 255.0;
        final green = pixel.g.toDouble() / 255.0;
        final blue = pixel.b.toDouble() / 255.0;

        inputData[index] = (red - mean[0]) / std[0];

        inputData[planeSize + index] = (green - mean[1]) / std[1];

        inputData[(2 * planeSize) + index] = (blue - mean[2]) / std[2];
      }
    }

    final inputName = session.inputNames.first;
    final outputName = session.outputNames.first;

    final inputTensor = await OrtValue.fromList(inputData, [
      1,
      3,
      inputSize,
      inputSize,
    ]);

    Map<String, OrtValue>? outputs;

    try {
      outputs = await session.run({inputName: inputTensor});

      final outputTensor = outputs[outputName];

      if (outputTensor == null) {
        throw StateError('The model did not return the expected output.');
      }

      final rawOutput = await outputTensor.asList();
      final logits = _flattenNumbers(rawOutput);

      if (logits.length != 2) {
        throw StateError(
          'Expected 2 classification outputs, '
          'but received ${logits.length}. '
          'Check the model output contract.',
        );
      }

      final probabilities = _softmax(logits);

      // Class order must match the order used during training.
      const normalIndex = 0;
      const pneumoniaIndex = 1;

      final normalProbability = probabilities[normalIndex];

      final pneumoniaProbability = probabilities[pneumoniaIndex];

      final isPneumonia = pneumoniaProbability >= normalProbability;

      final confidence = isPneumonia ? pneumoniaProbability : normalProbability;

      return PneumoniaInferenceResult(
        prediction: isPneumonia ? 'PNEUMONIA' : 'NORMAL',
        confidence: confidence,
        normalProbability: normalProbability,
        pneumoniaProbability: pneumoniaProbability,
        executedAt: DateTime.now(),
      );
    } finally {
      inputTensor.dispose();

      if (outputs != null) {
        for (final output in outputs.values) {
          output.dispose();
        }
      }
    }
  }

  List<double> _flattenNumbers(dynamic value) {
    final numbers = <double>[];

    void visit(dynamic item) {
      if (item is num) {
        numbers.add(item.toDouble());
      } else if (item is List) {
        for (final child in item) {
          visit(child);
        }
      } else {
        throw FormatException(
          'Unexpected model output type: '
          '${item.runtimeType}',
        );
      }
    }

    visit(value);
    return numbers;
  }

  List<double> _softmax(List<double> logits) {
    final maxLogit = logits.reduce(math.max);

    final exponentials = logits
        .map((value) => math.exp(value - maxLogit))
        .toList();

    final sum = exponentials.reduce((a, b) => a + b);

    return exponentials.map((value) => value / sum).toList();
  }

  Future<void> dispose() async {
    final session = _session;
    _session = null;

    await session?.close();
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Brain Tumor Inference Service
// ─────────────────────────────────────────────────────────────────────────────

/// ONNX inference service for the Brain Tumor ResNet18 model.
///
/// Preprocessing (per notebook):
///   • Resize to 224×224 (bilinear, default)
///   • Convert to RGB
///   • Normalize per channel: mean=[0.485,0.456,0.406], std=[0.229,0.224,0.225]
///   • Layout: NCHW [1, 3, 224, 224], float32
///
/// Output: raw logits [1, 4]
///   • No softmax is applied inside the model; softmax is applied here
///     to produce per-class probabilities for display only.
///   • Class index → label (alphabetical, matching PyTorch ImageFolder):
///       0 = glioma
///       1 = meningioma
///       2 = notumor
///       3 = pituitary
class BrainTumorInferenceService {
  BrainTumorInferenceService._();

  static final BrainTumorInferenceService instance =
      BrainTumorInferenceService._();

  static const String modelAsset = 'assets/models/brain_tumor_resnet18.onnx';

  static const int inputSize = 224;

  /// ImageNet mean per channel (R, G, B).
  static const List<double> mean = [0.485, 0.456, 0.406];

  /// ImageNet standard deviation per channel (R, G, B).
  static const List<double> std = [0.229, 0.224, 0.225];

  /// Class labels in the exact order produced by PyTorch ImageFolder
  /// (sorted alphabetically from the training directory names).
  static const List<String> classLabels = [
    'glioma', // index 0
    'meningioma', // index 1
    'notumor', // index 2
    'pituitary', // index 3
  ];

  /// Human-readable display names for each class index.
  static const List<String> classDisplayNames = [
    'Glioma',
    'Meningioma',
    'No Tumor',
    'Pituitary',
  ];

  final OnnxRuntime _runtime = OnnxRuntime();

  OrtSession? _session;
  bool _isInitializing = false;

  bool get isInitialized => _session != null;

  Future<void> initialize() async {
    if (_session != null) return;

    if (_isInitializing) {
      while (_isInitializing) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      if (_session != null) return;
    }

    _isInitializing = true;

    try {
      final session = await _runtime.createSessionFromAsset(modelAsset);

      if (session.inputNames.isEmpty || session.outputNames.isEmpty) {
        await session.close();
        throw StateError(
          'The Brain Tumor ONNX model has no input or output tensors.',
        );
      }

      _session = session;
    } finally {
      _isInitializing = false;
    }
  }

  /// Runs inference on [imageFile] and returns a [BrainTumorInferenceResult].
  ///
  /// Throws if the file is missing, cannot be decoded, or the model output
  /// is malformed. Never returns fabricated results.
  Future<BrainTumorInferenceResult> analyzeImage(File imageFile) async {
    await initialize();

    final session = _session!;

    if (!await imageFile.exists()) {
      throw ArgumentError('The selected image file does not exist.');
    }

    final bytes = await imageFile.readAsBytes();
    final decoded = img.decodeImage(bytes);

    if (decoded == null) {
      throw const FormatException('Could not decode the selected image file.');
    }

    // Resize to 224×224.
    final resized = img.copyResize(
      decoded,
      width: inputSize,
      height: inputSize,
    );

    // Build NCHW float32 tensor.
    final inputData = Float32List(3 * inputSize * inputSize);
    final planeSize = inputSize * inputSize;

    for (var y = 0; y < inputSize; y++) {
      for (var x = 0; x < inputSize; x++) {
        final pixel = resized.getPixel(x, y);
        final index = y * inputSize + x;

        final red = pixel.r.toDouble() / 255.0;
        final green = pixel.g.toDouble() / 255.0;
        final blue = pixel.b.toDouble() / 255.0;

        inputData[index] = (red - mean[0]) / std[0];
        inputData[planeSize + index] = (green - mean[1]) / std[1];
        inputData[(2 * planeSize) + index] = (blue - mean[2]) / std[2];
      }
    }

    final inputName = session.inputNames.first; // 'image'
    final outputName = session.outputNames.first; // 'output'

    final inputTensor = await OrtValue.fromList(inputData, [
      1,
      3,
      inputSize,
      inputSize,
    ]);

    Map<String, OrtValue>? outputs;

    try {
      outputs = await session.run({inputName: inputTensor});

      final outputTensor = outputs[outputName];

      if (outputTensor == null) {
        throw StateError(
          'The Brain Tumor model did not return the expected output tensor.',
        );
      }

      final rawOutput = await outputTensor.asList();
      final logits = _flattenNumbers(rawOutput);

      if (logits.length != 4) {
        throw StateError(
          'Expected 4 classification outputs (glioma, meningioma, notumor, '
          'pituitary), but received ${logits.length}. '
          'Check the model output contract.',
        );
      }

      // Validate outputs: reject NaN / Infinity values.
      for (final v in logits) {
        if (v.isNaN || v.isInfinite) {
          throw StateError(
            'Brain Tumor model produced invalid output values (NaN or Infinity). '
            'The model output is rejected.',
          );
        }
      }

      // Convert raw logits → probabilities.
      final probabilities = _softmax(logits);

      // Predicted class is the argmax over probabilities
      // (softmax preserves relative ordering of logits).
      var predictedIndex = 0;
      var maxProb = probabilities[0];
      for (var i = 1; i < probabilities.length; i++) {
        if (probabilities[i] > maxProb) {
          maxProb = probabilities[i];
          predictedIndex = i;
        }
      }

      return BrainTumorInferenceResult(
        prediction: classLabels[predictedIndex],
        confidence: maxProb,
        gliomaScore: probabilities[0],
        meningiomaScore: probabilities[1],
        noTumorScore: probabilities[2],
        pituitaryScore: probabilities[3],
        executedAt: DateTime.now(),
      );
    } finally {
      inputTensor.dispose();

      if (outputs != null) {
        for (final output in outputs.values) {
          output.dispose();
        }
      }
    }
  }

  List<double> _flattenNumbers(dynamic value) {
    final numbers = <double>[];

    void visit(dynamic item) {
      if (item is num) {
        numbers.add(item.toDouble());
      } else if (item is List) {
        for (final child in item) {
          visit(child);
        }
      } else {
        throw FormatException(
          'Unexpected Brain Tumor model output type: ${item.runtimeType}',
        );
      }
    }

    visit(value);
    return numbers;
  }

  List<double> _softmax(List<double> logits) {
    final maxLogit = logits.reduce(math.max);
    final exponentials = logits.map((v) => math.exp(v - maxLogit)).toList();
    final sum = exponentials.reduce((a, b) => a + b);
    return exponentials.map((v) => v / sum).toList();
  }

  Future<void> dispose() async {
    final session = _session;
    _session = null;
    await session?.close();
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Diabetic Retinopathy Inference Service
// ─────────────────────────────────────────────────────────────────────────────

/// ONNX inference service for the Diabetic Retinopathy ResNet18 model.
///
/// Preprocessing (per training notebook & evaluation pipeline):
///   • Color format: RGB (converted from input image)
///   • Resize to 224×224 (bilinear interpolation)
///   • Rescale pixel values: [0, 255] → [0.0, 1.0]
///   • Normalize per channel: mean=[0.485, 0.456, 0.406], std=[0.229, 0.224, 0.225]
///   • Layout: NCHW [1, 3, 224, 224], float32
///
/// Output: raw logits [1, 5]
///   • No softmax is applied inside the model; softmax is applied here
///     to produce per-class probabilities for display only.
///   • Class index → label (alphabetical, matching training order):
///       0 = Mild
///       1 = Moderate
///       2 = No_DR
///       3 = Proliferate_DR
///       4 = Severe
class DiabeticRetinopathyInferenceService {
  DiabeticRetinopathyInferenceService._();

  static final DiabeticRetinopathyInferenceService instance =
      DiabeticRetinopathyInferenceService._();

  static const String modelAsset = 'assets/models/dr_resnet18.onnx';

  static const int inputSize = 224;

  /// ImageNet mean per channel (R, G, B).
  static const List<double> mean = [0.485, 0.456, 0.406];

  /// ImageNet standard deviation per channel (R, G, B).
  static const List<double> std = [0.229, 0.224, 0.225];

  /// Class labels in the exact order produced during training
  /// (sorted alphabetically from the training directory names).
  static const List<String> classLabels = [
    'Mild', // index 0
    'Moderate', // index 1
    'No_DR', // index 2
    'Proliferate_DR', // index 3
    'Severe', // index 4
  ];

  /// Human-readable display names for each class index.
  static const List<String> classDisplayNames = [
    'Mild',
    'Moderate',
    'No DR',
    'Proliferative DR',
    'Severe',
  ];

  final OnnxRuntime _runtime = OnnxRuntime();

  OrtSession? _session;
  bool _isInitializing = false;

  bool get isInitialized => _session != null;

  Future<void> initialize() async {
    if (_session != null) return;

    if (_isInitializing) {
      while (_isInitializing) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      if (_session != null) return;
    }

    _isInitializing = true;

    try {
      final session = await _runtime.createSessionFromAsset(modelAsset);

      if (session.inputNames.isEmpty || session.outputNames.isEmpty) {
        await session.close();
        throw StateError(
          'The Diabetic Retinopathy ONNX model has no input or output tensors.',
        );
      }

      _session = session;
    } finally {
      _isInitializing = false;
    }
  }

  /// Runs inference on [imageFile] and returns a [DiabeticRetinopathyInferenceResult].
  ///
  /// Throws if the file is missing, cannot be decoded, or the model output
  /// is malformed. Never returns fabricated results.
  Future<DiabeticRetinopathyInferenceResult> analyzeImage(File imageFile) async {
    await initialize();

    final session = _session!;

    if (!await imageFile.exists()) {
      throw ArgumentError('The selected image file does not exist.');
    }

    final bytes = await imageFile.readAsBytes();
    final decoded = img.decodeImage(bytes);

    if (decoded == null) {
      throw const FormatException('Could not decode the selected image file.');
    }

    // Resize to 224×224 using bilinear interpolation.
    final resized = img.copyResize(
      decoded,
      width: inputSize,
      height: inputSize,
      interpolation: img.Interpolation.linear,
    );

    // Build NCHW float32 tensor: [1, 3, 224, 224].
    final inputData = Float32List(3 * inputSize * inputSize);
    final planeSize = inputSize * inputSize;

    for (var y = 0; y < inputSize; y++) {
      for (var x = 0; x < inputSize; x++) {
        final pixel = resized.getPixel(x, y);
        final index = y * inputSize + x;

        final red = pixel.r.toDouble() / 255.0;
        final green = pixel.g.toDouble() / 255.0;
        final blue = pixel.b.toDouble() / 255.0;

        inputData[index] = (red - mean[0]) / std[0];
        inputData[planeSize + index] = (green - mean[1]) / std[1];
        inputData[(2 * planeSize) + index] = (blue - mean[2]) / std[2];
      }
    }

    final inputName = session.inputNames.first; // 'image'
    final outputName = session.outputNames.first; // 'logits'

    final inputTensor = await OrtValue.fromList(inputData, [
      1,
      3,
      inputSize,
      inputSize,
    ]);

    Map<String, OrtValue>? outputs;

    try {
      outputs = await session.run({inputName: inputTensor});

      final outputTensor = outputs[outputName];

      if (outputTensor == null) {
        throw StateError(
          'The Diabetic Retinopathy model did not return the expected output tensor.',
        );
      }

      final rawOutput = await outputTensor.asList();
      final logits = _flattenNumbers(rawOutput);

      if (logits.length != 5) {
        throw StateError(
          'Expected 5 classification outputs (Mild, Moderate, No_DR, '
          'Proliferate_DR, Severe), but received ${logits.length}. '
          'Check the model output contract.',
        );
      }

      // Validate outputs: reject NaN / Infinity values.
      for (final v in logits) {
        if (v.isNaN || v.isInfinite) {
          throw StateError(
            'Diabetic Retinopathy model produced invalid output values (NaN or Infinity). '
            'The model output is rejected.',
          );
        }
      }

      // Convert raw logits → probabilities using softmax.
      final probabilities = _softmax(logits);

      // Predicted class is the argmax over probabilities.
      var predictedIndex = 0;
      var maxProb = probabilities[0];
      for (var i = 1; i < probabilities.length; i++) {
        if (probabilities[i] > maxProb) {
          maxProb = probabilities[i];
          predictedIndex = i;
        }
      }

      return DiabeticRetinopathyInferenceResult(
        prediction: classLabels[predictedIndex],
        confidence: maxProb,
        mildScore: probabilities[0],
        moderateScore: probabilities[1],
        noDrScore: probabilities[2],
        proliferateDrScore: probabilities[3],
        severeScore: probabilities[4],
        executedAt: DateTime.now(),
      );
    } finally {
      inputTensor.dispose();

      if (outputs != null) {
        for (final output in outputs.values) {
          output.dispose();
        }
      }
    }
  }

  List<double> _flattenNumbers(dynamic value) {
    final numbers = <double>[];

    void visit(dynamic item) {
      if (item is num) {
        numbers.add(item.toDouble());
      } else if (item is List) {
        for (final child in item) {
          visit(child);
        }
      } else {
        throw FormatException(
          'Unexpected Diabetic Retinopathy model output type: ${item.runtimeType}',
        );
      }
    }

    visit(value);
    return numbers;
  }

  List<double> _softmax(List<double> logits) {
    final maxLogit = logits.reduce(math.max);
    final exponentials = logits.map((v) => math.exp(v - maxLogit)).toList();
    final sum = exponentials.reduce((a, b) => a + b);
    return exponentials.map((v) => v / sum).toList();
  }

  Future<void> dispose() async {
    final session = _session;
    _session = null;
    await session?.close();
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Skin Lesion Inference Service
// ─────────────────────────────────────────────────────────────────────────────

/// ONNX inference service for the Skin Lesion ResNet18 V5 model.
///
/// Experimental AI-assisted finding generator requiring doctor review;
/// predictions are not definitive medical diagnoses.
///
/// Preprocessing (verified against assets/models/skin_resnet18.ipynb):
///   • Color format: RGB (grayscale/RGBA/palette images converted to 3-channel RGB)
///   • Resize to 224×224 (bilinear interpolation, matching torchvision.transforms.Resize)
///   • Scale pixel values: [0, 255] → [0.0, 1.0] (matching ToTensor)
///   • Normalize per channel: mean=[0.485, 0.456, 0.406], std=[0.229, 0.224, 0.225]
///   • Layout: HWC → NCHW [1, 3, 224, 224], float32
///
/// Model I/O contract (verified against assets/models/wisteria_skin_resnet18_v5.onnx):
///   • Input name:  'input'  shape [1, 3, 224, 224], float32
///   • Output name: 'output' shape [1, 7], float32 (raw logits, no softmax in graph)
///   • Softmax is applied here to produce probabilities for all 7 classes:
///       0 = akiec — Actinic Keratoses and Intraepithelial Carcinoma
///       1 = bcc   — Basal Cell Carcinoma
///       2 = bkl   — Benign Keratosis-like Lesions
///       3 = df    — Dermatofibroma
///       4 = mel   — Melanoma
///       5 = nv    — Melanocytic Nevi
///       6 = vasc  — Vascular Lesions
class SkinLesionInferenceService {
  SkinLesionInferenceService._();

  static final SkinLesionInferenceService instance =
      SkinLesionInferenceService._();

  static const String modelAsset = 'assets/models/wisteria_skin_resnet18_v5.onnx';

  static const String expectedInputName = 'input';
  static const String expectedOutputName = 'output';

  static const int inputSize = 224;
  static const int expectedClassCount = 7;

  /// ImageNet mean per channel (R, G, B).
  static const List<double> mean = [0.485, 0.456, 0.406];

  /// ImageNet standard deviation per channel (R, G, B).
  static const List<double> std = [0.229, 0.224, 0.225];

  /// Class codes in the exact order used during training (HAM10000 / ISIC 2018).
  static const List<String> classLabels = [
    'akiec', // index 0
    'bcc', // index 1
    'bkl', // index 2
    'df', // index 3
    'mel', // index 4
    'nv', // index 5
    'vasc', // index 6
  ];

  /// Human-readable display names matching [classLabels] index-for-index.
  static const List<String> classDisplayNames = [
    'Actinic Keratoses and Intraepithelial Carcinoma',
    'Basal Cell Carcinoma',
    'Benign Keratosis-like Lesions',
    'Dermatofibroma',
    'Melanoma',
    'Melanocytic Nevi',
    'Vascular Lesions',
  ];

  /// Classes generally flagged for higher clinical attention / urgent review.
  static const Set<String> highRiskClasses = {'akiec', 'bcc', 'mel'};

  final OnnxRuntime _runtime = OnnxRuntime();

  OrtSession? _session;
  bool _isInitializing = false;

  bool get isInitialized => _session != null;

  Future<void> initialize() async {
    if (_session != null) return;

    if (_isInitializing) {
      while (_isInitializing) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      if (_session != null) return;
    }

    _isInitializing = true;

    try {
      OrtSession session;
      try {
        session = await _runtime.createSessionFromAsset(modelAsset);
      } catch (e) {
        throw StateError(
          'Could not load Skin Lesion ONNX model asset "$modelAsset": $e',
        );
      }

      if (session.inputNames.isEmpty || session.outputNames.isEmpty) {
        await session.close();
        throw StateError(
          'The Skin Lesion ONNX model has no input or output tensors.',
        );
      }

      if (!session.inputNames.contains(expectedInputName)) {
        final actual = session.inputNames.join(', ');
        await session.close();
        throw StateError(
          'Skin Lesion ONNX model missing expected input "$expectedInputName" '
          '(found: $actual).',
        );
      }

      if (!session.outputNames.contains(expectedOutputName)) {
        final actual = session.outputNames.join(', ');
        await session.close();
        throw StateError(
          'Skin Lesion ONNX model missing expected output "$expectedOutputName" '
          '(found: $actual).',
        );
      }

      _session = session;
    } finally {
      _isInitializing = false;
    }
  }

  /// Decodes and preprocesses raw image [bytes] into a Float32 NCHW tensor
  /// matching the training notebook's `val_transform` exactly:
  /// RGB conversion → resize 224×224 (bilinear) → scale [0, 1] → normalize → NCHW.
  static Float32List preprocessImageBytes(Uint8List bytes) {
    return preprocessImage(_decodeMedicalImage(bytes));
  }

  /// Preprocesses an already-decoded [img.Image] into a Float32 NCHW buffer
  /// of length `3 * 224 * 224` representing shape `[1, 3, 224, 224]`.
  static Float32List preprocessImage(img.Image decoded) {
    if (decoded.width <= 0 || decoded.height <= 0) {
      throw const FormatException('The selected image has invalid dimensions.');
    }

    // Explicitly convert to 3-channel RGB (matching PIL Image.convert("RGB")).
    final rgb = decoded.numChannels == 3
        ? decoded
        : decoded.convert(numChannels: 3);

    // Resize to 224×224 using bilinear interpolation.
    final resized = img.copyResize(
      rgb,
      width: inputSize,
      height: inputSize,
      interpolation: img.Interpolation.linear,
    );

    final planeSize = inputSize * inputSize;
    final inputData = Float32List(3 * planeSize);

    // Convert HWC → NCHW: [1, 3, 224, 224].
    for (var y = 0; y < inputSize; y++) {
      for (var x = 0; x < inputSize; x++) {
        final pixel = resized.getPixel(x, y);
        final index = y * inputSize + x;

        // Scale to [0.0, 1.0] safely across bit depths (r/255 for 8-bit images).
        final red = pixel.rNormalized.toDouble();
        final green = pixel.gNormalized.toDouble();
        final blue = pixel.bNormalized.toDouble();

        inputData[index] = (red - mean[0]) / std[0];
        inputData[planeSize + index] = (green - mean[1]) / std[1];
        inputData[(2 * planeSize) + index] = (blue - mean[2]) / std[2];
      }
    }

    return inputData;
  }

  /// Runs offline ONNX inference on [imageFile] and returns a
  /// [SkinLesionInferenceResult] containing the predicted class and
  /// softmax probabilities for all seven skin lesion classes.
  ///
  /// Throws descriptive errors if the file is missing, unreadable, invalid,
  /// or if the model returns unexpected dimensions or non-finite values.
  Future<SkinLesionInferenceResult> analyzeImage(File imageFile) async {
    await initialize();

    final session = _session!;

    if (!await imageFile.exists()) {
      throw ArgumentError('The selected image file does not exist.');
    }

    final Uint8List bytes;
    try {
      bytes = await imageFile.readAsBytes();
    } catch (e) {
      throw FileSystemException(
        'Could not read the selected image file: $e',
        imageFile.path,
      );
    }

    final inputData = preprocessImageBytes(bytes);

    final inputTensor = await OrtValue.fromList(inputData, [
      1,
      3,
      inputSize,
      inputSize,
    ]);

    Map<String, OrtValue>? outputs;

    try {
      outputs = await session.run({expectedInputName: inputTensor});

      final outputTensor = outputs[expectedOutputName];
      if (outputTensor == null) {
        throw StateError(
          'The Skin Lesion model did not return the expected output tensor "$expectedOutputName".',
        );
      }

      final outputShape = outputTensor.shape;
      final isValidShape =
          (outputShape.length == 2 &&
              outputShape[0] == 1 &&
              outputShape[1] == expectedClassCount) ||
          (outputShape.length == 1 && outputShape[0] == expectedClassCount);
      if (!isValidShape) {
        throw StateError(
          'Unexpected Skin Lesion output tensor shape: $outputShape '
          '(expected [1, $expectedClassCount]).',
        );
      }

      final rawOutput = await outputTensor.asList();
      final logits = _flattenNumbers(rawOutput);

      if (logits.length != expectedClassCount) {
        throw StateError(
          'Expected $expectedClassCount classification outputs '
          '(akiec, bcc, bkl, df, mel, nv, vasc), but received ${logits.length}. '
          'Check the model output contract.',
        );
      }

      final probabilities = softmax(logits);
      return buildResultFromProbabilities(probabilities);
    } finally {
      inputTensor.dispose();

      if (outputs != null) {
        for (final output in outputs.values) {
          output.dispose();
        }
      }
    }
  }

  /// Numerically stable softmax converting raw [logits] to probabilities.
  /// Rejects empty, NaN, or infinite logits.
  static List<double> softmax(List<double> logits) => _stableSoftmax(logits);

  /// Builds a [SkinLesionInferenceResult] from a validated 7-element
  /// probability list in exact training class order.
  static SkinLesionInferenceResult buildResultFromProbabilities(
    List<double> probabilities, {
    DateTime? executedAt,
  }) {
    if (probabilities.length != expectedClassCount) {
      throw StateError(
        'Expected $expectedClassCount probabilities, got ${probabilities.length}.',
      );
    }

    var predictedIndex = 0;
    var maxProb = probabilities[0];
    for (var i = 1; i < probabilities.length; i++) {
      if (probabilities[i] > maxProb) {
        maxProb = probabilities[i];
        predictedIndex = i;
      }
    }

    return SkinLesionInferenceResult(
      prediction: classLabels[predictedIndex],
      confidence: maxProb,
      akiecScore: probabilities[0],
      bccScore: probabilities[1],
      bklScore: probabilities[2],
      dfScore: probabilities[3],
      melScore: probabilities[4],
      nvScore: probabilities[5],
      vascScore: probabilities[6],
      executedAt: executedAt ?? DateTime.now(),
    );
  }

  List<double> _flattenNumbers(dynamic value) {
    final numbers = <double>[];

    void visit(dynamic item) {
      if (item is num) {
        numbers.add(item.toDouble());
      } else if (item is List) {
        for (final child in item) {
          visit(child);
        }
      } else {
        throw FormatException(
          'Unexpected Skin Lesion model output type: ${item.runtimeType}',
        );
      }
    }

    visit(value);
    return numbers;
  }

  Future<void> dispose() async {
    final session = _session;
    _session = null;
    await session?.close();
  }
}
