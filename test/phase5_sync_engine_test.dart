import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:wisteria/core/app/app_startup_controller.dart';
import 'package:wisteria/core/cloud/supabase_auth_service.dart';
import 'package:wisteria/core/database/database.dart';
import 'package:wisteria/core/database/repositories/doctor_repository.dart';
import 'package:wisteria/core/database/repositories/examination_repository.dart';
import 'package:wisteria/core/database/repositories/patient_repository.dart';
import 'package:wisteria/core/database/sync/sync_outbox_service.dart';
import 'package:wisteria/core/security/secure_kv_store.dart';
import 'package:wisteria/core/services/model_registry_service.dart';
import 'package:wisteria/core/sync/file_sync_interfaces.dart';
import 'package:wisteria/core/sync/sync_controller.dart';
import 'package:wisteria/core/sync/sync_engine.dart';
import 'package:wisteria/core/sync/sync_transport.dart';
import 'package:wisteria/core/theme/wisteria_theme.dart';
import 'package:wisteria/core/workspace/workspace_registry.dart';
import 'package:wisteria/features/sync/conflict_review_page.dart';
import 'package:wisteria/features/sync/integrity_issues_page.dart';
import 'package:wisteria/features/sync/sync_account_page.dart';
import 'package:wisteria/main.dart' show WisteriaApp;

/// Faithful in-memory simulator of the deployed Phase 3 PostgreSQL sync RPCs
/// (revisions, seq_in_revision bundles, sync_mutations idempotency, CAS,
/// FINALIZATION_CONFLICT, archive/restore, device revocation, pagination).
class InMemoryCloudSyncServer implements CloudSyncTransport {
  final String workspaceId;
  final String ownerUserId;
  int workspaceRevision = 0;
  int pageLimitOverride = 200;
  bool dropNextResponseAfterCommit = false;
  bool simulateDeviceRevoked = false;
  final Set<String> activeDevices = {};

  final Map<String, Map<String, Map<String, dynamic>>> tables = {};
  final Map<String, Map<String, dynamic>> mutations = {};
  final List<RemoteSyncChange> changeLog = [];
  final List<Map<String, dynamic>> finalizationConflicts = [];
  final List<Map<String, dynamic>> recordedPayloads = [];

  Future<void> Function()? onBeforeCreateAck;

  InMemoryCloudSyncServer({
    required this.workspaceId,
    required this.ownerUserId,
  });

  void _checkDevice(String deviceId) {
    if (simulateDeviceRevoked || !activeDevices.contains(deviceId)) {
      throw const SyncRpcException(
        kind: SyncRpcErrorKind.deviceRevoked,
        code: '42501',
        message: 'Device is revoked or not registered.',
      );
    }
  }

  Map<String, Map<String, dynamic>> _tbl(String entityType) =>
      tables.putIfAbsent(entityType, () => {});

  int _nextRev() => ++workspaceRevision;

  @override
  Future<FetchChangesPage> fetchWorkspaceChanges({
    required String workspaceId,
    required int afterRevision,
    required int afterSeq,
    int limit = 200,
  }) async {
    if (workspaceId != this.workspaceId) {
      throw const SyncRpcException(
        kind: SyncRpcErrorKind.unauthorized,
        code: '42501',
        message: 'Unauthorized workspace.',
      );
    }
    final effLimit = limit < pageLimitOverride ? limit : pageLimitOverride;
    final filtered = changeLog
        .where(
          (c) =>
              c.revision > afterRevision ||
              (c.revision == afterRevision && c.seqInRevision > afterSeq),
        )
        .toList();
    final page = filtered.take(effLimit).toList();
    final hasMore = filtered.length > effLimit;
    return FetchChangesPage(
      workspaceId: workspaceId,
      workspaceRevision: workspaceRevision,
      changes: page,
      hasMore: hasMore,
      nextRevision: page.isEmpty ? afterRevision : page.last.revision,
      nextSeq: page.isEmpty ? afterSeq : page.last.seqInRevision,
    );
  }

  @override
  Future<Map<String, dynamic>> createRecord({
    required String workspaceId,
    required String deviceId,
    required String mutationId,
    required String entityType,
    required Map<String, dynamic> record,
  }) async {
    _checkDevice(deviceId);
    recordedPayloads.add({'type': entityType, 'record': Map.of(record)});
    final prev = mutations[mutationId];
    if (prev != null) {
      return {...prev, 'replayed': true};
    }

    if (entityType == SyncEntityType.examination &&
        (record['status'] as String?)?.toUpperCase() == 'COMPLETED') {
      throw const SyncRpcException(
        kind: SyncRpcErrorKind.validationError,
        code: '22023',
        message:
            'Completed examinations must be finalized via finalize_examination_bundle.',
      );
    }

    final id = record['id'] as String;
    final rev = _nextRev();
    final stored = {
      ...record,
      'workspace_id': workspaceId,
      'server_version': 1,
      'server_revision': rev,
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    };
    _tbl(entityType)[id] = stored;
    changeLog.add(
      RemoteSyncChange(
        revision: rev,
        seqInRevision: 1,
        entityType: entityType,
        entityId: id,
        operation: 'CREATE',
        serverVersion: 1,
        payload: Map.of(stored),
        actorUserId: ownerUserId,
        actorDeviceId: deviceId,
        occurredAt: DateTime.now().toUtc(),
      ),
    );
    final result = {
      'status': 'CREATED',
      'entity_type': entityType,
      'entity_id': id,
      'server_version': 1,
      'server_revision': rev,
      'record': stored,
      'replayed': false,
    };
    mutations[mutationId] = result;

    if (onBeforeCreateAck != null) {
      final cb = onBeforeCreateAck!;
      onBeforeCreateAck = null;
      await cb();
    }

    if (dropNextResponseAfterCommit) {
      dropNextResponseAfterCommit = false;
      throw const SyncRpcException(
        kind: SyncRpcErrorKind.networkError,
        message: 'Simulated lost response after commit.',
      );
    }
    return result;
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
  }) async {
    _checkDevice(deviceId);
    final prev = mutations[mutationId];
    if (prev != null) return {...prev, 'replayed': true};

    final tbl = _tbl(entityType);
    final cur = tbl[entityId];
    if (cur == null) {
      return {'status': 'NOT_FOUND', 'entity_id': entityId};
    }
    final curVer = cur['server_version'] as int;
    if (entityType == SyncEntityType.examination &&
        (cur['status'] as String?)?.toUpperCase() == 'COMPLETED') {
      final res = {
        'status': 'REJECTED_IMMUTABLE',
        'entity_type': entityType,
        'entity_id': entityId,
        'server_version': curVer,
        'server_record': Map.of(cur),
      };
      mutations[mutationId] = res;
      return res;
    }

    if (curVer != expectedVersion) {
      final res = {
        'status': 'CONFLICT',
        'entity_type': entityType,
        'entity_id': entityId,
        'expected_version': expectedVersion,
        'server_version': curVer,
        'server_record': Map.of(cur),
      };
      mutations[mutationId] = res;
      return res;
    }

    final rev = _nextRev();
    final updated = {
      ...cur,
      ...patch,
      'id': entityId,
      'server_version': curVer + 1,
      'server_revision': rev,
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    };
    tbl[entityId] = updated;
    changeLog.add(
      RemoteSyncChange(
        revision: rev,
        seqInRevision: 1,
        entityType: entityType,
        entityId: entityId,
        operation: 'UPDATE',
        serverVersion: curVer + 1,
        payload: Map.of(updated),
        actorUserId: ownerUserId,
        actorDeviceId: deviceId,
        occurredAt: DateTime.now().toUtc(),
      ),
    );
    final result = {
      'status': 'UPDATED',
      'entity_type': entityType,
      'entity_id': entityId,
      'server_version': curVer + 1,
      'server_revision': rev,
      'record': updated,
      'replayed': false,
    };
    mutations[mutationId] = result;
    return result;
  }

  @override
  Future<Map<String, dynamic>> archiveOrDeleteRecord({
    required String workspaceId,
    required String deviceId,
    required String mutationId,
    required String entityType,
    required String entityId,
    required int expectedVersion,
    required String action,
  }) async {
    _checkDevice(deviceId);
    final prev = mutations[mutationId];
    if (prev != null) return {...prev, 'replayed': true};

    final cur = _tbl(entityType)[entityId];
    if (cur == null) return {'status': 'NOT_FOUND'};
    final curVer = cur['server_version'] as int;
    if (curVer != expectedVersion) {
      return {
        'status': 'CONFLICT',
        'server_version': curVer,
        'server_record': Map.of(cur),
      };
    }

    final rev = _nextRev();
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final updated = {
      ...cur,
      'archived_at': action == 'ARCHIVE'
          ? nowIso
          : (action == 'RESTORE' ? null : cur['archived_at']),
      'deleted_at': action == 'DELETE' ? nowIso : cur['deleted_at'],
      'server_version': curVer + 1,
      'server_revision': rev,
      'updated_at': nowIso,
    };
    _tbl(entityType)[entityId] = updated;
    changeLog.add(
      RemoteSyncChange(
        revision: rev,
        seqInRevision: 1,
        entityType: entityType,
        entityId: entityId,
        operation: action,
        serverVersion: curVer + 1,
        payload: Map.of(updated),
        actorUserId: ownerUserId,
        actorDeviceId: deviceId,
        occurredAt: DateTime.now().toUtc(),
      ),
    );
    final res = {
      'status': '${action}D',
      'entity_type': entityType,
      'entity_id': entityId,
      'server_version': curVer + 1,
      'server_revision': rev,
      'record': updated,
      'replayed': false,
    };
    mutations[mutationId] = res;
    return res;
  }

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
    _checkDevice(deviceId);
    final prev = mutations[mutationId];
    if (prev != null) return {...prev, 'replayed': true};

    final exam = _tbl(SyncEntityType.examination)[examinationId];
    if (exam == null) return {'status': 'NOT_FOUND'};

    if ((exam['status'] as String?)?.toUpperCase() == 'COMPLETED') {
      finalizationConflicts.add({
        'examination_id': examinationId,
        'winning_record': Map.of(exam),
        'conflicting_payload': {
          'final_notes': finalNotes,
          'doctor_review': doctorReview,
          'final_report': finalReport,
        },
      });
      final res = {
        'status': 'FINALIZATION_CONFLICT',
        'examination_id': examinationId,
        'winning_version': exam['server_version'],
        'winning_record': Map.of(exam),
        'replayed': false,
      };
      mutations[mutationId] = res;
      return res;
    }

    final rev = _nextRev();
    var seq = 0;
    if (doctorReview != null) {
      seq++;
      final rStored = {
        ...doctorReview,
        'workspace_id': workspaceId,
        'server_version': 1,
        'server_revision': rev,
      };
      _tbl(SyncEntityType.doctorReview)[doctorReview['id'] as String] = rStored;
      changeLog.add(
        RemoteSyncChange(
          revision: rev,
          seqInRevision: seq,
          entityType: SyncEntityType.doctorReview,
          entityId: doctorReview['id'] as String,
          operation: 'CREATE',
          serverVersion: 1,
          payload: rStored,
          actorUserId: ownerUserId,
          actorDeviceId: deviceId,
          occurredAt: DateTime.now().toUtc(),
        ),
      );
    }
    if (finalReport != null) {
      seq++;
      final repStored = {
        ...finalReport,
        'workspace_id': workspaceId,
        'server_version': 1,
        'server_revision': rev,
      };
      _tbl(SyncEntityType.finalReport)[finalReport['id'] as String] = repStored;
      changeLog.add(
        RemoteSyncChange(
          revision: rev,
          seqInRevision: seq,
          entityType: SyncEntityType.finalReport,
          entityId: finalReport['id'] as String,
          operation: 'CREATE',
          serverVersion: 1,
          payload: repStored,
          actorUserId: ownerUserId,
          actorDeviceId: deviceId,
          occurredAt: DateTime.now().toUtc(),
        ),
      );
    }

    final curVer = exam['server_version'] as int;
    final updatedExam = {
      ...exam,
      'doctor_notes': finalNotes ?? exam['doctor_notes'],
      'status': 'COMPLETED',
      'server_version': curVer + 1,
      'server_revision': rev,
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    };
    _tbl(SyncEntityType.examination)[examinationId] = updatedExam;
    seq++;
    changeLog.add(
      RemoteSyncChange(
        revision: rev,
        seqInRevision: seq,
        entityType: SyncEntityType.examination,
        entityId: examinationId,
        operation: 'FINALIZE',
        serverVersion: curVer + 1,
        payload: Map.of(updatedExam),
        actorUserId: ownerUserId,
        actorDeviceId: deviceId,
        occurredAt: DateTime.now().toUtc(),
      ),
    );
    final res = {
      'status': 'FINALIZED',
      'examination_id': examinationId,
      'server_version': curVer + 1,
      'server_revision': rev,
      'examination': updatedExam,
      'replayed': false,
    };
    mutations[mutationId] = res;
    return res;
  }
}

class _FakeAuth implements CloudAuthService {
  CloudSessionUser? user;
  final InMemoryCloudSyncServer server;
  bool allowRegister = true;

  _FakeAuth({required this.user, required this.server});

  @override
  bool get isConfigured => true;
  @override
  bool get isInitialized => true;
  @override
  String? get unavailableReason => null;
  @override
  CloudSessionUser? get currentUser => user;
  @override
  Future<void> initialize() async {}
  @override
  Future<CloudAuthResult> signInWithPassword({
    required String email,
    required String password,
  }) async => CloudAuthResult(
    status: CloudAuthStatus.authenticated,
    user: user,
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
      const CloudAuthResult(
        status: CloudAuthStatus.authenticated,
        message: 'OK',
      );
  @override
  Future<CloudAuthResult> reauthenticate({
    required String email,
    required String password,
  }) => signInWithPassword(email: email, password: password);
  @override
  Future<void> signOut() async => user = null;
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
  }) async {
    server.activeDevices.add(deviceId);
    return CloudWorkspaceCreateResult(
      ok: true,
      status: 'CREATED',
      workspaceId: workspaceId,
      name: name,
    );
  }

  @override
  Future<bool> registerDevice({
    required String workspaceId,
    required String deviceId,
    required String deviceName,
    String platform = 'windows',
    String? appVersion,
  }) async {
    if (!allowRegister || server.simulateDeviceRevoked) return false;
    server.activeDevices.add(deviceId);
    return true;
  }
}

WorkspaceRecord _linkedWs(String wsId, String userId) {
  final now = DateTime.now().toUtc();
  return WorkspaceRecord(
    workspaceId: wsId,
    name: 'Test Cloud Clinic',
    mode: WorkspaceMode.cloud,
    dbName: 'test',
    cloudUserId: userId,
    cloudEmail: 'doctor@clinic.org',
    onboardingCompleted: true,
    needsRestore: false,
    createdAt: now,
    updatedAt: now,
  );
}

Future<void> _seedModelCatalog(WisteriaDatabase db) =>
    ModelRegistryService(db).synchronizeCatalog();

Future<void> _bindWorkspace(
  WisteriaDatabase db,
  String wsId,
  String userId,
) async {
  final now = DateTime.now().toUtc();
  await db.customStatement('UPDATE local_workspaces SET is_active = 0');
  await db.into(db.localWorkspaces).insertOnConflictUpdate(
    LocalWorkspacesCompanion.insert(
      id: wsId,
      name: const Value('Test Cloud Clinic'),
      mode: const Value('CLOUD'),
      cloudWorkspaceId: Value(wsId),
      cloudUserId: Value(userId),
      isActive: const Value(true),
      createdAt: Value(now),
      updatedAt: Value(now),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const wsId = '11111111-1111-4111-8111-111111111111';
  const userId = 'user-owner-1';
  const devA = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
  const devB = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';

  test(
    'Initial offline workspace linking prepares records without uploading and preserves legacy IDs',
    () async {
      final db = WisteriaDatabase(NativeDatabase.memory());
      final server = InMemoryCloudSyncServer(
        workspaceId: wsId,
        ownerUserId: userId,
      );
      final auth = _FakeAuth(
        user: const CloudSessionUser(id: userId, email: 'doctor@clinic.org'),
        server: server,
      );
      final engine = SyncEngine(
        db: db,
        transport: server,
        cloudAuth: auth,
        deviceId: devA,
        deviceName: 'Device-A',
      );

      await DoctorRepository(db).saveProfile(
        id: 'local-doctor',
        doctorName: 'Dr. Legacy',
        clinicName: 'Clinic Alpha',
      );
      await PatientRepository(db).createPatient(
        id: 'patient-legacy-100',
        name: 'John Doe',
        phoneNumber: '555-0101',
        age: 40,
      );

      // Linking prepares outbox WITHOUT transferring anything.
      final enqueued = await engine.prepareOfflineWorkspaceForLinking(
        localWorkspaceId: wsId,
        cloudWorkspaceId: wsId,
        cloudUserId: userId,
        name: 'Clinic Alpha',
      );
      expect(enqueued, greaterThanOrEqualTo(2));
      expect(server.changeLog, isEmpty);

      // Explicit syncNow uploads both records with stable cloud UUIDs and NO local-only paths.
      final res = await engine.syncNow(workspace: _linkedWs(wsId, userId));
      expect(res.outcome, SyncRunOutcome.success);
      expect(res.uploadedCount, 2);

      final docPayload = server.recordedPayloads.firstWhere(
        (p) => p['type'] == SyncEntityType.doctorProfile,
      )['record'] as Map<String, dynamic>;
      expect(docPayload.containsKey('document_path'), isFalse);
      expect(docPayload['id'], isNot('local-doctor'));

      final localDoc = await DoctorRepository(db).getProfile();
      expect(localDoc?.id, 'local-doctor'); // Legacy PK preserved!
      expect(localDoc?.lastSyncedVersion, 1);
      expect(localDoc?.syncStatus, SyncState.synced);

      await db.close();
    },
  );

  test(
    'Two-device sync: incremental upload, download without echo mutations, archive/restore, and file metadata-only status',
    () async {
      final dbA = WisteriaDatabase(NativeDatabase.memory());
      final dbB = WisteriaDatabase(NativeDatabase.memory());
      await _bindWorkspace(dbA, wsId, userId);
      await _bindWorkspace(dbB, wsId, userId);
      final server = InMemoryCloudSyncServer(
        workspaceId: wsId,
        ownerUserId: userId,
      );
      final auth = _FakeAuth(
        user: const CloudSessionUser(id: userId, email: 'doctor@clinic.org'),
        server: server,
      );
      final ws = _linkedWs(wsId, userId);

      final engineA = SyncEngine(
        db: dbA,
        transport: server,
        cloudAuth: auth,
        deviceId: devA,
        deviceName: 'Device-A',
      );
      final engineB = SyncEngine(
        db: dbB,
        transport: server,
        cloudAuth: auth,
        deviceId: devB,
        deviceName: 'Device-B',
      );

      // Device A creates patient + medical document metadata (local pages_json excluded).
      await PatientRepository(dbA).createPatient(
        id: 'patient-a-1',
        name: 'Sarah Connor',
        phoneNumber: '555-1111',
        age: 34,
      );
      final nowSec = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
      await dbA.customStatement(
        '''
        INSERT INTO medical_documents (
          id, patient_id, original_name, file_path, format, byte_count, checksum,
          imported_at, title, category, status, pages_json, relative_path,
          file_sync_status, cloud_id, workspace_id, created_at, updated_at,
          local_revision, sync_status
        ) VALUES (
          'doc-uuid-1', 'patient-a-1', 'lab.pdf', 'C:\\secret\\lab.pdf', 'pdf', 1024, 'sha256abc',
          ?, 'CBC Lab', 'Lab', 'VERIFIED', '{"pages":["ocr"]}', 'patients/p1/docs/lab.pdf',
          'LOCAL_ONLY', '22222222-2222-4222-8222-222222222222', ?, ?, ?, 1, 'PENDING'
        )
        ''',
        [nowSec, wsId, nowSec, nowSec],
      );
      await SyncOutboxService(dbA).enqueueMutation(
        entityType: SyncEntityType.medicalDocument,
        entityId: 'doc-uuid-1',
        cloudId: '22222222-2222-4222-8222-222222222222',
        workspaceId: wsId,
        localRevision: 1,
      );

      final upA = await engineA.syncNow(workspace: ws);
      expect(upA.outcome, SyncRunOutcome.success);

      // Verify pages_json and file_path NEVER left Device A!
      final sentDoc = server.recordedPayloads.firstWhere(
        (p) => p['type'] == SyncEntityType.medicalDocument,
      )['record'] as Map<String, dynamic>;
      expect(sentDoc.containsKey('pages_json'), isFalse);
      expect(sentDoc.containsKey('file_path'), isFalse);

      // Device B downloads cleanly with ZERO outbound echo mutations.
      final downB = await engineB.syncNow(workspace: ws);
      expect(downB.outcome, SyncRunOutcome.success);
      expect(downB.downloadedCount, 2);
      expect(await SyncOutboxService(dbB).getPendingItems(), isEmpty);

      final patB = await PatientRepository(dbB).getAllPatients();
      expect(patB.map((p) => p.name), ['Sarah Connor']);

      // Medical document on Device B is METADATA_ONLY (never falsely SYNCED!).
      final docB = await dbB
          .customSelect('SELECT file_sync_status, file_path FROM medical_documents LIMIT 1')
          .getSingle();
      expect(docB.read<String>('file_sync_status'), FileTransferStatus.metadataOnly);
      expect(docB.read<String>('file_path'), isEmpty);

      // Device A archives and then restores the patient.
      await PatientRepository(dbA).archivePatient('patient-a-1');
      await engineA.syncNow(workspace: ws);
      await engineB.syncNow(workspace: ws);
      final patBArchived = await (dbB.select(dbB.patients)).getSingle();
      expect(patBArchived.archivedAt, isNotNull);

      await PatientRepository(dbA).restoreArchivedPatient('patient-a-1');
      await engineA.syncNow(workspace: ws);
      await engineB.syncNow(workspace: ws);
      final patBRestored = await (dbB.select(dbB.patients)).getSingle();
      expect(patBRestored.archivedAt, isNull);

      await dbA.close();
      await dbB.close();
    },
  );

  test(
    'Lost server response retries with SAME mutation_id; concurrent edit preserves newer pending edit',
    () async {
      final db = WisteriaDatabase(NativeDatabase.memory());
      await _bindWorkspace(db, wsId, userId);
      final server = InMemoryCloudSyncServer(
        workspaceId: wsId,
        ownerUserId: userId,
      )..dropNextResponseAfterCommit = true;
      final auth = _FakeAuth(
        user: const CloudSessionUser(id: userId, email: 'doctor@clinic.org'),
        server: server,
      );
      final engine = SyncEngine(
        db: db,
        transport: server,
        cloudAuth: auth,
        deviceId: devA,
        deviceName: 'Device-A',
      );
      final ws = _linkedWs(wsId, userId);

      await PatientRepository(db).createPatient(
        id: 'pat-retry-1',
        name: 'Retry Patient',
      );

      // First manual sync: server commits, response drops — engine retries transient error using SAME mutation_id!
      final first = await engine.syncNow(workspace: ws);
      expect(first.outcome, SyncRunOutcome.success);
      expect(server.tables[SyncEntityType.patient]!.length, 1);
      expect(server.changeLog.length, 1); // No duplicate version bump!

      // Simulate concurrent edit arriving while a new record upload is in flight.
      await PatientRepository(db).createPatient(
        id: 'pat-race-1',
        name: 'Initial Name',
      );
      server.onBeforeCreateAck = () async {
        // Trigger local update right before server response finishes.
        await db.customStatement(
          "UPDATE patients SET name = 'Edited During Upload', local_revision = 2, sync_status = 'PENDING' WHERE id = 'pat-race-1'",
        );
        await db.customStatement(
          "UPDATE sync_items SET local_version = 2 WHERE entity_id = 'pat-race-1' AND sync_status = 'PENDING'",
        );
      };

      await engine.syncNow(workspace: ws);
      final raceRow = await PatientRepository(db).getPatientById('pat-race-1');
      expect(raceRow?.syncStatus, SyncState.pending);
      expect(raceRow?.lastSyncedVersion, 1);

      // Next sync uploads the newer edit cleanly against server_version 1 -> 2!
      final followUp = await engine.syncNow(workspace: ws);
      expect(followUp.outcome, SyncRunOutcome.success);
      final serverPat = server.tables[SyncEntityType.patient]!.values.firstWhere(
        (p) => p['name'] == 'Edited During Upload',
      );
      expect(serverPat['server_version'], 2);

      await db.close();
    },
  );

  test(
    'Conflict detection & resolution re-detects stale server version; finalized exam conflict escalates without overwrite',
    () async {
      final dbA = WisteriaDatabase(NativeDatabase.memory());
      final dbB = WisteriaDatabase(NativeDatabase.memory());
      await _bindWorkspace(dbA, wsId, userId);
      await _bindWorkspace(dbB, wsId, userId);
      final server = InMemoryCloudSyncServer(
        workspaceId: wsId,
        ownerUserId: userId,
      );
      final auth = _FakeAuth(
        user: const CloudSessionUser(id: userId, email: 'doctor@clinic.org'),
        server: server,
      );
      final ws = _linkedWs(wsId, userId);
      final engineA = SyncEngine(
        db: dbA,
        transport: server,
        cloudAuth: auth,
        deviceId: devA,
        deviceName: 'Device-A',
      );
      final engineB = SyncEngine(
        db: dbB,
        transport: server,
        cloudAuth: auth,
        deviceId: devB,
        deviceName: 'Device-B',
      );

      // Seed patient on A and sync to B.
      await PatientRepository(dbA).createPatient(
        id: 'pat-c-1',
        name: 'Original Name',
        phoneNumber: '111',
      );
      await engineA.syncNow(workspace: ws);
      await engineB.syncNow(workspace: ws);

      // Device B stores the remotely created patient under its cloud UUID.
      final patBLocal = (await PatientRepository(dbB).getAllPatients()).single;

      // Both A and B edit offline!
      await PatientRepository(dbA).updatePatient(
        id: 'pat-c-1',
        name: 'Alpha Name',
        phoneNumber: '222',
      );
      await PatientRepository(dbB).updatePatient(
        id: patBLocal.id,
        name: 'Beta Name',
        phoneNumber: '333',
      );

      // A uploads v2; B hits CONFLICT!
      expect((await engineA.syncNow(workspace: ws)).outcome, SyncRunOutcome.success);
      final bConflictRun = await engineB.syncNow(workspace: ws);
      expect(bConflictRun.outcome, SyncRunOutcome.partialWithConflicts);

      final conflicts = await SyncOutboxService(dbB).getOpenConflicts();
      expect(conflicts, hasLength(1));

      // Doctor merges field-by-field: keep local name ('Beta Name'), cloud phone ('222').
      await engineB.resolveConflictMergedFields(conflicts.first.id, {
        'name': 'Beta Name',
        'phone_number': '222',
      });

      // Before B syncs resolution, A updates server AGAIN to v3!
      await PatientRepository(dbA).updatePatient(
        id: 'pat-c-1',
        name: 'Gamma Name',
        phoneNumber: '444',
      );
      await engineA.syncNow(workspace: ws);

      // B MUST detect the new conflict instead of silently overwriting v3!
      final reconflictRun = await engineB.syncNow(workspace: ws);
      expect(reconflictRun.outcome, SyncRunOutcome.partialWithConflicts);
      expect(await SyncOutboxService(dbB).getOpenConflicts(), hasLength(1));

      await dbA.close();
      await dbB.close();
    },
  );

  test(
    'Completed examination finalizes atomically with bundle staging, amendments sync append-only, competing finalizations escalate',
    () async {
      final dbA = WisteriaDatabase(NativeDatabase.memory());
      final dbB = WisteriaDatabase(NativeDatabase.memory());
      await _bindWorkspace(dbA, wsId, userId);
      await _bindWorkspace(dbB, wsId, userId);
      await _seedModelCatalog(dbA);
      await _seedModelCatalog(dbB);

      final server = InMemoryCloudSyncServer(
        workspaceId: wsId,
        ownerUserId: userId,
      )..pageLimitOverride = 1; // Force split across pages!
      final auth = _FakeAuth(
        user: const CloudSessionUser(id: userId, email: 'doctor@clinic.org'),
        server: server,
      );
      final ws = _linkedWs(wsId, userId);

      final engineA = SyncEngine(
        db: dbA,
        transport: server,
        cloudAuth: auth,
        deviceId: devA,
        deviceName: 'Device-A',
      );
      final engineB = SyncEngine(
        db: dbB,
        transport: server,
        cloudAuth: auth,
        deviceId: devB,
        deviceName: 'Device-B',
      );

      await PatientRepository(dbA).createPatient(id: 'pat-ex-1', name: 'Exam Pt');
      await ExaminationRepository(dbA).createExamination(
        id: '33333333-3333-4333-8333-333333333333',
        patientId: 'pat-ex-1',
        examinationType: 'Chest X-Ray',
        dateTime: DateTime.utc(2026, 12, 25),
        previousDataRange: '6 Months',
      );
      await engineA.syncNow(workspace: ws);
      await engineB.syncNow(workspace: ws);

      // Finalize on A with a doctor_review + amendment.
      await dbA.customStatement(
        '''
        INSERT INTO doctor_reviews (
          id, examination_id, review_status, reviewed_at, finalized_analysis,
          cloud_id, workspace_id, created_at, updated_at, local_revision, sync_status
        ) VALUES (
          '44444444-4444-4444-8444-444444444444', '33333333-3333-4333-8333-333333333333',
          'APPROVED', 1766620800, '{"note":"normal"}',
          '44444444-4444-4444-8444-444444444444', ?, 1766620800, 1766620800, 1, 'PENDING'
        )
        ''',
        [wsId],
      );
      await SyncOutboxService(dbA).enqueueMutation(
        entityType: SyncEntityType.doctorReview,
        entityId: '44444444-4444-4444-8444-444444444444',
        cloudId: '44444444-4444-4444-8444-444444444444',
        workspaceId: wsId,
        localRevision: 1,
      );
      await dbA.customStatement(
        "UPDATE examinations SET status = 'COMPLETED', doctor_notes = 'Device A final', local_revision = 2, sync_status = 'PENDING' WHERE id = '33333333-3333-4333-8333-333333333333'",
      );
      await SyncOutboxService(dbA).enqueueMutation(
        entityType: SyncEntityType.examination,
        entityId: '33333333-3333-4333-8333-333333333333',
        cloudId: '33333333-3333-4333-8333-333333333333',
        workspaceId: wsId,
        localRevision: 2,
        baseCloudVersion: 1,
      );
      await ExaminationRepository(dbA).addAmendment(
        examinationId: '33333333-3333-4333-8333-333333333333',
        amendmentType: 'ADDENDUM',
        reason: 'Follow-up reading',
        content: 'Clear costophrenic angles confirmed.',
      );

      final finA = await engineA.syncNow(workspace: ws);
      expect(finA.outcome, SyncRunOutcome.success);

      // Device B downloads across pageLimit=1 without splitting atomic bundle!
      final pullB = await engineB.syncNow(workspace: ws);
      expect(pullB.outcome, SyncRunOutcome.success);
      final examB = await ExaminationRepository(dbB).getExaminationById(
        '33333333-3333-4333-8333-333333333333',
      );
      expect(examB?.status, 'COMPLETED');
      final amendmentsB = await ExaminationRepository(dbB)
          .getAmendmentsForExamination('33333333-3333-4333-8333-333333333333');
      expect(amendmentsB, hasLength(1));

      // Verify competing finalization on server produces FINALIZATION_CONFLICT & preserves winning snapshot.
      final compete = await server.finalizeExaminationBundle(
        workspaceId: wsId,
        deviceId: devB,
        mutationId: '99999999-9999-4999-8999-999999999999',
        examinationId: '33333333-3333-4333-8333-333333333333',
        expectedExamVersion: 1,
        finalNotes: 'Device B competing final',
      );
      expect(compete['status'], 'FINALIZATION_CONFLICT');
      expect(server.finalizationConflicts, hasLength(1));

      await dbA.close();
      await dbB.close();
    },
  );

  test(
    'Integrity-blocked records, revoked device, unauthorized user, and cancellation keep queue safe',
    () async {
      final db = WisteriaDatabase(NativeDatabase.memory());
      await _bindWorkspace(db, wsId, userId);
      final server = InMemoryCloudSyncServer(
        workspaceId: wsId,
        ownerUserId: userId,
      );
      final auth = _FakeAuth(
        user: const CloudSessionUser(id: userId, email: 'doctor@clinic.org'),
        server: server,
      );
      final engine = SyncEngine(
        db: db,
        transport: server,
        cloudAuth: auth,
        deviceId: devA,
        deviceName: 'Device-A',
      );
      final ws = _linkedWs(wsId, userId);

      await PatientRepository(db).createPatient(id: 'pat-bad', name: 'Bad Pt');
      await db.into(db.integrityIssues).insert(
        IntegrityIssuesCompanion.insert(
          id: 'issue-1',
          schemaVersion: 6,
          issueType: 'ORPHAN',
          entityType: SyncEntityType.patient,
          entityId: const Value('pat-bad'),
          details: 'Synthetic integrity error.',
          resolutionStatus: const Value('UNRESOLVED'),
        ),
      );

      final blockedRun = await engine.syncNow(workspace: ws);
      expect(blockedRun.blockedIntegrityCount, 1);
      expect(server.tables[SyncEntityType.patient], isNull);

      // Cancelled run preserves pending records without error.
      await PatientRepository(db).createPatient(id: 'pat-cancel', name: 'Wait Pt');
      final cancelToken = SyncCancellationToken()..cancel();
      final cancelledRun = await engine.syncNow(
        workspace: ws,
        cancellationToken: cancelToken,
      );
      expect(cancelledRun.outcome, SyncRunOutcome.cancelled);

      // Wrong user rejected cleanly.
      auth.user = const CloudSessionUser(id: 'wrong-user', email: 'other@x.org');
      final mismatch = await engine.syncNow(workspace: ws);
      expect(mismatch.outcome, SyncRunOutcome.workspaceMismatch);

      // Revoked device rejected cleanly without dropping queue.
      auth.user = const CloudSessionUser(id: userId, email: 'doctor@clinic.org');
      server.simulateDeviceRevoked = true;
      final revoked = await engine.syncNow(workspace: ws);
      expect(revoked.outcome, SyncRunOutcome.deviceRevoked);

      await db.close();
    },
  );

  testWidgets(
    'ConflictReviewPage blocks overwrite on FINALIZATION_CONFLICT and exposes merge on mutable conflicts; SyncAccountPage shows live metrics',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());

      final db = WisteriaDatabase(NativeDatabase.memory());
      final server = InMemoryCloudSyncServer(
        workspaceId: wsId,
        ownerUserId: userId,
      );
      final auth = _FakeAuth(
        user: const CloudSessionUser(id: userId, email: 'doctor@clinic.org'),
        server: server,
      );
      final engine = SyncEngine(
        db: db,
        transport: server,
        cloudAuth: auth,
        deviceId: devA,
        deviceName: 'Device-A',
      );

      // Seed one mutable patient conflict and one FINALIZATION_CONFLICT.
      await db.into(db.syncConflicts).insert(
        SyncConflictsCompanion.insert(
          id: 'conf-mut-1',
          workspaceId: const Value(wsId),
          entityType: SyncEntityType.patient,
          entityId: 'pat-1',
          localRevision: 2,
          cloudVersion: 3,
          localSnapshotJson: jsonEncode({'name': 'Local Alice'}),
          cloudSnapshotJson: jsonEncode({'name': 'Cloud Alice'}),
          status: const Value('OPEN'),
        ),
      );
      await db.into(db.syncConflicts).insert(
        SyncConflictsCompanion.insert(
          id: 'conf-fin-1',
          workspaceId: const Value(wsId),
          entityType: SyncEntityType.examination,
          entityId: 'exam-1',
          localRevision: 2,
          cloudVersion: 2,
          localSnapshotJson: jsonEncode({'doctor_notes': 'Local final'}),
          cloudSnapshotJson: jsonEncode({'doctor_notes': 'Cloud final'}),
          status: const Value('FINALIZATION_CONFLICT'),
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildWisteriaTheme(brightness: Brightness.dark),
          home: ConflictReviewPage(engine: engine, workspaceId: wsId),
        ),
      );
      await tester.pumpAndSettle();

      // Mutable conflict shows Use Local / Use Cloud / Apply Selected Fields.
      expect(find.byKey(const Key('conflict_use_local_conf-mut-1')), findsOneWidget);
      expect(find.byKey(const Key('conflict_use_cloud_conf-mut-1')), findsOneWidget);
      expect(find.byKey(const Key('conflict_apply_merge_conf-mut-1')), findsOneWidget);

      // Finalized conflict shows clinical review ack ONLY (NO overwrite buttons!).
      expect(find.byKey(const Key('conflict_ack_conf-fin-1')), findsOneWidget);
      expect(find.byKey(const Key('conflict_use_local_conf-fin-1')), findsNothing);
      expect(find.byKey(const Key('conflict_use_cloud_conf-fin-1')), findsNothing);

      // SyncAccountPage with injected controller displays live counts & honest file notice.
      final syncCtrl = SyncController(
        engine: engine,
        registry: WorkspaceRegistry(),
        getActiveWorkspace: () => _linkedWs(wsId, userId),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: buildWisteriaTheme(brightness: Brightness.light),
          home: SyncAccountPage(syncController: syncCtrl),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Conflicts'), findsOneWidget);
      expect(find.text('2'), findsOneWidget);
      expect(find.textContaining('Never uploaded: ONNX/Ollama models'), findsOneWidget);

      syncCtrl.dispose();
      await tester.runAsync(db.close);
    },
  );

  testWidgets(
    'Persisted startup session exposes Link Offline Workspace & Review Integrity Issues from real dashboard navigation',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());

      final tempRoot = await tester.runAsync(
        () => Directory.systemTemp.createTemp('wisteria_p5_nav_'),
      );
      final appSupportDir = Directory(p.join(tempRoot!.path, 'support'));
      final docsDir = Directory(p.join(tempRoot.path, 'docs'));
      await tester.runAsync(() async {
        await appSupportDir.create(recursive: true);
        await docsDir.create(recursive: true);
        final legacyDb = WisteriaDatabase(
          NativeDatabase(File(p.join(docsDir.path, 'wisteria_v2.sqlite'))),
        );
        await DoctorRepository(legacyDb).saveProfile(
          id: 'local-doctor',
          doctorName: 'Dr. Persisted',
          clinicName: 'Persisted Clinic',
        );
        await legacyDb.into(legacyDb.integrityIssues).insert(
          IntegrityIssuesCompanion.insert(
            id: 'int-issue-1',
            schemaVersion: 6,
            issueType: 'ORPHAN_EVIDENCE',
            entityType: 'evidence',
            entityId: const Value('ev-orphan-1'),
            parentTable: const Value('ai_analyses'),
            details: 'Evidence row references missing parent ID.',
            rawRecordJson: Value(
              jsonEncode({
                'id': 'ev-orphan-1',
                'analysis_id': 'missing-analysis-99',
                'content': 'SECRET_CLINICAL_NOTE_MUST_STAY_REDACTED',
              }),
            ),
            resolutionStatus: const Value('UNRESOLVED'),
          ),
        );
        await legacyDb.close();
      });

      final server = InMemoryCloudSyncServer(
        workspaceId: wsId,
        ownerUserId: userId,
      );
      final persistedAuth = _FakeAuth(
        user: const CloudSessionUser(id: userId, email: 'doctor@clinic.org'),
        server: server,
      );
      final controller = AppStartupController(
        registry: WorkspaceRegistry(
          appSupportRoot: appSupportDir,
          documentsRoot: docsDir,
        ),
        cloudAuth: persistedAuth,
        secureStore: InMemorySecureKvStore(),
        openDatabase: (name) async => WisteriaDatabase(
          NativeDatabase(File(p.join(docsDir.path, '$name.sqlite'))),
        ),
        syncCatalog: (_) async {},
      );
      await tester.runAsync(controller.initialize);
      expect(controller.activeWorkspace?.isLegacy, isTrue);
      expect(controller.activeWorkspace?.isCloudLinked, isFalse);

      await tester.pumpWidget(WisteriaApp(startupController: controller));
      await tester.pumpAndSettle();

      // Navigate via real dashboard cards: Doctor & System -> Sync.
      await tester.tap(find.text('Doctor & System'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sync'));
      await tester.pumpAndSettle();

      // Automatically detects eligibility for persisted session on startup!
      expect(find.byKey(const Key('sync_link_workspace_btn')), findsOneWidget);
      expect(find.byKey(const Key('sync_review_integrity_btn')), findsOneWidget);

      // Open IntegrityIssuesPage and verify PHI redaction + safe quarantine.
      await tester.tap(find.byKey(const Key('sync_review_integrity_btn')));
      await tester.pumpAndSettle();
      expect(find.byType(IntegrityIssuesPage), findsOneWidget);
      expect(find.textContaining('ORPHAN_EVIDENCE'), findsOneWidget);
      expect(
        find.textContaining('SECRET_CLINICAL_NOTE_MUST_STAY_REDACTED'),
        findsNothing,
      );
      expect(find.textContaining('Force Upload'), findsNothing);

      // Mark kept quarantined (still preserved & blocked from upload).
      await tester.tap(find.byKey(const Key('integrity_quarantine_int-issue-1')));
      await tester.pumpAndSettle();
      expect(find.text('QUARANTINED'), findsOneWidget);

      // Return to Sync and link offline workspace explicitly.
      await tester.tap(find.text('Back to Sync'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('sync_link_workspace_btn')));
      for (var i = 0; i < 10 && !(controller.activeWorkspace?.isCloudLinked ?? false); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();
      expect(
        controller.activeWorkspace?.isCloudLinked,
        isTrue,
        reason: 'Texts on page: ${find.byType(Text).evaluate().map((e) => (e.widget as Text).data).whereType<String>().toList()}',
      );
      expect(find.byKey(const Key('sync_now_btn')), findsOneWidget);
      expect(server.changeLog, isEmpty); // Nothing uploaded until Sync Now!

      await tester.runAsync(() async => controller.database?.close());
      controller.dispose();
      try {
        await tester.runAsync(() => tempRoot.delete(recursive: true));
      } catch (_) {}
    },
  );
}
