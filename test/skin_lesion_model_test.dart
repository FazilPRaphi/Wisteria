import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:wisteria/core/database/database.dart';
import 'package:wisteria/core/database/repositories/examination_repository.dart';
import 'package:wisteria/core/database/repositories/medical_model_repository.dart';
import 'package:wisteria/core/database/repositories/model_run_repository.dart';
import 'package:wisteria/core/models/system_model_catalog.dart';
import 'package:wisteria/core/services/model_registry_service.dart';
import 'package:wisteria/core/services/onnx_inference_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Skin Lesion ResNet18 V5 Catalog & Metadata Tests', () {
    test('Skin lesion model is properly registered in SystemModelCatalog', () {
      final model = SystemModelCatalog.skinLesionResNet18;

      expect(model.id, equals('wisteria-skin-lesion-resnet18'));
      expect(model.displayName, equals('Skin Lesion ResNet18 V5'));
      expect(model.task, equals('Skin Lesion Classification'));
      expect(model.modality, equals('Dermoscopy'));
      expect(model.architecture, equals('ResNet-18'));
      expect(model.runtime, equals('ONNX Runtime'));
      expect(
        model.assetPath,
        equals('assets/models/wisteria_skin_resnet18_v5.onnx'),
      );
      expect(model.version, equals('5.0.0'));
      expect(model.isSupported, isTrue);

      // Verify exact 7 output classes in training order.
      expect(
        model.outputClasses,
        equals(['akiec', 'bcc', 'bkl', 'df', 'mel', 'nv', 'vasc']),
      );

      // Verify presence in allModels and getById without removing existing models.
      final ids = SystemModelCatalog.allModels.map((m) => m.id).toList();
      expect(ids, contains('wisteria-pneumonia-resnet18'));
      expect(ids, contains('wisteria-brain-tumor-resnet18'));
      expect(ids, contains('wisteria-diabetic-retinopathy-resnet18'));
      expect(ids, contains(model.id));
      expect(SystemModelCatalog.getById(model.id), isNotNull);
      expect(SystemModelCatalog.getById(model.id)!.id, equals(model.id));
    });

    test('MedicalModelRepository constants match catalog', () {
      expect(
        MedicalModelRepository.skinLesionModelId,
        equals(SystemModelCatalog.skinLesionResNet18.id),
      );
      expect(
        MedicalModelRepository.skinLesionVersionId,
        equals('wisteria-skin-lesion-resnet18-v1'),
      );
    });
  });

  group('Skin Lesion Database Registry & Persistence Tests', () {
    late WisteriaDatabase db;
    late MedicalModelRepository modelRepo;
    late ModelRunRepository runRepo;

    setUp(() {
      db = WisteriaDatabase(NativeDatabase.memory());
      modelRepo = MedicalModelRepository(db);
      runRepo = ModelRunRepository(db);
    });

    tearDown(() async {
      await db.close();
    });

    test('ModelRegistryService synchronizes skin lesion model and version into DB', () async {
      final registryService = ModelRegistryService(db);
      await registryService.synchronizeCatalog();

      final model = await modelRepo.getModelById(
        MedicalModelRepository.skinLesionModelId,
      );
      expect(model, isNotNull);
      expect(model!.name, equals('Skin Lesion ResNet18 V5'));
      expect(model.task, equals('Skin Lesion Classification'));
      expect(model.modality, equals('Dermoscopy'));
      expect(model.runtime, equals('ONNX Runtime'));

      final versions = await modelRepo.getVersionsForModel(
        MedicalModelRepository.skinLesionModelId,
      );
      expect(versions, isNotEmpty);
      final version = versions.first;
      expect(version.id, equals(MedicalModelRepository.skinLesionVersionId));
      expect(version.version, equals('5.0.0'));
      expect(
        version.filePath,
        equals('assets/models/wisteria_skin_resnet18_v5.onnx'),
      );
    });

    test('ModelRunRepository saves and retrieves skin lesion run results and findings', () async {
      final registryService = ModelRegistryService(db);
      await registryService.synchronizeCatalog();

      await db.into(db.patients).insert(
        PatientsCompanion.insert(
          id: 'test-patient-skin',
          name: 'Alex Dermoscopy',
        ),
      );

      await db.into(db.examinations).insert(
        ExaminationsCompanion.insert(
          id: 'test-exam-skin',
          patientId: 'test-patient-skin',
          examinationType: 'Dermoscopy',
          examinationDate: DateTime.now(),
          previousDataRange: '6 Months',
          status: 'DRAFT',
        ),
      );

      await db.into(db.medicalImages).insert(
        MedicalImagesCompanion.insert(
          id: 'test-image-skin',
          examinationId: 'test-exam-skin',
          filePath: 'path/to/lesion.png',
          originalFileName: 'lesion.png',
          fileFormat: 'png',
          modality: 'Dermoscopy',
          clinicalDate: DateTime.now(),
        ),
      );

      final scores = {
        'akiec': 0.04,
        'bcc': 0.06,
        'bkl': 0.10,
        'df': 0.02,
        'mel': 0.65,
        'nv': 0.11,
        'vasc': 0.02,
      };

      await runRepo.saveSuccessfulSkinLesionRun(
        runId: 'run-skin-01',
        resultId: 'result-skin-01',
        findingId: 'finding-skin-01',
        examinationId: 'test-exam-skin',
        modelId: MedicalModelRepository.skinLesionModelId,
        modelVersionId: MedicalModelRepository.skinLesionVersionId,
        inputImageId: 'test-image-skin',
        inputImageDate: DateTime.now(),
        executionTimestamp: DateTime.now(),
        prediction: 'mel',
        confidence: 0.65,
        scores: scores,
      );

      // Finalize examination after saving inference results.
      await ExaminationRepository(db).updateExamination(
        examinationId: 'test-exam-skin',
        status: 'COMPLETED',
      );

      final runs = await runRepo.getRunsForExamination('test-exam-skin');
      expect(runs.length, equals(1));
      expect(
        runs.first.modelId,
        equals(MedicalModelRepository.skinLesionModelId),
      );

      final result = await runRepo.getResultForRun('run-skin-01');
      expect(result, isNotNull);
      expect(result!.status, equals('SUCCESS'));
      expect(result.confidence, equals('0.65'));

      final parsedRaw = jsonDecode(result.rawModelOutput!) as Map<String, dynamic>;
      expect(parsedRaw['modelType'], equals('skin_lesion'));
      expect(parsedRaw['prediction'], equals('mel'));
      for (final entry in scores.entries) {
        expect(parsedRaw[entry.key], equals(entry.value));
      }

      final findings = await runRepo.getFindingsForResult('result-skin-01');
      expect(findings.length, equals(1));
      expect(findings.first.label, equals('classification'));
      expect(findings.first.value, equals('mel'));
      expect(findings.first.confidence, equals('0.65'));
    });
  });

  group('Skin Lesion Preprocessing & Output Contract Verification', () {
    test('ONNX tensor contract, ImageNet stats, and class order match notebook', () {
      expect(SkinLesionInferenceService.expectedInputName, equals('input'));
      expect(SkinLesionInferenceService.expectedOutputName, equals('output'));
      expect(SkinLesionInferenceService.inputSize, equals(224));
      expect(SkinLesionInferenceService.expectedClassCount, equals(7));
      expect(
        SkinLesionInferenceService.mean,
        equals([0.485, 0.456, 0.406]),
      );
      expect(
        SkinLesionInferenceService.std,
        equals([0.229, 0.224, 0.225]),
      );
      expect(
        SkinLesionInferenceService.classLabels,
        equals(['akiec', 'bcc', 'bkl', 'df', 'mel', 'nv', 'vasc']),
      );
      expect(
        SkinLesionInferenceService.classDisplayNames,
        equals([
          'Actinic Keratoses and Intraepithelial Carcinoma',
          'Basal Cell Carcinoma',
          'Benign Keratosis-like Lesions',
          'Dermatofibroma',
          'Melanoma',
          'Melanocytic Nevi',
          'Vascular Lesions',
        ]),
      );
    });

    test('ONNX asset file exists and is non-empty', () {
      final file = File(SystemModelCatalog.skinLesionResNet18.assetPath);
      expect(file.existsSync(), isTrue);
      expect(file.lengthSync(), greaterThan(40 * 1024 * 1024));
    });

    test('Preprocessing outputs NCHW [1, 3, 224, 224] Float32 normalized tensor', () {
      // Solid color RGB image: R=255, G=128, B=0
      final rgbImage = img.Image(width: 64, height: 48, numChannels: 3);
      img.fill(rgbImage, color: img.ColorRgb8(255, 128, 0));

      final tensor = SkinLesionInferenceService.preprocessImage(rgbImage);
      const planeSize = 224 * 224;
      expect(tensor.length, equals(3 * planeSize));

      final expectedR = (1.0 - 0.485) / 0.229;
      final expectedG = ((128.0 / 255.0) - 0.456) / 0.224;
      final expectedB = (0.0 - 0.406) / 0.225;

      expect(tensor[0], closeTo(expectedR, 1e-4));
      expect(tensor[planeSize], closeTo(expectedG, 1e-4));
      expect(tensor[2 * planeSize], closeTo(expectedB, 1e-4));
    });

    test('Preprocessing converts grayscale and RGBA images to 3-channel RGB', () {
      final gray = img.Image(width: 32, height: 32, numChannels: 1);
      img.fill(gray, color: img.ColorUint8.rgb(127, 127, 127));
      final grayTensor = SkinLesionInferenceService.preprocessImage(gray);
      expect(grayTensor.length, equals(3 * 224 * 224));

      final rgba = img.Image(width: 32, height: 32, numChannels: 4);
      img.fill(rgba, color: img.ColorRgba8(50, 100, 200, 255));
      final rgbaBytes = Uint8List.fromList(img.encodePng(rgba));
      final rgbaTensor = SkinLesionInferenceService.preprocessImageBytes(
        rgbaBytes,
      );
      expect(rgbaTensor.length, equals(3 * 224 * 224));

      const planeSize = 224 * 224;
      expect(rgbaTensor[0], closeTo(((50.0 / 255.0) - 0.485) / 0.229, 1e-4));
      expect(
        rgbaTensor[planeSize],
        closeTo(((100.0 / 255.0) - 0.456) / 0.224, 1e-4),
      );
      expect(
        rgbaTensor[2 * planeSize],
        closeTo(((200.0 / 255.0) - 0.406) / 0.225, 1e-4),
      );
    });

    test('Softmax normalizes 7 logits, preserves ranking, and is stable', () {
      final logits = [1000.0, 1001.2, 999.5, 998.0, 1004.5, 1002.1, 997.0];
      final probs = SkinLesionInferenceService.softmax(logits);

      expect(probs.length, equals(7));
      final total = probs.reduce((a, b) => a + b);
      expect((total - 1.0).abs(), lessThan(1e-6));

      final result = SkinLesionInferenceService.buildResultFromProbabilities(
        probs,
      );
      expect(result.prediction, equals('mel')); // index 4 (1004.5)
      expect(
        result.displayName,
        equals('Melanoma'),
      );
      expect(result.confidence, closeTo(probs[4], 1e-9));
      expect(
        result.scores.keys.toList(),
        equals(['akiec', 'bcc', 'bkl', 'df', 'mel', 'nv', 'vasc']),
      );
    });

    test('Gracefully rejects invalid inputs, NaN/Inf logits, and wrong dimensions', () {
      expect(
        () => SkinLesionInferenceService.preprocessImageBytes(Uint8List(0)),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => SkinLesionInferenceService.preprocessImageBytes(
          Uint8List.fromList([1, 2, 3, 4, 5]),
        ),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => SkinLesionInferenceService.softmax([]),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => SkinLesionInferenceService.softmax([0.1, double.nan, 0.2]),
        throwsA(isA<StateError>()),
      );
      expect(
        () => SkinLesionInferenceService.softmax([0.1, double.infinity, 0.2]),
        throwsA(isA<StateError>()),
      );
      expect(
        () => SkinLesionInferenceService.buildResultFromProbabilities(
          [0.2, 0.3, 0.5],
        ),
        throwsA(isA<StateError>()),
      );
    });
  });
}
