import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:wisteria/core/cloud/supabase_auth_service.dart';
import 'package:wisteria/core/database/database.dart';
import 'package:wisteria/core/database/repositories/doctor_repository.dart';
import 'package:wisteria/core/database/repositories/examination_repository.dart';
import 'package:wisteria/core/database/repositories/patient_repository.dart';
import 'package:wisteria/core/database/sync/sync_outbox_service.dart';
import 'package:wisteria/core/services/model_registry_service.dart';
import 'package:wisteria/core/sync/binary_file_sync_engine.dart';
import 'package:wisteria/core/sync/file_sync_interfaces.dart';
import 'package:wisteria/core/sync/storage_path_builder.dart';
import 'package:wisteria/core/sync/sync_engine.dart';
import 'package:wisteria/core/sync/sync_transport.dart';
import 'package:wisteria/core/sync/workspace_restoration_engine.dart';
import 'package:wisteria/core/workspace/workspace_registry.dart';

class _InMemoryFileAdapter implements FileSyncAdapter {
  final Map<String, Map<String, List<int>>> buckets = {};
  bool corruptNextDownload = false;
  int uploadCalls = 0;
  int downloadCalls = 0;

  @override
  Future<String> uploadObject({
    required String workspaceId,
    required FileTransferDescriptor descriptor,
    required String localAbsolutePath,
  }) async {
    uploadCalls++;
    final objectPath = descriptor.storageObjectPath!;
    WisteriaStorageBuckets.validateObjectPath(
      bucket: descriptor.bucket,
      workspaceId: workspaceId,
      objectPath: objectPath,
    );
    final bytes = await File(localAbsolutePath).readAsBytes();
    final bucket = buckets.putIfAbsent(descriptor.bucket, () => {});
    // Immutable: never overwrite an existing object!
    if (!bucket.containsKey(objectPath)) {
      bucket[objectPath] = bytes;
    }
    return objectPath;
  }

  @override
  Future<({int byteCount, String checksum})> downloadObject({
    required String workspaceId,
    required FileTransferDescriptor descriptor,
    required String destinationAbsolutePath,
  }) async {
    downloadCalls++;
    final objectPath = descriptor.storageObjectPath!;
    WisteriaStorageBuckets.validateObjectPath(
      bucket: descriptor.bucket,
      workspaceId: workspaceId,
      objectPath: objectPath,
    );
    final raw = buckets[descriptor.bucket]?[objectPath];
    if (raw == null) {
      throw const FileSystemException('Remote object missing.');
    }
    final bytes = corruptNextDownload ? List<int>.filled(raw.length, 0xFF) : raw;
    corruptNextDownload = false;

    final dest = File(destinationAbsolutePath);
    await dest.parent.create(recursive: true);
    final staging = File('${dest.path}.part');
    await staging.writeAsBytes(bytes, flush: true);
    final digest = sha256.convert(bytes).toString();
    final expectedBase = p.basenameWithoutExtension(objectPath).toLowerCase();
    if (descriptor.checksum != null &&
        descriptor.checksum!.isNotEmpty &&
        digest != descriptor.checksum!.toLowerCase()) {
      await staging.delete();
      throw const FormatException('SHA-256 checksum mismatch.');
    }
    if (RegExp(r'^[0-9a-f]{64}$').hasMatch(expectedBase) &&
        digest != expectedBase) {
      await staging.delete();
      throw const FormatException('Content-addressed digest mismatch.');
    }
    await staging.rename(dest.path);
    return (byteCount: bytes.length, checksum: digest);
  }

  @override
  Future<List<String>> listObjects({
    required String bucket,
    required String prefix,
  }) async {
    final map = buckets[bucket] ?? const {};
    return map.keys.where((k) => k.startsWith('$prefix/')).toList();
  }

  @override
  Future<bool> verifyChecksum({
    required String localAbsolutePath,
    required String expectedSha256,
  }) async {
    final bytes = await File(localAbsolutePath).readAsBytes();
    return sha256.convert(bytes).toString() == expectedSha256.toLowerCase();
  }
}

class _InMemoryServer implements CloudSyncTransport {
  final String wsId;
  int rev = 0;
  final List<RemoteSyncChange> log = [];
  final Map<String, Map<String, Map<String, dynamic>>> tables = {};
  final Map<String, Map<String, dynamic>> muts = {};

  _InMemoryServer(this.wsId);

  @override
  Future<FetchChangesPage> fetchWorkspaceChanges({
    required String workspaceId,
    required int afterRevision,
    required int afterSeq,
    int limit = 200,
  }) async {
    final filtered = log
        .where(
          (c) =>
              c.revision > afterRevision ||
              (c.revision == afterRevision && c.seqInRevision > afterSeq),
        )
        .toList();
    final page = filtered.take(limit).toList();
    return FetchChangesPage(
      workspaceId: workspaceId,
      workspaceRevision: rev,
      changes: page,
      hasMore: filtered.length > limit,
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
    if (muts.containsKey(mutationId)) return {...muts[mutationId]!, 'replayed': true};
    rev++;
    final stored = {
      ...record,
      'workspace_id': workspaceId,
      'server_version': 1,
      'server_revision': rev,
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    };
    tables.putIfAbsent(entityType, () => {})[record['id'] as String] = stored;
    log.add(
      RemoteSyncChange(
        revision: rev,
        seqInRevision: 1,
        entityType: entityType,
        entityId: record['id'] as String,
        operation: 'CREATE',
        serverVersion: 1,
        payload: stored,
      ),
    );
    final res = {'status': 'CREATED', 'server_version': 1, 'server_revision': rev, 'record': stored};
    muts[mutationId] = res;
    return res;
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
    rev++;
    final cur = tables[entityType]![entityId]!;
    final updated = {...cur, ...patch, 'server_version': expectedVersion + 1, 'server_revision': rev};
    tables[entityType]![entityId] = updated;
    log.add(
      RemoteSyncChange(
        revision: rev,
        seqInRevision: 1,
        entityType: entityType,
        entityId: entityId,
        operation: 'UPDATE',
        serverVersion: expectedVersion + 1,
        payload: updated,
      ),
    );
    return {'status': 'UPDATED', 'server_version': expectedVersion + 1, 'server_revision': rev};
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
    rev++;
    var seq = 0;
    if (doctorReview != null) {
      seq++;
      final rStored = {...doctorReview, 'workspace_id': workspaceId, 'server_version': 1};
      log.add(
        RemoteSyncChange(
          revision: rev,
          seqInRevision: seq,
          entityType: SyncEntityType.doctorReview,
          entityId: doctorReview['id'] as String,
          operation: 'CREATE',
          serverVersion: 1,
          payload: rStored,
        ),
      );
    }
    final cur = tables[SyncEntityType.examination]![examinationId]!;
    final fin = {...cur, 'status': 'COMPLETED', 'doctor_notes': finalNotes, 'server_version': expectedExamVersion + 1};
    tables[SyncEntityType.examination]![examinationId] = fin;
    seq++;
    log.add(
      RemoteSyncChange(
        revision: rev,
        seqInRevision: seq,
        entityType: SyncEntityType.examination,
        entityId: examinationId,
        operation: 'FINALIZE',
        serverVersion: expectedExamVersion + 1,
        payload: fin,
      ),
    );
    return {'status': 'FINALIZED', 'server_version': expectedExamVersion + 1, 'server_revision': rev};
  }
}

class _FakeAuth implements CloudAuthService {
  final CloudSessionUser user;
  _FakeAuth(this.user);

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
  Future<CloudAuthResult> signInWithPassword({required String email, required String password}) async =>
      CloudAuthResult(status: CloudAuthStatus.authenticated, user: user, message: 'OK');
  @override
  Future<CloudAuthResult> signUp({required String email, required String password, String? fullName}) =>
      signInWithPassword(email: email, password: password);
  @override
  Future<CloudAuthResult> sendPasswordResetEmail(String email) async =>
      const CloudAuthResult(status: CloudAuthStatus.authenticated, message: 'OK');
  @override
  Future<CloudAuthResult> reauthenticate({required String email, required String password}) =>
      signInWithPassword(email: email, password: password);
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const wsId = '11111111-1111-4111-8111-111111111111';
  const otherWsId = '99999999-9999-4999-8999-999999999999';
  const patId = '22222222-2222-4222-8222-222222222222';
  const examId = '33333333-3333-4333-8333-333333333333';
  const imgId = '44444444-4444-4444-8444-444444444444';
  const docId = '55555555-5555-4555-8555-555555555555';
  const doctorId = '66666666-6666-4666-8666-666666666666';
  const userId = 'user-owner-p6';
  final fakeSha = 'a' * 64;

  late Directory tempRoot;
  late Directory supportA;
  late Directory supportB;
  late Directory docsB;

  setUp(() async {
    tempRoot = await Directory.systemTemp.createTemp('wisteria_phase6_');
    supportA = Directory(p.join(tempRoot.path, 'supportA'));
    supportB = Directory(p.join(tempRoot.path, 'supportB'));
    docsB = Directory(p.join(tempRoot.path, 'docsB'));
    await supportA.create(recursive: true);
    await supportB.create(recursive: true);
    await docsB.create(recursive: true);
  });

  tearDown(() async {
    try {
      if (await tempRoot.exists()) await tempRoot.delete(recursive: true);
    } catch (_) {}
  });

  test('WisteriaStorageBuckets enforces immutable path regex, cross-workspace denial, and MIME rules', () {
    final validMedia = WisteriaStorageBuckets.buildMediaObjectPath(
      workspaceId: wsId,
      patientId: patId,
      examinationId: examId,
      imageId: imgId,
      sha256: fakeSha,
      ext: 'png',
    );
    expect(
      () => WisteriaStorageBuckets.validateObjectPath(
        bucket: WisteriaStorageBuckets.medicalMedia,
        workspaceId: wsId,
        objectPath: validMedia,
      ),
      returnsNormally,
    );

    // Cross-workspace rejected.
    expect(
      () => WisteriaStorageBuckets.validateObjectPath(
        bucket: WisteriaStorageBuckets.medicalMedia,
        workspaceId: otherWsId,
        objectPath: validMedia,
      ),
      throwsFormatException,
    );

    // Traversal rejected.
    expect(
      () => WisteriaStorageBuckets.validateObjectPath(
        bucket: WisteriaStorageBuckets.medicalMedia,
        workspaceId: wsId,
        objectPath: '$wsId/../$otherWsId/patients/$patId/images/$imgId/$fakeSha.png',
      ),
      throwsFormatException,
    );

    // Unsupported MIME rejected (PDF not allowed in media bucket).
    expect(
      WisteriaStorageBuckets.mimeTypeForExtension(
        WisteriaStorageBuckets.medicalMedia,
        'pdf',
      ),
      isNull,
    );
    expect(
      WisteriaStorageBuckets.mimeTypeForExtension(
        WisteriaStorageBuckets.doctorAssets,
        'png',
      ),
      isNull,
    );
    expect(
      WisteriaStorageBuckets.mimeTypeForExtension(
        WisteriaStorageBuckets.medicalDocs,
        'pdf',
      ),
      'application/pdf',
    );
  });

  test('Full Device A binary upload -> fresh Device B 7-stage restoration with SHA-256 verification and zero-dup resync', () async {
    final server = _InMemoryServer(wsId);
    final fileAdapter = _InMemoryFileAdapter();
    final auth = _FakeAuth(const CloudSessionUser(id: userId, email: 'doc@wisteria.test'));

    // Prepare real synthetic medical files on Device A.
    final imgFileA = File(p.join(supportA.path, 'Wisteria', 'patients', patId, 'examinations', examId, 'images', '$imgId.png'));
    final docFileA = File(p.join(supportA.path, 'Wisteria', 'patients', patId, 'documents', '$docId.pdf'));
    final drPdfA = File(p.join(supportA.path, 'Wisteria', 'doctor', 'documents', 'cred.pdf'));
    await imgFileA.parent.create(recursive: true);
    await docFileA.parent.create(recursive: true);
    await drPdfA.parent.create(recursive: true);

    final imgBytes = List<int>.generate(256, (i) => i % 256);
    final docBytes = '%PDF-1.4 synthetic lab report'.codeUnits;
    final drBytes = '%PDF-1.4 synthetic doctor credential'.codeUnits;
    await imgFileA.writeAsBytes(imgBytes, flush: true);
    await docFileA.writeAsBytes(docBytes, flush: true);
    await drPdfA.writeAsBytes(drBytes, flush: true);

    final imgSha = sha256.convert(imgBytes).toString();
    final docSha = sha256.convert(docBytes).toString();

    final dbA = WisteriaDatabase(NativeDatabase.memory());
    final now = DateTime.now().toUtc();
    final nowSec = now.millisecondsSinceEpoch ~/ 1000;
    await dbA.customStatement('UPDATE local_workspaces SET is_active = 0');
    await dbA.into(dbA.localWorkspaces).insert(
      LocalWorkspacesCompanion.insert(
        id: wsId,
        name: const Value('Restorable Clinic'),
        mode: const Value('CLOUD'),
        cloudWorkspaceId: const Value(wsId),
        cloudUserId: const Value(userId),
        isActive: const Value(true),
      ),
    );
    await ModelRegistryService(dbA).synchronizeCatalog();

    await DoctorRepository(dbA).saveProfile(
      id: 'local-doctor',
      doctorName: 'Dr. Source',
      clinicName: 'Restorable Clinic',
      documentPath: drPdfA.path,
      documentFileName: 'cred.pdf',
      // Intentionally omit checksum/relativePath to test legacy backfill!
    );
    await dbA.customStatement(
      "UPDATE doctor_profiles SET cloud_id = ? WHERE id = 'local-doctor'",
      [doctorId],
    );
    await dbA.into(dbA.cloudIdMappings).insertOnConflictUpdate(
      CloudIdMappingsCompanion.insert(
        entityType: SyncEntityType.doctorProfile,
        localId: 'local-doctor',
        cloudId: doctorId,
        workspaceId: const Value(wsId),
      ),
    );
    await PatientRepository(dbA).createPatient(id: patId, name: 'Synth Patient');
    await ExaminationRepository(dbA).createExamination(
      id: examId,
      patientId: patId,
      examinationType: 'Chest X-Ray',
      dateTime: DateTime.utc(2026, 12, 25),
      previousDataRange: '6 Months',
    );
    await dbA.customStatement(
      "INSERT INTO medical_images (id, examination_id, file_path, original_file_name, file_format, modality, clinical_date, cloud_id, workspace_id, created_at, updated_at, local_revision, sync_status, file_sync_status) "
      "VALUES (?, ?, ?, 'xray.png', 'png', 'X-Ray', ?, ?, ?, ?, ?, 1, 'PENDING', 'LOCAL_ONLY')",
      [imgId, examId, imgFileA.path, nowSec, imgId, wsId, nowSec, nowSec],
    );
    await dbA.customStatement(
      "INSERT INTO medical_documents (id, patient_id, original_name, file_path, format, byte_count, checksum, imported_at, title, category, status, cloud_id, workspace_id, created_at, updated_at, local_revision, sync_status, file_sync_status) "
      "VALUES (?, ?, 'lab.pdf', ?, 'pdf', ?, ?, ?, 'CBC', 'Lab', 'VERIFIED', ?, ?, ?, ?, 1, 'PENDING', 'LOCAL_ONLY')",
      [docId, patId, docFileA.path, docBytes.length, docSha, nowSec, docId, wsId, nowSec, nowSec],
    );
    final outbox = SyncOutboxService(dbA);
    await outbox.enqueueMutation(
      entityType: SyncEntityType.medicalImage,
      entityId: imgId,
      cloudId: imgId,
      workspaceId: wsId,
      localRevision: 1,
    );
    await outbox.enqueueMutation(
      entityType: SyncEntityType.medicalDocument,
      entityId: docId,
      cloudId: docId,
      workspaceId: wsId,
      localRevision: 1,
    );
    await dbA.customStatement(
      "UPDATE examinations SET status = 'COMPLETED' WHERE id = ?",
      [examId],
    );

    final wsA = WorkspaceRecord(
      workspaceId: wsId,
      name: 'Restorable Clinic',
      mode: WorkspaceMode.cloud,
      dbName: 'wisteria_a',
      cloudUserId: userId,
      cloudEmail: 'doc@wisteria.test',
      onboardingCompleted: true,
      needsRestore: false,
      createdAt: now,
      updatedAt: now,
    );
    final engineA = SyncEngine(
      db: dbA,
      transport: server,
      cloudAuth: auth,
      deviceId: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
      deviceName: 'Dev-A',
    );
    final filesA = BinaryFileSyncEngine(
      db: dbA,
      adapter: fileAdapter,
      storageRoot: supportA,
      syncEngine: engineA,
    );

    final syncResA = await engineA.syncNow(workspace: wsA);
    expect(syncResA.outcome, SyncRunOutcome.success);
    final fileResA = await filesA.syncFiles(wsId: wsId);
    expect(fileResA.uploadedFiles, 3); // doctor PDF + image + medical PDF!
    expect(fileResA.failedFiles, 0);
    expect(await filesA.loadLastFullBackupAt(wsId), isNotNull);

    // ── Fresh Device B complete 7-stage restoration ──
    final regB = WorkspaceRegistry(appSupportRoot: supportB, documentsRoot: docsB);
    await regB.load();
    final stubB = await regB.upsertCloudWorkspace(
      workspaceId: wsId,
      cloudUserId: userId,
      cloudEmail: 'doc@wisteria.test',
      name: 'Restorable Clinic',
      onboardingCompleted: true,
      needsRestore: true,
    );

    final restoreEngine = WorkspaceRestorationEngine(
      registry: regB,
      cloudAuth: auth,
      transport: server,
      fileAdapter: fileAdapter,
      openDatabase: (name) async =>
          WisteriaDatabase(NativeDatabase(File(p.join(docsB.path, '$name.sqlite')))),
      syncCatalog: (_) async {},
      deviceName: 'Dev-B',
    );

    final restoreRes = await restoreEngine.restore(workspace: stubB);
    expect(restoreRes.ok, isTrue);
    expect(restoreRes.filesDownloaded, 3);
    expect(restoreRes.failedFiles, 0);
    expect(restoreRes.unavailableFiles, 0);
    expect(regB.findById(wsId)?.needsRestore, isFalse);

    // Open restored DB B and confirm completed exam, mappings, and verified files!
    final dbB = WisteriaDatabase(NativeDatabase(File(p.join(docsB.path, '${stubB.dbName}.sqlite'))));
    final examB = await ExaminationRepository(dbB).getExaminationById(examId);
    expect(examB?.status, 'COMPLETED');

    final imgB = await dbB
        .customSelect('SELECT file_path, checksum, file_sync_status FROM medical_images WHERE id = ?',
            variables: [Variable.withString(imgId)])
        .getSingle();
    expect(imgB.read<String>('file_sync_status'), FileTransferStatus.synced);
    expect(imgB.read<String>('checksum'), imgSha);
    expect(await File(imgB.read<String>('file_path')).exists(), isTrue);

    // Second sync on B produces ZERO duplicate uploads/downloads!
    final engineB = SyncEngine(
      db: dbB,
      transport: server,
      cloudAuth: auth,
      deviceId: regB.deviceId,
      deviceName: 'Dev-B',
    );
    final resyncB = await engineB.syncNow(workspace: regB.findById(wsId)!);
    expect(resyncB.uploadedCount, 0);
    expect(resyncB.downloadedCount, 0);

    await dbA.close();
    await dbB.close();
  });

  test('Corrupt download fails SHA-256 check cleanly; excluded category stays LOCAL_ONLY', () async {
    final db = WisteriaDatabase(NativeDatabase.memory());
    final server = _InMemoryServer(wsId);
    final fileAdapter = _InMemoryFileAdapter();
    final auth = _FakeAuth(const CloudSessionUser(id: userId, email: 'doc@wisteria.test'));
    final nowSec = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;

    await db.customStatement('UPDATE local_workspaces SET is_active = 0');
    await db.into(db.localWorkspaces).insert(
      LocalWorkspacesCompanion.insert(
        id: wsId,
        name: const Value('Clinic'),
        mode: const Value('CLOUD'),
        cloudWorkspaceId: const Value(wsId),
        cloudUserId: const Value(userId),
        isActive: const Value(true),
      ),
    );
    await PatientRepository(db).createPatient(id: patId, name: 'Pt');
    await ExaminationRepository(db).createExamination(
      id: examId,
      patientId: patId,
      examinationType: 'Chest X-Ray',
      dateTime: DateTime.utc(2026, 12, 25),
      previousDataRange: '6 Months',
    );

    final bytes = List<int>.filled(64, 42);
    final goodSha = sha256.convert(bytes).toString();
    final objPath = WisteriaStorageBuckets.buildMediaObjectPath(
      workspaceId: wsId,
      patientId: patId,
      examinationId: examId,
      imageId: imgId,
      sha256: goodSha,
      ext: 'png',
    );
    fileAdapter.buckets[WisteriaStorageBuckets.medicalMedia] = {objPath: bytes};

    await db.customStatement(
      "INSERT INTO medical_images (id, examination_id, file_path, original_file_name, file_format, modality, clinical_date, checksum, byte_count, storage_object_path, cloud_id, workspace_id, created_at, updated_at, local_revision, last_synced_version, sync_status, file_sync_status) "
      "VALUES (?, ?, '', 'x.png', 'png', 'X-Ray', ?, ?, 64, ?, ?, ?, ?, ?, 1, 1, 'SYNCED', 'METADATA_ONLY')",
      [imgId, examId, nowSec, goodSha, objPath, imgId, wsId, nowSec, nowSec],
    );

    final engine = SyncEngine(
      db: db,
      transport: server,
      cloudAuth: auth,
      deviceId: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
      deviceName: 'Test-PC',
    );
    final fileEngine = BinaryFileSyncEngine(
      db: db,
      adapter: fileAdapter,
      storageRoot: supportB,
      syncEngine: engine,
    );

    // 1. Corrupt download is rejected and marked FAILED (never SYNCED!).
    fileAdapter.corruptNextDownload = true;
    final badRes = await fileEngine.syncFiles(wsId: wsId, uploadsEnabled: false);
    expect(badRes.failedFiles, 1);
    expect(badRes.downloadedFiles, 0);
    final rowAfterBad = await db
        .customSelect('SELECT file_sync_status, file_path FROM medical_images WHERE id = ?',
            variables: [Variable.withString(imgId)])
        .getSingle();
    expect(rowAfterBad.read<String>('file_sync_status'), FileTransferStatus.failed);
    expect(rowAfterBad.read<String>('file_path'), isEmpty);

    // 2. Excluded category skips transfer completely.
    await fileEngine.savePreferences(
      wsId,
      const FileBackupPreferences(includeMedicalImages: false),
    );
    final exclRes = await fileEngine.syncFiles(wsId: wsId, uploadsEnabled: false);
    expect(exclRes.downloadedFiles, 0);
    expect(exclRes.failedFiles, 0);

    await db.close();
  });
}
