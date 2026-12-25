import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wisteria/core/cloud/supabase_auth_service.dart';
import 'package:wisteria/core/database/database.dart';
import 'package:wisteria/core/database/repositories/examination_repository.dart';
import 'package:wisteria/core/database/repositories/patient_repository.dart';
import 'package:wisteria/core/database/sync/sync_outbox_service.dart';
import 'package:wisteria/core/services/model_registry_service.dart';
import 'package:wisteria/core/sync/sync_controller.dart';
import 'package:wisteria/core/sync/sync_engine.dart';
import 'package:wisteria/core/sync/sync_transport.dart';
import 'package:wisteria/core/theme/wisteria_theme.dart';
import 'package:wisteria/core/workspace/workspace_registry.dart';
import 'package:wisteria/features/sync/failed_operations_page.dart';

class _RecordingServer implements CloudSyncTransport {
  final String wsId;
  int rev = 0;
  final List<String> attemptedCreates = [];
  bool returnNotFoundOnFinalize = false;
  bool failNextCreateTransient = false;

  _RecordingServer(this.wsId);

  @override
  Future<FetchChangesPage> fetchWorkspaceChanges({
    required String workspaceId,
    required int afterRevision,
    required int afterSeq,
    int limit = 200,
  }) async => FetchChangesPage(
    workspaceId: workspaceId,
    workspaceRevision: rev,
    changes: const [],
    hasMore: false,
    nextRevision: afterRevision,
    nextSeq: afterSeq,
  );

  @override
  Future<Map<String, dynamic>> createRecord({
    required String workspaceId,
    required String deviceId,
    required String mutationId,
    required String entityType,
    required Map<String, dynamic> record,
  }) async {
    attemptedCreates.add('$entityType:${record['id']}');
    if (failNextCreateTransient) {
      failNextCreateTransient = false;
      throw const SyncRpcException(
        kind: SyncRpcErrorKind.networkError,
        message: 'Transient network timeout',
      );
    }
    rev++;
    return {
      'status': 'CREATED',
      'entity_type': entityType,
      'entity_id': record['id'],
      'server_version': 1,
      'server_revision': rev,
      'record': {...record, 'server_version': 1, 'server_revision': rev},
    };
  }

  @override
  Future<Map<String, dynamic>> updateRecord({
    required String workspaceId,
    required String deviceId,
    required String mutationId,
    required String entityType,
    required String entityId,
    required int expectedVersion,
    required Map<String, dynamic> patch,
  }) async => {'status': 'UPDATED', 'server_version': expectedVersion + 1};

  @override
  Future<Map<String, dynamic>> archiveOrDeleteRecord({
    required String workspaceId,
    required String deviceId,
    required String mutationId,
    required String entityType,
    required String entityId,
    required int expectedVersion,
    required String action,
  }) async => {'status': '${action}D', 'server_version': expectedVersion + 1};

  @override
  Future<Map<String, dynamic>> finalizeExaminationBundle({
    required String workspaceId,
    required String deviceId,
    required String mutationId,
    required String examinationId,
    required int expectedExamVersion,
    String? finalNotes,
    Map<String, dynamic>? doctorReview,
    Map<String, dynamic>? finalReport,
  }) async {
    if (returnNotFoundOnFinalize) {
      return {'status': 'NOT_FOUND', 'examination_id': examinationId};
    }
    rev++;
    return {
      'status': 'FINALIZED',
      'examination_id': examinationId,
      'server_version': expectedExamVersion + 1,
      'server_revision': rev,
    };
  }
}

class _FakeAuth implements CloudAuthService {
  final CloudSessionUser _user;
  _FakeAuth(this._user);

  @override
  bool get isConfigured => true;
  @override
  bool get isInitialized => true;
  @override
  String? get unavailableReason => null;
  @override
  CloudSessionUser? get currentUser => _user;
  @override
  Future<void> initialize() async {}
  @override
  Future<CloudAuthResult> signInWithPassword({
    required String email,
    required String password,
  }) async => CloudAuthResult(
    status: CloudAuthStatus.authenticated,
    user: _user,
    message: 'OK',
  );
  @override
  Future<CloudAuthResult> signUp({
    required String email,
    required String password,
    String? fullName,
  }) => signInWithPassword(email: email, password: password);
  @override
  Future<CloudAuthResult> sendPasswordResetEmail(String email) async =>
      const CloudAuthResult(status: CloudAuthStatus.authenticated, message: '');
  @override
  Future<CloudAuthResult> reauthenticate({
    required String email,
    required String password,
  }) => signInWithPassword(email: email, password: password);
  @override
  Future<void> signOut() async {}
  @override
  Future<List<CloudWorkspaceSummary>> listMyWorkspaces() async => [];
  @override
  Future<CloudWorkspaceCreateResult> createCloudWorkspace({
    required String workspaceId,
    required String name,
    required String deviceId,
    required String deviceName,
    String platform = 'windows',
    String? appVersion,
  }) async => const CloudWorkspaceCreateResult(ok: true, status: 'CREATED');
  @override
  Future<bool> registerDevice({
    required String workspaceId,
    required String deviceId,
    required String deviceName,
    String platform = 'windows',
    String? appVersion,
  }) async => true;
}

Future<void> _bindWs(WisteriaDatabase db, String wsId, String userId) async {
  final now = DateTime.now().toUtc();
  await db.customStatement('UPDATE local_workspaces SET is_active = 0');
  await db.into(db.localWorkspaces).insertOnConflictUpdate(
    LocalWorkspacesCompanion.insert(
      id: wsId,
      name: const Value('Test Clinic'),
      mode: const Value('CLOUD'),
      cloudWorkspaceId: Value(wsId),
      cloudUserId: Value(userId),
      isActive: const Value(true),
      createdAt: Value(now),
      updatedAt: Value(now),
    ),
  );
}

WorkspaceRecord _ws(String wsId, String userId) => WorkspaceRecord(
  workspaceId: wsId,
  name: 'Test Clinic',
  mode: WorkspaceMode.cloud,
  dbName: 'test',
  cloudUserId: userId,
  cloudEmail: 'doctor@clinic.org',
  onboardingCompleted: true,
  needsRestore: false,
  createdAt: DateTime.now().toUtc(),
  updatedAt: DateTime.now().toUtc(),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const wsId = '11111111-1111-4111-8111-111111111111';
  const userId = 'user-owner-1';
  const devId = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';

  test(
    'Plural integrity_issues blocks orphaned examination and ALL descendants transitively while valid records sync cleanly',
    () async {
      final db = WisteriaDatabase(NativeDatabase.memory());
      await _bindWs(db, wsId, userId);
      await ModelRegistryService(db).synchronizeCatalog();

      final server = _RecordingServer(wsId);
      final engine = SyncEngine(
        db: db,
        transport: server,
        cloudAuth: _FakeAuth(
          const CloudSessionUser(id: userId, email: 'doctor@clinic.org'),
        ),
        deviceId: devId,
        deviceName: 'Test-PC',
      );
      final outbox = SyncOutboxService(db);

      // Valid patient + valid examination (MUST sync cleanly).
      await PatientRepository(db).createPatient(id: 'pat-valid', name: 'Valid Pt');
      await ExaminationRepository(db).createExamination(
        id: 'aaaaaaaa-0000-4000-8000-000000000001',
        patientId: 'pat-valid',
        examinationType: 'Chest X-Ray',
        dateTime: DateTime.utc(2026, 12, 25),
        previousDataRange: '6 Months',
      );

      // Temporarily disable FK only in test fixture setup to replicate legacy pre-v6 orphan.
      await db.customStatement('PRAGMA foreign_keys = OFF');
      const nowSec = 1766620800;
      const orphanExamId = '6afce3ec-1d4d-4a5a-9665-81b9781c0631';
      await db.customStatement(
        "INSERT INTO examinations (id, patient_id, examination_type, examination_date, previous_data_range, status, cloud_id, workspace_id, created_at, updated_at, local_revision, sync_status) "
        "VALUES (?, 'patient-1790442133210446', 'Chest X-Ray', ?, '6 Months', 'COMPLETED', ?, ?, ?, ?, 1, 'PENDING')",
        [orphanExamId, nowSec, orphanExamId, wsId, nowSec, nowSec],
      );
      await db.customStatement(
        "INSERT INTO medical_images (id, examination_id, file_path, original_file_name, file_format, modality, clinical_date, cloud_id, workspace_id, created_at, updated_at, local_revision, sync_status) "
        "VALUES ('img-orphan', ?, '', 'x.png', 'png', 'X-Ray', ?, 'bbbbbbbb-0000-4000-8000-000000000001', ?, ?, ?, 1, 'PENDING')",
        [orphanExamId, nowSec, wsId, nowSec, nowSec],
      );
      await db.customStatement(
        "INSERT INTO model_runs (id, examination_id, model_id, model_version_id, input_image_id, input_image_date, execution_timestamp, cloud_id, workspace_id, created_at, updated_at, local_revision, sync_status) "
        "VALUES ('run-orphan', ?, 'wisteria-pneumonia-resnet18', 'wisteria-pneumonia-resnet18-v1', 'img-orphan', ?, ?, 'cccccccc-0000-4000-8000-000000000001', ?, ?, ?, 1, 'PENDING')",
        [orphanExamId, nowSec, nowSec, wsId, nowSec, nowSec],
      );
      await db.customStatement(
        "INSERT INTO model_run_results (id, model_run_id, status, cloud_id, workspace_id, created_at, updated_at, local_revision, sync_status) "
        "VALUES ('res-orphan', 'run-orphan', 'SUCCESS', 'dddddddd-0000-4000-8000-000000000001', ?, ?, ?, 1, 'PENDING')",
        [wsId, nowSec, nowSec],
      );
      await db.customStatement(
        "INSERT INTO model_findings (id, model_run_result_id, label, value, cloud_id, workspace_id, created_at, updated_at, local_revision, sync_status) "
        "VALUES ('find-orphan', 'res-orphan', 'normal', '0.95', 'eeeeeeee-0000-4000-8000-000000000001', ?, ?, ?, 1, 'PENDING')",
        [wsId, nowSec, nowSec],
      );
      await db.customStatement('PRAGMA foreign_keys = ON');

      // Record integrity issue with PLURAL table name ('examinations') just like Phase 2!
      await db.into(db.integrityIssues).insert(
        IntegrityIssuesCompanion.insert(
          id: 'fk-orphan-1',
          schemaVersion: 6,
          issueType: 'FK_VIOLATION',
          entityType: 'examinations',
          entityId: const Value(orphanExamId),
          parentTable: const Value('patients'),
          details: 'Missing legacy patient patient-1790442133210446.',
          resolutionStatus: const Value('UNRESOLVED'),
        ),
      );

      for (final pair in [
        (SyncEntityType.examination, orphanExamId, orphanExamId),
        (SyncEntityType.medicalImage, 'img-orphan', 'bbbbbbbb-0000-4000-8000-000000000001'),
        (SyncEntityType.modelRun, 'run-orphan', 'cccccccc-0000-4000-8000-000000000001'),
        (SyncEntityType.modelRunResult, 'res-orphan', 'dddddddd-0000-4000-8000-000000000001'),
        (SyncEntityType.modelFinding, 'find-orphan', 'eeeeeeee-0000-4000-8000-000000000001'),
      ]) {
        await outbox.enqueueMutation(
          entityType: pair.$1,
          entityId: pair.$2,
          cloudId: pair.$3,
          workspaceId: wsId,
          localRevision: 1,
        );
      }

      final run = await engine.syncNow(workspace: _ws(wsId, userId));
      expect(run.outcome, SyncRunOutcome.success);
      expect(run.uploadedCount, 2); // Only valid patient + valid examination!
      expect(run.failedCount, 0);
      expect(run.blockedIntegrityCount, 5); // Exam + image + run + result + finding!

      // NONE of the orphaned subtree ever reached the server!
      expect(server.attemptedCreates, hasLength(2));
      expect(server.attemptedCreates.any((e) => e.contains(orphanExamId)), isFalse);
      expect(server.attemptedCreates.any((e) => e.contains('bbbbbbbb')), isFalse);
      expect(server.attemptedCreates.any((e) => e.contains('eeeeeeee')), isFalse);

      // All 5 rows are classified BLOCKED (not FAILED), and lastSyncAt IS populated!
      final snap = await engine.loadStatus(wsId);
      expect(snap.failedCount, 0);
      expect(snap.blockedOutboxCount, 5);
      expect(snap.lastSyncAt, isNotNull);

      // Subsequent sync does NOT duplicate the 2 valid records and does NOT retry blocked rows!
      final second = await engine.syncNow(workspace: _ws(wsId, userId), includeFailed: true);
      expect(second.uploadedCount, 0);
      expect(server.attemptedCreates, hasLength(2));

      await db.close();
    },
  );

  test(
    'NOT_FOUND from finalize_examination_bundle never falsely marks an examination SYNCED',
    () async {
      final db = WisteriaDatabase(NativeDatabase.memory());
      await _bindWs(db, wsId, userId);
      final server = _RecordingServer(wsId)..returnNotFoundOnFinalize = true;
      final engine = SyncEngine(
        db: db,
        transport: server,
        cloudAuth: _FakeAuth(
          const CloudSessionUser(id: userId, email: 'doctor@clinic.org'),
        ),
        deviceId: devId,
        deviceName: 'Test-PC',
      );

      await PatientRepository(db).createPatient(id: 'pat-f', name: 'Final Pt');
      const exId = 'ffffffff-0000-4000-8000-000000000001';
      await ExaminationRepository(db).createExamination(
        id: exId,
        patientId: 'pat-f',
        examinationType: 'Chest X-Ray',
        dateTime: DateTime.utc(2026, 12, 25),
        previousDataRange: '6 Months',
      );
      await db.customStatement(
        "UPDATE examinations SET status = 'COMPLETED' WHERE id = ?",
        [exId],
      );

      final res = await engine.syncNow(workspace: _ws(wsId, userId));
      expect(res.outcome, SyncRunOutcome.partialWithErrors);
      expect(res.failedCount, 1);

      final examRow = await ExaminationRepository(db).getExaminationById(exId);
      expect(examRow?.syncStatus, isNot(SyncState.synced));

      await db.close();
    },
  );

  testWidgets(
    'FailedOperationsPage separates BLOCKED, PERMANENT VALIDATION, and RETRYABLE TRANSIENT and exposes Retry Eligible Only',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());

      final db = WisteriaDatabase(NativeDatabase.memory());
      final now = DateTime.now().toUtc();
      await db.into(db.syncItems).insert(
        SyncItemsCompanion.insert(
          id: 'item-blocked',
          entityId: 'ex-1',
          entityType: SyncEntityType.examination,
          localVersion: 1,
          syncStatus: SyncState.blocked,
          updatedAt: now,
          workspaceId: const Value(wsId),
          lastError: const Value('Blocked: parent patient missing.'),
        ),
      );
      await db.into(db.syncItems).insert(
        SyncItemsCompanion.insert(
          id: 'item-perm',
          entityId: 'ex-2',
          entityType: SyncEntityType.examination,
          localVersion: 1,
          syncStatus: SyncState.failed,
          updatedAt: now,
          workspaceId: const Value(wsId),
          lastError: const Value(
            'violates foreign key constraint "examinations_workspace_id_patient_id_fkey"',
          ),
        ),
      );
      await db.into(db.syncItems).insert(
        SyncItemsCompanion.insert(
          id: 'item-trans',
          entityId: 'pat-3',
          entityType: SyncEntityType.patient,
          localVersion: 1,
          syncStatus: SyncState.failed,
          updatedAt: now,
          workspaceId: const Value(wsId),
          lastError: const Value('Connection timed out.'),
        ),
      );

      final engine = SyncEngine(
        db: db,
        transport: _RecordingServer(wsId),
        cloudAuth: _FakeAuth(
          const CloudSessionUser(id: userId, email: 'doctor@clinic.org'),
        ),
        deviceId: devId,
        deviceName: 'Test-PC',
      );
      final ctrl = SyncController(
        engine: engine,
        registry: WorkspaceRegistry(),
        getActiveWorkspace: () => _ws(wsId, userId),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildWisteriaTheme(brightness: Brightness.dark),
          home: FailedOperationsPage(syncController: ctrl, workspaceId: wsId),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('BLOCKED (LOCAL-ONLY)'), findsOneWidget);
      expect(find.text('PERMANENT VALIDATION'), findsOneWidget);
      expect(find.text('RETRYABLE TRANSIENT'), findsOneWidget);
      expect(find.text('Retry Eligible Only (1)'), findsOneWidget);

      ctrl.dispose();
      await tester.runAsync(db.close);
    },
  );

  test(
    'Quarantined orphan metadata correction preserves clinical fields and dependent rows while keeping upload blocked',
    () async {
      final db = WisteriaDatabase(NativeDatabase.memory());
      await _bindWs(db, wsId, userId);
      final server = _RecordingServer(wsId);
      final engine = SyncEngine(
        db: db,
        transport: server,
        cloudAuth: _FakeAuth(
          const CloudSessionUser(id: userId, email: 'doctor@clinic.org'),
        ),
        deviceId: devId,
        deviceName: 'Test-PC',
      );

      const orphanExamId = '6afce3ec-1d4d-4a5a-9665-81b9781c0631';
      const nowSec = 1766620800;
      await db.customStatement('PRAGMA foreign_keys = OFF');
      await db.customStatement(
        "INSERT INTO examinations (id, patient_id, examination_type, examination_date, doctor_notes, previous_data_range, status, cloud_id, workspace_id, created_at, updated_at, local_revision, last_synced_version, last_synced_at, sync_status) "
        "VALUES (?, 'patient-1790442133210446', 'Chest X-Ray', ?, 'Preserved note', '6 Months', 'COMPLETED', ?, ?, ?, ?, 1, 4, ?, 'SYNCED')",
        [orphanExamId, nowSec, orphanExamId, wsId, nowSec, nowSec, nowSec],
      );
      await db.customStatement(
        "INSERT INTO medical_images (id, examination_id, file_path, original_file_name, file_format, modality, clinical_date, cloud_id, workspace_id, created_at, updated_at, local_revision, sync_status) "
        "VALUES ('img-keep', ?, '', 'keep.png', 'png', 'X-Ray', ?, 'bbbbbbbb-0000-4000-8000-000000000099', ?, ?, ?, 1, 'PENDING')",
        [orphanExamId, nowSec, wsId, nowSec, nowSec],
      );
      await db.customStatement('PRAGMA foreign_keys = ON');
      await db.into(db.integrityIssues).insert(
        IntegrityIssuesCompanion.insert(
          id: 'fk-keep',
          schemaVersion: 6,
          issueType: 'FK_VIOLATION',
          entityType: 'examinations',
          entityId: const Value(orphanExamId),
          parentTable: const Value('patients'),
          details: 'Missing legacy patient.',
          resolutionStatus: const Value('UNRESOLVED'),
        ),
      );
      await db.into(db.syncItems).insert(
        SyncItemsCompanion.insert(
          id: '1c807f99-0a81-4875-aef9-db9f94df0e42',
          entityId: orphanExamId,
          entityType: SyncEntityType.examination,
          localVersion: 1,
          cloudVersion: const Value(3),
          baseCloudVersion: const Value(3),
          syncStatus: SyncState.synced,
          updatedAt: DateTime.now().toUtc(),
          cloudId: const Value(orphanExamId),
          workspaceId: const Value(wsId),
        ),
      );
      await SyncOutboxService(db).enqueueMutation(
        entityType: SyncEntityType.medicalImage,
        entityId: 'img-keep',
        cloudId: 'bbbbbbbb-0000-4000-8000-000000000099',
        workspaceId: wsId,
        localRevision: 1,
      );

      // Apply the exact transactional metadata-only correction.
      await db.transaction(() async {
        await db.customStatement(
          "UPDATE examinations SET sync_status = 'BLOCKED', last_synced_version = NULL, last_synced_at = NULL WHERE id = ?",
          [orphanExamId],
        );
        await db.customStatement(
          "UPDATE sync_items SET sync_status = 'BLOCKED', cloud_version = NULL, base_cloud_version = NULL WHERE id = ?",
          ['1c807f99-0a81-4875-aef9-db9f94df0e42'],
        );
      });

      final run = await engine.syncNow(
        workspace: _ws(wsId, userId),
        includeFailed: true,
      );
      expect(run.outcome, SyncRunOutcome.success);
      expect(server.attemptedCreates, isEmpty);

      final exam = await ExaminationRepository(db).getExaminationById(orphanExamId);
      expect(exam?.status, 'COMPLETED');
      expect(exam?.doctorNotes, 'Preserved note');
      expect(exam?.syncStatus, SyncState.blocked);
      expect(exam?.lastSyncedVersion, isNull);
      expect(exam?.lastSyncedAt, isNull);

      final imgCount = await db
          .customSelect('SELECT COUNT(*) AS c FROM medical_images WHERE id = ?',
              variables: [Variable.withString('img-keep')])
          .getSingle();
      expect(imgCount.read<int>('c'), 1);

      await db.close();
    },
  );
}
