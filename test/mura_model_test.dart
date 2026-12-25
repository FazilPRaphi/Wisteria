import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:wisteria/core/database/database.dart';
import 'package:wisteria/core/database/repositories/examination_archive_repository.dart';
import 'package:wisteria/core/database/repositories/examination_repository.dart';
import 'package:wisteria/core/database/repositories/medical_model_repository.dart';
import 'package:wisteria/core/database/repositories/model_run_repository.dart';
import 'package:wisteria/core/models/system_model_catalog.dart';
import 'package:wisteria/core/services/examination_context.dart';
import 'package:wisteria/core/services/model_registry_service.dart';
import 'package:wisteria/core/services/onnx_inference_service.dart';
import 'package:wisteria/core/theme/wisteria_theme.dart';
import 'package:wisteria/features/examinations/examination_details_page.dart';

Future<void> fixture(
  WisteriaDatabase db, {
  bool saveRun = true,
  bool finalize = true,
}) async {
  await db
      .into(db.patients)
      .insert(PatientsCompanion.insert(id: 'p', name: 'Example'));
  await db
      .into(db.examinations)
      .insert(
        ExaminationsCompanion.insert(
          id: 'exam',
          patientId: 'p',
          examinationType: 'Musculoskeletal X-Ray',
          examinationDate: DateTime(2026, 1, 3),
          previousDataRange: '6 Months',
          status: 'DRAFT',
        ),
      );
  await db
      .into(db.medicalImages)
      .insert(
        MedicalImagesCompanion.insert(
          id: 'scan',
          examinationId: 'exam',
          filePath: 'test/fixture.png',
          originalFileName: 'study.png',
          fileFormat: 'png',
          modality: 'X-Ray',
          clinicalDate: DateTime(2026, 1, 2),
        ),
      );
  if (saveRun) {
    final result = MuraInferenceService.fromLogits([-1.0, 1.0]);
    await ModelRunRepository(db).saveSuccessfulMuraRun(
      runId: 'run',
      resultId: 'result',
      findingId: 'finding',
      examinationId: 'exam',
      modelId: MedicalModelRepository.muraModelId,
      modelVersionId: MedicalModelRepository.muraVersionId,
      inputImageId: 'scan',
      inputImageDate: DateTime(2026, 1, 2),
      executionTimestamp: DateTime(2026, 1, 4),
      prediction: result.prediction,
      confidence: result.confidence,
      scores: result.scores,
    );
    if (finalize) {
      await ExaminationRepository(db).updateExamination(
        examinationId: 'exam',
        status: 'COMPLETED',
      );
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const model = SystemModelCatalog.muraDenseNet121;
  test('Bundled MURA asset, signature, label order and version', () async {
    final bytes = await rootBundle.load(model.assetPath);
    expect(bytes.lengthInBytes, 28217044);
    expect(
      sha256.convert(Uint8List.sublistView(bytes)).toString(),
      model.sha256,
    );
    expect(model.outputClasses, ['Normal', 'Abnormal']);
    expect(model.version, '1.0');
    expect(model.architecture, 'DenseNet121');
    expect(model.modality, 'X-Ray');
    final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
    expect(manifest.listAssets(), isNot(contains('assets/models/mura.ipynb')));
  });

  // Independent reference digests of the patterned images below. Pillow 13
  // convert('RGB'), BILINEAR to 224², then Float32 /255, Normalize and CHW.
  for (final (w, h, expected) in [
    (
      327,
      512,
      'd1a1a69ad0a109a59a5961efeb04fd43c658ebab7e8ae21f05504b8b3921006d',
    ),
    (
      512,
      406,
      '2f9904bd82e5343d71c55ad0f055eb0f9f87b46426a45d3251e4076cf1671bc2',
    ),
    (
      113,
      95,
      'c818a37a2a9ef730e5c64a8d4c60e2bb047fa505e257e30e41ee0433bc91c567',
    ),
  ]) {
    test('Notebook preprocessing matches reference for ${w}x$h', () {
      final image = img.Image(
        width: w,
        height: h,
        numChannels: w == 327 ? 1 : 3,
      );
      for (final px in image) {
        final a = (px.x * 7 + px.y * 5) % 256;
        px.r = a;
        if (w != 327) {
          px.g = 255 - a;
          px.b = px.x % 256;
        }
      }
      final x = MuraInferenceService.preprocessImageBytes(img.encodePng(image));
      expect(x.length, 3 * 224 * 224);
      expect(sha256.convert(x.buffer.asUint8List()).toString(), expected);
    });
  }
  test('One stable softmax, positive threshold and invalid inputs', () async {
    for (final shift in [-10000.0, 0.0, 10000.0]) {
      final r = MuraInferenceService.fromLogits([shift + 2, shift]);
      expect(r.prediction, 'Normal');
      expect(r.normalProbability, closeTo(.880797078, 1e-8));
      expect(r.normalProbability + r.abnormalProbability, closeTo(1, 1e-12));
    }
    expect(MuraInferenceService.fromLogits([0, 0]).prediction, 'Abnormal');
    expect(() => MuraInferenceService.fromLogits([0]), throwsFormatException);
    expect(
      () => MuraInferenceService.fromLogits([double.nan, 0]),
      throwsStateError,
    );
    expect(
      () => MuraInferenceService.fromLogits([0, double.infinity]),
      throwsStateError,
    );
    for (final bytes in [
      Uint8List(0),
      Uint8List.fromList([1, 2, 3, 4, 5]),
    ]) {
      expect(
        () => MuraInferenceService.preprocessImageBytes(bytes),
        throwsFormatException,
      );
    }
    await expectLater(
      MuraInferenceService.instance.analyzeImage(File('test/missing-xray.png')),
      throwsFormatException,
    );
  });
  test('Registry is idempotent and missing assets are unavailable', () async {
    final db = WisteriaDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final service = ModelRegistryService(db);
    final models = MedicalModelRepository(db);
    await service.synchronizeCatalog();
    await service.synchronizeCatalog();
    expect(await models.getVersionsForModel(model.id), hasLength(1));
    final version = await models.getInstalledVersion(model.id);
    expect(version?.checksum, model.sha256);
    expect(version?.id, MedicalModelRepository.muraVersionId);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMessageHandler('flutter/assets', (message) async => null);
    addTearDown(() => messenger.setMockMessageHandler('flutter/assets', null));
    await service.synchronizeCatalog();
    expect(await models.getInstalledVersion(model.id), isNull);
    expect(await models.getVersionsForModel(model.id), hasLength(1));
    expect(await db.select(db.modelFindings).get(), isEmpty);
  });
  test(
    'Runs, image dates, findings, archive, analytics and history remain linked',
    () async {
      final db = WisteriaDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await ModelRegistryService(db).synchronizeCatalog();
      await fixture(db);
      final run = await db.select(db.modelRuns).getSingle();
      expect(run.inputImageDate, DateTime(2026, 1, 2));
      expect(run.executionTimestamp, DateTime(2026, 1, 4));
      expect(run.modelVersionId, MedicalModelRepository.muraVersionId);
      final result = await db.select(db.modelRunResults).getSingle();
      final raw = jsonDecode(result.rawModelOutput!);
      expect(raw['modelType'], 'mura');
      expect(raw['Normal'] + raw['Abnormal'], closeTo(1, 1e-10));
      expect((await db.select(db.modelFindings).getSingle()).value, 'Abnormal');
      final entry = (await ExaminationArchiveRepository(db).load('p')).single;
      expect(entry.image?.id, 'scan');
      expect(entry.screening.model, model.displayName);
      expect(entry.screening.version, model.version);
      expect(entry.screening.classification, 'Abnormal');
      expect(entry.screening.muraScores?['Abnormal'], closeTo(.880797, 1e-6));
      final event = (await ExaminationContext(db).history('p')).single;
      expect(event.detail, contains('Abnormal'));
      expect(event.date, DateTime(2026, 1, 3));
      expect(await ExaminationContext(db).history('unrelated'), isEmpty);
    },
  );
  testWidgets('Saved MURA exam shows both scores and stays read-only', (
    tester,
  ) async {
    final db = WisteriaDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await tester.runAsync(() => ModelRegistryService(db).synchronizeCatalog());
    await fixture(db, saveRun: true, finalize: true);
    await tester.binding.setSurfaceSize(const Size(1430, 980));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        theme: buildWisteriaTheme(brightness: Brightness.dark),
        home: ExaminationDetailsPage(database: db, examinationId: 'exam'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Normal'), findsOneWidget);
    expect(find.text('Abnormal'), findsOneWidget);
    expect(find.text('PNEUMONIA'), findsNothing);
    // Finalized examination hides inference runner controls (immutable).
    expect(find.text('Run MURA'), findsNothing);
  });

  testWidgets('Draft X-ray exam shows explicit MURA and Pneumonia choices', (
    tester,
  ) async {
    final db = WisteriaDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await tester.runAsync(() => ModelRegistryService(db).synchronizeCatalog());
    await fixture(db, saveRun: false, finalize: false);
    await tester.binding.setSurfaceSize(const Size(1430, 980));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        theme: buildWisteriaTheme(brightness: Brightness.dark),
        home: ExaminationDetailsPage(database: db, examinationId: 'exam'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Run MURA'), findsOneWidget);
    final chest = find.text('Pneumonia · Chest');
    await tester.ensureVisible(chest);
    await tester.pumpAndSettle();
    await tester.tap(chest);
    await tester.pumpAndSettle();
    expect(find.text('Run Pneumonia ResNet18'), findsOneWidget);
    await tester.tap(find.text('MURA · Musculoskeletal'));
    await tester.pumpAndSettle();
    expect(find.text('Run MURA'), findsOneWidget);
  });
}
