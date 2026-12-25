import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../database.dart';
import '../sync/sync_outbox_service.dart';

class ExaminationRepository {
  static const _uuid = Uuid();
  final WisteriaDatabase database;
  final SyncOutboxService _outbox;

  ExaminationRepository(this.database) : _outbox = SyncOutboxService(database);

  static bool isFinalizedStatus(String? status) =>
      status?.trim().toUpperCase() == 'COMPLETED';

  Future<bool> isFinalized(String examinationId) async {
    final exam = await getExaminationById(examinationId);
    return exam != null && isFinalizedStatus(exam.status);
  }

  Future<void> _ensureNotFinalized(String examinationId) async {
    if (await isFinalized(examinationId)) {
      throw StateError(
        'This examination is finalized and read-only. Further edits are blocked.',
      );
    }
  }

  Future<List<Examination>> getExaminationsForPatient(String patientId) {
    return (database.select(database.examinations)
          ..where(
            (examination) =>
                examination.patientId.equals(patientId) &
                examination.deletedAt.isNull(),
          )
          ..orderBy([
            (examination) => OrderingTerm.desc(examination.examinationDate),
          ]))
        .get();
  }

  Future<Examination?> getExaminationById(String examinationId) {
    return (database.select(database.examinations)
          ..where((examination) => examination.id.equals(examinationId)))
        .getSingleOrNull();
  }

  Future<void> createExamination({
    required String id,
    required String patientId,
    required String examinationType,
    required DateTime dateTime,
    String? doctorNotes,
    required String previousDataRange,
  }) async {
    await database.transaction(() async {
      final now = DateTime.now().toUtc();
      final workspaceId = await _outbox.getOrCreateDefaultWorkspaceId();
      final cloudId = await _outbox.getOrCreateCloudId(
        entityType: SyncEntityType.examination,
        localId: id,
        workspaceId: workspaceId,
      );

      await database
          .into(database.examinations)
          .insert(
            ExaminationsCompanion.insert(
              id: id,
              patientId: patientId,
              examinationType: examinationType,
              examinationDate: dateTime,
              doctorNotes: Value(doctorNotes),
              previousDataRange: previousDataRange,
              status: 'DRAFT',
              cloudId: Value(cloudId),
              workspaceId: Value(workspaceId),
              createdAt: Value(now),
              updatedAt: Value(now),
              localRevision: const Value(1),
              syncStatus: const Value(SyncState.pending),
            ),
          );

      await _outbox.enqueueMutation(
        entityType: SyncEntityType.examination,
        entityId: id,
        cloudId: cloudId,
        workspaceId: workspaceId,
        operation: SyncOperation.upsert,
        localRevision: 1,
      );
    });
  }

  Future<bool> updateDoctorNotes({
    required String examinationId,
    required String doctorNotes,
  }) async {
    return database.transaction(() async {
      await _ensureNotFinalized(examinationId);
      final existing = await getExaminationById(examinationId);
      if (existing == null) return false;

      final now = DateTime.now().toUtc();
      final workspaceId =
          existing.workspaceId ?? await _outbox.getOrCreateDefaultWorkspaceId();
      final cloudId = existing.cloudId ??
          await _outbox.getOrCreateCloudId(
            entityType: SyncEntityType.examination,
            localId: examinationId,
            workspaceId: workspaceId,
          );
      final nextRevision = existing.localRevision + 1;

      final updatedRows =
          await (database.update(
            database.examinations,
          )..where((examination) => examination.id.equals(examinationId))).write(
            ExaminationsCompanion(
              doctorNotes: Value(doctorNotes),
              cloudId: Value(cloudId),
              workspaceId: Value(workspaceId),
              updatedAt: Value(now),
              localRevision: Value(nextRevision),
              syncStatus: const Value(SyncState.pending),
            ),
          );

      if (updatedRows > 0) {
        await _outbox.enqueueMutation(
          entityType: SyncEntityType.examination,
          entityId: examinationId,
          cloudId: cloudId,
          workspaceId: workspaceId,
          operation: SyncOperation.upsert,
          localRevision: nextRevision,
          baseCloudVersion: existing.lastSyncedVersion,
        );
      }

      return updatedRows > 0;
    });
  }

  Future<bool> updateExamination({
    required String examinationId,
    String? doctorNotes,
    String? status,
    String? previousDataRange,
  }) async {
    return database.transaction(() async {
      await _ensureNotFinalized(examinationId);
      final existing = await getExaminationById(examinationId);
      if (existing == null) return false;

      final now = DateTime.now().toUtc();
      final workspaceId =
          existing.workspaceId ?? await _outbox.getOrCreateDefaultWorkspaceId();
      final cloudId = existing.cloudId ??
          await _outbox.getOrCreateCloudId(
            entityType: SyncEntityType.examination,
            localId: examinationId,
            workspaceId: workspaceId,
          );
      final nextRevision = existing.localRevision + 1;

      final companion = ExaminationsCompanion(
        doctorNotes: doctorNotes != null
            ? Value(doctorNotes)
            : const Value.absent(),
        status: status != null ? Value(status) : const Value.absent(),
        previousDataRange: previousDataRange != null
            ? Value(previousDataRange)
            : const Value.absent(),
        cloudId: Value(cloudId),
        workspaceId: Value(workspaceId),
        updatedAt: Value(now),
        localRevision: Value(nextRevision),
        syncStatus: const Value(SyncState.pending),
      );

      final updatedRows =
          await (database.update(
            database.examinations,
          )..where((examination) => examination.id.equals(examinationId))).write(
            companion,
          );

      if (updatedRows > 0) {
        await _outbox.enqueueMutation(
          entityType: SyncEntityType.examination,
          entityId: examinationId,
          cloudId: cloudId,
          workspaceId: workspaceId,
          operation: SyncOperation.upsert,
          localRevision: nextRevision,
          baseCloudVersion: existing.lastSyncedVersion,
        );
      }

      return updatedRows > 0;
    });
  }

  /// Appends an explicit addendum/amendment linked to an examination without
  /// modifying the historical examination row, images, runs, AI analyses, or
  /// finalized doctor reviews.
  Future<ExaminationAmendment> addAmendment({
    required String examinationId,
    String? authorDoctorId,
    required String amendmentType,
    required String reason,
    required String content,
  }) async {
    if (reason.trim().isEmpty || content.trim().isEmpty) {
      throw const FormatException('Amendment reason and content are required.');
    }
    return database.transaction(() async {
      final exam = await getExaminationById(examinationId);
      if (exam == null) {
        throw StateError('Examination not found.');
      }

      final id = _uuid.v4();
      final now = DateTime.now().toUtc();
      final workspaceId =
          exam.workspaceId ?? await _outbox.getOrCreateDefaultWorkspaceId();
      final cloudId = await _outbox.getOrCreateCloudId(
        entityType: SyncEntityType.examinationAmendment,
        localId: id,
        workspaceId: workspaceId,
      );

      await database
          .into(database.examinationAmendments)
          .insert(
            ExaminationAmendmentsCompanion.insert(
              id: id,
              examinationId: examinationId,
              authorDoctorId: Value(authorDoctorId),
              amendmentType: amendmentType.trim(),
              reason: reason.trim(),
              content: content.trim(),
              authoredAt: now,
              cloudId: Value(cloudId),
              workspaceId: Value(workspaceId),
              createdAt: Value(now),
              updatedAt: Value(now),
              localRevision: const Value(1),
              syncStatus: const Value(SyncState.pending),
            ),
          );

      await _outbox.enqueueMutation(
        entityType: SyncEntityType.examinationAmendment,
        entityId: id,
        cloudId: cloudId,
        workspaceId: workspaceId,
        operation: SyncOperation.upsert,
        localRevision: 1,
      );

      return (database.select(
        database.examinationAmendments,
      )..where((a) => a.id.equals(id))).getSingle();
    });
  }

  Future<List<ExaminationAmendment>> getAmendmentsForExamination(
    String examinationId,
  ) {
    return (database.select(database.examinationAmendments)
          ..where((a) => a.examinationId.equals(examinationId))
          ..orderBy([(a) => OrderingTerm.desc(a.authoredAt)]))
        .get();
  }
}
