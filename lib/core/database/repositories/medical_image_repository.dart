import 'package:drift/drift.dart';

import '../database.dart';
import '../sync/sync_outbox_service.dart';
import 'examination_repository.dart';

class MedicalImageRepository {
  final WisteriaDatabase database;
  final SyncOutboxService _outbox;

  MedicalImageRepository(this.database)
    : _outbox = SyncOutboxService(database);

  Future<void> _ensureNotFinalized(String examinationId) async {
    final exam =
        await (database.select(
          database.examinations,
        )..where((e) => e.id.equals(examinationId))).getSingleOrNull();
    if (exam != null && ExaminationRepository.isFinalizedStatus(exam.status)) {
      throw StateError(
        'Cannot modify medical images on a finalized examination.',
      );
    }
  }

  Future<List<MedicalImage>> getImagesForExamination(String examinationId) {
    return (database.select(database.medicalImages)
          ..where(
            (image) =>
                image.examinationId.equals(examinationId) &
                image.deletedAt.isNull(),
          )
          ..orderBy([(image) => OrderingTerm.asc(image.clinicalDate)]))
        .get();
  }

  Future<MedicalImage?> getImageById(String imageId) {
    return (database.select(
      database.medicalImages,
    )..where((image) => image.id.equals(imageId))).getSingleOrNull();
  }

  Future<void> createMedicalImage({
    required String id,
    required String examinationId,
    required String filePath,
    required String originalFileName,
    required String fileFormat,
    required String modality,
    required DateTime clinicalDate,
    String? relativePath,
    String? checksum,
    int? byteCount,
  }) async {
    await database.transaction(() async {
      await _ensureNotFinalized(examinationId);
      final now = DateTime.now().toUtc();
      final workspaceId = await _outbox.getOrCreateDefaultWorkspaceId();
      final cloudId = await _outbox.getOrCreateCloudId(
        entityType: SyncEntityType.medicalImage,
        localId: id,
        workspaceId: workspaceId,
      );

      await database
          .into(database.medicalImages)
          .insert(
            MedicalImagesCompanion.insert(
              id: id,
              examinationId: examinationId,
              filePath: filePath,
              originalFileName: originalFileName,
              fileFormat: fileFormat,
              modality: modality,
              clinicalDate: clinicalDate,
              relativePath: Value(relativePath),
              checksum: Value(checksum),
              byteCount: Value(byteCount),
              cloudId: Value(cloudId),
              workspaceId: Value(workspaceId),
              createdAt: Value(now),
              updatedAt: Value(now),
              localRevision: const Value(1),
              syncStatus: const Value(SyncState.pending),
            ),
          );

      await _outbox.enqueueMutation(
        entityType: SyncEntityType.medicalImage,
        entityId: id,
        cloudId: cloudId,
        workspaceId: workspaceId,
        operation: SyncOperation.upsert,
        localRevision: 1,
      );
    });
  }

  Future<bool> deleteMedicalImage(String imageId) async {
    return database.transaction(() async {
      final existing = await getImageById(imageId);
      if (existing == null) return false;

      await _ensureNotFinalized(existing.examinationId);

      // Protect historical inference runs from losing their source image FK.
      final referencingRun = await (database.select(database.modelRuns)
            ..where((r) => r.inputImageId.equals(imageId))
            ..limit(1))
          .getSingleOrNull();
      if (referencingRun != null) {
        throw StateError(
          'Cannot delete a medical image that is referenced by an existing inference run.',
        );
      }

      final workspaceId =
          existing.workspaceId ?? await _outbox.getOrCreateDefaultWorkspaceId();
      final cloudId = existing.cloudId ??
          await _outbox.getOrCreateCloudId(
            entityType: SyncEntityType.medicalImage,
            localId: imageId,
            workspaceId: workspaceId,
          );

      final deletedRows = await (database.delete(
        database.medicalImages,
      )..where((image) => image.id.equals(imageId))).go();

      if (deletedRows > 0 && existing.lastSyncedVersion != null) {
        await _outbox.enqueueMutation(
          entityType: SyncEntityType.medicalImage,
          entityId: imageId,
          cloudId: cloudId,
          workspaceId: workspaceId,
          operation: SyncOperation.delete,
          localRevision: existing.localRevision + 1,
          baseCloudVersion: existing.lastSyncedVersion,
        );
      }

      return deletedRows > 0;
    });
  }
}
