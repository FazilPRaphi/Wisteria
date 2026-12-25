import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
// ignore: depend_on_referenced_packages
import 'package:sqlite3/sqlite3.dart' as sqlite;
import 'package:uuid/uuid.dart';
import 'package:wisteria/core/database/database.dart';
import 'package:wisteria/core/database/database_backup.dart';
import 'package:wisteria/core/database/repositories/doctor_repository.dart';
import 'package:wisteria/core/database/repositories/examination_repository.dart';
import 'package:wisteria/core/database/repositories/medical_document_repository.dart';
import 'package:wisteria/core/database/repositories/medical_image_repository.dart';
import 'package:wisteria/core/database/repositories/medical_model_repository.dart';
import 'package:wisteria/core/database/repositories/model_run_repository.dart';
import 'package:wisteria/core/database/repositories/patient_repository.dart';
import 'package:wisteria/core/database/sync/sync_outbox_service.dart';
import 'package:wisteria/core/services/document_extraction.dart';
import 'package:wisteria/core/services/examination_context.dart';
import 'package:wisteria/core/services/ollama_service.dart';
import 'package:wisteria/core/storage/doctor_document_storage.dart';
import 'package:wisteria/core/storage/medical_image_storage.dart';
import 'package:wisteria/core/storage/portable_file_storage.dart';

class _FakeOllama extends OllamaService {
  @override
  Future<Map<String, dynamic>> structured(
    String instructions,
    Object data,
    Map<String, dynamic> schema, {
    Future<void>? cancel,
  }) async {
    return {
      'summary': 'Should never be stored on finalized exam',
      'uncertainty': 'Test',
    };
  }
}

/// Builds a synthetic schema-version-5 SQLite file containing legacy
/// `local-doctor`, `patient-<microseconds>`, valid UUID examination,
/// valid AI analysis + evidence, unambiguous mixed-exam evidence, and an
/// ambiguous orphaned evidence row.
void _createPopulatedV5Database(
  File file, {
  required String existingExamUuid,
  required String existingAnalysisUuid,
  bool includeAmbiguousOrphan = true,
}) {
  final raw = sqlite.sqlite3.open(file.path);
  try {
    raw.execute('PRAGMA user_version = 5;');
    raw.execute('''
      CREATE TABLE doctor_profiles (
        id TEXT NOT NULL PRIMARY KEY,
        doctor_name TEXT NOT NULL,
        specialization TEXT,
        clinic_name TEXT,
        clinic_address TEXT,
        clinic_phone_number TEXT,
        email TEXT,
        signature TEXT,
        document_path TEXT,
        document_file_name TEXT
      );
      CREATE TABLE patients (
        id TEXT NOT NULL PRIMARY KEY,
        name TEXT NOT NULL,
        phone_number TEXT,
        age INTEGER,
        date_of_birth INTEGER,
        blood_group TEXT,
        gender TEXT,
        other_contact TEXT,
        address TEXT
      );
      CREATE TABLE previous_medical_informations (
        id TEXT NOT NULL PRIMARY KEY,
        patient_id TEXT NOT NULL REFERENCES patients (id),
        title TEXT NOT NULL,
        description TEXT NOT NULL,
        source TEXT,
        date_or_period INTEGER
      );
      CREATE TABLE previous_medications (
        id TEXT NOT NULL PRIMARY KEY,
        patient_id TEXT NOT NULL REFERENCES patients (id),
        medicine_name TEXT NOT NULL,
        dosage TEXT,
        duration TEXT,
        reason_or_condition TEXT,
        source TEXT,
        date_or_period INTEGER
      );
      CREATE TABLE previous_test_results (
        id TEXT NOT NULL PRIMARY KEY,
        patient_id TEXT NOT NULL REFERENCES patients (id),
        test_name TEXT NOT NULL,
        category TEXT,
        date_taken INTEGER,
        hospital_or_clinic TEXT,
        summary TEXT,
        key_findings TEXT
      );
      CREATE TABLE medical_documents (
        id TEXT NOT NULL PRIMARY KEY,
        patient_id TEXT NOT NULL REFERENCES patients (id),
        original_name TEXT NOT NULL,
        file_path TEXT NOT NULL,
        format TEXT NOT NULL,
        byte_count INTEGER NOT NULL,
        checksum TEXT NOT NULL,
        imported_at INTEGER NOT NULL,
        clinical_date INTEGER,
        title TEXT NOT NULL,
        category TEXT NOT NULL,
        status TEXT NOT NULL,
        pages_json TEXT,
        extraction_json TEXT,
        reviewed_json TEXT,
        notes TEXT,
        failure TEXT,
        verified_at INTEGER,
        UNIQUE (patient_id, checksum)
      );
      CREATE TABLE examinations (
        id TEXT NOT NULL PRIMARY KEY,
        patient_id TEXT NOT NULL REFERENCES patients (id),
        examination_type TEXT NOT NULL,
        examination_date INTEGER NOT NULL,
        doctor_notes TEXT,
        previous_data_range TEXT NOT NULL,
        status TEXT NOT NULL
      );
      CREATE TABLE medical_images (
        id TEXT NOT NULL PRIMARY KEY,
        examination_id TEXT NOT NULL REFERENCES examinations (id),
        file_path TEXT NOT NULL,
        original_file_name TEXT NOT NULL,
        file_format TEXT NOT NULL,
        modality TEXT NOT NULL,
        clinical_date INTEGER NOT NULL
      );
      CREATE TABLE medical_models (
        id TEXT NOT NULL PRIMARY KEY,
        name TEXT NOT NULL,
        description TEXT,
        task TEXT NOT NULL,
        modality TEXT NOT NULL,
        runtime TEXT NOT NULL
      );
      CREATE TABLE model_versions (
        id TEXT NOT NULL PRIMARY KEY,
        model_id TEXT NOT NULL REFERENCES medical_models (id),
        version TEXT NOT NULL,
        file_path TEXT NOT NULL,
        checksum TEXT NOT NULL,
        compatibility TEXT,
        installation_status TEXT NOT NULL
      );
      CREATE TABLE model_runs (
        id TEXT NOT NULL PRIMARY KEY,
        examination_id TEXT NOT NULL REFERENCES examinations (id),
        model_id TEXT NOT NULL REFERENCES medical_models (id),
        model_version_id TEXT NOT NULL REFERENCES model_versions (id),
        input_image_id TEXT NOT NULL REFERENCES medical_images (id),
        input_image_date INTEGER NOT NULL,
        execution_timestamp INTEGER NOT NULL
      );
      CREATE TABLE model_run_results (
        id TEXT NOT NULL PRIMARY KEY,
        model_run_id TEXT NOT NULL REFERENCES model_runs (id),
        status TEXT NOT NULL,
        confidence TEXT,
        uncertainty TEXT,
        raw_model_output TEXT
      );
      CREATE TABLE model_findings (
        id TEXT NOT NULL PRIMARY KEY,
        model_run_result_id TEXT NOT NULL REFERENCES model_run_results (id),
        label TEXT NOT NULL,
        value TEXT NOT NULL,
        confidence TEXT
      );
      CREATE TABLE ai_analyses (
        id TEXT NOT NULL PRIMARY KEY,
        examination_id TEXT NOT NULL REFERENCES examinations (id),
        generated_at INTEGER NOT NULL,
        ollama_model TEXT NOT NULL,
        context_window TEXT NOT NULL,
        summary TEXT,
        uncertainty TEXT,
        status TEXT NOT NULL
      );
      CREATE TABLE evidence (
        id TEXT NOT NULL PRIMARY KEY,
        analysis_id TEXT NOT NULL REFERENCES ai_analyses (id),
        source_type TEXT NOT NULL,
        source_id TEXT NOT NULL,
        source_date INTEGER,
        content TEXT NOT NULL,
        relevance TEXT
      );
      CREATE TABLE doctor_reviews (
        id TEXT NOT NULL PRIMARY KEY,
        examination_id TEXT NOT NULL REFERENCES examinations (id),
        review_status TEXT NOT NULL,
        reviewed_at INTEGER NOT NULL,
        finalized_analysis TEXT NOT NULL
      );
      CREATE TABLE final_reports (
        id TEXT NOT NULL PRIMARY KEY,
        examination_id TEXT NOT NULL REFERENCES examinations (id),
        generated_at INTEGER NOT NULL,
        file_path TEXT NOT NULL,
        finalized_analysis TEXT NOT NULL
      );
      CREATE TABLE sync_items (
        id TEXT NOT NULL PRIMARY KEY,
        entity_id TEXT NOT NULL,
        entity_type TEXT NOT NULL,
        local_version INTEGER NOT NULL,
        cloud_version INTEGER,
        sync_status TEXT NOT NULL,
        updated_at INTEGER NOT NULL
      );
    ''');

    final ts = DateTime(2026, 5, 10).millisecondsSinceEpoch ~/ 1000;
    raw.execute(
      "INSERT INTO doctor_profiles VALUES ('local-doctor','Dr. Legacy','Cardiology','City Clinic','123 Main','555-0100','doc@example.com','Dr. L',NULL,NULL)",
    );
    raw.execute(
      "INSERT INTO patients VALUES ('patient-1760000000000000','Legacy Patient','555-0199',42,NULL,'O+','Female','alt@example.com','45 Oak Ave')",
    );
    raw.execute(
      "INSERT INTO examinations VALUES ('$existingExamUuid','patient-1760000000000000','MIXED',$ts,'Legacy note','6 Months','COMPLETED')",
    );
    raw.execute(
      "INSERT INTO medical_models VALUES ('m1','Model 1',NULL,'Task','X-Ray','ONNX')",
    );
    raw.execute(
      "INSERT INTO model_versions VALUES ('m1-v1','m1','1.0','assets/m.onnx','chk','1.0','INSTALLED')",
    );
    raw.execute(
      "INSERT INTO medical_images VALUES ('img-1','$existingExamUuid','C:\\\\legacy\\\\img.png','img.png','png','X-Ray',$ts)",
    );
    raw.execute(
      "INSERT INTO model_runs VALUES ('run-1','$existingExamUuid','m1','m1-v1','img-1',$ts,$ts)",
    );
    raw.execute(
      "INSERT INTO model_run_results VALUES ('res-1','run-1','SUCCESS','0.93',NULL,'{}')",
    );
    raw.execute(
      "INSERT INTO model_findings VALUES ('find-1','res-1','classification','NORMAL','0.93')",
    );
    raw.execute(
      "INSERT INTO ai_analyses VALUES ('$existingAnalysisUuid','$existingExamUuid',$ts,'gemma3:4b','6 Months','Draft summary','Low','DRAFT')",
    );
    // 1. Valid LLM-backed evidence row
    raw.execute(
      "INSERT INTO evidence VALUES ('ev-valid','$existingAnalysisUuid','Document','doc-1',$ts,'{\"title\":\"Valid\"}','1')",
    );
    // 2. Unambiguous legacy mixed-exam evidence row (analysis_id points to exam ID)
    raw.execute(
      "INSERT INTO evidence VALUES ('ev-mixed','$existingExamUuid','Document','doc-2',$ts,'{\"title\":\"Mixed\"}','supporting_record')",
    );
    // 3. Ambiguous orphaned evidence row (references neither analysis nor exam)
    if (includeAmbiguousOrphan) {
      raw.execute(
        "INSERT INTO evidence VALUES ('ev-orphan','does-not-exist','Document','doc-3',$ts,'{\"title\":\"Orphan\"}','supporting_record')",
      );
    }
    raw.execute(
      "INSERT INTO doctor_reviews VALUES ('rev-1','$existingExamUuid','ACKNOWLEDGED',$ts,'{\"acknowledged\":true}')",
    );
    raw.execute(
      "INSERT INTO medical_documents VALUES ('doc-1','patient-1760000000000000','lab.pdf','C:\\\\legacy\\\\lab.pdf','pdf',512,'sha-abc',$ts,$ts,'Lab Report','Laboratory','Verified','[]','{}','{}','note',NULL,$ts)",
    );
  } finally {
    raw.close();
  }
}

void main() {
  test(
    'v5 -> v6 migration preserves legacy IDs, repairs mixed evidence, quarantines orphans, assigns stable cloud UUIDs, and supports backup/restore',
    () async {
      final dir = await Directory.systemTemp.createTemp('wisteria-v6-mig-');
      addTearDown(() => dir.delete(recursive: true));

      final dbFile = File(p.join(dir.path, 'wisteria_v2.sqlite'));
      final examUuid = const Uuid().v4();
      final analysisUuid = const Uuid().v4();
      _createPopulatedV5Database(
        dbFile,
        existingExamUuid: examUuid,
        existingAnalysisUuid: analysisUuid,
      );

      // Backup before upgrade and verify magic header.
      final backupFile = await DatabaseBackupService.createPreMigrationBackup(
        dbFile,
        targetVersion: WisteriaDatabase.currentSchemaVersion,
        backupDir: Directory(p.join(dir.path, 'backups')),
      );
      expect(backupFile, isNotNull);
      expect(await DatabaseBackupService.isValidSqliteFile(backupFile!), isTrue);

      final db = WisteriaDatabase(NativeDatabase(dbFile));

      // Trigger lazy open/migration first, then verify FK enforcement.
      final doctor = await DoctorRepository(db).getProfileById('local-doctor');
      expect(db.foreignKeysEnabled, isTrue);

      // Legacy PKs preserved untouched.
      expect(doctor, isNotNull);
      expect(doctor!.doctorName, 'Dr. Legacy');
      expect(Uuid.isValidUUID(fromString: doctor.cloudId!), isTrue);

      final patient = await PatientRepository(
        db,
      ).getPatientById('patient-1760000000000000');
      expect(patient, isNotNull);
      expect(patient!.name, 'Legacy Patient');
      expect(Uuid.isValidUUID(fromString: patient.cloudId!), isTrue);
      expect(patient.cloudId, isNot(patient.id));

      // Valid existing UUIDs reused as cloudId.
      final exam = await ExaminationRepository(db).getExaminationById(examUuid);
      expect(exam, isNotNull);
      expect(exam!.cloudId, examUuid);
      expect(exam.workspaceId, isNotNull);

      // Evidence repair & quarantine checks.
      final allEvidence = await db.select(db.evidence).get();
      final validEv = allEvidence.singleWhere((e) => e.id == 'ev-valid');
      expect(validEv.analysisId, analysisUuid);
      expect(validEv.examinationId, examUuid);

      final mixedEv = allEvidence.singleWhere((e) => e.id == 'ev-mixed');
      expect(mixedEv.analysisId, isNull);
      expect(mixedEv.examinationId, examUuid);

      // Ambiguous orphan preserved verbatim in integrity_issues (never deleted).
      final issues = await db.select(db.integrityIssues).get();
      final repaired = issues.singleWhere(
        (i) => i.entityId == 'ev-mixed' && i.resolutionStatus == 'REPAIRED',
      );
      expect(repaired.issueType, 'LEGACY_MIXED_EVIDENCE_REPAIRED');

      final quarantined = issues.singleWhere(
        (i) => i.entityId == 'ev-orphan' && i.resolutionStatus == 'QUARANTINED',
      );
      expect(quarantined.rawRecordJson, contains('does-not-exist'));
      expect(quarantined.rawRecordJson, contains('Orphan'));

      // Repeated backfill/reopen produces identical cloud UUIDs.
      final originalDocCloudId = doctor.cloudId;
      final originalPatientCloudId = patient.cloudId;
      expect(await db.backfillSyncIdentifiers(), 0);
      await db.close();

      final reopened = WisteriaDatabase(NativeDatabase(dbFile));
      addTearDown(reopened.close);
      expect(
        (await DoctorRepository(reopened).getProfileById('local-doctor'))
            ?.cloudId,
        originalDocCloudId,
      );
      expect(
        (await PatientRepository(
          reopened,
        ).getPatientById('patient-1760000000000000'))
            ?.cloudId,
        originalPatientCloudId,
      );
      expect(reopened.foreignKeysEnabled, isTrue);

      // Backup restore check.
      final restoreTarget = File(p.join(dir.path, 'restored.sqlite'));
      await DatabaseBackupService.restoreFromBackup(
        backupFile: backupFile,
        targetFile: restoreTarget,
      );
      expect(await DatabaseBackupService.isValidSqliteFile(restoreTarget), isTrue);
    },
  );

  test(
    'DoctorRepository.saveProfile updates only target ID and records outbox mutations',
    () async {
      final db = WisteriaDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = DoctorRepository(db);

      await repo.saveProfile(id: 'local-doctor', doctorName: 'Dr. One');
      await repo.saveProfile(id: 'other-doctor', doctorName: 'Dr. Two');

      await repo.saveProfile(
        id: 'local-doctor',
        doctorName: 'Dr. One Updated',
        specialization: 'Radiology',
      );

      final first = await repo.getProfileById('local-doctor');
      final second = await repo.getProfileById('other-doctor');
      expect(first?.doctorName, 'Dr. One Updated');
      expect(first?.localRevision, 2);
      expect(second?.doctorName, 'Dr. Two');
      expect(second?.localRevision, 1);

      final outbox = await SyncOutboxService(db).getPendingItems();
      expect(
        outbox
            .where((o) => o.entityType == SyncEntityType.doctorProfile)
            .length,
        2,
      );
    },
  );

  test(
    'Patient archiving, completed exam immutability, amendments, and ExaminationContext guard',
    () async {
      final db = WisteriaDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final patients = PatientRepository(db);
      final exams = ExaminationRepository(db);
      final images = MedicalImageRepository(db);
      final models = MedicalModelRepository(db);
      final runs = ModelRunRepository(db);

      final pId = const Uuid().v4();
      await patients.createPatient(id: pId, name: 'Elena Brooks');
      final createdPatient = await patients.getPatientById(pId);
      expect(createdPatient?.cloudId, pId);
      expect(createdPatient?.localRevision, 1);
      expect(createdPatient?.lastSyncedVersion, isNull);

      await patients.updatePatient(id: pId, name: 'Elena Brooks-Lee');
      final updatedPatient = await patients.getPatientById(pId);
      expect(updatedPatient?.localRevision, 2);
      expect(updatedPatient?.lastSyncedVersion, isNull);

      await exams.createExamination(
        id: 'exam-1',
        patientId: pId,
        examinationType: 'X-Ray',
        dateTime: DateTime(2026, 6, 1),
        previousDataRange: '6 Months',
      );
      await images.createMedicalImage(
        id: 'img-1',
        examinationId: 'exam-1',
        filePath: 'test.png',
        originalFileName: 'test.png',
        fileFormat: 'png',
        modality: 'X-Ray',
        clinicalDate: DateTime(2026, 6, 1),
      );
      await models.createModel(
        id: 'm1',
        name: 'Model 1',
        task: 'Task',
        modality: 'X-Ray',
        runtime: 'ONNX',
      );
      await models.registerVersion(
        id: 'm1-v1',
        modelId: 'm1',
        version: '1.0',
        filePath: '',
        checksum: '',
        installationStatus: 'INSTALLED',
      );
      await runs.saveSuccessfulRun(
        runId: 'run-1',
        resultId: 'res-1',
        findingId: 'find-1',
        examinationId: 'exam-1',
        modelId: 'm1',
        modelVersionId: 'm1-v1',
        inputImageId: 'img-1',
        inputImageDate: DateTime(2026, 6, 1),
        executionTimestamp: DateTime(2026, 6, 1),
        prediction: 'NORMAL',
        confidence: 0.91,
        normalProbability: 0.91,
        pneumoniaProbability: 0.09,
      );

      // Deleting an image referenced by a model run is blocked even on draft exams.
      await expectLater(images.deleteMedicalImage('img-1'), throwsStateError);

      await exams.updateExamination(
        examinationId: 'exam-1',
        status: 'COMPLETED',
      );

      // ExaminationContext cannot mutate finalized exams.
      await expectLater(
        ExaminationContext(
          db,
          ollama: _FakeOllama(),
        ).generate('exam-1', window: '2 Years', older: const {}),
        throwsStateError,
      );
      expect(
        (await exams.getExaminationById('exam-1'))?.previousDataRange,
        '6 Months',
      );

      // Explicit amendment exists separately without modifying exam row.
      final amendment = await exams.addAmendment(
        examinationId: 'exam-1',
        amendmentType: 'ADDENDUM',
        reason: 'Follow-up radiologist comment',
        content: 'Minor clarification recorded separately.',
      );
      expect(amendment.examinationId, 'exam-1');
      expect(
        (await exams.getAmendmentsForExamination('exam-1')).single.id,
        amendment.id,
      );
      expect((await exams.getExaminationById('exam-1'))?.doctorNotes, isNull);

      // Hard delete blocked for patient with completed exams.
      await expectLater(patients.deletePatient(pId), throwsStateError);

      // Safe archive preserves patient and completed exam while hiding from active list.
      expect(await patients.archivePatient(pId), isTrue);
      expect(await patients.getAllPatients(), isEmpty);
      expect(await patients.searchPatients('Elena'), isEmpty);
      expect(await patients.getArchivedPatients(), hasLength(1));
      expect(await exams.getExaminationById('exam-1'), isNotNull);

      // Can restore archived patient cleanly.
      expect(await patients.restoreArchivedPatient(pId), isTrue);
      expect(await patients.getAllPatients(), hasLength(1));
    },
  );

  test(
    'Portable file storage resolves relative/legacy paths, prevents traversal, and avoids doctor PDF collisions',
    () async {
      final root = await Directory.systemTemp.createTemp('wisteria-portable-');
      addTearDown(() => root.delete(recursive: true));

      final sourcePdf = File(p.join(root.path, 'license.pdf'));
      await sourcePdf.writeAsString('%PDF-1.4 doctor license v1');
      final docStorage = DoctorDocumentStorage(root: root);

      final first = await docStorage.saveDocumentWithMetadata(sourcePdf.path);
      await sourcePdf.writeAsString('%PDF-1.4 doctor license v2');
      final second = await docStorage.saveDocumentWithMetadata(sourcePdf.path);

      // Collision-resistant filenames preserve both files independently.
      expect(first.absolutePath, isNot(second.absolutePath));
      expect(first.relativePath, isNot(second.relativePath));
      expect(first.checksum, isNot(second.checksum));
      expect(await File(first.absolutePath).exists(), isTrue);
      expect(await File(second.absolutePath).exists(), isTrue);

      final resolved = await docStorage.resolveDocumentPath(
        relativePath: first.relativePath,
      );
      expect(resolved, first.absolutePath);

      // Legacy absolute path fallback still works.
      final legacyResolved = await PortableFileStorage.resolvePath(
        relativePath: null,
        legacyAbsolutePath: second.absolutePath,
        root: root,
      );
      expect(legacyResolved, second.absolutePath);

      // Traversal attempts are rejected strictly.
      for (final bad in [
        '../outside.pdf',
        'doctor/../../Windows/win.ini',
        'C:\\Windows\\System32\\cmd.exe',
        '/etc/passwd',
        '\\\\server\\share\\file.pdf',
      ]) {
        expect(
          () => PortableFileStorage.validateAndNormalizeRelativePath(bad),
          throwsFormatException,
          reason: 'Expected traversal rejection for "$bad"',
        );
      }

      // Medical image metadata & portable path.
      final srcImg = File(p.join(root.path, 'scan.png'));
      await srcImg.writeAsBytes([137, 80, 78, 71, 1, 2, 3, 4]);
      final imgStorage = MedicalImageStorage(root: root);
      final savedImg = await imgStorage.saveImageWithMetadata(
        patientId: 'patient-legacy-123',
        examinationId: 'exam-123',
        originalFilePath: srcImg.path,
      );
      expect(savedImg.relativePath, startsWith('patients/patient-legacy-123/'));
      expect(savedImg.byteCount, 8);
      expect(savedImg.checksum.length, 64);

      // Medical document deduplication + portable relativePath preserved.
      final db = WisteriaDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await PatientRepository(db).createPatient(id: 'p-doc', name: 'Doc Test');
      final docRepo = MedicalDocumentRepository(db, 'p-doc', root: root);
      final imported = await docRepo.prepare(sourcePdf.path, ImportJob((_) {}));
      expect(imported.relativePath, startsWith('patients/p-doc/documents/'));
      expect(imported.checksum.length, 64);
      await expectLater(
        docRepo.prepare(sourcePdf.path, ImportJob((_) {})),
        throwsFormatException,
      );
    },
  );

  test(
    'Sync outbox coalesces edits while preserving baseCloudVersion and logs conflicts',
    () async {
      final db = WisteriaDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final outbox = SyncOutboxService(db);

      final cloudId = await outbox.getOrCreateCloudId(
        entityType: SyncEntityType.patient,
        localId: 'patient-legacy-42',
      );
      final cloudIdAgain = await outbox.getOrCreateCloudId(
        entityType: SyncEntityType.patient,
        localId: 'patient-legacy-42',
      );
      expect(cloudIdAgain, cloudId);

      await outbox.enqueueMutation(
        entityType: SyncEntityType.patient,
        entityId: 'patient-legacy-42',
        cloudId: cloudId,
        localRevision: 2,
        baseCloudVersion: 5,
      );
      await outbox.enqueueMutation(
        entityType: SyncEntityType.patient,
        entityId: 'patient-legacy-42',
        cloudId: cloudId,
        localRevision: 3,
        baseCloudVersion: 6,
      );

      final pending = await outbox.getPendingItems();
      expect(pending, hasLength(1));
      expect(pending.single.localVersion, 3);
      expect(pending.single.baseCloudVersion, 5);

      await outbox.recordConflict(
        entityType: SyncEntityType.patient,
        entityId: 'patient-legacy-42',
        cloudId: cloudId,
        localRevision: 3,
        cloudVersion: 7,
        localSnapshotJson: '{"name":"Local"}',
        cloudSnapshotJson: '{"name":"Cloud"}',
      );
      final conflicts = await outbox.getOpenConflicts();
      expect(conflicts, hasLength(1));
      expect(conflicts.single.cloudVersion, 7);
    },
  );

  test(
    'Existing unresolved FK violations on open are reported without deleting rows or crashing',
    () async {
      final dir = await Directory.systemTemp.createTemp('wisteria-fk-audit-');
      addTearDown(() => dir.delete(recursive: true));

      final dbFile = File(p.join(dir.path, 'broken.sqlite'));

      // Open cleanly first to create v6 schema.
      final first = WisteriaDatabase(NativeDatabase(dbFile));
      await first.customStatement('SELECT 1');
      await first.customStatement('PRAGMA foreign_keys = OFF');
      await first.customStatement(
        "INSERT INTO examinations (id, patient_id, examination_type, examination_date, previous_data_range, status) VALUES ('orphan-exam', 'missing-patient', 'X-Ray', 1760000000, '6 Months', 'DRAFT')",
      );
      await first.close();

      // Reopening detects the FK violation, records it, preserves row, and
      // keeps PRAGMA foreign_keys disabled until resolved.
      final second = WisteriaDatabase(NativeDatabase(dbFile));
      addTearDown(second.close);
      final exam = await ExaminationRepository(
        second,
      ).getExaminationById('orphan-exam');
      expect(second.foreignKeysEnabled, isFalse);
      expect(second.unresolvedIntegrityIssueCount, greaterThan(0));
      expect(exam, isNotNull);
      final issues = await second.select(second.integrityIssues).get();
      expect(
        issues.any(
          (i) =>
              i.issueType == 'FK_VIOLATION' &&
              i.entityType == 'examinations' &&
              i.entityId == 'orphan-exam',
        ),
        isTrue,
      );
    },
  );
}
