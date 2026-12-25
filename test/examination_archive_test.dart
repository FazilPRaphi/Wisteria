import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wisteria/core/database/database.dart';
import 'package:wisteria/core/database/repositories/examination_archive_repository.dart';
import 'package:wisteria/core/database/repositories/examination_repository.dart';
import 'package:wisteria/core/database/repositories/medical_image_repository.dart';
import 'package:wisteria/core/database/repositories/medical_model_repository.dart';
import 'package:wisteria/core/database/repositories/model_run_repository.dart';
import 'package:wisteria/core/database/repositories/patient_repository.dart';
import 'package:wisteria/core/theme/wisteria_theme.dart';
import 'package:wisteria/features/patients/patient_examination_records_page.dart';

Future<WisteriaDatabase> archive({
  int count = 240,
  bool checkFile = false,
}) async {
  final db = WisteriaDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  final patients = PatientRepository(db);
  await patients.createPatient(id: 'p', name: 'Test patient');
  await patients.createPatient(id: 'other', name: 'Another patient');
  if (count == 0) return db;
  final day = DateTime(2026, 1, 6, 9, 15);
  await db.batch((batch) {
    for (var n = 0; n <= count; n++) {
      batch.insert(
        db.examinations,
        ExaminationsCompanion.insert(
          id: 'exam-$n',
          patientId: n == count ? 'other' : 'p',
          examinationType: [
            'Chest X-Ray',
            'MRI',
            'Retinal Fundus',
            'Dermoscopy',
            'Ultrasound',
          ][n % 5],
          examinationDate: day.subtract(Duration(days: n)),
          previousDataRange: '',
          status: n == 0 || n % 3 == 1 ? 'DRAFT' : 'COMPLETED',
        ),
      );
    }
  });
  final images = MedicalImageRepository(db);
  for (var n = 0; n < 2; n++) {
    await images.createMedicalImage(
      id: 'scan$n',
      examinationId: 'exam-0',
      filePath: 'missing$n.png',
      originalFileName: 'scan.png',
      fileFormat: 'PNG',
      modality: 'X-Ray',
      clinicalDate: day.add(Duration(hours: n)),
    );
  }
  await MedicalModelRepository(db).createModel(
    id: MedicalModelRepository.bundledModelId,
    name: 'Pneumonia ResNet18',
    task: 'Pneumonia Classification',
    modality: 'X-Ray',
    runtime: 'ONNX Runtime',
  );
  await MedicalModelRepository(db).registerVersion(
    id: 'v1',
    modelId: MedicalModelRepository.bundledModelId,
    version: '1.0',
    filePath: '',
    checksum: '',
    installationStatus: 'INSTALLED',
  );
  await ModelRunRepository(db).saveSuccessfulRun(
    runId: 'run',
    resultId: 'result',
    findingId: 'finding',
    examinationId: 'exam-0',
    modelId: MedicalModelRepository.bundledModelId,
    modelVersionId: 'v1',
    inputImageId: 'scan0',
    inputImageDate: day,
    executionTimestamp: day,
    prediction: 'NORMAL',
    confidence: .95,
    normalProbability: .95,
    pneumoniaProbability: .05,
  );
  await ExaminationRepository(db).updateExamination(
    examinationId: 'exam-0',
    status: 'COMPLETED',
  );
  await db
      .into(db.doctorReviews)
      .insert(
        DoctorReviewsCompanion.insert(
          id: 'review',
          examinationId: 'exam-0',
          reviewStatus: 'Reviewed',
          reviewedAt: day,
          finalizedAnalysis: 'Recorded conclusion',
        ),
      );
  await db
      .into(db.finalReports)
      .insert(
        FinalReportsCompanion.insert(
          id: 'report',
          examinationId: 'exam-0',
          generatedAt: day,
          filePath: 'missing.txt',
          finalizedAnalysis: 'Saved report text',
        ),
      );
  await db
      .into(db.finalReports)
      .insert(
        FinalReportsCompanion.insert(
          id: 'missing',
          examinationId: 'exam-2',
          generatedAt: day,
          filePath: checkFile ? 'missing.pdf' : '',
          finalizedAnalysis: '',
        ),
      );
  return db;
}

Future<void> renderArchive(
  WidgetTester tester,
  WisteriaDatabase db, {
  Brightness brightness = Brightness.light,
}) async {
  await tester.binding.setSurfaceSize(const Size(1520, 900));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    MaterialApp(
      theme: buildWisteriaTheme(brightness: brightness),
      home: PatientExaminationRecordsPage(database: db, patientId: 'p'),
    ),
  );
  await tester.pumpAndSettle();
}

Finder record(int n) => find.byKey(ValueKey('record-exam-$n'));

void main() {
  test('Patient isolation, input image, review, report availability', () async {
    final db = await archive(checkFile: true);
    final rows = await ExaminationArchiveRepository(db).load('p');
    expect(rows.length, 240);
    expect(rows.first.image?.id, 'scan0');
    expect(rows.first.screening.prediction, 'NORMAL');
    expect(rows.first.review?.finalizedAnalysis, 'Recorded conclusion');
    expect(rows.first.hasReport, isTrue);
    expect(rows[2].hasReport, isFalse);
    expect(rows[1].screening.pending, isTrue);
    expect(rows.last.exam.id, 'exam-239');
  });
  for (final mode in Brightness.values) {
    testWidgets('Responsive worklist and preview $mode', (tester) async {
      await renderArchive(tester, await archive(), brightness: mode);
      expect(find.text('Examinations (240)'), findsOneWidget);
      expect(record(200), findsNothing);
      expect(find.text('95.0%'), findsOneWidget);
      expect(find.text('Recorded conclusion'), findsOneWidget);
      await tester.tap(find.text('View report'));
      await tester.pumpAndSettle();
      expect(find.text('Saved report text'), findsOneWidget);
      await tester.tap(find.byTooltip('Close report'));
      await tester.pumpAndSettle();
      await tester.tap(record(1));
      await tester.pumpAndSettle();
      expect(find.text('Resume exam'), findsOneWidget);
      expect(find.text('View report'), findsNothing);
      await tester.tap(find.byTooltip('Close preview'));
      await tester.pumpAndSettle();
      expect(find.text('Examination preview'), findsNothing);
      await tester.tap(find.text('Preview'));
      await tester.pumpAndSettle();
      for (final size in const [
        Size(1920, 1080),
        Size(1280, 720),
        Size(1024, 640),
        Size(800, 600),
        Size(640, 500),
      ]) {
        await tester.binding.setSurfaceSize(size);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: '$size');
        if (size.width <= 1024) {
          expect(find.text('Examination preview'), findsNothing);
        }
      }
      await tester.drag(find.byType(ListView), const Offset(0, -94));
      await tester.pumpAndSettle();
      await tester.tap(record(2));
      await tester.pumpAndSettle();
      expect(find.text('File unavailable'), findsOneWidget);
      expect(find.text('View report'), findsNothing);
    });
  }
  testWidgets('Search, filter, order, date range, pinned headings and reset', (
    tester,
  ) async {
    await renderArchive(tester, await archive());
    final y = tester.getTopLeft(find.text('Exam ID')).dy;
    await tester.drag(find.byType(ListView), const Offset(0, -1400));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('Exam ID')).dy, y);
    expect(record(0), findsNothing);
    await tester.tap(find.text('Newest first'));
    await tester.pumpAndSettle();
    expect(record(239), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'normal');
    await tester.pumpAndSettle();
    expect(find.text('Examinations (1)'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('All modalities')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ultrasound').last);
    await tester.pumpAndSettle();
    expect(find.text('No examinations match these filters.'), findsOneWidget);
    await tester.tap(find.text('Clear filters').first);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('All statuses')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Draft').last);
    await tester.pumpAndSettle();
    expect(find.text('Examinations (80)'), findsOneWidget);
    await tester.tap(find.text('All dates'));
    await tester.pumpAndSettle();
    Navigator.pop(
      tester.element(find.byType(DateRangePickerDialog)),
      DateTimeRange(start: DateTime(2026, 1, 5), end: DateTime(2026, 1, 6)),
    );
    await tester.pumpAndSettle();
    expect(find.text('Examinations (1)'), findsOneWidget);
    expect(record(1), findsOneWidget);
  });
  testWidgets('Empty archive retains creation action', (tester) async {
    await renderArchive(tester, await archive(count: 0));
    expect(find.text('No examinations recorded.'), findsOneWidget);
    expect(find.text('New Examination'), findsWidgets);
  });
}
