import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../database.dart';

/// Entity type constants persisted in `cloud_id_mappings`, `sync_items`, and
/// `sync_conflicts`.
class SyncEntityType {
  SyncEntityType._();

  static const String doctorProfile = 'doctor_profile';
  static const String patient = 'patient';
  static const String previousMedicalInformation =
      'previous_medical_information';
  static const String previousMedication = 'previous_medication';
  static const String previousTestResult = 'previous_test_result';
  static const String medicalDocument = 'medical_document';
  static const String examination = 'examination';
  static const String examinationAmendment = 'examination_amendment';
  static const String medicalImage = 'medical_image';
  static const String modelRun = 'model_run';
  static const String modelRunResult = 'model_run_result';
  static const String modelFinding = 'model_finding';
  static const String aiAnalysis = 'ai_analysis';
  static const String evidence = 'evidence';
  static const String doctorReview = 'doctor_review';
  static const String finalReport = 'final_report';
}

class SyncOperation {
  SyncOperation._();

  static const String upsert = 'UPSERT';
  static const String delete = 'DELETE';
  static const String archive = 'ARCHIVE';
  static const String restore = 'RESTORE';
  static const String mediaUpload = 'MEDIA_UPLOAD';
}

class SyncState {
  SyncState._();

  static const String pending = 'PENDING';
  static const String synced = 'SYNCED';
  static const String conflict = 'CONFLICT';
  static const String failed = 'FAILED';
  static const String blocked = 'BLOCKED';
  static const String localOnly = 'LOCAL_ONLY';
}

/// Manages stable cloud UUID mappings, default offline workspace metadata,
/// transactional sync outbox entries, and local conflict records.
///
/// This layer performs NO network calls and NO Supabase operations.
class SyncOutboxService {
  static const _uuid = Uuid();
  static const String _activeWorkspaceKey = 'active_workspace_id';

  final WisteriaDatabase db;

  SyncOutboxService(this.db);

  /// Returns true if [value] is a syntactically valid UUID (any version).
  static bool isValidUuid(String? value) {
    if (value == null || value.trim().isEmpty) return false;
    return Uuid.isValidUUID(fromString: value.trim());
  }

  /// Returns the active local workspace UUID, creating a default OFFLINE
  /// workspace if none exists yet. Idempotent.
  Future<String> getOrCreateDefaultWorkspaceId() async {
    final existingActive = await (db.select(
      db.localWorkspaces,
    )..where((w) => w.isActive.equals(true))).getSingleOrNull();
    if (existingActive != null) {
      return existingActive.id;
    }

    final anyWorkspace = await (db.select(
      db.localWorkspaces,
    )..limit(1)).getSingleOrNull();
    if (anyWorkspace != null) {
      await (db.update(
        db.localWorkspaces,
      )..where((w) => w.id.equals(anyWorkspace.id))).write(
        LocalWorkspacesCompanion(
          isActive: const Value(true),
          updatedAt: Value(DateTime.now().toUtc()),
        ),
      );
      return anyWorkspace.id;
    }

    final newId = _uuid.v4();
    final now = DateTime.now().toUtc();
    await db
        .into(db.localWorkspaces)
        .insert(
          LocalWorkspacesCompanion.insert(
            id: newId,
            name: const Value('Local Workspace'),
            mode: const Value('OFFLINE'),
            isActive: const Value(true),
            createdAt: Value(now),
            updatedAt: Value(now),
          ),
        );
    await db
        .into(db.syncMetadata)
        .insertOnConflictUpdate(
          SyncMetadataCompanion.insert(
            key: _activeWorkspaceKey,
            workspaceId: Value(newId),
            value: newId,
            updatedAt: Value(now),
          ),
        );
    return newId;
  }

  /// Returns a stable, persistent cloud UUID v4 for `(entityType, localId)`.
  ///
  /// - If a mapping already exists in `cloud_id_mappings`, it is always reused.
  /// - If [localId] is already a valid UUID, it is preserved as the `cloudId`.
  /// - Otherwise (e.g. `local-doctor`, `patient-<microseconds>`), a new UUID v4
  ///   is generated once and persisted permanently in `cloud_id_mappings`.
  Future<String> getOrCreateCloudId({
    required String entityType,
    required String localId,
    String? workspaceId,
  }) async {
    final existing =
        await (db.select(db.cloudIdMappings)..where(
              (m) =>
                  m.entityType.equals(entityType) & m.localId.equals(localId),
            ))
            .getSingleOrNull();
    if (existing != null) {
      return existing.cloudId;
    }

    final resolvedWorkspaceId =
        workspaceId ?? await getOrCreateDefaultWorkspaceId();
    final cloudId = isValidUuid(localId) ? localId : _uuid.v4();

    await db
        .into(db.cloudIdMappings)
        .insertOnConflictUpdate(
          CloudIdMappingsCompanion.insert(
            entityType: entityType,
            localId: localId,
            cloudId: cloudId,
            workspaceId: Value(resolvedWorkspaceId),
            createdAt: Value(DateTime.now().toUtc()),
          ),
        );

    return cloudId;
  }

  /// Records or coalesces a pending outbox mutation. Must be called inside the
  /// same transaction as the clinical entity mutation so outbox state stays
  /// consistent with local records.
  Future<void> enqueueMutation({
    required String entityType,
    required String entityId,
    required String cloudId,
    String? workspaceId,
    String operation = SyncOperation.upsert,
    required int localRevision,
    int? baseCloudVersion,
    String? payloadJson,
  }) async {
    final now = DateTime.now().toUtc();
    final resolvedWorkspaceId =
        workspaceId ?? await getOrCreateDefaultWorkspaceId();

    final existingPending =
        await (db.select(db.syncItems)
              ..where(
                (s) =>
                    s.entityType.equals(entityType) &
                    s.entityId.equals(entityId) &
                    s.operation.equals(operation) &
                    s.syncStatus.equals(SyncState.pending),
              )
              ..limit(1))
            .getSingleOrNull();

    if (existingPending != null) {
      await (db.update(
        db.syncItems,
      )..where((s) => s.id.equals(existingPending.id))).write(
        SyncItemsCompanion(
          cloudId: Value(cloudId),
          workspaceId: Value(resolvedWorkspaceId),
          localVersion: Value(localRevision),
          // Preserve the earliest known server base version for optimistic CAS.
          baseCloudVersion: existingPending.baseCloudVersion != null
              ? const Value.absent()
              : Value(baseCloudVersion),
          payloadJson: payloadJson != null
              ? Value(payloadJson)
              : const Value.absent(),
          updatedAt: Value(now),
        ),
      );
      return;
    }

    await db
        .into(db.syncItems)
        .insert(
          SyncItemsCompanion.insert(
            id: _uuid.v4(),
            entityId: entityId,
            entityType: entityType,
            localVersion: localRevision,
            cloudVersion: Value(baseCloudVersion),
            syncStatus: SyncState.pending,
            updatedAt: now,
            cloudId: Value(cloudId),
            workspaceId: Value(resolvedWorkspaceId),
            operation: Value(operation),
            baseCloudVersion: Value(baseCloudVersion),
            payloadJson: Value(payloadJson),
            retryCount: const Value(0),
            createdAt: Value(now),
          ),
        );
  }

  /// Records a synchronization conflict snapshot for future manual resolution.
  Future<String> recordConflict({
    String? workspaceId,
    required String entityType,
    required String entityId,
    String? cloudId,
    required int localRevision,
    required int cloudVersion,
    required String localSnapshotJson,
    required String cloudSnapshotJson,
  }) async {
    final id = _uuid.v4();
    final now = DateTime.now().toUtc();
    await db
        .into(db.syncConflicts)
        .insert(
          SyncConflictsCompanion.insert(
            id: id,
            workspaceId: Value(workspaceId),
            entityType: entityType,
            entityId: entityId,
            cloudId: Value(cloudId),
            localRevision: localRevision,
            cloudVersion: cloudVersion,
            localSnapshotJson: localSnapshotJson,
            cloudSnapshotJson: cloudSnapshotJson,
            status: const Value('OPEN'),
            detectedAt: Value(now),
          ),
        );
    return id;
  }

  Future<List<SyncItem>> getPendingItems() {
    return (db.select(db.syncItems)
          ..where((s) => s.syncStatus.equals(SyncState.pending))
          ..orderBy([(s) => OrderingTerm.asc(s.createdAt)]))
        .get();
  }

  Future<List<SyncConflict>> getOpenConflicts() {
    return (db.select(db.syncConflicts)
          ..where((c) => c.status.equals('OPEN'))
          ..orderBy([(c) => OrderingTerm.desc(c.detectedAt)]))
        .get();
  }

  Future<void> setMetadata(
    String key,
    String value, {
    String? workspaceId,
  }) async {
    await db
        .into(db.syncMetadata)
        .insertOnConflictUpdate(
          SyncMetadataCompanion.insert(
            key: key,
            workspaceId: Value(workspaceId),
            value: value,
            updatedAt: Value(DateTime.now().toUtc()),
          ),
        );
  }

  Future<String?> getMetadata(String key) async {
    final row = await (db.select(
      db.syncMetadata,
    )..where((m) => m.key.equals(key))).getSingleOrNull();
    return row?.value;
  }
}
