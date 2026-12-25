import 'dart:convert';
import 'dart:io';

import '../cloud/supabase_auth_service.dart';
import '../database/database.dart';
import '../database/sync/sync_outbox_service.dart';
import '../services/model_registry_service.dart';
import '../storage/disk_space_checker.dart';
import '../workspace/workspace_registry.dart';
import 'binary_file_sync_engine.dart';
import 'file_sync_interfaces.dart';
import 'sync_engine.dart';
import 'sync_entity_mapper.dart';
import 'sync_transport.dart';

class RestorationResult {
  final bool ok;
  final bool cancelled;
  final int structuredRecordsRestored;
  final int filesDownloaded;
  final int excludedFiles;
  final int unavailableFiles;
  final int failedFiles;
  final int bytesTransferred;
  final String message;
  final List<String> diagnostics;

  const RestorationResult({
    required this.ok,
    this.cancelled = false,
    this.structuredRecordsRestored = 0,
    this.filesDownloaded = 0,
    this.excludedFiles = 0,
    this.unavailableFiles = 0,
    this.failedFiles = 0,
    this.bytesTransferred = 0,
    required this.message,
    this.diagnostics = const [],
  });
}

/// Complete, checkpointed 7-stage cloud workspace restoration engine.
///
/// Guarantees:
/// - Writes into an isolated local SQLite DB & storage root for the workspace.
/// - Never overwrites an unrelated workspace or copies another device's PIN.
/// - Validates Windows free disk space before downloading medical files.
/// - Persists checkpoints (`restore_checkpoint.<wsId>`) so interrupted or
///   cancelled restorations resume cleanly across app restarts.
/// - Reconciles any changes committed while restoration was running, INCLUDING
///   newly introduced file dependencies.
/// - Marks `needsRestore = false` ONLY after SQLite integrity, foreign-key
///   verification, and all enabled/required file verifications succeed.
class WorkspaceRestorationEngine {
  final WorkspaceRegistry registry;
  final CloudAuthService cloudAuth;
  final CloudSyncTransport transport;
  final FileSyncAdapter fileAdapter;
  final Future<WisteriaDatabase> Function(String dbName) openDatabase;
  final Future<void> Function(WisteriaDatabase db) syncCatalog;
  final DiskSpaceChecker diskSpaceChecker;
  final String deviceName;

  WorkspaceRestorationEngine({
    required this.registry,
    required this.cloudAuth,
    required this.transport,
    required this.fileAdapter,
    required this.openDatabase,
    Future<void> Function(WisteriaDatabase db)? syncCatalog,
    DiskSpaceChecker? diskSpaceChecker,
    String? deviceName,
  }) : syncCatalog =
           syncCatalog ??
           ((db) => ModelRegistryService(db).synchronizeCatalog()),
       diskSpaceChecker = diskSpaceChecker ?? const WindowsDiskSpaceChecker(),
       deviceName =
           deviceName ??
           (Platform.localHostname.trim().isEmpty
               ? 'Windows Workstation'
               : Platform.localHostname.trim());

  static String _checkpointKey(String wsId) => 'restore_checkpoint.$wsId';

  Future<RestorationResult> restore({
    required WorkspaceRecord workspace,
    SyncCancellationToken? cancel,
    void Function(WorkspaceRestoreProgress progress)? onProgress,
  }) async {
    final token = cancel ?? SyncCancellationToken();
    final wsId = workspace.workspaceId;
    var structuredRestored = 0;
    var filesDown = 0;
    var excludedFiles = 0;
    var unavailableFiles = 0;
    var failedFiles = 0;
    var totalBytes = 0;
    final diagnostics = <String>[];

    void emit(WorkspaceRestoreStage stage, String msg, {int totalFiles = 0}) {
      onProgress?.call(
        WorkspaceRestoreProgress(
          stage: stage,
          message: msg,
          structuredRecordsRestored: structuredRestored,
          filesDownloaded: filesDown,
          totalFiles: totalFiles,
          bytesTransferred: totalBytes,
          failedFiles: failedFiles,
          unavailableFiles: unavailableFiles,
        ),
      );
    }

    // ── Stage 1: Authenticate & register new device ──
    emit(
      WorkspaceRestoreStage.connecting,
      'Verifying cloud session, ownership, and registering this device...',
    );

    final user = cloudAuth.currentUser;
    if (user == null || user.isSessionExpired) {
      return const RestorationResult(
        ok: false,
        message: 'Sign in with the owning cloud account to restore this workspace.',
      );
    }
    if (workspace.cloudUserId != null && workspace.cloudUserId != user.id) {
      return const RestorationResult(
        ok: false,
        message: 'Signed-in account does not own this workspace.',
      );
    }

    final registered = await cloudAuth.registerDevice(
      workspaceId: wsId,
      deviceId: registry.deviceId,
      deviceName: deviceName,
      appVersion: '1.0.0',
    );
    if (!registered) {
      return const RestorationResult(
        ok: false,
        message: 'Could not register this workstation for restoration.',
      );
    }

    if (token.isCancelled) {
      return const RestorationResult(
        ok: false,
        cancelled: true,
        message: 'Restoration cancelled before downloading data.',
      );
    }

    final storageRoot = await registry.resolveStorageBaseDirectory(workspace);
    final db = await openDatabase(workspace.dbName);
    final outbox = SyncOutboxService(db);

    try {
      await syncCatalog(db);

      // Ensure local workspace metadata row exists inside isolated staging DB.
      final nowSec = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
      await db.customStatement('UPDATE local_workspaces SET is_active = 0');
      await db.customStatement(
        'INSERT OR REPLACE INTO local_workspaces '
        '(id, name, mode, cloud_workspace_id, cloud_user_id, is_active, created_at, updated_at) '
        "VALUES (?, ?, 'CLOUD', ?, ?, 1, ?, ?)",
        [wsId, workspace.name, wsId, user.id, nowSec, nowSec],
      );

      // Load previous checkpoint if resuming after interruption.
      final prevCheckpointRaw = await outbox.getMetadata(_checkpointKey(wsId));
      if (prevCheckpointRaw != null && prevCheckpointRaw.isNotEmpty) {
        try {
          final cp = jsonDecode(prevCheckpointRaw) as Map<String, dynamic>;
          structuredRestored = (cp['structuredRestored'] as num?)?.toInt() ?? 0;
        } catch (_) {}
      }

      // ── Stages 2–5: Download structured records with bundle-safe cursor ──
      emit(
        WorkspaceRestoreStage.doctorProfile,
        'Downloading structured clinical records...',
      );

      final syncEngine = SyncEngine(
        db: db,
        transport: transport,
        cloudAuth: cloudAuth,
        deviceId: registry.deviceId,
        deviceName: deviceName,
      );

      final pullSummary = await syncEngine.syncNow(
        workspace: workspace,
        cancellationToken: token,
        onProgress: (p) {
          final stage = _stageForMessage(p.message);
          emit(
            stage,
            'Restoring structured records (${structuredRestored + p.downloadedCount} applied)...',
          );
        },
      );
      structuredRestored += pullSummary.downloadedCount;

      await outbox.setMetadata(
        _checkpointKey(wsId),
        jsonEncode({
          'stage': 'structured_done',
          'structuredRestored': structuredRestored,
          'updatedAt': DateTime.now().toUtc().toIso8601String(),
        }),
        workspaceId: wsId,
      );

      if (pullSummary.outcome == SyncRunOutcome.cancelled || token.isCancelled) {
        return RestorationResult(
          ok: false,
          cancelled: true,
          structuredRecordsRestored: structuredRestored,
          message:
              'Restoration paused. Progress checkpoint saved — resume anytime.',
        );
      }

      if (pullSummary.outcome == SyncRunOutcome.failed ||
          pullSummary.outcome == SyncRunOutcome.authRequired ||
          pullSummary.outcome == SyncRunOutcome.deviceRevoked ||
          pullSummary.outcome == SyncRunOutcome.workspaceMismatch) {
        return RestorationResult(
          ok: false,
          structuredRecordsRestored: structuredRestored,
          message: pullSummary.message,
        );
      }

      // ── Stage 6: Disk-space check + download available verified medical files ──
      final fileEngine = BinaryFileSyncEngine(
        db: db,
        adapter: fileAdapter,
        storageRoot: storageRoot,
        syncEngine: syncEngine,
      );

      final estimatedBytes = await _estimatePendingDownloadBytes(db);
      final spaceCheck = await diskSpaceChecker.check(
        directory: storageRoot,
        requiredBytes: estimatedBytes,
      );
      if (!spaceCheck.hasEnoughSpace) {
        return RestorationResult(
          ok: false,
          structuredRecordsRestored: structuredRestored,
          message: spaceCheck.formatActionableError(),
          diagnostics: [spaceCheck.formatActionableError()],
        );
      }

      final preCounts = await fileEngine.loadCounts(wsId: wsId);
      emit(
        WorkspaceRestoreStage.medicalFiles,
        'Restoring available medical files...',
        totalFiles: preCounts.pendingDownloads,
      );

      final fileSummary = await fileEngine.syncFiles(
        wsId: wsId,
        cancel: token,
        uploadsEnabled: false,
        downloadsEnabled: true,
        onProgress: (msg, done, total, bytes) {
          filesDown = done;
          totalBytes = bytes;
          emit(
            WorkspaceRestoreStage.medicalFiles,
            msg,
            totalFiles: total,
          );
        },
      );

      filesDown = fileSummary.downloadedFiles;
      excludedFiles = fileSummary.excludedFiles;
      unavailableFiles = fileSummary.missingFiles;
      failedFiles = fileSummary.failedFiles;
      totalBytes = fileSummary.bytesDownloaded;
      diagnostics.addAll(fileSummary.diagnostics);

      if (fileSummary.cancelled || token.isCancelled) {
        return RestorationResult(
          ok: false,
          cancelled: true,
          structuredRecordsRestored: structuredRestored,
          filesDownloaded: filesDown,
          excludedFiles: excludedFiles,
          unavailableFiles: unavailableFiles,
          failedFiles: failedFiles,
          bytesTransferred: totalBytes,
          message: 'Restoration paused during file download. Resume to continue.',
          diagnostics: diagnostics,
        );
      }

      // ── Stage 7: Reconcile concurrent cloud edits (including newly added files) + strict verification ──
      emit(
        WorkspaceRestoreStage.databaseVerification,
        'Reconciling concurrent changes and verifying local database integrity...',
      );

      final reconcile = await syncEngine.syncNow(
        workspace: workspace,
        cancellationToken: token,
      );
      structuredRestored += reconcile.downloadedCount;

      if (reconcile.downloadedCount > 0 && !token.isCancelled) {
        // Re-run file downloads to capture any binary files introduced by
        // records committed while restoration was running.
        final extraFiles = await fileEngine.syncFiles(
          wsId: wsId,
          cancel: token,
          uploadsEnabled: false,
          downloadsEnabled: true,
        );
        filesDown += extraFiles.downloadedFiles;
        excludedFiles = extraFiles.excludedFiles;
        unavailableFiles += extraFiles.missingFiles;
        failedFiles += extraFiles.failedFiles;
        totalBytes += extraFiles.bytesDownloaded;
        diagnostics.addAll(extraFiles.diagnostics);
      }

      final integrityRow = await db
          .customSelect('PRAGMA integrity_check')
          .getSingle();
      final integrityOk =
          integrityRow.read<String>('integrity_check').toLowerCase() == 'ok';
      final fkViolations = await db.customSelect('PRAGMA foreign_key_check').get();

      if (!integrityOk || fkViolations.isNotEmpty) {
        return RestorationResult(
          ok: false,
          structuredRecordsRestored: structuredRestored,
          filesDownloaded: filesDown,
          excludedFiles: excludedFiles,
          unavailableFiles: unavailableFiles,
          failedFiles: failedFiles,
          bytesTransferred: totalBytes,
          message:
              'Database verification failed (${fkViolations.length} FK violation(s)). '
              'Workspace remains paused so incomplete data cannot open. '
              'Review diagnostics or resume restoration after repairing.',
          diagnostics: diagnostics,
        );
      }

      // Verify NO required/enabled files remain missing, corrupt, or failed.
      // Intentionally excluded optional categories do NOT block restoration.
      final prefs = await fileEngine.loadPreferences(wsId);
      final brokenRequired = await _countUnverifiedEnabledFiles(db, prefs);
      if (brokenRequired > 0 || failedFiles > 0 || unavailableFiles > 0) {
        return RestorationResult(
          ok: false,
          structuredRecordsRestored: structuredRestored,
          filesDownloaded: filesDown,
          excludedFiles: excludedFiles,
          unavailableFiles: unavailableFiles,
          failedFiles: failedFiles,
          bytesTransferred: totalBytes,
          message:
              'Restoration incomplete: $brokenRequired enabled file(s) are missing, '
              'corrupt, or failed verification ($unavailableFiles unavailable, '
              '$failedFiles failed). Check your connection and select Resume / Retry '
              'Restoration. Intentionally excluded optional files ($excludedFiles) '
              'do not block completion.',
          diagnostics: diagnostics,
        );
      }

      // Clear checkpoint and mark workspace READY locally (PIN stays device-specific!).
      await db.customStatement(
        'DELETE FROM sync_metadata WHERE key = ?',
        [_checkpointKey(wsId)],
      );
      await registry.upsertCloudWorkspace(
        workspaceId: wsId,
        cloudUserId: user.id,
        cloudEmail: user.email,
        name: workspace.name,
        onboardingCompleted: true,
        needsRestore: false,
      );

      final excludedNote = excludedFiles > 0
          ? ' ($excludedFiles optional file(s) excluded by backup preferences.)'
          : '';
      return RestorationResult(
        ok: true,
        structuredRecordsRestored: structuredRestored,
        filesDownloaded: filesDown,
        excludedFiles: excludedFiles,
        unavailableFiles: unavailableFiles,
        failedFiles: failedFiles,
        bytesTransferred: totalBytes,
        message:
            'Workspace restored: $structuredRestored record(s), $filesDown file(s) verified.$excludedNote',
        diagnostics: diagnostics,
      );
    } finally {
      await db.close();
    }
  }

  Future<int> _estimatePendingDownloadBytes(WisteriaDatabase db) async {
    var total = 0;
    for (final (table, byteCol, statusCol, pathCol) in const [
      ('doctor_profiles', 'document_byte_count', 'document_file_sync_status', 'document_path'),
      ('medical_documents', 'byte_count', 'file_sync_status', 'file_path'),
      ('medical_images', 'byte_count', 'file_sync_status', 'file_path'),
      ('final_reports', 'byte_count', 'file_sync_status', 'file_path'),
    ]) {
      final rows = await db
          .customSelect(
            "SELECT COALESCE(SUM($byteCol), 0) AS b FROM $table "
            "WHERE ($pathCol IS NULL OR $pathCol = '') AND upper($statusCol) <> 'SYNCED'",
          )
          .get();
      total += rows.first.read<int>('b');
    }
    return total;
  }

  Future<int> _countUnverifiedEnabledFiles(
    WisteriaDatabase db,
    FileBackupPreferences prefs,
  ) async {
    var count = 0;
    final checks = <(String, String, FileBackupCategory)>[
      ('doctor_profiles', 'document_file_sync_status', FileBackupCategory.doctorAssets),
      ('medical_documents', 'file_sync_status', FileBackupCategory.medicalDocuments),
      ('medical_images', 'file_sync_status', FileBackupCategory.medicalImages),
      ('final_reports', 'file_sync_status', FileBackupCategory.finalReports),
    ];
    for (final (table, statusCol, cat) in checks) {
      if (!prefs.includes(cat)) continue;
      final row = await db
          .customSelect(
            "SELECT COUNT(*) AS c FROM $table "
            "WHERE upper($statusCol) IN ('FAILED', 'MISSING', 'DOWNLOADING', 'UPLOADING')",
          )
          .getSingle();
      count += row.read<int>('c');
    }
    return count;
  }

  WorkspaceRestoreStage _stageForMessage(String msg) {
    final lower = msg.toLowerCase();
    if (lower.contains(SyncEntityMapper.tableByEntityType['doctor_profile'] ?? 'doctor')) {
      return WorkspaceRestoreStage.doctorProfile;
    }
    if (lower.contains('patient')) return WorkspaceRestoreStage.patients;
    if (lower.contains('history') || lower.contains('document')) {
      return WorkspaceRestoreStage.medicalHistory;
    }
    return WorkspaceRestoreStage.examinationsAndFindings;
  }
}
