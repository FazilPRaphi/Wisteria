import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:wisteria/core/app/app_startup_controller.dart';
import 'package:wisteria/core/cloud/supabase_auth_service.dart';
import 'package:wisteria/core/database/database.dart';
import 'package:wisteria/core/database/repositories/examination_repository.dart';
import 'package:wisteria/core/database/repositories/patient_repository.dart';
import 'package:wisteria/core/security/pin_security_service.dart';
import 'package:wisteria/core/security/secure_kv_store.dart';
import 'package:wisteria/core/storage/disk_space_checker.dart';
import 'package:wisteria/core/sync/binary_file_sync_engine.dart';
import 'package:wisteria/core/sync/file_sync_interfaces.dart';
import 'package:wisteria/core/sync/storage_path_builder.dart';
import 'package:wisteria/core/sync/sync_engine.dart';
import 'package:wisteria/core/sync/sync_transport.dart';
import 'package:wisteria/core/sync/workspace_restoration_engine.dart';
import 'package:wisteria/core/workspace/workspace_registry.dart';
import 'package:wisteria/features/security/pin_lock_page.dart';
import 'package:wisteria/main.dart';

class _FakeDiskSpaceChecker extends DiskSpaceChecker {
  final int? freeBytesToReturn;
  _FakeDiskSpaceChecker(this.freeBytesToReturn);

  @override
  Future<int?> getFreeBytes(Directory directory) async => freeBytesToReturn;
}

class _MutableFileAdapter implements FileSyncAdapter {
  final Map<String, Map<String, List<int>>> buckets = {};
  bool failAllDownloads = false;

  @override
  Future<String> uploadObject({
    required String workspaceId,
    required FileTransferDescriptor descriptor,
    required String localAbsolutePath,
  }) async {
    final path = descriptor.storageObjectPath!;
    buckets.putIfAbsent(descriptor.bucket, () => {})[path] =
        await File(localAbsolutePath).readAsBytes();
    return path;
  }

  @override
  Future<({int byteCount, String checksum})> downloadObject({
    required String workspaceId,
    required FileTransferDescriptor descriptor,
    required String destinationAbsolutePath,
  }) async {
    if (failAllDownloads) {
      throw const SocketException('Simulated interrupted download.');
    }
    final path = descriptor.storageObjectPath!;
    final bytes = buckets[descriptor.bucket]?[path];
    if (bytes == null) {
      throw const FileSystemException('Missing remote object.');
    }
    final dest = File(destinationAbsolutePath);
    await dest.parent.create(recursive: true);
    await dest.writeAsBytes(bytes, flush: true);
    return (byteCount: bytes.length, checksum: sha256.convert(bytes).toString());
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

class _ReconcilingServer implements CloudSyncTransport {
  final String wsId;
  int rev = 0;
  final List<RemoteSyncChange> log = [];
  void Function(int fetchCall)? onFetch;
  int _fetchCalls = 0;

  _ReconcilingServer(this.wsId);

  @override
  Future<FetchChangesPage> fetchWorkspaceChanges({
    required String workspaceId,
    required int afterRevision,
    required int afterSeq,
    int limit = 200,
  }) async {
    _fetchCalls++;
    onFetch?.call(_fetchCalls);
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
  }) async => {'status': 'CREATED', 'server_version': 1};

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
  }) async => {'status': 'ARCHIVED', 'server_version': expectedVersion + 1};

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
  }) async => {'status': 'FINALIZED', 'server_version': expectedExamVersion + 1};
}

class _StubCloudAuth implements CloudAuthService {
  final CloudSessionUser user;
  _StubCloudAuth(this.user);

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
  const patId = '22222222-2222-4222-8222-222222222222';
  const examId = '33333333-3333-4333-8333-333333333333';
  const img1Id = '44444444-4444-4444-8444-444444444444';
  const img2Id = '55555555-5555-4555-8555-555555555555';
  const userId = 'user-p7';

  late Directory tempRoot;
  late Directory supportDir;
  late Directory docsDir;

  setUp(() async {
    tempRoot = await Directory.systemTemp.createTemp('wisteria_phase7_');
    supportDir = Directory(p.join(tempRoot.path, 'support'));
    docsDir = Directory(p.join(tempRoot.path, 'docs'));
    await supportDir.create(recursive: true);
    await docsDir.create(recursive: true);
  });

  tearDown(() async {
    try {
      if (await tempRoot.exists()) await tempRoot.delete(recursive: true);
    } catch (_) {}
  });

  void seedBaseExam(List<RemoteSyncChange> log, String nowIso) {
    log.addAll([
      RemoteSyncChange(
        revision: 1,
        seqInRevision: 1,
        entityType: 'patient',
        entityId: patId,
        operation: 'CREATE',
        serverVersion: 1,
        payload: {'id': patId, 'name': 'Synth P7', 'created_at': nowIso, 'updated_at': nowIso},
      ),
      RemoteSyncChange(
        revision: 2,
        seqInRevision: 1,
        entityType: 'examination',
        entityId: examId,
        operation: 'CREATE',
        serverVersion: 1,
        payload: {
          'id': examId,
          'patient_id': patId,
          'examination_type': 'Chest X-Ray',
          'examination_date': nowIso,
          'previous_data_range': '6 Months',
          'status': 'DRAFT',
          'created_at': nowIso,
          'updated_at': nowIso,
        },
      ),
    ]);
  }

  test('Restoration refuses to mark ready when required file download fails, keeps checkpoint', () async {
    final server = _ReconcilingServer(wsId);
    final nowIso = DateTime.now().toUtc().toIso8601String();
    seedBaseExam(server.log, nowIso);
    final bytes = List<int>.filled(128, 7);
    final sha = sha256.convert(bytes).toString();
    final objPath = WisteriaStorageBuckets.buildMediaObjectPath(
      workspaceId: wsId,
      patientId: patId,
      examinationId: examId,
      imageId: img1Id,
      sha256: sha,
      ext: 'png',
    );
    server.log.add(
      RemoteSyncChange(
        revision: 3,
        seqInRevision: 1,
        entityType: 'medical_image',
        entityId: img1Id,
        operation: 'CREATE',
        serverVersion: 1,
        payload: {
          'id': img1Id,
          'examination_id': examId,
          'original_file_name': 'scan.png',
          'file_format': 'png',
          'modality': 'X-Ray',
          'clinical_date': nowIso,
          'checksum': sha,
          'byte_count': bytes.length,
          'storage_object_path': objPath,
          'created_at': nowIso,
          'updated_at': nowIso,
        },
      ),
    );
    server.rev = 3;

    final fileAdapter = _MutableFileAdapter()..failAllDownloads = true;
    final auth = _StubCloudAuth(const CloudSessionUser(id: userId, email: 'p7@test.local'));
    final reg = WorkspaceRegistry(appSupportRoot: supportDir, documentsRoot: docsDir);
    await reg.load();
    final stub = await reg.upsertCloudWorkspace(
      workspaceId: wsId,
      cloudUserId: userId,
      cloudEmail: 'p7@test.local',
      name: 'P7 Clinic',
      onboardingCompleted: true,
      needsRestore: true,
    );

    final restore = WorkspaceRestorationEngine(
      registry: reg,
      cloudAuth: auth,
      transport: server,
      fileAdapter: fileAdapter,
      diskSpaceChecker: _FakeDiskSpaceChecker(5 * 1024 * 1024 * 1024),
      openDatabase: (name) async =>
          WisteriaDatabase(NativeDatabase(File(p.join(docsDir.path, '$name.sqlite')))),
      syncCatalog: (_) async {},
      deviceName: 'Dev-P7',
    );

    // 1. Failing required file MUST keep needsRestore == true and return ok: false.
    final badRes = await restore.restore(workspace: stub);
    expect(badRes.ok, isFalse);
    expect(badRes.failedFiles, 1);
    expect(badRes.message, contains('incomplete'));
    expect(reg.findById(wsId)?.needsRestore, isTrue);

    // 2. Resuming after connectivity returns completes cleanly!
    fileAdapter.failAllDownloads = false;
    fileAdapter.buckets[WisteriaStorageBuckets.medicalMedia] = {objPath: bytes};
    final okRes = await restore.restore(workspace: reg.findById(wsId)!);
    expect(okRes.ok, isTrue);
    expect(okRes.filesDownloaded, 1);
    expect(reg.findById(wsId)?.needsRestore, isFalse);
  });

  test('Restoration aborts safely with actionable error when free disk space is insufficient', () async {
    final server = _ReconcilingServer(wsId);
    final nowIso = DateTime.now().toUtc().toIso8601String();
    seedBaseExam(server.log, nowIso);
    server.rev = 2;

    final fileAdapter = _MutableFileAdapter();
    final auth = _StubCloudAuth(const CloudSessionUser(id: userId, email: 'p7@test.local'));
    final reg = WorkspaceRegistry(appSupportRoot: supportDir, documentsRoot: docsDir);
    await reg.load();
    final stub = await reg.upsertCloudWorkspace(
      workspaceId: wsId,
      cloudUserId: userId,
      cloudEmail: 'p7@test.local',
      name: 'Low Disk Clinic',
      onboardingCompleted: true,
      needsRestore: true,
    );

    final restore = WorkspaceRestorationEngine(
      registry: reg,
      cloudAuth: auth,
      transport: server,
      fileAdapter: fileAdapter,
      diskSpaceChecker: _FakeDiskSpaceChecker(10 * 1024 * 1024), // Only 10 MiB (< 100 MiB margin)
      openDatabase: (name) async =>
          WisteriaDatabase(NativeDatabase(File(p.join(docsDir.path, '$name.sqlite')))),
      syncCatalog: (_) async {},
      deviceName: 'Dev-LowDisk',
    );

    final res = await restore.restore(workspace: stub);
    expect(res.ok, isFalse);
    expect(res.message, contains('Insufficient free disk space'));
    expect(reg.findById(wsId)?.needsRestore, isTrue);
  });

  test('Stage 7 reconciles concurrent records AND downloads newly introduced files', () async {
    final server = _ReconcilingServer(wsId);
    final nowIso = DateTime.now().toUtc().toIso8601String();
    seedBaseExam(server.log, nowIso);
    final bytes = List<int>.filled(64, 9);
    final sha = sha256.convert(bytes).toString();
    final objPath = WisteriaStorageBuckets.buildMediaObjectPath(
      workspaceId: wsId,
      patientId: patId,
      examinationId: examId,
      imageId: img2Id,
      sha256: sha,
      ext: 'png',
    );
    server.rev = 2;

    // Simulate another doctor uploading a new medical image WHILE restoration is running!
    var injected = false;
    server.onFetch = (call) {
      if (call >= 2 && !injected) {
        injected = true;
        server.rev = 3;
        server.log.add(
          RemoteSyncChange(
            revision: 3,
            seqInRevision: 1,
            entityType: 'medical_image',
            entityId: img2Id,
            operation: 'CREATE',
            serverVersion: 1,
            payload: {
              'id': img2Id,
              'examination_id': examId,
              'original_file_name': 'concurrent.png',
              'file_format': 'png',
              'modality': 'X-Ray',
              'clinical_date': nowIso,
              'checksum': sha,
              'byte_count': bytes.length,
              'storage_object_path': objPath,
              'created_at': nowIso,
              'updated_at': nowIso,
            },
          ),
        );
      }
    };

    final fileAdapter = _MutableFileAdapter();
    fileAdapter.buckets[WisteriaStorageBuckets.medicalMedia] = {objPath: bytes};
    final auth = _StubCloudAuth(const CloudSessionUser(id: userId, email: 'p7@test.local'));
    final reg = WorkspaceRegistry(appSupportRoot: supportDir, documentsRoot: docsDir);
    await reg.load();
    final stub = await reg.upsertCloudWorkspace(
      workspaceId: wsId,
      cloudUserId: userId,
      cloudEmail: 'p7@test.local',
      name: 'Concurrent Clinic',
      onboardingCompleted: true,
      needsRestore: true,
    );

    final restore = WorkspaceRestorationEngine(
      registry: reg,
      cloudAuth: auth,
      transport: server,
      fileAdapter: fileAdapter,
      diskSpaceChecker: _FakeDiskSpaceChecker(5 * 1024 * 1024 * 1024),
      openDatabase: (name) async =>
          WisteriaDatabase(NativeDatabase(File(p.join(docsDir.path, '$name.sqlite')))),
      syncCatalog: (_) async {},
      deviceName: 'Dev-Concurrent',
    );

    final res = await restore.restore(workspace: stub);
    expect(res.ok, isTrue);
    expect(res.filesDownloaded, 1); // Downloaded the concurrently committed file!
    expect(reg.findById(wsId)?.needsRestore, isFalse);
  });

  test('Excluded optional category does not block restoration', () async {
    final db = WisteriaDatabase(NativeDatabase.memory());
    final server = _ReconcilingServer(wsId);
    final fileAdapter = _MutableFileAdapter();
    final auth = _StubCloudAuth(const CloudSessionUser(id: userId, email: 'p7@test.local'));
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
    await db.customStatement(
      "INSERT INTO medical_images (id, examination_id, file_path, original_file_name, file_format, modality, clinical_date, cloud_id, workspace_id, created_at, updated_at, local_revision, last_synced_version, sync_status, file_sync_status) "
      "VALUES (?, ?, '', 'x.png', 'png', 'X-Ray', ?, ?, ?, ?, ?, 1, 1, 'SYNCED', 'METADATA_ONLY')",
      [img1Id, examId, nowSec, img1Id, wsId, nowSec, nowSec],
    );

    final engine = SyncEngine(
      db: db,
      transport: server,
      cloudAuth: auth,
      deviceId: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
      deviceName: 'Dev-Excl',
    );
    final files = BinaryFileSyncEngine(
      db: db,
      adapter: fileAdapter,
      storageRoot: supportDir,
      syncEngine: engine,
    );
    await files.savePreferences(
      wsId,
      const FileBackupPreferences(includeMedicalImages: false),
    );
    final sum = await files.syncFiles(wsId: wsId, uploadsEnabled: false);
    expect(sum.excludedFiles, 0); // download queue counts excluded in upload only or skips cleanly
    expect(sum.failedFiles, 0);
    expect(sum.missingFiles, 0);

    await db.close();
  });

  testWidgets('Auto-lock dismisses pushed medical dialogs immediately and shows PinLockPage', (tester) async {
    final store = InMemorySecureKvStore();
    late AppStartupController controller;

    await tester.runAsync(() async {
      final reg = WorkspaceRegistry(appSupportRoot: supportDir, documentsRoot: docsDir);
      await reg.load();
      final pinService = PinSecurityService(store: store);
      controller = AppStartupController(
        registry: reg,
        pinService: pinService,
        secureStore: store,
        cloudAuth: _StubCloudAuth(const CloudSessionUser(id: userId, email: 'p7@test.local')),
        openDatabase: (_) async => WisteriaDatabase(NativeDatabase.memory()),
        syncCatalog: (_) async {},
      );
      await controller.initialize();
      await controller.completeOfflineOnboarding(
        const DoctorOnboardingDraft(doctorName: 'Dr. Lock Test', clinicName: 'Lock Clinic'),
      );
      await controller.completePinSetup(pin: '4321');
    });
    addTearDown(controller.dispose);
    expect(controller.state, AppStartupState.ready);

    await tester.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(WisteriaApp(startupController: controller));
    await tester.pumpAndSettle();

    // Simulate opening a medical modal dialog on top of the active workspace.
    final navContext = tester.element(find.byType(Navigator).first);
    showDialog<void>(
      context: navContext,
      builder: (_) => const AlertDialog(title: Text('Sensitive Patient Record')),
    );
    await tester.pumpAndSettle();
    expect(find.text('Sensitive Patient Record'), findsOneWidget);

    // Trigger lockNow() — dialog MUST be dismissed and PinLockPage shown!
    controller.lockNow();
    await tester.pumpAndSettle();

    expect(find.text('Sensitive Patient Record'), findsNothing);
    expect(find.byType(PinLockPage), findsOneWidget);
  });
}
