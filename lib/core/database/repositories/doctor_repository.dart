import 'package:drift/drift.dart';

import '../database.dart';
import '../sync/sync_outbox_service.dart';

class DoctorRepository {
  final WisteriaDatabase database;
  final SyncOutboxService _outbox;

  DoctorRepository(this.database) : _outbox = SyncOutboxService(database);

  Future<DoctorProfile?> getProfile() {
    return (database.select(database.doctorProfiles)
          ..where((d) => d.deletedAt.isNull())
          ..orderBy([(d) => OrderingTerm.asc(d.createdAt)])
          ..limit(1))
        .getSingleOrNull();
  }

  Future<DoctorProfile?> getProfileById(String id) {
    return (database.select(database.doctorProfiles)
          ..where((d) => d.id.equals(id) & d.deletedAt.isNull()))
        .getSingleOrNull();
  }

  Stream<DoctorProfile?> watchProfile() {
    return (database.select(database.doctorProfiles)
          ..where((d) => d.deletedAt.isNull())
          ..orderBy([(d) => OrderingTerm.asc(d.createdAt)])
          ..limit(1))
        .watchSingleOrNull();
  }

  Future<void> saveProfile({
    required String id,
    required String doctorName,
    String? specialization,
    String? clinicName,
    String? clinicAddress,
    String? clinicPhoneNumber,
    String? email,
    String? signature,
    String? documentPath,
    String? documentFileName,
    String? documentRelativePath,
    String? documentChecksum,
    int? documentByteCount,
  }) async {
    await database.transaction(() async {
      final now = DateTime.now().toUtc();
      final workspaceId = await _outbox.getOrCreateDefaultWorkspaceId();
      final existing = await (database.select(
        database.doctorProfiles,
      )..where((d) => d.id.equals(id))).getSingleOrNull();

      final cloudId = existing?.cloudId ??
          await _outbox.getOrCreateCloudId(
            entityType: SyncEntityType.doctorProfile,
            localId: id,
            workspaceId: workspaceId,
          );
      final nextRevision = (existing?.localRevision ?? 0) + 1;

      if (existing == null) {
        await database
            .into(database.doctorProfiles)
            .insert(
              DoctorProfilesCompanion.insert(
                id: id,
                doctorName: doctorName,
                specialization: Value(specialization),
                clinicName: Value(clinicName),
                clinicAddress: Value(clinicAddress),
                clinicPhoneNumber: Value(clinicPhoneNumber),
                email: Value(email),
                signature: Value(signature),
                documentPath: Value(documentPath),
                documentFileName: Value(documentFileName),
                documentRelativePath: Value(documentRelativePath),
                documentChecksum: Value(documentChecksum),
                documentByteCount: Value(documentByteCount),
                cloudId: Value(cloudId),
                workspaceId: Value(workspaceId),
                createdAt: Value(now),
                updatedAt: Value(now),
                localRevision: const Value(1),
                syncStatus: const Value(SyncState.pending),
              ),
            );
      } else {
        await (database.update(
          database.doctorProfiles,
        )..where((d) => d.id.equals(id))).write(
          DoctorProfilesCompanion(
            doctorName: Value(doctorName),
            specialization: Value(specialization),
            clinicName: Value(clinicName),
            clinicAddress: Value(clinicAddress),
            clinicPhoneNumber: Value(clinicPhoneNumber),
            email: Value(email),
            signature: Value(signature),
            documentPath: Value(documentPath),
            documentFileName: Value(documentFileName),
            documentRelativePath: documentRelativePath != null
                ? Value(documentRelativePath)
                : const Value.absent(),
            documentChecksum: documentChecksum != null
                ? Value(documentChecksum)
                : const Value.absent(),
            documentByteCount: documentByteCount != null
                ? Value(documentByteCount)
                : const Value.absent(),
            cloudId: Value(cloudId),
            workspaceId: Value(existing.workspaceId ?? workspaceId),
            updatedAt: Value(now),
            localRevision: Value(nextRevision),
            syncStatus: const Value(SyncState.pending),
          ),
        );
      }

      await _outbox.enqueueMutation(
        entityType: SyncEntityType.doctorProfile,
        entityId: id,
        cloudId: cloudId,
        workspaceId: existing?.workspaceId ?? workspaceId,
        operation: SyncOperation.upsert,
        localRevision: existing == null ? 1 : nextRevision,
        baseCloudVersion: existing?.lastSyncedVersion,
      );
    });
  }
}
