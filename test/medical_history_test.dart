import 'dart:convert';
import 'dart:io';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wisteria/core/database/database.dart';
import 'package:wisteria/core/database/repositories/examination_repository.dart';
import 'package:wisteria/core/database/repositories/medical_document_repository.dart';
import 'package:wisteria/core/database/repositories/patient_repository.dart';
import 'package:wisteria/core/services/clinical_extraction.dart';
import 'package:wisteria/core/services/document_extraction.dart';
import 'package:wisteria/core/services/examination_context.dart';
import 'package:wisteria/core/services/ollama_service.dart';
import 'package:wisteria/core/theme/wisteria_theme.dart';
import 'package:wisteria/features/examinations/history_insight_panel.dart';
import 'package:wisteria/features/patients/patient_medical_history_page.dart';

class _Text extends DocumentExtraction {
  int calls = 0;
  @override
  Future<List<Json>> extract(String path, ImportJob job) async {
    calls++;
    return [
      {
        'page': 1,
        'method': 'PDF',
        'text': 'Sample value 12.5 mg/L\n2025-04-30',
      },
    ];
  }
}

class _Local extends OllamaService {
  Json? last;
  Json? response;
  bool fail = false;
  @override
  Future<Json> structured(
    String instructions,
    Object data,
    Json schema, {
    Future<void>? cancel,
  }) async {
    last = data as Json;
    if (fail) throw const OllamaException('Disconnected');
    if (response != null) return response!;
    if (last!.containsKey('historical')) {
      return {
        'summary': 'For clinician review',
        'uncertainty': 'Synthetic test',
      };
    }
    return {
      'insight': 'Sample report',
      'facts': [
        {
          'kind': 'Lab',
          'name': 'Sample value',
          'value': '12.5',
          'unit': 'mg/L',
          'excerpt': 'Sample value 12.5 mg/L',
        },
        {
          'kind': 'Lab',
          'name': 'Sample value',
          'value': '12.5',
          'unit': 'mg/L',
          'excerpt': 'Sample value 12.5 mg/L',
        },
        {
          'kind': 'Diagnosis',
          'name': 'Unsupported',
          'excerpt': 'Unrelated statement',
        },
        {'kind': 'Report issue', 'name': '2025-04-30', 'excerpt': '2025-04-30'},
      ],
    };
  }
}

Future<WisteriaDatabase> database() async {
  final db = WisteriaDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  for (final id in ['p', 'q']) {
    await PatientRepository(db).createPatient(id: id, name: 'Test $id');
  }
  return db;
}

Future<Directory> temp() async {
  final dir = await Directory.systemTemp.createTemp('wisteria-history-');
  addTearDown(() => dir.delete(recursive: true));
  return dir;
}

Future<File> source(Directory dir) =>
    File('${dir.path}/source.pdf').writeAsString('%PDF-1.4 fixture');
ImportJob job() => ImportJob((_) {});

Future<void> seed(WisteriaDatabase db) async {
  for (final (i, unit) in ['mg/L', 'mg/L', 'g/L', 'mg/L'].indexed) {
    final data = jsonEncode({
      'insight': 'Sample investigation',
      'facts': [
        {
          'kind': 'Lab',
          'name': 'Test',
          'unit': unit,
          'value': '${i + 1}',
          'page': 1,
        },
      ],
    });
    await db.customStatement(
      'INSERT INTO medical_documents (id,patient_id,original_name,file_path,format,byte_count,checksum,imported_at,clinical_date,title,category,status,pages_json,extraction_json,reviewed_json,verified_at) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)',
      [
        'doc$i',
        'p',
        'source.pdf',
        'source.pdf',
        'pdf',
        200,
        'sum$i',
        1760000000,
        1735689600 + i * 86400,
        'Lab $i',
        'Laboratory',
        i == 3 ? draft : verified,
        '[]',
        data,
        data,
        i == 3 ? null : 1750000000,
      ],
    );
  }
}

void main() {
  test(
    'Printed dates survive differing model layouts and unsupported numbers are omitted',
    () async {
      final model = _Local()
        ..response = {
          'insight': 'Sample value 2.5 mg/L',
          'facts': [
            {
              'kind': 'Clinical event',
              'name': 'Clinical event',
              'value': '2025-01-12',
              'excerpt': 'Clinical event 2025-01-12',
            },
            {
              'kind': 'Lab',
              'name': 'Sample value',
              'value': '2.5',
              'unit': 'mg/L',
              'excerpt': 'Sample value 12.5 mg/L',
            },
          ],
        };
      final extracted = await ClinicalExtraction(model).analyze([
        {
          'page': 1,
          'text':
              'Laboratory report\nClinical event 2025-01-12\nSample value 12.5 mg/L',
        },
        {'page': 2, 'text': 'Report issued 2025-01-15'},
      ], job());
      expect(facts(extracted).map((e) => e['name']), [
        '2025-01-12',
        '2025-01-15',
      ]);
      expect(extracted['insight'], isEmpty);
      expect(extracted['category'], 'Laboratory');
      expect(extracted['warnings'], isNotEmpty);
    },
  );
  test(
    'Migration from v4 preserves patient rows and adds document support',
    () async {
      final dir = await temp();
      final file = File('${dir.path}/old.db');
      final db = WisteriaDatabase(NativeDatabase(file));
      await PatientRepository(db).createPatient(id: 'p', name: 'Saved patient');
      await db.customStatement('DROP TABLE medical_documents');
      await db.customStatement('PRAGMA user_version = 4');
      await db.close();
      final upgraded = WisteriaDatabase(NativeDatabase(file));
      addTearDown(upgraded.close);
      expect(
        (await PatientRepository(upgraded).getPatientById('p'))?.name,
        'Saved patient',
      );
      expect(await MedicalDocumentRepository(upgraded, 'p').all(), isEmpty);
    },
  );
  test(
    'Original copy, duplicate detection, failed retry, review and deletion',
    () async {
      final db = await database();
      final dir = await temp();
      final repo = MedicalDocumentRepository(db, 'p', root: dir);
      final file = await source(dir);
      final d = await repo.prepare(file.path, job());
      expect(d.clinicalDate, isNull);
      expect(await File(d.filePath).readAsBytes(), await file.readAsBytes());
      await expectLater(repo.prepare(file.path, job()), throwsFormatException);
      final other = MedicalDocumentRepository(db, 'q', root: dir);
      await expectLater(other.get(d.id), throwsStateError);
      expect((await other.prepare(file.path, job())).id, isNot(d.id));
      final reader = _Text();
      final model = _Local()..fail = true;
      Future<MedicalDocument> run() => repo.process(
        d.id,
        job(),
        reader: reader,
        extractor: ClinicalExtraction(model),
      );
      expect((await run()).status, failed);
      model.fail = false;
      final ready = await run();
      expect(reader.calls, 1);
      expect(ready.status, awaiting);
      expect(ready.clinicalDate, DateTime(2025, 4, 30));
      final data = readData(ready.extractionJson);
      expect(facts(data).length, 2);
      expect(await ExaminationContext(db).history('p'), isEmpty);
      data['insight'] = 'Corrected text';
      await repo.save(
        d.id,
        title: 'Corrected',
        category: 'Laboratory',
        date: DateTime(2025, 5, 2),
        notes: 'Reviewed',
        data: data,
        verify: true,
      );
      expect(
        (await ExaminationContext(db).history('p')).single.detail,
        contains('Corrected text'),
      );
      expect((await repo.get(d.id)).extractionJson, ready.extractionJson);
      await repo.remove(d.id);
      expect(await file.exists(), isTrue);
      expect(await File(d.filePath).exists(), isFalse);
    },
  );

  test('Cancelled jobs and modified sources cannot become evidence', () async {
    final db = await database();
    final dir = await temp();
    final file = await source(dir);
    final repo = MedicalDocumentRepository(db, 'p', root: dir);
    final doc = await repo.prepare(file.path, job());
    final task = job()..cancel();
    final reader = _Text();
    final extractor = ClinicalExtraction(_Local());
    final cancelled = await repo.process(
      doc.id,
      task,
      reader: reader,
      extractor: extractor,
    );
    expect(cancelled.status, draft);
    expect(cancelled.extractionJson, isNull);
    final ready = await repo.process(
      doc.id,
      job(),
      reader: reader,
      extractor: extractor,
    );
    expect(ready.status, awaiting);
    await File(doc.filePath).writeAsString('%PDF-modified');
    await expectLater(
      repo.save(
        doc.id,
        title: 'Changed',
        category: 'Other',
        date: ready.clinicalDate,
        notes: '',
        data: readData(ready.extractionJson),
        verify: true,
      ),
      throwsFormatException,
    );
    expect(await ExaminationContext(db).history('p'), isEmpty);
  });

  test(
    'Cited documents are protected and their snapshots survive corrections',
    () async {
      final db = await database();
      final dir = await temp();
      final repo = MedicalDocumentRepository(db, 'p', root: dir);
      final doc = await repo.prepare((await source(dir)).path, job());
      final ready = await repo.process(
        doc.id,
        job(),
        reader: _Text(),
        extractor: ClinicalExtraction(_Local()),
      );
      Future<void> save(String notes) => repo.save(
        doc.id,
        title: 'Source',
        category: 'Laboratory',
        date: ready.clinicalDate,
        notes: notes,
        data: readData(ready.extractionJson),
        verify: true,
      );
      await save('Original note');
      await ExaminationRepository(db).createExamination(
        id: 'exam',
        patientId: 'p',
        examinationType: 'MRI',
        dateTime: DateTime(2025, 5, 15),
        previousDataRange: '2 Months',
      );
      await ExaminationContext(
        db,
        ollama: _Local(),
      ).generate('exam', window: '2 Months', older: {});
      await save('Updated note');
      final refs = await db.select(db.evidence).get();
      expect(
        refs.singleWhere((e) => e.sourceId == doc.id).content,
        contains('Original note'),
      );
      await expectLater(repo.remove(doc.id), throwsFormatException);
      expect(await File(doc.filePath).exists(), isTrue);
      await expectLater(
        PatientRepository(db).deletePatient('p'),
        throwsStateError,
      );
    },
  );

  testWidgets(
    'Exam panel shows a saved draft, snapshots and older verified choices',
    (tester) async {
      final db = await database();
      await seed(db);
      await ExaminationRepository(db).createExamination(
        id: 'exam',
        patientId: 'p',
        examinationType: 'MRI',
        dateTime: DateTime(2025, 5, 15),
        previousDataRange: '2 Months',
      );
      await ExaminationContext(
        db,
        ollama: _Local(),
      ).generate('exam', window: '2 Months', older: {'doc0'});
      await tester.pumpWidget(
        MaterialApp(
          theme: buildWisteriaTheme(brightness: Brightness.light),
          home: Scaffold(
            body: ListView(
              children: [
                HistoryInsightPanel(database: db, examinationId: 'exam'),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('For clinician review'), findsOneWidget);
      await tester.tap(find.text('Source snapshots'));
      await tester.pumpAndSettle();
      expect(find.textContaining('[1] Document'), findsOneWidget);
      await tester.tap(find.textContaining('Include older records'));
      await tester.pumpAndSettle();
      expect(find.byType(CheckboxListTile), findsNWidgets(3));
      expect(find.text('Lab 3'), findsNothing);
    },
  );

  test(
    'Only dated verified patient history enters model window and cited snapshots',
    () async {
      final db = await database();
      await seed(db);
      final model = _Local();
      final context = ExaminationContext(db, ollama: model);
      for (final id in ['p', 'q']) {
        await ExaminationRepository(db).createExamination(
          id: 'exam$id',
          patientId: id,
          examinationType: 'MRI',
          dateTime: DateTime(2025, 5, 31),
          previousDataRange: '2 Months',
        );
      }
      expect(
        windowStart(DateTime(2024, 4, 30), '2 Months'),
        DateTime(2024, 2, 29),
      );
      expect(clinicalDay('02/03/2025'), isNull);
      expect(clinicalDay('2025-02-30'), isNull);
      await context.generate('examq', window: '6 Months', older: {'doc0'});
      expect(model.last!['historical'], isEmpty);
      await context.generate('examp', window: '2 Months', older: {});
      expect(model.last!['historical'], isEmpty);
      await context.generate(
        'examp',
        window: '2 Months',
        older: {'doc0', 'doc3'},
        notes: 'Current notes',
        currentPrediction: {'prediction': 'Class A', 'confidence': .87},
      );
      expect(model.last!['historical'], hasLength(1));
      expect(model.last!['current']['notes'], 'Current notes');
      expect(model.last!['current']['onnx']['confidence'], .87);
      final refs = await db.select(db.evidence).get();
      expect(refs.where((e) => e.sourceId == 'doc0'), hasLength(1));
      await context.generate('examp', window: '6 Months', older: {});
      expect(model.last!['historical'], hasLength(3));
      final groups = trends(await MedicalDocumentRepository(db, 'p').all());
      expect(groups.keys.single, 'Test (mg/L)');
      expect(groups.values.single.length, 2);
    },
  );
  for (final mode in Brightness.values) {
    testWidgets('History review, timeline and trends resize in $mode', (
      tester,
    ) async {
      final db = await database();
      await seed(db);
      await tester.binding.setSurfaceSize(const Size(1440, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          theme: buildWisteriaTheme(brightness: mode),
          home: PatientMedicalHistoryPage(database: db, patientId: 'p'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Import Medical Document'), findsOneWidget);
      await tester.tap(find.text('Lab 0').first);
      await tester.pumpAndSettle();
      expect(find.text('Save Verified Record'), findsOneWidget);
      await tester.enterText(
        find.widgetWithText(TextField, 'Document title'),
        'Unsaved title',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Medical History'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Clinical Timeline'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Imported document'), findsNWidgets(3));
      await tester.tap(find.text('Trends'));
      await tester.pumpAndSettle();
      expect(find.text('Verified measurements'), findsOneWidget);
      for (final size in const [
        Size(1024, 700),
        Size(780, 560),
        Size(1280, 720),
      ]) {
        await tester.binding.setSurfaceSize(size);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }
      await tester.tap(find.text('Medical History'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Lab 0').first);
      await tester.pumpAndSettle();
      expect(find.text('Unsaved title'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Lab 0').first);
      await tester.pumpAndSettle();
      expect(find.text('Unsaved title'), findsNothing);
      await tester.tap(find.text('Medical History'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Lab 3').first);
      await tester.pumpAndSettle();
      expect(find.text('Retry Extraction'), findsOneWidget);
    });
  }
}
