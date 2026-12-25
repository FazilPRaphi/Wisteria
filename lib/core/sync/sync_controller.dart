import 'dart:io';

import 'package:flutter/foundation.dart';

import '../cloud/supabase_auth_service.dart';
import '../database/database.dart';
import '../workspace/workspace_registry.dart';
import 'binary_file_sync_engine.dart';
import 'file_sync_interfaces.dart';
import 'supabase_file_sync_adapter.dart';
import 'sync_engine.dart';
import 'sync_transport.dart';

/// UI-facing controller wrapping [SyncEngine] + [BinaryFileSyncEngine] for a
/// single explicit manual **Sync Now** workflow (structured records first,
/// then eligible private Storage binary transfers).
class SyncController extends ChangeNotifier {
  final SyncEngine engine;
  final BinaryFileSyncEngine? fileEngine;
  final WorkspaceRegistry registry;
  final WorkspaceRecord Function() getActiveWorkspace;
  final void Function()? onWorkspaceLinked;

  SyncStatusSnapshot _snapshot = const SyncStatusSnapshot();
  FileSyncCounts _fileCounts = const FileSyncCounts();
  FileBackupPreferences _backupPrefs = const FileBackupPreferences();
  DateTime? _lastFullBackupAt;
  FileTransferSummary? _lastFileSummary;
  SyncProgress _progress = const SyncProgress(
    phase: SyncRunPhase.idle,
    message: 'Idle',
  );
  SyncRunSummary? _lastSummary;
  SyncCancellationToken? _cancelToken;
  bool _isSyncing = false;
  bool _isDisposed = false;

  SyncController({
    required this.engine,
    this.fileEngine,
    required this.registry,
    required this.getActiveWorkspace,
    this.onWorkspaceLinked,
  });

  factory SyncController.forWorkspace({
    required WisteriaDatabase database,
    required CloudAuthService cloudAuth,
    required WorkspaceRegistry registry,
    required WorkspaceRecord Function() getActiveWorkspace,
    Directory? storageRoot,
    CloudSyncTransport? transport,
    FileSyncAdapter? fileAdapter,
    String deviceName = 'Windows Workstation',
    void Function()? onWorkspaceLinked,
  }) {
    final engine = SyncEngine(
      db: database,
      transport: transport ?? const SupabaseCloudSyncTransport(),
      cloudAuth: cloudAuth,
      deviceId: registry.deviceId,
      deviceName: deviceName,
    );
    final files = BinaryFileSyncEngine(
      db: database,
      adapter: fileAdapter ?? const SupabaseFileSyncAdapter(),
      storageRoot: storageRoot,
      syncEngine: engine,
    );
    return SyncController(
      engine: engine,
      fileEngine: files,
      registry: registry,
      getActiveWorkspace: getActiveWorkspace,
      onWorkspaceLinked: onWorkspaceLinked,
    );
  }

  SyncStatusSnapshot get snapshot => _snapshot;
  FileSyncCounts get fileCounts => _fileCounts;
  FileBackupPreferences get backupPrefs => _backupPrefs;
  DateTime? get lastFullBackupAt => _lastFullBackupAt;
  FileTransferSummary? get lastFileSummary => _lastFileSummary;
  SyncProgress get progress => _progress;
  SyncRunSummary? get lastSummary => _lastSummary;
  bool get isSyncing => _isSyncing;

  Future<void> refreshStats() async {
    final ws = getActiveWorkspace();
    await engine.reclassifyBlockedOutboxItems(ws.workspaceId);
    _snapshot = await engine.loadStatus(ws.workspaceId);
    final fe = fileEngine;
    if (fe != null) {
      _backupPrefs = await fe.loadPreferences(ws.workspaceId);
      _fileCounts = await fe.loadCounts(wsId: ws.workspaceId);
      _lastFullBackupAt = await fe.loadLastFullBackupAt(ws.workspaceId);
    }
    _safeNotify();
  }

  Future<void> setBackupPreferences(FileBackupPreferences prefs) async {
    final fe = fileEngine;
    if (fe == null) return;
    final ws = getActiveWorkspace();
    await fe.savePreferences(ws.workspaceId, prefs);
    _backupPrefs = prefs;
    _fileCounts = await fe.loadCounts(wsId: ws.workspaceId);
    _safeNotify();
  }

  Future<SyncRunSummary> syncNow({bool includeFailed = false}) async {
    if (_isSyncing) {
      return _lastSummary ??
          SyncRunSummary(
            startedAt: DateTime.now().toUtc(),
            finishedAt: DateTime.now().toUtc(),
            outcome: SyncRunOutcome.alreadyRunning,
            message: 'Synchronization is already running.',
          );
    }

    _isSyncing = true;
    _cancelToken = SyncCancellationToken();
    _progress = const SyncProgress(
      phase: SyncRunPhase.validating,
      message: 'Starting manual synchronization...',
    );
    _safeNotify();

    try {
      final token = _cancelToken!;
      var summary = await engine.syncNow(
        workspace: getActiveWorkspace(),
        includeFailed: includeFailed,
        cancellationToken: token,
        onProgress: (p) {
          _progress = p;
          _safeNotify();
        },
      );

      // Phase 6: After structured records succeed (and not cancelled/auth error),
      // synchronize eligible binary medical files according to backup preferences.
      final fe = fileEngine;
      if (fe != null &&
          !token.isCancelled &&
          summary.outcome != SyncRunOutcome.authRequired &&
          summary.outcome != SyncRunOutcome.deviceRevoked &&
          summary.outcome != SyncRunOutcome.workspaceMismatch &&
          summary.outcome != SyncRunOutcome.failed) {
        final ws = getActiveWorkspace();
        final fileRes = await fe.syncFiles(
          wsId: ws.workspaceId,
          cancel: token,
          onProgress: (msg, done, total, bytes) {
            _progress = SyncProgress(
              phase: SyncRunPhase.uploading,
              message: msg,
              processedItems: done,
              totalItems: total,
              uploadedCount: summary.uploadedCount,
              downloadedCount: summary.downloadedCount,
              conflictCount: summary.conflictCount,
              failedCount: summary.failedCount,
            );
            _safeNotify();
          },
        );
        _lastFileSummary = fileRes;

        final fileNote =
            ' Files: +${fileRes.uploadedFiles} up, +${fileRes.downloadedFiles} down'
            '${fileRes.failedFiles > 0 ? ", ${fileRes.failedFiles} failed" : ""}'
            '${fileRes.missingFiles > 0 ? ", ${fileRes.missingFiles} missing" : ""}'
            '${fileRes.blockedFiles > 0 ? ", ${fileRes.blockedFiles} blocked" : ""}'
            '${fileRes.excludedFiles > 0 ? ", ${fileRes.excludedFiles} excluded" : ""}.';
        summary = SyncRunSummary(
          startedAt: summary.startedAt,
          finishedAt: DateTime.now().toUtc(),
          outcome: fileRes.cancelled
              ? SyncRunOutcome.cancelled
              : (fileRes.failedFiles > 0 &&
                        summary.outcome == SyncRunOutcome.success
                    ? SyncRunOutcome.partialWithErrors
                    : summary.outcome),
          uploadedCount: summary.uploadedCount,
          downloadedCount: summary.downloadedCount,
          conflictCount: summary.conflictCount,
          failedCount: summary.failedCount,
          blockedIntegrityCount: summary.blockedIntegrityCount,
          message: '${summary.message}$fileNote',
        );
      }

      _lastSummary = summary;
      _progress = SyncProgress(
        phase: summary.outcome == SyncRunOutcome.cancelled
            ? SyncRunPhase.cancelled
            : (summary.outcome == SyncRunOutcome.failed ||
                      summary.outcome == SyncRunOutcome.authRequired ||
                      summary.outcome == SyncRunOutcome.deviceRevoked ||
                      summary.outcome == SyncRunOutcome.workspaceMismatch
                  ? SyncRunPhase.failed
                  : SyncRunPhase.completed),
        message: summary.message,
        uploadedCount: summary.uploadedCount,
        downloadedCount: summary.downloadedCount,
        conflictCount: summary.conflictCount,
        failedCount: summary.failedCount,
      );
      await refreshStats();
      return summary;
    } finally {
      _isSyncing = false;
      _cancelToken = null;
      _safeNotify();
    }
  }

  void cancelSync() {
    _cancelToken?.cancel();
  }

  /// Explicitly links the active offline workspace to the signed-in cloud
  /// account without transferring clinical data until **Sync Now**.
  Future<int> linkOfflineWorkspaceToCloud({
    required CloudSessionUser user,
  }) async {
    final active = getActiveWorkspace();
    if (active.isCloudLinked) return 0;

    final createRes = await engine.cloudAuth.createCloudWorkspace(
      workspaceId: active.workspaceId,
      name: active.name,
      deviceId: registry.deviceId,
      deviceName: engine.deviceName,
      appVersion: '1.0.0',
    );
    if (!createRes.ok) {
      throw StateError(
        createRes.message ?? 'Could not create linked cloud workspace.',
      );
    }

    await engine.cloudAuth.registerDevice(
      workspaceId: active.workspaceId,
      deviceId: registry.deviceId,
      deviceName: engine.deviceName,
      appVersion: '1.0.0',
    );

    final enqueued = await engine.prepareOfflineWorkspaceForLinking(
      localWorkspaceId: active.workspaceId,
      cloudWorkspaceId: active.workspaceId,
      cloudUserId: user.id,
      name: active.name,
    );

    await registry.upsertCloudWorkspace(
      workspaceId: active.workspaceId,
      cloudUserId: user.id,
      cloudEmail: user.email,
      name: active.name,
      onboardingCompleted: true,
      needsRestore: false,
    );

    onWorkspaceLinked?.call();
    await refreshStats();
    return enqueued;
  }

  void _safeNotify() {
    if (!_isDisposed) notifyListeners();
  }

  @override
  void dispose() {
    _isDisposed = true;
    _cancelToken?.cancel();
    super.dispose();
  }
}
