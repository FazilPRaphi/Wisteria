import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wisteria/core/database/database.dart';
import 'package:wisteria/core/database/repositories/examination_repository.dart';
import 'package:wisteria/core/database/repositories/medical_image_repository.dart';
import 'package:wisteria/core/database/repositories/medical_model_repository.dart';
import 'package:wisteria/core/database/repositories/model_run_repository.dart';
import 'package:wisteria/core/database/repositories/patient_analytics_repository.dart';
import 'package:wisteria/core/database/repositories/patient_repository.dart';
import 'package:wisteria/core/theme/wisteria_theme.dart';
import 'package:wisteria/features/patients/patient_analytics_page.dart';
import 'package:wisteria/features/patients/patient_details_page.dart';

Future<WisteriaDatabase> records({bool empty = false}) async {
  final db = WisteriaDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  await PatientRepository(
    db,
  ).createPatient(id: 'p', name: 'Test patient', age: 57, bloodGroup: 'A+');
  if (empty) return db;
  final exams = ExaminationRepository(db);
  final registry = MedicalModelRepository(db);
  await registry.createModel(
    id: 'new',
    name: 'Example model',
    task: 'Example Classification',
    modality: 'Image',
    runtime: 'ONNX',
  );
  await registry.registerVersion(
    id: 'v',
    modelId: 'new',
    version: '2.1',
    filePath: '',
    checksum: '',
    installationStatus: 'INSTALLED',
  );
  await registry.createModel(
    id: MedicalModelRepository.diabeticRetinopathyModelId,
    name: 'Diabetic Retinopathy ResNet18',
    task: 'DR Classification',
    modality: 'Retinal Fundus',
    runtime: 'ONNX Runtime',
  );
  await registry.registerVersion(
    id: 'dr',
    modelId: MedicalModelRepository.diabeticRetinopathyModelId,
    version: '1.0',
    filePath: '',
    checksum: '',
    installationStatus: 'INSTALLED',
  );
  final imageRepo = MedicalImageRepository(db);
  for (final (i, id) in [
    'new',
    'new',
    'new',
    MedicalModelRepository.diabeticRetinopathyModelId,
    null,
  ].indexed) {
    final date = DateTime(2026, 1, i < 2 ? 5 : i + 5, 9 + i);
    await exams.createExamination(
      id: '$i',
      patientId: 'p',
      examinationType: 'Image',
      dateTime: date,
      previousDataRange: '',
    );
    if (id == null) continue;
    await imageRepo.createMedicalImage(
      id: 'img$i',
      examinationId: '$i',
      filePath: 'img$i.png',
      originalFileName: 'img$i.png',
      fileFormat: 'png',
      modality: 'Image',
      clinicalDate: date,
    );
    await ModelRunRepository(db).saveSuccessfulRun(
      runId: 'r$i',
      resultId: 's$i',
      findingId: 'f$i',
      examinationId: '$i',
      modelId: id,
      modelVersionId: id == 'new' ? 'v' : 'dr',
      inputImageId: 'img$i',
      inputImageDate: date,
      executionTimestamp: date,
      prediction: i == 3
          ? 'Mild'
          : i == 1
          ? 'Class B'
          : 'Class A',
      confidence: i == 2 ? 1 : .91,
      normalProbability: .91,
      pneumoniaProbability: .09,
    );
    await exams.updateExamination(examinationId: '$i', status: 'COMPLETED');
  }
  return db;
}

Future<void> showPage(
  WidgetTester tester,
  WisteriaDatabase db, {
  Brightness theme = Brightness.light,
}) async {
  await tester.binding.setSurfaceSize(const Size(1440, 960));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    MaterialApp(
      theme: buildWisteriaTheme(brightness: theme),
      home: PatientAnalyticsPage(database: db, patientId: 'p'),
    ),
  );
  await tester.pumpAndSettle();
}

Finder byKey(String key) => find.byKey(ValueKey(key));

void main() {
  testWidgets(
    'Larger overview cards fit both desktop rows and open analytics',
    (tester) async {
      final db = await records();
      await tester.binding.setSurfaceSize(const Size(1525, 880));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          theme: buildWisteriaTheme(),
          home: PatientDetailsPage(database: db, patientId: 'p'),
        ),
      );
      await tester.pumpAndSettle();
      final top = tester.getRect(byKey('card_patient_info'));
      final bottom = tester.getRect(byKey('card_patient_analytics'));
      expect(top.width, 680);
      expect(top.height, 350);
      expect(bottom.height, top.height);
      expect(880 - bottom.bottom, inInclusiveRange(65, 85));
      await tester.tap(byKey('card_patient_analytics'));
      await tester.pumpAndSettle();
      expect(find.text('Screening distribution'), findsOneWidget);
    },
  );

  for (final theme in Brightness.values) {
    testWidgets('Resize and select an exploded slice in $theme', (
      tester,
    ) async {
      await showPage(tester, await records(), theme: theme);
      expect(find.text('Test patient'), findsOneWidget);
      expect(find.text('A+'), findsOneWidget);
      expect(byKey('point-3'), findsNothing);
      expect(
        tester.getCenter(byKey('point-0')).dx,
        lessThan(tester.getCenter(byKey('point-1')).dx),
      );
      final tooltip = tester.widget<Tooltip>(
        find
            .ancestor(of: byKey('point-0'), matching: find.byType(Tooltip))
            .first,
      );
      expect(tooltip.message, contains('Version: 2.1'));
      expect(tooltip.message, contains('05/01/2026  09:00'));
      final slice = byKey('slice-Diabetic Retinopathy');
      Path shape() => tester
          .widget<ClipPath>(
            find.descendant(of: slice, matching: find.byType(ClipPath)),
          )
          .clipper!
          .getClip(const Size.square(164));
      // The draft is newest, so the retinal slice is last (80–100%).
      final edge = Offset.fromDirection(-.7 * 3.14159265, 76);
      expect(shape().contains(const Offset(82, 82) + edge), isFalse);
      await tester.tapAt(tester.getCenter(slice) + edge * .8);
      await tester.pumpAndSettle();
      expect(shape().contains(const Offset(82, 82) + edge), isTrue);
      expect(byKey('point-3'), findsOneWidget);
      expect(byKey('point-0'), findsNothing);
      for (final size in const [
        Size(1920, 1080),
        Size(1280, 720),
        Size(1040, 680),
        Size(960, 650),
        Size(800, 600),
        Size(390, 844),
      ]) {
        await tester.binding.setSurfaceSize(size);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: '$size');
      }
    });
  }

  testWidgets('Toolbar filters history, empty results, resets and sorts', (
    tester,
  ) async {
    await showPage(tester, await records());
    await tester.tap(find.text('View full history'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Examination date'));
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(byKey('exam-0')).dy,
      lessThan(tester.getTopLeft(byKey('exam-4')).dy),
    );
    await tester.tap(find.text('Patient Analytics'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('Screening category'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Diabetic Retinopathy').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('View full history'));
    await tester.pumpAndSettle();
    expect(byKey('exam-0'), findsNothing);
    expect(byKey('exam-3'), findsOneWidget);
    await tester.tap(find.text('Patient Analytics'));
    await tester.pumpAndSettle();
    await tester.tap(byKey('Examination status'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Draft').last);
    await tester.pumpAndSettle();
    expect(find.textContaining('No examinations match'), findsOneWidget);
    await tester.tap(find.text('Reset filters'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('View full history'));
    await tester.pumpAndSettle();
    expect(byKey('exam-0'), findsOneWidget);
    await tester.tap(find.text('Patient Analytics'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('All dates'));
    await tester.pumpAndSettle();
    expect(find.byType(DateRangePickerDialog), findsOneWidget);
    Navigator.pop(
      tester.element(find.byType(DateRangePickerDialog)),
      DateTimeRange(start: DateTime(2026, 1, 5), end: DateTime(2026, 1, 5)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('View full history'));
    await tester.pumpAndSettle();
    expect(byKey('exam-0'), findsOneWidget);
    expect(byKey('exam-1'), findsOneWidget);
    expect(byKey('exam-2'), findsNothing);
  });

  testWidgets('Patient without exams can start one', (tester) async {
    await showPage(tester, await records(empty: true));
    expect(find.text('Begin first examination'), findsOneWidget);
    expect(find.text('No examinations recorded'), findsOneWidget);
  });

  test(
    'Latest failure does not duplicate an exam or expose a stale score',
    () async {
      final db = await records();
      final now = DateTime(2026, 2);
      await db
          .into(db.modelRuns)
          .insert(
            ModelRunsCompanion.insert(
              id: 'again',
              examinationId: '0',
              modelId: 'new',
              modelVersionId: 'v',
              inputImageId: 'img0',
              inputImageDate: now,
              executionTimestamp: now,
            ),
          );
      await db
          .into(db.modelRunResults)
          .insert(
            ModelRunResultsCompanion.insert(
              id: 'failure',
              modelRunId: 'again',
              status: 'FAILED',
            ),
          );
      final data = await PatientAnalyticsRepository(db).load('p');
      expect(data.length, 5);
      expect(data.last.runStatus, 'FAILED');
      expect(data.last.confidence, isNull);
      expect(data.last.prediction, isNull);
      expect(data.first.pending, isTrue);
      expect(data.where((s) => s.completed).length, 4);
      expect(await PatientAnalyticsRepository(db).load('other'), isEmpty);
    },
  );
}
