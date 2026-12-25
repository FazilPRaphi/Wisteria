import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wisteria/core/database/database.dart';
import 'package:wisteria/core/database/repositories/examination_repository.dart';
import 'package:wisteria/core/database/repositories/medical_image_repository.dart';
import 'package:wisteria/core/database/repositories/medical_model_repository.dart';
import 'package:wisteria/core/database/repositories/model_run_repository.dart';
import 'package:wisteria/core/database/repositories/patient_repository.dart';
import 'package:wisteria/core/models/system_model_catalog.dart';
import 'package:wisteria/core/services/multi_model_examination_service.dart';
import 'package:wisteria/core/services/onnx_inference_service.dart';
import 'package:wisteria/core/storage/medical_image_storage.dart';
import 'package:wisteria/core/theme/wisteria_theme.dart';
import 'package:wisteria/features/examinations/examination_details_page.dart';
import 'package:wisteria/features/examinations/mixed_examination_details_page.dart';
import 'package:wisteria/features/patients/patient_examination_records_page.dart';
import 'package:wisteria/features/patients/patient_medical_history_page.dart';

class _TestImageStorage extends MedicalImageStorage {
  _TestImageStorage(Directory root) : super(root: root);

  @override
  Future<String> saveImage({
    required String patientId,
    required String examinationId,
    required String originalFilePath,
  }) async {
    final targetDir = Directory(
      '${root!.path}/patients/$patientId/examinations/$examinationId/images',
    );
    await targetDir.create(recursive: true);
    final name = File(originalFilePath).uri.pathSegments.last;
    final dest = '${targetDir.path}/$name';
    await File(originalFilePath).copy(dest);
    return dest;
  }
}

Future<WisteriaDatabase> _seedDb() async {
  final db = WisteriaDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  await PatientRepository(db).createPatient(id: 'p1', name: 'Clara Vance');

  final models = MedicalModelRepository(db);
  for (final catalog in SystemModelCatalog.allModels) {
    await models.createModel(
      id: catalog.id,
      name: catalog.displayName,
      description: catalog.description,
      task: catalog.task,
      modality: catalog.modality,
      runtime: catalog.runtime,
    );
    await models.registerVersion(
      id: '${catalog.id}-v1',
      modelId: catalog.id,
      version: catalog.version,
      filePath: catalog.assetPath,
      checksum: catalog.sha256 ?? 'bundled',
      compatibility: catalog.compatibility,
      installationStatus: 'INSTALLED',
    );
  }
  return db;
}

ModelExecutionOutput _fakeOutput(String modelId) {
  final now = DateTime.now();
  if (modelId == MedicalModelRepository.bundledModelId) {
    return ModelExecutionOutput(
      modelId: modelId,
      prediction: 'NORMAL',
      confidence: 0.92,
      scores: const {'NORMAL': 0.92, 'PNEUMONIA': 0.08},
      executedAt: now,
      rawResult: PneumoniaInferenceResult(
        prediction: 'NORMAL',
        confidence: 0.92,
        normalProbability: 0.92,
        pneumoniaProbability: 0.08,
        executedAt: now,
      ),
    );
  }
  return ModelExecutionOutput(
    modelId: modelId,
    prediction: 'notumor',
    confidence: 0.88,
    scores: const {
      'glioma': 0.04,
      'meningioma': 0.04,
      'notumor': 0.88,
      'pituitary': 0.04,
    },
    executedAt: now,
    rawResult: BrainTumorInferenceResult(
      prediction: 'notumor',
      confidence: 0.88,
      gliomaScore: 0.04,
      meningiomaScore: 0.04,
      noTumorScore: 0.88,
      pituitaryScore: 0.04,
      executedAt: now,
    ),
  );
}

void main() {
  test(
    'Service and repository layers reject mutations on finalized individual examinations',
    () async {
      final db = await _seedDb();
      final examRepo = ExaminationRepository(db);
      final imageRepo = MedicalImageRepository(db);
      final runRepo = ModelRunRepository(db);

      await examRepo.createExamination(
        id: 'exam-ind',
        patientId: 'p1',
        examinationType: 'X-Ray',
        dateTime: DateTime(2026, 12, 24),
        previousDataRange: '6 Months',
      );
      await imageRepo.createMedicalImage(
        id: 'img-ind',
        examinationId: 'exam-ind',
        filePath: 'chest.png',
        originalFileName: 'chest.png',
        fileFormat: 'png',
        modality: 'X-Ray',
        clinicalDate: DateTime(2026, 12, 24),
      );
      await examRepo.updateExamination(
        examinationId: 'exam-ind',
        status: 'COMPLETED',
      );

      expect(await examRepo.isFinalized('exam-ind'), isTrue);

      await expectLater(
        examRepo.updateExamination(examinationId: 'exam-ind', status: 'DRAFT'),
        throwsStateError,
      );
      await expectLater(
        examRepo.updateDoctorNotes(
          examinationId: 'exam-ind',
          doctorNotes: 'Edited after completion',
        ),
        throwsStateError,
      );
      await expectLater(
        imageRepo.createMedicalImage(
          id: 'img-ind-2',
          examinationId: 'exam-ind',
          filePath: 'chest2.png',
          originalFileName: 'chest2.png',
          fileFormat: 'png',
          modality: 'X-Ray',
          clinicalDate: DateTime(2026, 12, 24),
        ),
        throwsStateError,
      );
      await expectLater(
        imageRepo.deleteMedicalImage('img-ind'),
        throwsStateError,
      );
      await expectLater(
        runRepo.saveSuccessfulRun(
          runId: 'run-2',
          resultId: 'res-2',
          findingId: 'find-2',
          examinationId: 'exam-ind',
          modelId: MedicalModelRepository.bundledModelId,
          modelVersionId: '${MedicalModelRepository.bundledModelId}-v1',
          inputImageId: 'img-ind',
          inputImageDate: DateTime(2026, 12, 24),
          executionTimestamp: DateTime.now(),
          prediction: 'NORMAL',
          confidence: 0.9,
          normalProbability: 0.9,
          pneumoniaProbability: 0.1,
        ),
        throwsStateError,
      );
      await expectLater(
        runRepo.saveFailedRun(
          runId: 'run-fail',
          resultId: 'res-fail',
          examinationId: 'exam-ind',
          modelId: MedicalModelRepository.bundledModelId,
          modelVersionId: '${MedicalModelRepository.bundledModelId}-v1',
          inputImageId: 'img-ind',
          inputImageDate: DateTime(2026, 12, 24),
          executionTimestamp: DateTime.now(),
          errorMessage: 'Should be blocked',
        ),
        throwsStateError,
      );
    },
  );

  testWidgets(
    'Draft exam hides additional inference after success, finalizes to Examination Records, and reopens read-only',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1440, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final db = await _seedDb();
      final examRepo = ExaminationRepository(db);
      final imageRepo = MedicalImageRepository(db);
      final runRepo = ModelRunRepository(db);

      await examRepo.createExamination(
        id: 'exam-flow',
        patientId: 'p1',
        examinationType: 'MRI',
        dateTime: DateTime(2026, 12, 24, 10, 0),
        previousDataRange: '6 Months',
      );
      await imageRepo.createMedicalImage(
        id: 'img-flow',
        examinationId: 'exam-flow',
        filePath: 'missing-test-mri.jpg',
        originalFileName: 'brain_mri.jpg',
        fileFormat: 'jpg',
        modality: 'MRI',
        clinicalDate: DateTime(2026, 12, 24, 10, 0),
      );
      await runRepo.saveSuccessfulBrainTumorRun(
        runId: 'run-flow',
        resultId: 'res-flow',
        findingId: 'find-flow',
        examinationId: 'exam-flow',
        modelId: MedicalModelRepository.brainTumorModelId,
        modelVersionId: '${MedicalModelRepository.brainTumorModelId}-v1',
        inputImageId: 'img-flow',
        inputImageDate: DateTime(2026, 12, 24, 10, 0),
        executionTimestamp: DateTime(2026, 12, 24, 10, 2),
        prediction: 'notumor',
        confidence: 0.89,
        scores: const {
          'glioma': 0.03,
          'meningioma': 0.04,
          'notumor': 0.89,
          'pituitary': 0.04,
        },
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildWisteriaTheme(brightness: Brightness.dark),
          home: ExaminationDetailsPage(
            database: db,
            examinationId: 'exam-flow',
          ),
        ),
      );
      await tester.pumpAndSettle();

      // After successful inference on an unfinished exam: no additional inference UI, only Save Result.
      expect(find.text('RUN ADDITIONAL AI INFERENCE'), findsNothing);
      expect(find.text('Run Brain Tumor ResNet18'), findsNothing);
      expect(find.text('Add Image'), findsNothing);
      expect(find.byTooltip('Delete image'), findsNothing);
      expect(find.text('Save Result'), findsOneWidget);

      await tester.ensureVisible(find.text('Save Result'));
      await tester.tap(find.text('Save Result'));
      await tester.pumpAndSettle();

      // Redirected directly to Examination Records, removing editable workflow from stack.
      expect(find.byType(PatientExaminationRecordsPage), findsOneWidget);
      expect(find.byType(ExaminationDetailsPage), findsNothing);
      expect((await examRepo.getExaminationById('exam-flow'))?.status, 'COMPLETED');

      // Reopen finalized exam directly -> strict read-only mode.
      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('reopened-exam-app'),
          theme: buildWisteriaTheme(brightness: Brightness.light),
          home: ExaminationDetailsPage(
            database: db,
            examinationId: 'exam-flow',
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('READ-ONLY'), findsWidgets);
      expect(find.text('RUN ADDITIONAL AI INFERENCE'), findsNothing);
      expect(find.text('Run Brain Tumor ResNet18'), findsNothing);
      expect(find.text('Add Image'), findsNothing);
      expect(find.byTooltip('Delete image'), findsNothing);
      expect(find.text('Save Result'), findsNothing);
      expect(find.text('No Tumor Detected'), findsOneWidget);
    },
  );

  testWidgets(
    'Finalized Mixed examination enforces service guards and renders strictly read-only',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1440, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final db = await _seedDb();
      final setup = await tester.runAsync(() async {
        final tempDir = await Directory.systemTemp.createTemp('wisteria-mm-fin-');
        addTearDown(() => tempDir.delete(recursive: true));

        final img1 = await File('${tempDir.path}/c.png').writeAsBytes([1, 2, 3]);
        final img2 = await File('${tempDir.path}/b.png').writeAsBytes([4, 5, 6]);
        final service = MultiModelExaminationService(
          db,
          imageStorage: _TestImageStorage(tempDir),
          runner: (entry, file) async => _fakeOutput(entry.model.id),
        );
        final entries = await service.loadRegisteredModels();
        final progress = await service.executeCombinedExamination(
          patientId: 'p1',
          examinationDate: DateTime(2026, 12, 24),
          doctorNotes: 'Mixed notes',
          historyWindow: '6 Months',
          selectedOlderDocIds: const {},
          slots: [
            MultiModelSlotInput(
              entry: entries.firstWhere(
                (e) => e.model.id == MedicalModelRepository.bundledModelId,
              ),
              imageFile: img1,
              originalFileName: 'c.png',
            ),
            MultiModelSlotInput(
              entry: entries.firstWhere(
                (e) => e.model.id == MedicalModelRepository.brainTumorModelId,
              ),
              imageFile: img2,
              originalFileName: 'b.png',
            ),
          ],
        );

        await service.saveAcknowledgement(
          examinationId: progress.examinationId,
          observations: 'Reviewed both models.',
          corrections: '',
          failedRunCount: 0,
          incompleteRunCount: 0,
          finalize: true,
        );
        return (service: service, examinationId: progress.examinationId);
      });
      final service = setup!.service;
      final examId = setup.examinationId;

      // Finalized service calls are rejected.
      await expectLater(
        service.saveAcknowledgement(
          examinationId: examId,
          observations: 'Second edit',
          corrections: '',
          failedRunCount: 0,
          incompleteRunCount: 0,
        ),
        throwsStateError,
      );
      await expectLater(
        service.retryFailedPersistedRuns(
          examinationId: examId,
          failedRuns: const [],
        ),
        throwsStateError,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildWisteriaTheme(brightness: Brightness.dark),
          home: MixedExaminationDetailsPage(
            database: db,
            examinationId: examId,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('READ-ONLY'), findsOneWidget);
      expect(find.text('Retry Failed Models'), findsNothing);
      expect(find.text('Save Acknowledgement'), findsNothing);
      expect(find.text('Reviewed both models.'), findsOneWidget);
      expect(
        tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).onChanged,
        isNull,
      );
    },
  );

  testWidgets(
    'PatientMedicalHistoryPage places single centered Import Medical Document button at bottom in light and dark themes',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final db = await _seedDb();

      for (final brightness in Brightness.values) {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildWisteriaTheme(brightness: brightness),
            home: PatientMedicalHistoryPage(
              database: db,
              patientId: 'p1',
            ),
          ),
        );
        await tester.pumpAndSettle();

        final importButton = find.byKey(
          const ValueKey('import-medical-document-btn'),
        );
        expect(find.text('Import Medical Document'), findsOneWidget);
        expect(importButton, findsOneWidget);

        final rect = tester.getRect(importButton);
        // Horizontally centered within the 1280px viewport.
        expect((rect.center.dx - 640).abs(), lessThan(2.0));
        // Anchored near the bottom of the 800px viewport (not in top bar).
        expect(rect.center.dy, greaterThan(700));
        expect(tester.takeException(), isNull);
      }
    },
  );
}
