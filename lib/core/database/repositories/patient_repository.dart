import 'package:drift/drift.dart';

import '../database.dart';
import '../sync/sync_outbox_service.dart';
import 'examination_repository.dart';

class PatientRepository {
  final WisteriaDatabase database;
  final SyncOutboxService _outbox;

  PatientRepository(this.database) : _outbox = SyncOutboxService(database);

  Future<List<Patient>> getAllPatients({bool includeArchived = false}) {
    final query = database.select(database.patients)
      ..where((patient) {
        final notDeleted = patient.deletedAt.isNull();
        return includeArchived
            ? notDeleted
            : notDeleted & patient.archivedAt.isNull();
      });
    return query.get();
  }

  Future<List<Patient>> getArchivedPatients() {
    return (database.select(database.patients)
          ..where(
            (patient) =>
                patient.deletedAt.isNull() & patient.archivedAt.isNotNull(),
          )
          ..orderBy([(patient) => OrderingTerm.desc(patient.archivedAt)]))
        .get();
  }

  Future<Patient?> getPatientById(String id) {
    return (database.select(
      database.patients,
    )..where((patient) => patient.id.equals(id))).getSingleOrNull();
  }

  Future<void> createPatient({
    required String id,
    required String name,
    String? phoneNumber,
    int? age,
    DateTime? dateOfBirth,
    String? bloodGroup,
    String? gender,
    String? otherContact,
    String? address,
  }) async {
    await database.transaction(() async {
      final now = DateTime.now().toUtc();
      final workspaceId = await _outbox.getOrCreateDefaultWorkspaceId();
      final cloudId = await _outbox.getOrCreateCloudId(
        entityType: SyncEntityType.patient,
        localId: id,
        workspaceId: workspaceId,
      );

      await database
          .into(database.patients)
          .insert(
            PatientsCompanion.insert(
              id: id,
              name: name,
              phoneNumber: Value(phoneNumber),
              age: Value(age),
              dateOfBirth: Value(dateOfBirth),
              bloodGroup: Value(bloodGroup),
              gender: Value(gender),
              otherContact: Value(otherContact),
              address: Value(address),
              cloudId: Value(cloudId),
              workspaceId: Value(workspaceId),
              createdAt: Value(now),
              updatedAt: Value(now),
              localRevision: const Value(1),
              syncStatus: const Value(SyncState.pending),
            ),
          );

      await _outbox.enqueueMutation(
        entityType: SyncEntityType.patient,
        entityId: id,
        cloudId: cloudId,
        workspaceId: workspaceId,
        operation: SyncOperation.upsert,
        localRevision: 1,
      );
    });
  }

  Future<bool> updatePatient({
    required String id,
    required String name,
    String? phoneNumber,
    int? age,
    DateTime? dateOfBirth,
    String? bloodGroup,
    String? gender,
    String? otherContact,
    String? address,
  }) async {
    return database.transaction(() async {
      final existing = await getPatientById(id);
      if (existing == null || existing.deletedAt != null) return false;

      final now = DateTime.now().toUtc();
      final workspaceId =
          existing.workspaceId ?? await _outbox.getOrCreateDefaultWorkspaceId();
      final cloudId = existing.cloudId ??
          await _outbox.getOrCreateCloudId(
            entityType: SyncEntityType.patient,
            localId: id,
            workspaceId: workspaceId,
          );
      final nextRevision = existing.localRevision + 1;

      final updatedRows =
          await (database.update(
            database.patients,
          )..where((patient) => patient.id.equals(id))).write(
            PatientsCompanion(
              name: Value(name),
              phoneNumber: Value(phoneNumber),
              age: Value(age),
              dateOfBirth: Value(dateOfBirth),
              bloodGroup: Value(bloodGroup),
              gender: Value(gender),
              otherContact: Value(otherContact),
              address: Value(address),
              cloudId: Value(cloudId),
              workspaceId: Value(workspaceId),
              updatedAt: Value(now),
              localRevision: Value(nextRevision),
              syncStatus: const Value(SyncState.pending),
            ),
          );

      if (updatedRows > 0) {
        await _outbox.enqueueMutation(
          entityType: SyncEntityType.patient,
          entityId: id,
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

  /// Safely archives a patient without deleting or modifying any examinations,
  /// medical documents, images, or AI results.
  Future<bool> archivePatient(String id) async {
    return database.transaction(() async {
      final existing = await getPatientById(id);
      if (existing == null || existing.deletedAt != null) return false;
      if (existing.archivedAt != null) return true;

      final now = DateTime.now().toUtc();
      final workspaceId =
          existing.workspaceId ?? await _outbox.getOrCreateDefaultWorkspaceId();
      final cloudId = existing.cloudId ??
          await _outbox.getOrCreateCloudId(
            entityType: SyncEntityType.patient,
            localId: id,
            workspaceId: workspaceId,
          );
      final nextRevision = existing.localRevision + 1;

      final updated =
          await (database.update(
            database.patients,
          )..where((p) => p.id.equals(id))).write(
            PatientsCompanion(
              archivedAt: Value(now),
              cloudId: Value(cloudId),
              workspaceId: Value(workspaceId),
              updatedAt: Value(now),
              localRevision: Value(nextRevision),
              syncStatus: const Value(SyncState.pending),
            ),
          );

      if (updated > 0) {
        await _outbox.enqueueMutation(
          entityType: SyncEntityType.patient,
          entityId: id,
          cloudId: cloudId,
          workspaceId: workspaceId,
          operation: SyncOperation.archive,
          localRevision: nextRevision,
          baseCloudVersion: existing.lastSyncedVersion,
        );
      }

      return updated > 0;
    });
  }

  /// Restores a previously archived patient back to active directories.
  Future<bool> restoreArchivedPatient(String id) async {
    return database.transaction(() async {
      final existing = await getPatientById(id);
      if (existing == null || existing.deletedAt != null) return false;
      if (existing.archivedAt == null) return true;

      final now = DateTime.now().toUtc();
      final workspaceId =
          existing.workspaceId ?? await _outbox.getOrCreateDefaultWorkspaceId();
      final cloudId = existing.cloudId ??
          await _outbox.getOrCreateCloudId(
            entityType: SyncEntityType.patient,
            localId: id,
            workspaceId: workspaceId,
          );
      final nextRevision = existing.localRevision + 1;

      final updated =
          await (database.update(
            database.patients,
          )..where((p) => p.id.equals(id))).write(
            PatientsCompanion(
              archivedAt: const Value(null),
              cloudId: Value(cloudId),
              workspaceId: Value(workspaceId),
              updatedAt: Value(now),
              localRevision: Value(nextRevision),
              syncStatus: const Value(SyncState.pending),
            ),
          );

      if (updated > 0) {
        await _outbox.enqueueMutation(
          entityType: SyncEntityType.patient,
          entityId: id,
          cloudId: cloudId,
          workspaceId: workspaceId,
          operation: SyncOperation.restore,
          localRevision: nextRevision,
          baseCloudVersion: existing.lastSyncedVersion,
        );
      }

      return updated > 0;
    });
  }

  /// Returns whether the patient has any finalized (`COMPLETED`) examinations.
  Future<bool> hasCompletedExaminations(String id) async {
    final exams = await (database.select(
      database.examinations,
    )..where((e) => e.patientId.equals(id))).get();
    return exams.any((e) => ExaminationRepository.isFinalizedStatus(e.status));
  }

  /// Hard deletion is only allowed when the patient has NO medical documents,
  /// NO completed examinations, and NO associated clinical child rows.
  /// Use [archivePatient] instead to preserve clinical records safely.
  Future<bool> deletePatient(String id) async {
    return database.transaction(() async {
      final existing = await getPatientById(id);
      if (existing == null) return false;

      if (await (database.select(database.medicalDocuments)
                ..where((d) => d.patientId.equals(id))
                ..limit(1))
              .getSingleOrNull() !=
          null) {
        throw StateError(
          'Remove the patient’s medical documents first to preserve source files and evidence.',
        );
      }

      final exams = await (database.select(
        database.examinations,
      )..where((e) => e.patientId.equals(id))).get();
      if (exams.any((e) => ExaminationRepository.isFinalizedStatus(e.status))) {
        throw StateError(
          'This patient has completed examinations and cannot be permanently deleted. Archive the patient instead to preserve finalized clinical records.',
        );
      }
      if (exams.isNotEmpty) {
        throw StateError(
          'This patient has associated examinations and cannot be permanently deleted. Archive the patient instead to avoid orphaned records.',
        );
      }

      final hasPrevInfo = await (database.select(
        database.previousMedicalInformations,
      )..where((r) => r.patientId.equals(id))..limit(1)).getSingleOrNull();
      final hasPrevMeds = await (database.select(
        database.previousMedications,
      )..where((r) => r.patientId.equals(id))..limit(1)).getSingleOrNull();
      final hasPrevTests = await (database.select(
        database.previousTestResults,
      )..where((r) => r.patientId.equals(id))..limit(1)).getSingleOrNull();
      if (hasPrevInfo != null || hasPrevMeds != null || hasPrevTests != null) {
        throw StateError(
          'This patient has associated medical history records and cannot be permanently deleted. Archive the patient instead.',
        );
      }

      final workspaceId =
          existing.workspaceId ?? await _outbox.getOrCreateDefaultWorkspaceId();
      final cloudId = existing.cloudId ??
          await _outbox.getOrCreateCloudId(
            entityType: SyncEntityType.patient,
            localId: id,
            workspaceId: workspaceId,
          );

      final deletedRows = await (database.delete(
        database.patients,
      )..where((patient) => patient.id.equals(id))).go();

      if (deletedRows > 0 && existing.lastSyncedVersion != null) {
        await _outbox.enqueueMutation(
          entityType: SyncEntityType.patient,
          entityId: id,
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

  Future<List<Patient>> searchPatients(
    String query, {
    bool includeArchived = false,
  }) {
    final searchQuery = '%${query.trim()}%';

    return (database.select(database.patients)
          ..where((patient) {
            final matches =
                patient.name.like(searchQuery) |
                patient.id.like(searchQuery) |
                patient.phoneNumber.like(searchQuery);
            final notDeleted = patient.deletedAt.isNull();
            final scope = includeArchived
                ? notDeleted
                : notDeleted & patient.archivedAt.isNull();
            return scope & matches;
          })
          ..orderBy([(patient) => OrderingTerm.asc(patient.name)]))
        .get();
  }
}
