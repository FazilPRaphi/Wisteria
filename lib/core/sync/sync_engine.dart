import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../cloud/supabase_auth_service.dart';
import '../database/database.dart';
import '../database/sync/sync_outbox_service.dart';
import '../workspace/workspace_registry.dart';
import 'file_sync_interfaces.dart';
import 'sync_entity_mapper.dart';
import 'sync_transport.dart';

enum SyncRunPhase {
  idle,
  validating,
  uploading,
  downloading,
  completed,
  cancelled,
  failed,
}

enum SyncRunOutcome {
  success,
  partialWithConflicts,
  partialWithErrors,
  cancelled,
  failed,
  authRequired,
  deviceRevoked,
  workspaceMismatch,
  alreadyRunning,
}

class SyncCancellationToken {
  bool _cancelled = false;
  bool get isCancelled => _cancelled;
  void cancel() => _cancelled = true;
}

class SyncProgress {
  final SyncRunPhase phase;
  final String message;
  final int processedItems;
  final int totalItems;
  final int uploadedCount;
  final int downloadedCount;
  final int conflictCount;
  final int failedCount;

  const SyncProgress({
    required this.phase,
    required this.message,
    this.processedItems = 0,
    this.totalItems = 0,
    this.uploadedCount = 0,
    this.downloadedCount = 0,
    this.conflictCount = 0,
    this.failedCount = 0,
  });
}

class SyncRunSummary {
  final DateTime startedAt;
  final DateTime finishedAt;
  final SyncRunOutcome outcome;
  final int uploadedCount;
  final int downloadedCount;
  final int conflictCount;
  final int failedCount;
  final int blockedIntegrityCount;
  final String message;

  const SyncRunSummary({
    required this.startedAt,
    required this.finishedAt,
    required this.outcome,
    this.uploadedCount = 0,
    this.downloadedCount = 0,
    this.conflictCount = 0,
    this.failedCount = 0,
    this.blockedIntegrityCount = 0,
    required this.message,
  });

  bool get isSuccess => outcome == SyncRunOutcome.success;

  Map<String, dynamic> toJson() => {
    'startedAt': startedAt.toIso8601String(),
    'finishedAt': finishedAt.toIso8601String(),
    'outcome': outcome.name,
    'uploadedCount': uploadedCount,
    'downloadedCount': downloadedCount,
    'conflictCount': conflictCount,
    'failedCount': failedCount,
    'blockedIntegrityCount': blockedIntegrityCount,
    'message': message,
  };

  factory SyncRunSummary.fromJson(Map<String, dynamic> json) {
    final outcomeName = (json['outcome'] as String?) ?? 'failed';
    final outcome = SyncRunOutcome.values.firstWhere(
      (v) => v.name == outcomeName,
      orElse: () => SyncRunOutcome.failed,
    );
    return SyncRunSummary(
      startedAt:
          DateTime.tryParse(json['startedAt'] as String? ?? '') ??
          DateTime.now().toUtc(),
      finishedAt:
          DateTime.tryParse(json['finishedAt'] as String? ?? '') ??
          DateTime.now().toUtc(),
      outcome: outcome,
      uploadedCount: (json['uploadedCount'] as num?)?.toInt() ?? 0,
      downloadedCount: (json['downloadedCount'] as num?)?.toInt() ?? 0,
      conflictCount: (json['conflictCount'] as num?)?.toInt() ?? 0,
      failedCount: (json['failedCount'] as num?)?.toInt() ?? 0,
      blockedIntegrityCount:
          (json['blockedIntegrityCount'] as num?)?.toInt() ?? 0,
      message: (json['message'] as String?) ?? '',
    );
  }
}

enum SyncFailureCategory {
  blockedIntegrity,
  permanentValidation,
  transient,
}

class SyncStatusSnapshot {
  final int pendingCount;
  final int failedCount;
  final int blockedOutboxCount;
  final int retryableFailedCount;
  final int openConflictCount;
  final int metadataOnlyFileCount;
  final int localOnlyFileCount;
  final int unresolvedIntegrityCount;
  final int cursorRevision;
  final int cursorSeq;
  final DateTime? lastSyncAt;
  final List<SyncRunSummary> history;

  const SyncStatusSnapshot({
    this.pendingCount = 0,
    this.failedCount = 0,
    this.blockedOutboxCount = 0,
    this.retryableFailedCount = 0,
    this.openConflictCount = 0,
    this.metadataOnlyFileCount = 0,
    this.localOnlyFileCount = 0,
    this.unresolvedIntegrityCount = 0,
    this.cursorRevision = 0,
    this.cursorSeq = 0,
    this.lastSyncAt,
    this.history = const [],
  });
}

/// Manual, offline-first two-way synchronization engine for structured clinical
/// records.
///
/// Guarantees:
/// - Runs strictly on explicit user action (zero timers, zero Realtime).
/// - Uses persistent `sync_items.id` UUIDs as idempotency keys across retries.
/// - Preserves newer local edits made while an older revision is in flight.
/// - Holds back trailing split revisions across paginated downloads so atomic
///   finalized-examination bundles are applied in a single SQLite transaction.
/// - Never emits outbound echo mutations while applying downloaded records.
/// - Never silently overwrites conflicting clinical data or finalized exams.
class SyncEngine {
  static const _uuid = Uuid();
  static const int _maxTransientRetries = 2;
  static const int _pageSize = 200;
  static const int _maxHistoryEntries = 20;

  /// Workspace-scoped mutex preventing overlapping sync runs across the app.
  static final Set<String> _activeWorkspaceLocks = <String>{};

  final WisteriaDatabase db;
  final CloudSyncTransport transport;
  final CloudAuthService cloudAuth;
  final String deviceId;
  final String deviceName;
  final SyncOutboxService _outbox;

  SyncEngine({
    required this.db,
    required this.transport,
    required this.cloudAuth,
    required this.deviceId,
    required this.deviceName,
  }) : _outbox = SyncOutboxService(db);

  static String _cursorRevKey(String wsId) => 'sync_cursor_rev.$wsId';
  static String _cursorSeqKey(String wsId) => 'sync_cursor_seq.$wsId';
  static String _lastSyncAtKey(String wsId) => 'sync_last_at.$wsId';
  static String _historyKey(String wsId) => 'sync_history.$wsId';

  static bool isSyncRunningFor(String workspaceId) =>
      _activeWorkspaceLocks.contains(workspaceId);

  /// Classifies a failed/blocked outbox item so `Retry Failed` never retries
  /// quarantined integrity records or permanent validation failures.
  static SyncFailureCategory classifyFailure(SyncItem item) {
    if (item.syncStatus == SyncState.blocked) {
      return SyncFailureCategory.blockedIntegrity;
    }
    final err = (item.lastError ?? '').toLowerCase();
    if (err.contains('blocked due to unresolved') ||
        err.contains('blocked transitively') ||
        err.contains('quarantined') ||
        err.contains('parent patient is missing')) {
      return SyncFailureCategory.blockedIntegrity;
    }
    if (err.contains('foreign key constraint') ||
        err.contains('violates check constraint') ||
        err.contains('not_found') ||
        err.contains('unsupported entity_type') ||
        err.contains('finalize_examination_bundle') ||
        err.contains('immutable') ||
        err.contains('22023') ||
        err.contains('23503') ||
        err.contains('23505')) {
      return SyncFailureCategory.permanentValidation;
    }
    return SyncFailureCategory.transient;
  }

  static bool isRetryEligible(SyncItem item) =>
      item.syncStatus == SyncState.failed &&
      classifyFailure(item) == SyncFailureCategory.transient;

  /// Returns a concise, credential-free error description without clinical text.
  static String sanitizeErrorMessage(String? raw) {
    if (raw == null || raw.trim().isEmpty) {
      return 'No error details recorded.';
    }
    final lower = raw.toLowerCase();
    if (lower.contains('examinations_workspace_id_patient_id_fkey')) {
      return 'Parent patient does not exist on the server (orphaned examination).';
    }
    if (lower.contains('medical_images_workspace_id_examination_id_fkey')) {
      return 'Parent examination does not exist on the server.';
    }
    if (lower.contains('model_runs_workspace_id_examination_id_fkey')) {
      return 'Parent examination does not exist on the server.';
    }
    if (lower.contains('model_run_results_workspace_id_model_run_id_fkey')) {
      return 'Parent model run does not exist on the server.';
    }
    if (lower.contains('model_findings_workspace_id_model_run_result_id_fkey')) {
      return 'Parent model run result does not exist on the server.';
    }
    if (lower.contains('foreign key constraint')) {
      return 'Referenced parent record is missing on the server (foreign-key violation).';
    }
    if (lower.contains('not_found')) {
      return 'Target record was not found on the server.';
    }
    return raw.trim();
  }

  Future<SyncStatusSnapshot> loadStatus(String workspaceId) async {
    final pendingRows = await (db.select(db.syncItems)
          ..where(
            (s) =>
                s.syncStatus.equals(SyncState.pending) &
                (s.workspaceId.equals(workspaceId) | s.workspaceId.isNull()),
          ))
        .get();
    final failedRows = await (db.select(db.syncItems)
          ..where(
            (s) =>
                s.syncStatus.equals(SyncState.failed) &
                (s.workspaceId.equals(workspaceId) | s.workspaceId.isNull()),
          ))
        .get();
    final blockedRows = await (db.select(db.syncItems)
          ..where(
            (s) =>
                s.syncStatus.equals(SyncState.blocked) &
                (s.workspaceId.equals(workspaceId) | s.workspaceId.isNull()),
          ))
        .get();
    final retryableFailed = failedRows.where(isRetryEligible).length;
    final conflicts = await (db.select(db.syncConflicts)
          ..where(
            (c) =>
                (c.status.equals('OPEN') |
                    c.status.equals('FINALIZATION_CONFLICT')) &
                (c.workspaceId.equals(workspaceId) | c.workspaceId.isNull()),
          ))
        .get();
    final integrity = await (db.select(db.integrityIssues)
          ..where(
            (i) =>
                i.resolutionStatus.equals('UNRESOLVED') |
                i.resolutionStatus.equals('QUARANTINED'),
          ))
        .get();

    final metaFiles = await _countFileStatus(FileTransferStatus.metadataOnly);
    final localFiles = await _countFileStatus(FileTransferStatus.localOnly);

    final rev = int.tryParse(await _outbox.getMetadata(_cursorRevKey(workspaceId)) ?? '') ?? 0;
    final seq = int.tryParse(await _outbox.getMetadata(_cursorSeqKey(workspaceId)) ?? '') ?? 0;
    final lastAtRaw = await _outbox.getMetadata(_lastSyncAtKey(workspaceId));
    final historyRaw = await _outbox.getMetadata(_historyKey(workspaceId));

    List<SyncRunSummary> history = const [];
    if (historyRaw != null && historyRaw.isNotEmpty) {
      try {
        final decoded = jsonDecode(historyRaw) as List<dynamic>;
        history = decoded
            .map((e) => SyncRunSummary.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList();
      } catch (_) {}
    }

    return SyncStatusSnapshot(
      pendingCount: pendingRows.length,
      failedCount: failedRows.length,
      blockedOutboxCount: blockedRows.length,
      retryableFailedCount: retryableFailed,
      openConflictCount: conflicts.length,
      metadataOnlyFileCount: metaFiles,
      localOnlyFileCount: localFiles,
      unresolvedIntegrityCount: integrity.length,
      cursorRevision: rev,
      cursorSeq: seq,
      lastSyncAt: lastAtRaw == null ? null : DateTime.tryParse(lastAtRaw),
      history: history,
    );
  }

  Future<int> _countFileStatus(String status) async {
    var total = 0;
    for (final q in [
      ('doctor_profiles', 'document_file_sync_status'),
      ('medical_documents', 'file_sync_status'),
      ('medical_images', 'file_sync_status'),
      ('final_reports', 'file_sync_status'),
    ]) {
      try {
        final row = await db
            .customSelect(
              'SELECT COUNT(*) AS c FROM ${q.$1} WHERE ${q.$2} = ?',
              variables: [Variable.withString(status)],
            )
            .getSingle();
        total += row.read<int>('c');
      } catch (_) {}
    }
    return total;
  }

  /// Prepares an existing offline workspace to be linked to an authenticated
  /// cloud workspace **without** copying, deleting, or immediately uploading
  /// any clinical records.
  Future<int> prepareOfflineWorkspaceForLinking({
    required String localWorkspaceId,
    required String cloudWorkspaceId,
    required String cloudUserId,
    required String name,
  }) async {
    var enqueuedCount = 0;
    await db.transaction(() async {
      final now = DateTime.now().toUtc();
      final nowSec = now.millisecondsSinceEpoch ~/ 1000;

      final existing = await (db.select(db.localWorkspaces)
            ..where((w) => w.id.equals(localWorkspaceId)))
          .getSingleOrNull();
      await db.customStatement('UPDATE local_workspaces SET is_active = 0');
      if (existing == null) {
        await db.into(db.localWorkspaces).insert(
          LocalWorkspacesCompanion.insert(
            id: localWorkspaceId,
            name: Value(name),
            mode: const Value('CLOUD'),
            cloudWorkspaceId: Value(cloudWorkspaceId),
            cloudUserId: Value(cloudUserId),
            isActive: const Value(true),
            createdAt: Value(now),
            updatedAt: Value(now),
          ),
        );
      } else {
        await (db.update(db.localWorkspaces)
              ..where((w) => w.id.equals(localWorkspaceId)))
            .write(
          LocalWorkspacesCompanion(
            name: Value(name),
            mode: const Value('CLOUD'),
            cloudWorkspaceId: Value(cloudWorkspaceId),
            cloudUserId: Value(cloudUserId),
            isActive: const Value(true),
            updatedAt: Value(now),
          ),
        );
      }

      // Re-parent any existing pending outbox entries to this workspace ID.
      await db.customStatement(
        "UPDATE sync_items SET workspace_id = ? WHERE sync_status IN ('PENDING', 'FAILED') AND (workspace_id IS NULL OR workspace_id <> ?)",
        [localWorkspaceId, localWorkspaceId],
      );

      // Enqueue every eligible unsynced clinical record in dependency order.
      for (final entityType in SyncEntityMapper.entityDependencyOrder) {
        final table = SyncEntityMapper.tableByEntityType[entityType];
        if (table == null) continue;
        final rows = await db
            .customSelect('SELECT id, cloud_id, local_revision, last_synced_version, archived_at, deleted_at FROM $table')
            .get();

        for (final row in rows) {
          final localId = row.read<String>('id');
          final lastSyncedVer = row.readNullable<int>('last_synced_version');
          if (lastSyncedVer != null) continue; // Already acknowledged.

          final existingCloudId = row.readNullable<String>('cloud_id');
          final cloudId = (existingCloudId != null && existingCloudId.isNotEmpty)
              ? existingCloudId
              : await _outbox.getOrCreateCloudId(
                  entityType: entityType,
                  localId: localId,
                  workspaceId: localWorkspaceId,
                );

          await db.customStatement(
            'UPDATE $table SET cloud_id = ?, workspace_id = ?, updated_at = COALESCE(updated_at, ?) WHERE id = ?',
            [cloudId, localWorkspaceId, nowSec, localId],
          );

          final op = row.readNullable<int>('deleted_at') != null
              ? SyncOperation.delete
              : (row.readNullable<int>('archived_at') != null
                    ? SyncOperation.archive
                    : SyncOperation.upsert);

          await _outbox.enqueueMutation(
            entityType: entityType,
            entityId: localId,
            cloudId: cloudId,
            workspaceId: localWorkspaceId,
            operation: op,
            localRevision: row.read<int>('local_revision'),
            baseCloudVersion: lastSyncedVer,
          );
          enqueuedCount++;
        }
      }
    });
    return enqueuedCount;
  }

  /// Executes one explicit manual two-way synchronization pass.
  Future<SyncRunSummary> syncNow({
    required WorkspaceRecord workspace,
    bool includeFailed = false,
    SyncCancellationToken? cancellationToken,
    void Function(SyncProgress progress)? onProgress,
  }) async {
    final startedAt = DateTime.now().toUtc();
    final cancel = cancellationToken ?? SyncCancellationToken();
    final wsId = workspace.workspaceId;

    void emit(SyncProgress p) => onProgress?.call(p);

    if (_activeWorkspaceLocks.contains(wsId)) {
      return SyncRunSummary(
        startedAt: startedAt,
        finishedAt: DateTime.now().toUtc(),
        outcome: SyncRunOutcome.alreadyRunning,
        message: 'A synchronization session is already running for this workspace.',
      );
    }

    _activeWorkspaceLocks.add(wsId);
    var uploadedCount = 0;
    var downloadedCount = 0;
    var conflictCount = 0;
    var failedCount = 0;
    var blockedIntegrityCount = 0;

    try {
      emit(
        const SyncProgress(
          phase: SyncRunPhase.validating,
          message: 'Validating workspace, cloud session, and device...',
        ),
      );

      if (!workspace.isCloudLinked) {
        return await _finish(
          wsId,
          SyncRunSummary(
            startedAt: startedAt,
            finishedAt: DateTime.now().toUtc(),
            outcome: SyncRunOutcome.workspaceMismatch,
            message: 'Link this offline workspace to a Wisteria Cloud account before syncing.',
          ),
        );
      }

      final user = cloudAuth.currentUser;
      if (user == null || user.isSessionExpired) {
        return await _finish(
          wsId,
          SyncRunSummary(
            startedAt: startedAt,
            finishedAt: DateTime.now().toUtc(),
            outcome: SyncRunOutcome.authRequired,
            message: 'Sign in or re-authenticate to synchronize with Wisteria Cloud.',
          ),
        );
      }

      if (user.id != workspace.cloudUserId) {
        return await _finish(
          wsId,
          SyncRunSummary(
            startedAt: startedAt,
            finishedAt: DateTime.now().toUtc(),
            outcome: SyncRunOutcome.workspaceMismatch,
            message: 'Signed-in cloud account does not own the active local workspace.',
          ),
        );
      }

      // Ensure device registration is active before pushing/pulling.
      final deviceOk = await _retryTransient(
        () => cloudAuth.registerDevice(
          workspaceId: wsId,
          deviceId: deviceId,
          deviceName: deviceName,
          appVersion: '1.0.0',
        ),
        cancel,
      );
      if (!deviceOk) {
        return await _finish(
          wsId,
          SyncRunSummary(
            startedAt: startedAt,
            finishedAt: DateTime.now().toUtc(),
            outcome: SyncRunOutcome.deviceRevoked,
            message: 'This device is not authorized for the cloud workspace.',
          ),
        );
      }

      if (cancel.isCancelled) {
        return await _finish(
          wsId,
          SyncRunSummary(
            startedAt: startedAt,
            finishedAt: DateTime.now().toUtc(),
            outcome: SyncRunOutcome.cancelled,
            message: 'Synchronization cancelled before transferring records.',
          ),
        );
      }

      // Build transitive blocked map (normalizing plural table names like
      // 'examinations' -> 'examination' AND blocking all descendant children).
      final blockedReasons = await loadBlockedEntityReasons();
      final reclassifiedCount = await reclassifyBlockedOutboxItems(wsId);
      blockedIntegrityCount += reclassifiedCount;

      // ── 1. Upload Phase (dependency order) ────────────────────────────────
      // Only include FAILED items that are genuinely retry-eligible transient
      // failures; never retry BLOCKED/quarantined or permanent validation rows.
      final pendingCandidates = await (db.select(db.syncItems)
            ..where(
              (s) =>
                  (includeFailed
                      ? (s.syncStatus.equals(SyncState.pending) |
                            s.syncStatus.equals(SyncState.failed))
                      : s.syncStatus.equals(SyncState.pending)) &
                  (s.workspaceId.equals(wsId) | s.workspaceId.isNull()),
            )
            ..orderBy([(s) => OrderingTerm.asc(s.createdAt)]))
          .get();

      final pendingItems = pendingCandidates
          .where(
            (item) =>
                item.syncStatus == SyncState.pending ||
                (includeFailed && isRetryEligible(item)),
          )
          .toList();

      pendingItems.sort((a, b) {
        final oa = SyncEntityMapper.orderOf(a.entityType);
        final ob = SyncEntityMapper.orderOf(b.entityType);
        if (oa != ob) return oa.compareTo(ob);
        return a.createdAt.compareTo(b.createdAt);
      });

      final totalWork = pendingItems.length;
      final deferredFinalizeExamIds = <String>{};
      final failedExamIdsInRun = <String>{};
      final reviewItemByExamId = <String, SyncItem>{};
      final reportItemByExamId = <String, SyncItem>{};

      // Pre-pass: detect locally COMPLETED exams (excluding blocked exams!)
      // so they create as DRAFT first, upload children, and finalize atomically.
      for (final item in pendingItems) {
        final key = '${SyncEntityMapper.normalizeEntityType(item.entityType)}:${item.entityId}';
        if (blockedReasons.containsKey(key)) continue;

        if (item.entityType == SyncEntityType.examination) {
          final row = await SyncEntityMapper.readLocalRow(
            db,
            SyncEntityType.examination,
            item.entityId,
          );
          if ((row?['status'] as String?)?.toUpperCase() == 'COMPLETED') {
            deferredFinalizeExamIds.add(item.entityId);
          }
        } else if (item.entityType == SyncEntityType.doctorReview) {
          final row = await SyncEntityMapper.readLocalRow(
            db,
            SyncEntityType.doctorReview,
            item.entityId,
          );
          final examId = row?['examination_id'] as String?;
          if (examId != null) reviewItemByExamId[examId] = item;
        } else if (item.entityType == SyncEntityType.finalReport) {
          final row = await SyncEntityMapper.readLocalRow(
            db,
            SyncEntityType.finalReport,
            item.entityId,
          );
          final examId = row?['examination_id'] as String?;
          if (examId != null) reportItemByExamId[examId] = item;
        }
      }

      final completedFinalizeIds = <String>{};

      for (var i = 0; i < pendingItems.length; i++) {
        if (cancel.isCancelled) {
          return await _finish(
            wsId,
            SyncRunSummary(
              startedAt: startedAt,
              finishedAt: DateTime.now().toUtc(),
              outcome: SyncRunOutcome.cancelled,
              uploadedCount: uploadedCount,
              downloadedCount: downloadedCount,
              conflictCount: conflictCount,
              failedCount: failedCount,
              blockedIntegrityCount: blockedIntegrityCount,
              message: 'Synchronization cancelled. Remaining pending changes were kept safely.',
            ),
          );
        }

        final item = pendingItems[i];
        emit(
          SyncProgress(
            phase: SyncRunPhase.uploading,
            message: 'Uploading ${item.entityType} (${i + 1}/$totalWork)...',
            processedItems: i,
            totalItems: totalWork,
            uploadedCount: uploadedCount,
            downloadedCount: downloadedCount,
            conflictCount: conflictCount,
            failedCount: failedCount,
          ),
        );

        // Defer review/report belonging to a bundle finalization call.
        if (item.entityType == SyncEntityType.doctorReview) {
          final row = await SyncEntityMapper.readLocalRow(
            db,
            SyncEntityType.doctorReview,
            item.entityId,
          );
          final examId = row?['examination_id'] as String?;
          if (examId != null && deferredFinalizeExamIds.contains(examId)) {
            continue;
          }
        }
        if (item.entityType == SyncEntityType.finalReport) {
          final row = await SyncEntityMapper.readLocalRow(
            db,
            SyncEntityType.finalReport,
            item.entityId,
          );
          final examId = row?['examination_id'] as String?;
          if (examId != null && deferredFinalizeExamIds.contains(examId)) {
            continue;
          }
        }

        // Before uploading any examination amendment, flush pending exam finalizations.
        if (item.entityType == SyncEntityType.examinationAmendment &&
            deferredFinalizeExamIds.isNotEmpty) {
          for (final examId in deferredFinalizeExamIds) {
            if (completedFinalizeIds.contains(examId) ||
                failedExamIdsInRun.contains(examId) ||
                blockedReasons.containsKey('${SyncEntityType.examination}:$examId')) {
              continue;
            }
            final finRes = await _finalizeExamBundle(
              wsId: wsId,
              examLocalId: examId,
              reviewItem: reviewItemByExamId[examId],
              reportItem: reportItemByExamId[examId],
              cancel: cancel,
            );
            uploadedCount += finRes.uploaded;
            conflictCount += finRes.conflicts;
            failedCount += finRes.failed;
            completedFinalizeIds.add(examId);
          }
        }

        // Block records flagged by integrity issues OR whose ancestor is blocked.
        final itemKey =
            '${SyncEntityMapper.normalizeEntityType(item.entityType)}:${item.entityId}';
        final blockReason = blockedReasons[itemKey];
        if (blockReason != null) {
          blockedIntegrityCount++;
          await _markItemBlocked(item.id, blockReason);
          continue;
        }

        final isBundleExamCreate =
            item.entityType == SyncEntityType.examination &&
            deferredFinalizeExamIds.contains(item.entityId);

        final res = await _uploadSingleItem(
          wsId: wsId,
          item: item,
          forceDraftExam: isBundleExamCreate,
          cancel: cancel,
        );
        uploadedCount += res.uploaded;
        conflictCount += res.conflicts;
        failedCount += res.failed;
        if (item.entityType == SyncEntityType.examination && res.failed > 0) {
          failedExamIdsInRun.add(item.entityId);
        }
      }

      // Finalize any remaining completed examination bundles after children uploaded.
      for (final examId in deferredFinalizeExamIds) {
        if (completedFinalizeIds.contains(examId) ||
            failedExamIdsInRun.contains(examId) ||
            blockedReasons.containsKey('${SyncEntityType.examination}:$examId')) {
          continue;
        }
        if (cancel.isCancelled) break;
        final finRes = await _finalizeExamBundle(
          wsId: wsId,
          examLocalId: examId,
          reviewItem: reviewItemByExamId[examId],
          reportItem: reportItemByExamId[examId],
          cancel: cancel,
        );
        uploadedCount += finRes.uploaded;
        conflictCount += finRes.conflicts;
        failedCount += finRes.failed;
        completedFinalizeIds.add(examId);
      }

      // ── 2. Download Phase (cursor-paginated, bundle-safe) ─────────────────
      if (!cancel.isCancelled) {
        emit(
          SyncProgress(
            phase: SyncRunPhase.downloading,
            message: 'Checking cloud change log...',
            processedItems: totalWork,
            totalItems: totalWork,
            uploadedCount: uploadedCount,
            downloadedCount: downloadedCount,
            conflictCount: conflictCount,
            failedCount: failedCount,
          ),
        );

        final pullRes = await _downloadChanges(
          wsId: wsId,
          cancel: cancel,
          onPage: (countSoFar) {
            emit(
              SyncProgress(
                phase: SyncRunPhase.downloading,
                message: 'Applied $countSoFar remote changes...',
                processedItems: totalWork,
                totalItems: totalWork,
                uploadedCount: uploadedCount,
                downloadedCount: downloadedCount + countSoFar,
                conflictCount: conflictCount,
                failedCount: failedCount,
              ),
            );
          },
        );
        downloadedCount += pullRes.downloaded;
        conflictCount += pullRes.conflicts;
        failedCount += pullRes.failed;

        if (pullRes.cancelled) {
          return await _finish(
            wsId,
            SyncRunSummary(
              startedAt: startedAt,
              finishedAt: DateTime.now().toUtc(),
              outcome: SyncRunOutcome.cancelled,
              uploadedCount: uploadedCount,
              downloadedCount: downloadedCount,
              conflictCount: conflictCount,
              failedCount: failedCount,
              blockedIntegrityCount: blockedIntegrityCount,
              message: 'Synchronization cancelled. Committed pages saved safely.',
            ),
          );
        }
      }

      // Quarantined/blocked legacy records do NOT count as sync failures when
      // all eligible records synchronized cleanly.
      final outcome = conflictCount > 0
          ? SyncRunOutcome.partialWithConflicts
          : (failedCount > 0
                ? SyncRunOutcome.partialWithErrors
                : SyncRunOutcome.success);

      final blockedNote = blockedIntegrityCount > 0
          ? ' ($blockedIntegrityCount quarantined/blocked record(s) excluded from upload.)'
          : '';
      final summaryMessage = switch (outcome) {
        SyncRunOutcome.success =>
          'Sync complete: $uploadedCount uploaded, $downloadedCount downloaded.$blockedNote',
        SyncRunOutcome.partialWithConflicts =>
          'Sync finished with $conflictCount conflict(s) requiring review ($uploadedCount uploaded, $downloadedCount downloaded).$blockedNote',
        SyncRunOutcome.partialWithErrors =>
          'Sync finished with $failedCount error(s) and $blockedIntegrityCount blocked record(s).',
        _ => 'Synchronization finished.',
      };

      if (outcome == SyncRunOutcome.success) {
        await _outbox.setMetadata(
          _lastSyncAtKey(wsId),
          DateTime.now().toUtc().toIso8601String(),
          workspaceId: wsId,
        );
      }

      return await _finish(
        wsId,
        SyncRunSummary(
          startedAt: startedAt,
          finishedAt: DateTime.now().toUtc(),
          outcome: outcome,
          uploadedCount: uploadedCount,
          downloadedCount: downloadedCount,
          conflictCount: conflictCount,
          failedCount: failedCount,
          blockedIntegrityCount: blockedIntegrityCount,
          message: summaryMessage,
        ),
      );
    } on SyncRpcException catch (e) {
      final outcome = switch (e.kind) {
        SyncRpcErrorKind.authExpired => SyncRunOutcome.authRequired,
        SyncRpcErrorKind.deviceRevoked => SyncRunOutcome.deviceRevoked,
        SyncRpcErrorKind.unauthorized => SyncRunOutcome.workspaceMismatch,
        _ => SyncRunOutcome.failed,
      };
      return await _finish(
        wsId,
        SyncRunSummary(
          startedAt: startedAt,
          finishedAt: DateTime.now().toUtc(),
          outcome: outcome,
          uploadedCount: uploadedCount,
          downloadedCount: downloadedCount,
          conflictCount: conflictCount,
          failedCount: failedCount,
          blockedIntegrityCount: blockedIntegrityCount,
          message: e.message,
        ),
      );
    } catch (e) {
      return await _finish(
        wsId,
        SyncRunSummary(
          startedAt: startedAt,
          finishedAt: DateTime.now().toUtc(),
          outcome: SyncRunOutcome.failed,
          uploadedCount: uploadedCount,
          downloadedCount: downloadedCount,
          conflictCount: conflictCount,
          failedCount: failedCount,
          blockedIntegrityCount: blockedIntegrityCount,
          message: 'Synchronization failed: $e',
        ),
      );
    } finally {
      _activeWorkspaceLocks.remove(wsId);
    }
  }

  Future<({int uploaded, int conflicts, int failed})> _uploadSingleItem({
    required String wsId,
    required SyncItem item,
    required bool forceDraftExam,
    required SyncCancellationToken cancel,
  }) async {
    final row = await SyncEntityMapper.readLocalRow(
      db,
      item.entityType,
      item.entityId,
    );
    if (row == null) {
      // Local row no longer exists — clear dangling outbox item cleanly.
      await _markItemSynced(item.id, item.localVersion);
      return (uploaded: 0, conflicts: 0, failed: 0);
    }

    final cloudId = (item.cloudId != null && item.cloudId!.isNotEmpty)
        ? item.cloudId!
        : ((row['cloud_id'] as String?)?.isNotEmpty == true
              ? row['cloud_id'] as String
              : await _outbox.getOrCreateCloudId(
                  entityType: item.entityType,
                  localId: item.entityId,
                  workspaceId: wsId,
                ));

    final uploadedRevision = row['local_revision'] as int? ?? item.localVersion;
    final lastSyncedVersion = row['last_synced_version'] as int?;
    final baseVersion = item.baseCloudVersion ?? lastSyncedVersion;

    try {
      Map<String, dynamic> response;
      if (item.operation == SyncOperation.archive ||
          item.operation == SyncOperation.restore ||
          item.operation == SyncOperation.delete) {
        if (!SyncEntityMapper.supportsArchiveOrDelete(item.entityType) ||
            baseVersion == null) {
          // Record was never uploaded yet — no remote tombstone required.
          await _markItemSynced(item.id, uploadedRevision);
          return (uploaded: 0, conflicts: 0, failed: 0);
        }
        response = await _retryTransient(
          () => transport.archiveOrDeleteRecord(
            workspaceId: wsId,
            deviceId: deviceId,
            mutationId: item.id, // Stable idempotency key across retries!
            entityType: item.entityType,
            entityId: cloudId,
            expectedVersion: baseVersion,
            action: item.operation,
          ),
          cancel,
        );
      } else if (baseVersion == null) {
        final payload = await SyncEntityMapper.toCloudPayload(
          db,
          _outbox,
          entityType: item.entityType,
          cloudId: cloudId,
          workspaceId: wsId,
          row: row,
          forceDraftStatus: forceDraftExam,
        );
        response = await _retryTransient(
          () => transport.createRecord(
            workspaceId: wsId,
            deviceId: deviceId,
            mutationId: item.id,
            entityType: item.entityType,
            record: payload,
          ),
          cancel,
        );
      } else if (SyncEntityMapper.isImmutable(item.entityType)) {
        // Immutable record already acknowledged by server — skip in-place update.
        await _markItemSynced(item.id, uploadedRevision);
        return (uploaded: 0, conflicts: 0, failed: 0);
      } else {
        final payload = await SyncEntityMapper.toCloudPayload(
          db,
          _outbox,
          entityType: item.entityType,
          cloudId: cloudId,
          workspaceId: wsId,
          row: row,
          forceDraftStatus: forceDraftExam,
        );
        response = await _retryTransient(
          () => transport.updateRecord(
            workspaceId: wsId,
            deviceId: deviceId,
            mutationId: item.id,
            entityType: item.entityType,
            entityId: cloudId,
            expectedVersion: baseVersion,
            patch: payload,
          ),
          cancel,
        );
      }

      final status = (response['status'] as String?)?.toUpperCase() ?? '';
      if (status == 'CONFLICT') {
        final serverRecord = response['server_record'] is Map
            ? Map<String, dynamic>.from(response['server_record'] as Map)
            : <String, dynamic>{};
        final serverVer =
            (response['server_version'] as num?)?.toInt() ?? (baseVersion ?? 0);
        await _recordConflictAndFlagLocal(
          wsId: wsId,
          item: item,
          cloudId: cloudId,
          localRevision: uploadedRevision,
          cloudVersion: serverVer,
          localRow: row,
          cloudSnapshot: serverRecord,
          conflictStatus: 'OPEN',
        );
        return (uploaded: 0, conflicts: 1, failed: 0);
      }

      if (status == 'REJECTED_IMMUTABLE') {
        final serverRecord = response['server_record'] is Map
            ? Map<String, dynamic>.from(response['server_record'] as Map)
            : <String, dynamic>{};
        final serverVer =
            (response['server_version'] as num?)?.toInt() ?? (baseVersion ?? 1);
        await _recordConflictAndFlagLocal(
          wsId: wsId,
          item: item,
          cloudId: cloudId,
          localRevision: uploadedRevision,
          cloudVersion: serverVer,
          localRow: row,
          cloudSnapshot: serverRecord,
          conflictStatus: 'FINALIZATION_CONFLICT',
        );
        return (uploaded: 0, conflicts: 1, failed: 0);
      }

      final newServerVersion =
          (response['server_version'] as num?)?.toInt() ??
          ((baseVersion ?? 0) + 1);
      await _acknowledgeUpload(
        entityType: item.entityType,
        localId: item.entityId,
        itemId: item.id,
        cloudId: cloudId,
        wsId: wsId,
        uploadedRevision: uploadedRevision,
        serverVersion: newServerVersion,
        isForceDraftBundle: forceDraftExam,
      );
      return (uploaded: 1, conflicts: 0, failed: 0);
    } on SyncRpcException catch (e) {
      if (e.kind == SyncRpcErrorKind.authExpired ||
          e.kind == SyncRpcErrorKind.deviceRevoked ||
          e.kind == SyncRpcErrorKind.unauthorized) {
        rethrow;
      }
      await _markItemFailed(
        item.id,
        e.message,
        incrementRetry: true,
        keepPendingForRetry: e.isTransient,
      );
      return (uploaded: 0, conflicts: 0, failed: 1);
    } catch (e) {
      await _markItemFailed(
        item.id,
        e.toString(),
        incrementRetry: true,
        keepPendingForRetry: false,
      );
      return (uploaded: 0, conflicts: 0, failed: 1);
    }
  }

  Future<({int uploaded, int conflicts, int failed})> _finalizeExamBundle({
    required String wsId,
    required String examLocalId,
    required SyncItem? reviewItem,
    required SyncItem? reportItem,
    required SyncCancellationToken cancel,
  }) async {
    final examRow = await SyncEntityMapper.readLocalRow(
      db,
      SyncEntityType.examination,
      examLocalId,
    );
    if (examRow == null) return (uploaded: 0, conflicts: 0, failed: 0);

    final examCloudId =
        (examRow['cloud_id'] as String?) ??
        await _outbox.getOrCreateCloudId(
          entityType: SyncEntityType.examination,
          localId: examLocalId,
          workspaceId: wsId,
        );
    final expectedVer = (examRow['last_synced_version'] as int?) ?? 1;

    Map<String, dynamic>? reviewPayload;
    if (reviewItem != null) {
      final rRow = await SyncEntityMapper.readLocalRow(
        db,
        SyncEntityType.doctorReview,
        reviewItem.entityId,
      );
      if (rRow != null) {
        final rCloudId =
            reviewItem.cloudId ??
            await _outbox.getOrCreateCloudId(
              entityType: SyncEntityType.doctorReview,
              localId: reviewItem.entityId,
              workspaceId: wsId,
            );
        reviewPayload = await SyncEntityMapper.toCloudPayload(
          db,
          _outbox,
          entityType: SyncEntityType.doctorReview,
          cloudId: rCloudId,
          workspaceId: wsId,
          row: rRow,
        );
      }
    }

    Map<String, dynamic>? reportPayload;
    if (reportItem != null) {
      final repRow = await SyncEntityMapper.readLocalRow(
        db,
        SyncEntityType.finalReport,
        reportItem.entityId,
      );
      if (repRow != null) {
        final repCloudId =
            reportItem.cloudId ??
            await _outbox.getOrCreateCloudId(
              entityType: SyncEntityType.finalReport,
              localId: reportItem.entityId,
              workspaceId: wsId,
            );
        reportPayload = await SyncEntityMapper.toCloudPayload(
          db,
          _outbox,
          entityType: SyncEntityType.finalReport,
          cloudId: repCloudId,
          workspaceId: wsId,
          row: repRow,
        );
      }
    }

    final bundleMutationKey = 'finalize_bundle_mut.$examLocalId';
    final existingMut = await _outbox.getMetadata(bundleMutationKey);
    final mutationId = existingMut ?? _uuid.v4();
    if (existingMut == null) {
      await _outbox.setMetadata(bundleMutationKey, mutationId, workspaceId: wsId);
    }

    try {
      final res = await _retryTransient(
        () => transport.finalizeExaminationBundle(
          workspaceId: wsId,
          deviceId: deviceId,
          mutationId: mutationId,
          examinationId: examCloudId,
          expectedExamVersion: expectedVer,
          finalNotes: examRow['doctor_notes'] as String?,
          doctorReview: reviewPayload,
          finalReport: reportPayload,
        ),
        cancel,
      );

      final status = (res['status'] as String?)?.toUpperCase() ?? '';
      if (status == 'FINALIZATION_CONFLICT' || status == 'CONFLICT') {
        final winRecord = res['winning_record'] is Map
            ? Map<String, dynamic>.from(res['winning_record'] as Map)
            : (res['server_record'] is Map
                  ? Map<String, dynamic>.from(res['server_record'] as Map)
                  : <String, dynamic>{});
        final winVer =
            (res['winning_version'] as num?)?.toInt() ??
            (res['server_version'] as num?)?.toInt() ??
            expectedVer;

        await _outbox.recordConflict(
          workspaceId: wsId,
          entityType: SyncEntityType.examination,
          entityId: examLocalId,
          cloudId: examCloudId,
          localRevision: examRow['local_revision'] as int? ?? 1,
          cloudVersion: winVer,
          localSnapshotJson: jsonEncode({
            'examination': _sanitizeLocalMap(examRow),
            'doctor_review': reviewPayload,
            'final_report': reportPayload,
          }),
          cloudSnapshotJson: jsonEncode(winRecord),
        );
        await db.customStatement(
          "UPDATE examinations SET sync_status = 'CONFLICT' WHERE id = ?",
          [examLocalId],
        );
        await (db.update(db.syncConflicts)
              ..where(
                (c) =>
                    c.entityType.equals(SyncEntityType.examination) &
                    c.entityId.equals(examLocalId) &
                    c.status.equals('OPEN'),
              ))
            .write(const SyncConflictsCompanion(
              status: Value('FINALIZATION_CONFLICT'),
            ));
        return (uploaded: 0, conflicts: 1, failed: 0);
      }

      if (status != 'FINALIZED') {
        // NEVER mark an examination SYNCED on NOT_FOUND or any non-FINALIZED status!
        return (uploaded: 0, conflicts: 0, failed: 1);
      }

      final newVer = (res['server_version'] as num?)?.toInt() ?? (expectedVer + 1);
      final nowSec = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
      await db.transaction(() async {
        await db.customStatement(
          "UPDATE examinations SET status = 'COMPLETED', last_synced_version = ?, sync_status = 'SYNCED', last_synced_at = ? WHERE id = ?",
          [newVer, nowSec, examLocalId],
        );
        if (reviewItem != null) {
          await _acknowledgeUpload(
            entityType: SyncEntityType.doctorReview,
            localId: reviewItem.entityId,
            itemId: reviewItem.id,
            cloudId: reviewPayload?['id'] as String? ?? reviewItem.cloudId ?? '',
            wsId: wsId,
            uploadedRevision: reviewItem.localVersion,
            serverVersion: 1,
          );
        }
        if (reportItem != null) {
          await _acknowledgeUpload(
            entityType: SyncEntityType.finalReport,
            localId: reportItem.entityId,
            itemId: reportItem.id,
            cloudId: reportPayload?['id'] as String? ?? reportItem.cloudId ?? '',
            wsId: wsId,
            uploadedRevision: reportItem.localVersion,
            serverVersion: 1,
          );
        }
      });
      await db.customStatement(
        'DELETE FROM sync_metadata WHERE key = ?',
        [bundleMutationKey],
      );
      return (uploaded: 1, conflicts: 0, failed: 0);
    } on SyncRpcException catch (e) {
      if (e.kind == SyncRpcErrorKind.authExpired ||
          e.kind == SyncRpcErrorKind.deviceRevoked ||
          e.kind == SyncRpcErrorKind.unauthorized) {
        rethrow;
      }
      return (uploaded: 0, conflicts: 0, failed: 1);
    }
  }

  Future<({int downloaded, int conflicts, int failed, bool cancelled})>
  _downloadChanges({
    required String wsId,
    required SyncCancellationToken cancel,
    required void Function(int totalSoFar) onPage,
  }) async {
    var fetchRev =
        int.tryParse(await _outbox.getMetadata(_cursorRevKey(wsId)) ?? '') ?? 0;
    var fetchSeq =
        int.tryParse(await _outbox.getMetadata(_cursorSeqKey(wsId)) ?? '') ?? 0;

    var downloaded = 0;
    var conflicts = 0;
    var failed = 0;
    final staged = <RemoteSyncChange>[];

    while (true) {
      if (cancel.isCancelled) {
        return (
          downloaded: downloaded,
          conflicts: conflicts,
          failed: failed,
          cancelled: true,
        );
      }

      final page = await _retryTransient(
        () => transport.fetchWorkspaceChanges(
          workspaceId: wsId,
          afterRevision: fetchRev,
          afterSeq: fetchSeq,
          limit: _pageSize,
        ),
        cancel,
      );

      if (page.workspaceId != wsId) {
        throw const SyncRpcException(
          kind: SyncRpcErrorKind.unauthorized,
          message: 'Server returned changes for an unexpected workspace ID.',
        );
      }

      // Advance fetch cursor across server pages independently of the
      // persisted SQLite cursor (which only advances inside _applyRemoteBatch).
      if (page.changes.isNotEmpty) {
        fetchRev = page.nextRevision;
        fetchSeq = page.nextSeq;
      }

      staged.addAll(page.changes);
      if (staged.isEmpty && !page.hasMore) break;

      // Determine safe revision boundary so an atomic bundle sharing one
      // `revision` is NEVER split across two local SQLite transactions!
      List<RemoteSyncChange> readyToApply;
      if (page.hasMore && staged.isNotEmpty) {
        final trailingRevision = staged.last.revision;
        readyToApply = staged
            .where((c) => c.revision < trailingRevision)
            .toList();
        staged.removeWhere((c) => c.revision < trailingRevision);
      } else {
        readyToApply = List<RemoteSyncChange>.from(staged);
        staged.clear();
      }

      if (readyToApply.isNotEmpty) {
        // Apply complete revisions in ONE atomic transaction together with cursor!
        final batchResult = await _applyRemoteBatch(wsId, readyToApply);
        downloaded += batchResult.applied;
        conflicts += batchResult.conflicts;
        failed += batchResult.failed;
        onPage(downloaded);
      }

      if (!page.hasMore) break;
    }

    return (
      downloaded: downloaded,
      conflicts: conflicts,
      failed: failed,
      cancelled: false,
    );
  }

  Future<({int applied, int conflicts, int failed})> _applyRemoteBatch(
    String wsId,
    List<RemoteSyncChange> changes,
  ) async {
    var applied = 0;
    var conflicts = 0;
    var failed = 0;
    final now = DateTime.now().toUtc();

    await db.transaction(() async {
      // Group by revision (ascending) and apply entities in dependency order
      // inside each revision so parent FKs always exist before children.
      final byRevision = <int, List<RemoteSyncChange>>{};
      for (final c in changes) {
        byRevision.putIfAbsent(c.revision, () => []).add(c);
      }
      final revisions = byRevision.keys.toList()..sort();

      for (final rev in revisions) {
        final group = byRevision[rev]!
          ..sort((a, b) {
            final oa = SyncEntityMapper.orderOf(a.entityType);
            final ob = SyncEntityMapper.orderOf(b.entityType);
            if (oa != ob) return oa.compareTo(ob);
            return a.seqInRevision.compareTo(b.seqInRevision);
          });

        for (final change in group) {
          final existingLocalId = await SyncEntityMapper.findLocalIdForCloudId(
            db,
            entityType: change.entityType,
            cloudId: change.entityId,
          );
          final localRow = existingLocalId == null
              ? null
              : await SyncEntityMapper.readLocalRow(
                  db,
                  change.entityType,
                  existingLocalId,
                );

          final localSyncStatus = (localRow?['sync_status'] as String?)
              ?.toUpperCase();
          final localLastSyncedVer = localRow?['last_synced_version'] as int?;
          final localExamStatus = (localRow?['status'] as String?)?.toUpperCase();

          // Never silently overwrite a record that already has an open conflict!
          if (localRow != null && localSyncStatus == SyncState.conflict) {
            continue;
          }

          // Skip server echo when a newer local edit is already PENDING on top
          // of this acknowledged server_version (never overwrite newer edit!).
          if (localRow != null &&
              localSyncStatus == SyncState.pending &&
              localLastSyncedVer != null &&
              change.serverVersion <= localLastSyncedVer) {
            continue;
          }

          // Detect echo of our own already-acknowledged upload (skip silently).
          if (localLastSyncedVer != null &&
              localLastSyncedVer >= change.serverVersion &&
              localSyncStatus == SyncState.synced) {
            continue;
          }

          // Competing finalization of an already-COMPLETED local examination.
          if (change.entityType == SyncEntityType.examination &&
              localRow != null &&
              localExamStatus == 'COMPLETED' &&
              change.operation == 'FINALIZE' &&
              (localLastSyncedVer == null ||
                  localLastSyncedVer < change.serverVersion)) {
            await _outbox.recordConflict(
              workspaceId: wsId,
              entityType: change.entityType,
              entityId: existingLocalId!,
              cloudId: change.entityId,
              localRevision: localRow['local_revision'] as int? ?? 1,
              cloudVersion: change.serverVersion,
              localSnapshotJson: jsonEncode(_sanitizeLocalMap(localRow)),
              cloudSnapshotJson: jsonEncode(change.payload),
            );
            await db.customStatement(
              "UPDATE examinations SET sync_status = 'CONFLICT' WHERE id = ?",
              [existingLocalId],
            );
            await (db.update(db.syncConflicts)
                  ..where(
                    (c) =>
                        c.entityType.equals(SyncEntityType.examination) &
                        c.entityId.equals(existingLocalId) &
                        c.status.equals('OPEN'),
                  ))
                .write(
                  const SyncConflictsCompanion(
                    status: Value('FINALIZATION_CONFLICT'),
                  ),
                );
            conflicts++;
            continue;
          }

          // Divergence: local row has un-uploaded PENDING edit AND remote changed!
          if (localRow != null &&
              localSyncStatus == SyncState.pending &&
              (localLastSyncedVer == null ||
                  change.serverVersion > localLastSyncedVer)) {
            await _outbox.recordConflict(
              workspaceId: wsId,
              entityType: change.entityType,
              entityId: existingLocalId!,
              cloudId: change.entityId,
              localRevision: localRow['local_revision'] as int? ?? 1,
              cloudVersion: change.serverVersion,
              localSnapshotJson: jsonEncode(_sanitizeLocalMap(localRow)),
              cloudSnapshotJson: jsonEncode(change.payload),
            );
            final table = SyncEntityMapper.tableByEntityType[change.entityType]!;
            await db.customStatement(
              "UPDATE $table SET sync_status = 'CONFLICT' WHERE id = ?",
              [existingLocalId],
            );
            conflicts++;
            continue;
          }

          // Apply remote record cleanly WITHOUT emitting outbound outbox rows.
          await SyncEntityMapper.applyRemoteChange(
            db,
            workspaceId: wsId,
            entityType: change.entityType,
            cloudId: change.entityId,
            operation: change.operation,
            serverVersion: change.serverVersion,
            payload: change.payload,
            syncedAt: now,
          );
          applied++;
        }
      }

      // Advance persisted cursor ONLY inside the same committed transaction!
      final last = changes.last;
      await _outbox.setMetadata(
        _cursorRevKey(wsId),
        last.revision.toString(),
        workspaceId: wsId,
      );
      await _outbox.setMetadata(
        _cursorSeqKey(wsId),
        last.seqInRevision.toString(),
        workspaceId: wsId,
      );
    });

    return (applied: applied, conflicts: conflicts, failed: failed);
  }

  /// Resolves a **mutable** conflict by choosing the local record and queuing
  /// a fresh mutation using the latest acknowledged server version.
  Future<void> resolveConflictUseLocal(
    String conflictId, {
    String? resolutionNote,
  }) async {
    final conflict = await _loadMutableConflict(conflictId);
    final wsId = conflict.workspaceId ?? await _outbox.getOrCreateDefaultWorkspaceId();
    final table = SyncEntityMapper.tableByEntityType[conflict.entityType]!;
    final row = await SyncEntityMapper.readLocalRow(
      db,
      conflict.entityType,
      conflict.entityId,
    );
    if (row == null) {
      throw StateError('Local record no longer exists.');
    }

    await db.transaction(() async {
      final now = DateTime.now().toUtc();
      final nextRev = (row['local_revision'] as int? ?? 1) + 1;
      await db.customStatement(
        "UPDATE $table SET local_revision = ?, last_synced_version = ?, sync_status = 'PENDING' WHERE id = ?",
        [nextRev, conflict.cloudVersion, conflict.entityId],
      );
      // Clear older conflicted outbox entries so the resolution uploads as a NEW mutation ID.
      await db.customStatement(
        "DELETE FROM sync_items WHERE entity_type = ? AND entity_id = ? AND sync_status IN ('CONFLICT', 'PENDING')",
        [conflict.entityType, conflict.entityId],
      );
      await _outbox.enqueueMutation(
        entityType: conflict.entityType,
        entityId: conflict.entityId,
        cloudId: conflict.cloudId ?? (row['cloud_id'] as String? ?? conflict.entityId),
        workspaceId: wsId,
        operation: SyncOperation.upsert,
        localRevision: nextRev,
        baseCloudVersion: conflict.cloudVersion,
      );
      await (db.update(db.syncConflicts)..where((c) => c.id.equals(conflictId)))
          .write(
        SyncConflictsCompanion(
          status: const Value('RESOLVED_LOCAL'),
          resolvedAt: Value(now),
          resolutionNote: Value(resolutionNote ?? 'Doctor kept local version.'),
        ),
      );
    });
  }

  /// Resolves a **mutable** conflict by applying the reviewed cloud snapshot.
  Future<void> resolveConflictUseCloud(
    String conflictId, {
    String? resolutionNote,
  }) async {
    final conflict = await _loadMutableConflict(conflictId);
    final wsId = conflict.workspaceId ?? await _outbox.getOrCreateDefaultWorkspaceId();
    final cloudMap = jsonDecode(conflict.cloudSnapshotJson) as Map<String, dynamic>;

    await db.transaction(() async {
      await SyncEntityMapper.applyRemoteChange(
        db,
        workspaceId: wsId,
        entityType: conflict.entityType,
        cloudId: conflict.cloudId ?? (cloudMap['id'] as String? ?? conflict.entityId),
        operation: 'UPDATE',
        serverVersion: conflict.cloudVersion,
        payload: cloudMap,
        syncedAt: DateTime.now().toUtc(),
      );
      await db.customStatement(
        "DELETE FROM sync_items WHERE entity_type = ? AND entity_id = ? AND sync_status IN ('CONFLICT', 'PENDING')",
        [conflict.entityType, conflict.entityId],
      );
      await (db.update(db.syncConflicts)..where((c) => c.id.equals(conflictId)))
          .write(
        SyncConflictsCompanion(
          status: const Value('RESOLVED_CLOUD'),
          resolvedAt: Value(DateTime.now().toUtc()),
          resolutionNote: Value(resolutionNote ?? 'Doctor accepted cloud version.'),
        ),
      );
    });
  }

  /// Resolves a **mutable** conflict with field-level selections merged by the
  /// doctor, queuing a fresh CAS update against the conflict's server version.
  Future<void> resolveConflictMergedFields(
    String conflictId,
    Map<String, dynamic> mergedValues, {
    String? resolutionNote,
  }) async {
    final conflict = await _loadMutableConflict(conflictId);
    final wsId = conflict.workspaceId ?? await _outbox.getOrCreateDefaultWorkspaceId();
    final table = SyncEntityMapper.tableByEntityType[conflict.entityType]!;
    final row = await SyncEntityMapper.readLocalRow(
      db,
      conflict.entityType,
      conflict.entityId,
    );
    if (row == null) throw StateError('Local record no longer exists.');

    await db.transaction(() async {
      final now = DateTime.now().toUtc();
      final nextRev = (row['local_revision'] as int? ?? 1) + 1;
      for (final entry in mergedValues.entries) {
        if (SyncEntityMapper.localOnlyKeys.contains(entry.key) ||
            entry.key == 'id' ||
            !row.containsKey(entry.key)) {
          continue;
        }
        final val = entry.value is String &&
                (entry.key.endsWith('_at') ||
                    entry.key == 'date_of_birth' ||
                    entry.key == 'date_taken' ||
                    entry.key == 'clinical_date')
            ? SyncEntityMapper.isoToEpochSec(entry.value)
            : entry.value;
        await db.customStatement(
          'UPDATE $table SET ${entry.key} = ? WHERE id = ?',
          [val, conflict.entityId],
        );
      }
      await db.customStatement(
        "UPDATE $table SET local_revision = ?, last_synced_version = ?, sync_status = 'PENDING' WHERE id = ?",
        [nextRev, conflict.cloudVersion, conflict.entityId],
      );
      await db.customStatement(
        "DELETE FROM sync_items WHERE entity_type = ? AND entity_id = ? AND sync_status IN ('CONFLICT', 'PENDING')",
        [conflict.entityType, conflict.entityId],
      );
      await _outbox.enqueueMutation(
        entityType: conflict.entityType,
        entityId: conflict.entityId,
        cloudId: conflict.cloudId ?? (row['cloud_id'] as String? ?? conflict.entityId),
        workspaceId: wsId,
        operation: SyncOperation.upsert,
        localRevision: nextRev,
        baseCloudVersion: conflict.cloudVersion,
      );
      await (db.update(db.syncConflicts)..where((c) => c.id.equals(conflictId)))
          .write(
        SyncConflictsCompanion(
          status: const Value('RESOLVED_LOCAL'),
          resolvedAt: Value(now),
          resolutionNote: Value(
            resolutionNote ?? 'Doctor applied reviewed field-level merge.',
          ),
        ),
      );
    });
  }

  /// Records clinical review acknowledgement for immutable or competing
  /// examination finalization conflicts WITHOUT overwriting any finalized data.
  Future<void> acknowledgeClinicalReviewConflict(
    String conflictId, {
    required String resolutionNote,
  }) async {
    await (db.update(db.syncConflicts)..where((c) => c.id.equals(conflictId)))
        .write(
      SyncConflictsCompanion(
        status: const Value('ACKNOWLEDGED'),
        resolvedAt: Value(DateTime.now().toUtc()),
        resolutionNote: Value(resolutionNote.trim()),
      ),
    );
  }

  Future<SyncConflict> _loadMutableConflict(String conflictId) async {
    final conflict = await (db.select(db.syncConflicts)
          ..where((c) => c.id.equals(conflictId)))
        .getSingleOrNull();
    if (conflict == null) {
      throw StateError('Conflict not found.');
    }
    if (conflict.status == 'FINALIZATION_CONFLICT' ||
        SyncEntityMapper.isImmutable(conflict.entityType)) {
      throw StateError(
        'Finalized examinations and immutable clinical results cannot be overwritten. Use clinical review acknowledgement or append an examination amendment.',
      );
    }
    if (conflict.entityType == SyncEntityType.examination) {
      final row = await SyncEntityMapper.readLocalRow(
        db,
        SyncEntityType.examination,
        conflict.entityId,
      );
      if ((row?['status'] as String?)?.toUpperCase() == 'COMPLETED') {
        throw StateError(
          'Completed examinations are immutable and cannot be overwritten.',
        );
      }
    }
    return conflict;
  }

  Future<void> _acknowledgeUpload({
    required String entityType,
    required String localId,
    required String itemId,
    required String cloudId,
    required String wsId,
    required int uploadedRevision,
    required int serverVersion,
    bool isForceDraftBundle = false,
  }) async {
    final nowSec = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
    final table = SyncEntityMapper.tableByEntityType[entityType];

    await db.transaction(() async {
      if (table != null) {
        final currentRow = await SyncEntityMapper.readLocalRow(db, entityType, localId);
        final currentRev = currentRow?['local_revision'] as int? ?? uploadedRevision;
        final isStillSame = currentRev == uploadedRevision;

        await db.customStatement(
          'UPDATE $table SET cloud_id = ?, workspace_id = ?, last_synced_version = ?, last_synced_at = ?, '
          'sync_status = ? WHERE id = ?',
          [
            cloudId,
            wsId,
            serverVersion,
            nowSec,
            // Preserve PENDING if user edited locally while upload was in flight
            // OR if this exam was uploaded as DRAFT pending bundle finalization!
            (isStillSame && !isForceDraftBundle)
                ? SyncState.synced
                : SyncState.pending,
            localId,
          ],
        );
      }

      final currentItem = await (db.select(db.syncItems)
            ..where((s) => s.id.equals(itemId)))
          .getSingleOrNull();
      if (currentItem == null) return;

      if (currentItem.localVersion > uploadedRevision) {
        // Newer local edit arrived while uploading! Rotate mutation_id so next
        // manual sync sends the newer edit as a fresh mutation against serverVersion.
        await db.customStatement('DELETE FROM sync_items WHERE id = ?', [itemId]);
        await db.into(db.syncItems).insert(
          SyncItemsCompanion.insert(
            id: _uuid.v4(),
            entityId: currentItem.entityId,
            entityType: currentItem.entityType,
            localVersion: currentItem.localVersion,
            cloudVersion: Value(serverVersion),
            syncStatus: SyncState.pending,
            updatedAt: DateTime.now().toUtc(),
            cloudId: Value(cloudId),
            workspaceId: Value(wsId),
            operation: Value(currentItem.operation),
            baseCloudVersion: Value(serverVersion),
            retryCount: const Value(0),
            createdAt: Value(DateTime.now().toUtc()),
          ),
        );
      } else {
        await (db.update(db.syncItems)..where((s) => s.id.equals(itemId))).write(
          SyncItemsCompanion(
            cloudVersion: Value(serverVersion),
            baseCloudVersion: Value(serverVersion),
            syncStatus: const Value(SyncState.synced),
            lastError: const Value(null),
            updatedAt: Value(DateTime.now().toUtc()),
          ),
        );
      }
    });
  }

  Future<void> _recordConflictAndFlagLocal({
    required String wsId,
    required SyncItem item,
    required String cloudId,
    required int localRevision,
    required int cloudVersion,
    required Map<String, dynamic> localRow,
    required Map<String, dynamic> cloudSnapshot,
    required String conflictStatus,
  }) async {
    await db.transaction(() async {
      final conflictId = await _outbox.recordConflict(
        workspaceId: wsId,
        entityType: item.entityType,
        entityId: item.entityId,
        cloudId: cloudId,
        localRevision: localRevision,
        cloudVersion: cloudVersion,
        localSnapshotJson: jsonEncode(_sanitizeLocalMap(localRow)),
        cloudSnapshotJson: jsonEncode(cloudSnapshot),
      );
      if (conflictStatus != 'OPEN') {
        await (db.update(db.syncConflicts)
              ..where((c) => c.id.equals(conflictId)))
            .write(SyncConflictsCompanion(status: Value(conflictStatus)));
      }
      final table = SyncEntityMapper.tableByEntityType[item.entityType];
      if (table != null) {
        await db.customStatement(
          "UPDATE $table SET sync_status = 'CONFLICT' WHERE id = ?",
          [item.entityId],
        );
      }
      await (db.update(db.syncItems)..where((s) => s.id.equals(item.id))).write(
        SyncItemsCompanion(
          syncStatus: const Value(SyncState.conflict),
          updatedAt: Value(DateTime.now().toUtc()),
        ),
      );
    });
  }

  Future<void> _markItemSynced(String itemId, int localRev) async {
    await (db.update(db.syncItems)..where((s) => s.id.equals(itemId))).write(
      SyncItemsCompanion(
        localVersion: Value(localRev),
        syncStatus: const Value(SyncState.synced),
        lastError: const Value(null),
        updatedAt: Value(DateTime.now().toUtc()),
      ),
    );
  }

  Future<void> _markItemFailed(
    String itemId,
    String error, {
    required bool incrementRetry,
    bool keepPendingForRetry = false,
  }) async {
    final existing = await (db.select(db.syncItems)
          ..where((s) => s.id.equals(itemId)))
        .getSingleOrNull();
    if (existing == null) return;
    await (db.update(db.syncItems)..where((s) => s.id.equals(itemId))).write(
      SyncItemsCompanion(
        syncStatus: Value(
          keepPendingForRetry ? SyncState.pending : SyncState.failed,
        ),
        retryCount: Value(existing.retryCount + (incrementRetry ? 1 : 0)),
        lastError: Value(error),
        updatedAt: Value(DateTime.now().toUtc()),
      ),
    );
  }

  Future<void> _markItemBlocked(String itemId, String reason) async {
    await (db.update(db.syncItems)..where((s) => s.id.equals(itemId))).write(
      SyncItemsCompanion(
        syncStatus: const Value(SyncState.blocked),
        lastError: Value(reason),
        updatedAt: Value(DateTime.now().toUtc()),
      ),
    );
  }

  /// Safely reclassifies existing `PENDING`/`FAILED` outbox rows belonging to
  /// quarantined/orphaned records (or their descendants) as `BLOCKED` without
  /// deleting any data or attempting any network upload.
  Future<int> reclassifyBlockedOutboxItems(String wsId) async {
    final reasons = await loadBlockedEntityReasons();
    if (reasons.isEmpty) return 0;

    final candidates = await (db.select(db.syncItems)
          ..where(
            (s) =>
                (s.syncStatus.equals(SyncState.pending) |
                    s.syncStatus.equals(SyncState.failed)) &
                (s.workspaceId.equals(wsId) | s.workspaceId.isNull()),
          ))
        .get();

    var moved = 0;
    for (final item in candidates) {
      final key =
          '${SyncEntityMapper.normalizeEntityType(item.entityType)}:${item.entityId}';
      final reason = reasons[key];
      if (reason != null) {
        await _markItemBlocked(item.id, reason);
        moved++;
      }
    }
    return moved;
  }

  /// Computes the **transitively closed** map of blocked entities
  /// (`canonicalEntityType:localId` → human-readable reason) covering:
  /// 1. All `UNRESOLVED` / `QUARANTINED` rows in `integrity_issues`
  ///    (normalizing plural table names like `'examinations'` → `'examination'`).
  /// 2. Any local `examinations` row whose `patient_id` does not exist locally.
  /// 3. Every descendant record under any blocked patient, examination,
  ///    model run, model run result, or AI analysis.
  Future<Map<String, String>> loadBlockedEntityReasons() async {
    final reasons = <String, String>{};
    final queue = <({String entityType, String id, String rootReason})>[];

    void enqueue(String rawType, String id, String reason) {
      final norm = SyncEntityMapper.normalizeEntityType(rawType);
      final key = '$norm:$id';
      if (reasons.containsKey(key)) return;
      reasons[key] = reason;
      queue.add((entityType: norm, id: id, rootReason: reason));
    }

    final issues = await (db.select(db.integrityIssues)
          ..where(
            (i) =>
                i.resolutionStatus.equals('UNRESOLVED') |
                i.resolutionStatus.equals('QUARANTINED'),
          ))
        .get();
    for (final issue in issues) {
      if (issue.entityId != null && issue.entityId!.isNotEmpty) {
        final norm = SyncEntityMapper.normalizeEntityType(issue.entityType);
        enqueue(
          norm,
          issue.entityId!,
          'Blocked (${issue.resolutionStatus} ${issue.issueType}): $norm ${issue.entityId}.',
        );
      }
    }

    // Defensive check: also catch orphaned examinations missing their local patient.
    final orphanExams = await db
        .customSelect(
          'SELECT e.id, e.patient_id FROM examinations e '
          'LEFT JOIN patients p ON p.id = e.patient_id WHERE p.id IS NULL',
        )
        .get();
    for (final r in orphanExams) {
      final examId = r.read<String>('id');
      final patId = r.read<String>('patient_id');
      enqueue(
        SyncEntityType.examination,
        examId,
        'Blocked: parent patient $patId is missing locally (orphaned examination).',
      );
    }

    // BFS across all clinical parent → child FK relationships.
    while (queue.isNotEmpty) {
      final cur = queue.removeAt(0);
      final childReason =
          'Blocked transitively: ancestor ${cur.entityType} (${cur.id}) is quarantined/blocked.';

      final childrenQueries = switch (cur.entityType) {
        SyncEntityType.patient => [
          ('previous_medical_informations', 'patient_id', SyncEntityType.previousMedicalInformation),
          ('previous_medications', 'patient_id', SyncEntityType.previousMedication),
          ('previous_test_results', 'patient_id', SyncEntityType.previousTestResult),
          ('medical_documents', 'patient_id', SyncEntityType.medicalDocument),
          ('examinations', 'patient_id', SyncEntityType.examination),
        ],
        SyncEntityType.examination => [
          ('medical_images', 'examination_id', SyncEntityType.medicalImage),
          ('model_runs', 'examination_id', SyncEntityType.modelRun),
          ('ai_analyses', 'examination_id', SyncEntityType.aiAnalysis),
          ('evidence', 'examination_id', SyncEntityType.evidence),
          ('doctor_reviews', 'examination_id', SyncEntityType.doctorReview),
          ('final_reports', 'examination_id', SyncEntityType.finalReport),
          ('examination_amendments', 'examination_id', SyncEntityType.examinationAmendment),
        ],
        SyncEntityType.modelRun => [
          ('model_run_results', 'model_run_id', SyncEntityType.modelRunResult),
        ],
        SyncEntityType.modelRunResult => [
          ('model_findings', 'model_run_result_id', SyncEntityType.modelFinding),
        ],
        SyncEntityType.aiAnalysis => [
          ('evidence', 'analysis_id', SyncEntityType.evidence),
        ],
        _ => const <(String, String, String)>[],
      };

      for (final (table, fkCol, childType) in childrenQueries) {
        final rows = await db
            .customSelect(
              'SELECT id FROM $table WHERE $fkCol = ?',
              variables: [Variable.withString(cur.id)],
            )
            .get();
        for (final r in rows) {
          enqueue(childType, r.read<String>('id'), childReason);
        }
      }
    }

    return reasons;
  }

  Future<T> _retryTransient<T>(
    Future<T> Function() action,
    SyncCancellationToken cancel,
  ) async {
    var attempt = 0;
    while (true) {
      try {
        return await action();
      } on SyncRpcException catch (e) {
        if (!e.isTransient || attempt >= _maxTransientRetries || cancel.isCancelled) {
          rethrow;
        }
        attempt++;
        await Future<void>.delayed(Duration(milliseconds: 250 * attempt));
      }
    }
  }

  Future<SyncRunSummary> _finish(String wsId, SyncRunSummary summary) async {
    final existingRaw = await _outbox.getMetadata(_historyKey(wsId));
    final list = <Map<String, dynamic>>[summary.toJson()];
    if (existingRaw != null && existingRaw.isNotEmpty) {
      try {
        final prev = jsonDecode(existingRaw) as List<dynamic>;
        list.addAll(prev.cast<Map<String, dynamic>>());
      } catch (_) {}
    }
    final trimmed = list.take(_maxHistoryEntries).toList();
    await _outbox.setMetadata(
      _historyKey(wsId),
      jsonEncode(trimmed),
      workspaceId: wsId,
    );
    return summary;
  }

  Map<String, dynamic> _sanitizeLocalMap(Map<String, dynamic> row) {
    final copy = Map<String, dynamic>.from(row);
    for (final key in SyncEntityMapper.localOnlyKeys) {
      copy.remove(key);
    }
    return copy;
  }
}
