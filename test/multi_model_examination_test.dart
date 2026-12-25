import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wisteria/core/database/database.dart';
import 'package:wisteria/core/database/repositories/examination_archive_repository.dart';
import 'package:wisteria/core/database/repositories/medical_document_repository.dart';
import 'package:wisteria/core/database/repositories/medical_model_repository.dart';
import 'package:wisteria/core/database/repositories/patient_analytics_repository.dart';
import 'package:wisteria/core/database/repositories/patient_repository.dart';
import 'package:wisteria/core/models/system_model_catalog.dart';
import 'package:wisteria/core/services/multi_model_examination_service.dart';
import 'package:wisteria/core/services/onnx_inference_service.dart';
import 'package:wisteria/core/storage/medical_image_storage.dart';
import 'package:wisteria/core/theme/wisteria_theme.dart';
import 'package:wisteria/features/examinations/create_examination_page.dart';
import 'package:wisteria/features/examinations/examination_details_page.dart';
import 'package:wisteria/features/examinations/mixed_examination_details_page.dart';
import 'package:wisteria/features/examinations/multi_model_examination_page.dart';
import 'package:wisteria/features/examinations/multi_model_selection_page.dart';
import 'package:wisteria/features/patients/patient_examination_records_page.dart';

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

Future<WisteriaDatabase> _seedDatabase({bool includeUnavailable = false}) async {
  final db = WisteriaDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  await PatientRepository(db).createPatient(id: 'p1', name: 'Alice Carter');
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
      installationStatus:
          includeUnavailable && catalog.id == MedicalModelRepository.muraModelId
              ? 'NOT_INSTALLED'
              : 'INSTALLED',
    );
  }
  await db.customStatement(
    'INSERT INTO medical_documents (id,patient_id,original_name,file_path,format,byte_count,checksum,imported_at,clinical_date,title,category,status,pages_json,extraction_json,reviewed_json,verified_at) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)',
    [
      'doc-verified',
      'p1',
      'lab.pdf',
      'lab.pdf',
      'pdf',
      128,
      'chk1',
      1760000000,
      DateTime(2026, 11, 1).millisecondsSinceEpoch ~/ 1000,
      'HbA1c Follow-up Report',
      'Laboratory',
      verified,
      '[]',
      '{"insight":"HbA1c 6.8%","facts":[]}',
      '{"insight":"HbA1c 6.8%","facts":[]}',
      DateTime(2026, 11, 2).millisecondsSinceEpoch ~/ 1000,
    ],
  );
  return db;
}

ModelExecutionOutput _fakeOutput(String modelId) {
  final now = DateTime.now();
  if (modelId == MedicalModelRepository.bundledModelId) {
    return ModelExecutionOutput(
      modelId: modelId,
      prediction: 'NORMAL',
      confidence: 0.91,
      scores: const {'NORMAL': 0.91, 'PNEUMONIA': 0.09},
      executedAt: now,
      rawResult: PneumoniaInferenceResult(
        prediction: 'NORMAL',
        confidence: 0.91,
        normalProbability: 0.91,
        pneumoniaProbability: 0.09,
        executedAt: now,
      ),
    );
  }
  if (modelId == MedicalModelRepository.brainTumorModelId) {
    return ModelExecutionOutput(
      modelId: modelId,
      prediction: 'notumor',
      confidence: 0.87,
      scores: const {
        'glioma': 0.04,
        'meningioma': 0.05,
        'notumor': 0.87,
        'pituitary': 0.04,
      },
      executedAt: now,
      rawResult: BrainTumorInferenceResult(
        prediction: 'notumor',
        confidence: 0.87,
        gliomaScore: 0.04,
        meningiomaScore: 0.05,
        noTumorScore: 0.87,
        pituitaryScore: 0.04,
        executedAt: now,
      ),
    );
  }
  if (modelId == MedicalModelRepository.diabeticRetinopathyModelId) {
    return ModelExecutionOutput(
      modelId: modelId,
      prediction: 'No_DR',
      confidence: 0.82,
      scores: const {
        'Mild': 0.08,
        'Moderate': 0.05,
        'No_DR': 0.82,
        'Proliferate_DR': 0.03,
        'Severe': 0.02,
      },
      executedAt: now,
      rawResult: DiabeticRetinopathyInferenceResult(
        prediction: 'No_DR',
        confidence: 0.82,
        mildScore: 0.08,
        moderateScore: 0.05,
        noDrScore: 0.82,
        proliferateDrScore: 0.03,
        severeScore: 0.02,
        executedAt: now,
      ),
    );
  }
  throw UnsupportedError('Unexpected model $modelId');
}

void main() {
  test('Orchestration runs 3 models sequentially, handles partial failure, retries only failed, persists evidence & acknowledgement', () async {
    final db = await _seedDatabase();
    final tempDir = await Directory.systemTemp.createTemp('wisteria-mm-');
    addTearDown(() => tempDir.delete(recursive: true));

    final img1 = await File('${tempDir.path}/chest.png').writeAsBytes([1, 2, 3]);
    final img2 = await File('${tempDir.path}/mri.png').writeAsBytes([4, 5, 6]);
    final img3 = await File('${tempDir.path}/fundus.png').writeAsBytes([7, 8, 9]);

    final calls = <String>[];
    var failBrainOnce = true;

    final service = MultiModelExaminationService(
      db,
      imageStorage: _TestImageStorage(tempDir),
      runner: (entry, file) async {
        calls.add(entry.model.id);
        if (entry.model.id == MedicalModelRepository.brainTumorModelId &&
            failBrainOnce) {
          throw const FormatException('Simulated MRI decode failure');
        }
        return _fakeOutput(entry.model.id);
      },
    );

    final registered = await service.loadRegisteredModels();
    final selected = registered
        .where((e) => [
              MedicalModelRepository.bundledModelId,
              MedicalModelRepository.brainTumorModelId,
              MedicalModelRepository.diabeticRetinopathyModelId,
            ].contains(e.model.id))
        .toList();
    expect(selected, hasLength(3));

    final slots = [
      MultiModelSlotInput(
        entry: selected.firstWhere(
          (e) => e.model.id == MedicalModelRepository.bundledModelId,
        ),
        imageFile: img1,
        originalFileName: 'chest.png',
      ),
      MultiModelSlotInput(
        entry: selected.firstWhere(
          (e) => e.model.id == MedicalModelRepository.brainTumorModelId,
        ),
        imageFile: img2,
        originalFileName: 'mri.png',
      ),
      MultiModelSlotInput(
        entry: selected.firstWhere(
          (e) => e.model.id == MedicalModelRepository.diabeticRetinopathyModelId,
        ),
        imageFile: img3,
        originalFileName: 'fundus.png',
      ),
    ];

    final partial = await service.executeCombinedExamination(
      patientId: 'p1',
      examinationDate: DateTime(2026, 12, 24),
      doctorNotes: 'Combined diagnostic screening',
      historyWindow: '6 Months',
      selectedOlderDocIds: const {},
      slots: slots,
    );

    expect(partial.overallStatus, 'PARTIALLY_COMPLETED');
    expect(partial.completed, 2);
    expect(partial.failed, 1);
    expect(calls, hasLength(3));

    // Verify single parent Mixed examination in archive and analytics.
    final analytics = await PatientAnalyticsRepository(db).load('p1');
    expect(analytics, hasLength(1));
    expect(analytics.single.category, 'Mixed');

    final archive = await ExaminationArchiveRepository(db).load('p1');
    expect(archive, hasLength(1));
    expect(archive.single.isMixed, isTrue);
    expect(archive.single.totalModels, 3);
    expect(archive.single.completedModels, 2);
    expect(archive.single.failedModels, 1);

    // Retry ONLY the failed model.
    calls.clear();
    failBrainOnce = false;
    final retried = await service.executeCombinedExamination(
      existingExaminationId: partial.examinationId,
      patientId: 'p1',
      examinationDate: DateTime(2026, 12, 24),
      doctorNotes: 'Combined diagnostic screening',
      historyWindow: '6 Months',
      selectedOlderDocIds: const {},
      slots: slots,
      retryFailedOnly: true,
    );

    expect(calls, [MedicalModelRepository.brainTumorModelId]);
    expect(retried.overallStatus, 'COMPLETED');
    expect(retried.completed, 3);
    expect(retried.failed, 0);

    // Supporting evidence persisted without creating fake AiAnalyses rows.
    final bundle = await service.loadBundle(partial.examinationId);
    expect(bundle, isNotNull);
    expect(bundle!.isFinalized, isFalse);
    expect(bundle.evidence.any((e) => e.title == 'HbA1c Follow-up Report'), isTrue);
    expect(await db.select(db.aiAnalyses).get(), isEmpty);

    // Save doctor acknowledgement (finalizes examination) and verify reload.
    await service.saveAcknowledgement(
      examinationId: partial.examinationId,
      observations: 'All outputs reviewed against history.',
      corrections: 'None noted.',
      failedRunCount: 0,
      incompleteRunCount: 0,
      finalize: true,
    );
    final reloaded = await service.loadBundle(partial.examinationId);
    expect(reloaded!.isFinalized, isTrue);
    expect(reloaded.acknowledgement?.reviewStatus, 'ACKNOWLEDGED');
    expect(
      reloaded.acknowledgement?.observations,
      'All outputs reviewed against history.',
    );

    final archiveAfterAck = await ExaminationArchiveRepository(db).load('p1');
    expect(archiveAfterAck.single.acknowledgementLabel, 'Acknowledged');
    expect(archiveAfterAck.single.completedModels, 3);
  });

  test('Handles missing image file and requires minimum two models', () async {
    final db = await _seedDatabase();
    final tempDir = await Directory.systemTemp.createTemp('wisteria-mm-err-');
    addTearDown(() => tempDir.delete(recursive: true));

    final validImg = await File('${tempDir.path}/ok.png').writeAsBytes([1, 2, 3]);
    final missingImg = File('${tempDir.path}/missing.png');
    final service = MultiModelExaminationService(
      db,
      imageStorage: _TestImageStorage(tempDir),
      runner: (entry, file) async => _fakeOutput(entry.model.id),
    );
    final registered = await service.loadRegisteredModels();
    final pneu = registered.firstWhere(
      (e) => e.model.id == MedicalModelRepository.bundledModelId,
    );
    final brain = registered.firstWhere(
      (e) => e.model.id == MedicalModelRepository.brainTumorModelId,
    );

    await expectLater(
      service.executeCombinedExamination(
        patientId: 'p1',
        examinationDate: DateTime(2026, 12, 24),
        doctorNotes: null,
        historyWindow: '6 Months',
        selectedOlderDocIds: const {},
        slots: [
          MultiModelSlotInput(
            entry: pneu,
            imageFile: validImg,
            originalFileName: 'ok.png',
          ),
        ],
      ),
      throwsFormatException,
    );

    final progress = await service.executeCombinedExamination(
      patientId: 'p1',
      examinationDate: DateTime(2026, 12, 24),
      doctorNotes: null,
      historyWindow: '6 Months',
      selectedOlderDocIds: const {},
      slots: [
        MultiModelSlotInput(
          entry: pneu,
          imageFile: validImg,
          originalFileName: 'ok.png',
        ),
        MultiModelSlotInput(
          entry: brain,
          imageFile: missingImg,
          originalFileName: 'missing.png',
        ),
      ],
    );
    expect(progress.overallStatus, 'PARTIALLY_COMPLETED');
    expect(progress.completed, 1);
    expect(progress.failed, 1);
  });

  test('Database migration from v4 preserves existing data alongside Mixed support', () async {
    final tempDir = await Directory.systemTemp.createTemp('wisteria-mm-mig-');
    addTearDown(() => tempDir.delete(recursive: true));
    final dbFile = File('${tempDir.path}/legacy.db');
    final db = WisteriaDatabase(NativeDatabase(dbFile));
    await PatientRepository(db).createPatient(id: 'legacy-p', name: 'Legacy Patient');
    await db.customStatement('DROP TABLE medical_documents');
    await db.customStatement('PRAGMA user_version = 4');
    await db.close();

    final upgraded = WisteriaDatabase(NativeDatabase(dbFile));
    addTearDown(upgraded.close);
    expect(
      (await PatientRepository(upgraded).getPatientById('legacy-p'))?.name,
      'Legacy Patient',
    );
    expect(await PatientAnalyticsRepository(upgraded).load('legacy-p'), isEmpty);
  });

  testWidgets('CreateExaminationPage card opens dynamic Model Selection and enforces minimum 2 & availability', (tester) async {
    final db = await _seedDatabase(includeUnavailable: true);
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        theme: buildWisteriaTheme(brightness: Brightness.dark),
        home: CreateExaminationPage(
          database: db,
          patientId: 'p1',
          patientName: 'Alice Carter',
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Multi-Model Examination'), findsOneWidget);
    expect(
      find.text('Run multiple medical AI models within a single examination.'),
      findsOneWidget,
    );
    await tester.ensureVisible(find.text('Multi-Model Examination'));
    await tester.tap(find.text('Multi-Model Examination'));
    await tester.pumpAndSettle();

    expect(find.byType(MultiModelSelectionPage), findsOneWidget);
    expect(find.text('Not installed'), findsOneWidget);

    // Selecting unavailable MURA model does nothing.
    await tester.tap(
      find.byKey(const ValueKey('multi-model-option-${MedicalModelRepository.muraModelId}')),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('0 selected'), findsOneWidget);

    // Selecting 1 model keeps Continue disabled.
    await tester.tap(
      find.byKey(const ValueKey('multi-model-option-${MedicalModelRepository.bundledModelId}')),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('1 selected'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.byKey(const ValueKey('multi-model-continue')))
          .onPressed,
      isNull,
    );

    // Selecting 2nd model enables Continue and opens workspace.
    await tester.tap(
      find.byKey(const ValueKey('multi-model-option-${MedicalModelRepository.brainTumorModelId}')),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('2 models selected'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('multi-model-continue')));
    await tester.pumpAndSettle();

    expect(find.byType(MultiModelExaminationPage), findsOneWidget);
    expect(find.text('Run Combined Examination'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.byKey(const ValueKey('run-combined-exam')))
          .onPressed,
      isNull,
    );
  });

  testWidgets('Reopening Mixed examination from history opens MixedExaminationDetailsPage in Light and Dark mode', (tester) async {
    final db = await _seedDatabase();
    final progress = await tester.runAsync(() async {
      final tempDir = await Directory.systemTemp.createTemp('wisteria-mm-ui-');
      addTearDown(() => tempDir.delete(recursive: true));
      final img1 = await File('${tempDir.path}/c.png').writeAsBytes([1, 2, 3]);
      final img2 = await File('${tempDir.path}/b.png').writeAsBytes([4, 5, 6]);

      final service = MultiModelExaminationService(
        db,
        imageStorage: _TestImageStorage(tempDir),
        runner: (entry, file) async => _fakeOutput(entry.model.id),
      );
      final entries = await service.loadRegisteredModels();
      return service.executeCombinedExamination(
        patientId: 'p1',
        examinationDate: DateTime(2026, 12, 24),
        doctorNotes: 'UI history test notes',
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
    });
    expect(progress, isNotNull);

    await tester.binding.setSurfaceSize(const Size(1440, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    for (final brightness in Brightness.values) {
      await tester.pumpWidget(
        MaterialApp(
          key: ValueKey('records-$brightness'),
          theme: buildWisteriaTheme(brightness: brightness),
          home: PatientExaminationRecordsPage(database: db, patientId: 'p1'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Mixed'), findsWidgets);
      expect(find.textContaining('2/2 runs'), findsOneWidget);

      await tester.pumpWidget(
        MaterialApp(
          key: ValueKey('details-$brightness'),
          theme: buildWisteriaTheme(brightness: brightness),
          home: ExaminationDetailsPage(
            database: db,
            examinationId: progress!.examinationId,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(MixedExaminationDetailsPage), findsOneWidget);
      expect(find.text('Chained Examination Timeline'), findsOneWidget);
      expect(find.textContaining('HbA1c Follow-up Report'), findsWidgets);
      expect(tester.takeException(), isNull);
    }
  });
}
