import 'dart:convert';

import 'package:drift/drift.dart';

import '../database/database.dart';
import '../database/sync/sync_outbox_service.dart';
import 'file_sync_interfaces.dart';

/// Explicit dependency-ordered mapping between local Drift v6 clinical tables
/// and deployed Phase 3 PostgreSQL RPC contracts.
///
/// Strict boundaries:
/// - Never transmits local-only columns (`document_path`, `file_path`,
///   `pages_json`, `failure`, `local_revision`, `last_synced_version`,
///   `sync_status`, `last_synced_at`, `file_sync_status`,
///   `document_file_sync_status`).
/// - Preserves legacy local primary keys (`local-doctor`, `patient-<ts>`) via
///   `cloud_id_mappings`.
/// - Marks file-bearing records `METADATA_ONLY` (never `SYNCED`) until Phase 6
///   binary transfer completes.
class SyncEntityMapper {
  SyncEntityMapper._();

  static const List<String> entityDependencyOrder = [
    SyncEntityType.doctorProfile,
    SyncEntityType.patient,
    SyncEntityType.previousMedicalInformation,
    SyncEntityType.previousMedication,
    SyncEntityType.previousTestResult,
    SyncEntityType.medicalDocument,
    SyncEntityType.examination,
    SyncEntityType.medicalImage,
    SyncEntityType.modelRun,
    SyncEntityType.modelRunResult,
    SyncEntityType.modelFinding,
    SyncEntityType.aiAnalysis,
    SyncEntityType.evidence,
    SyncEntityType.doctorReview,
    SyncEntityType.finalReport,
    SyncEntityType.examinationAmendment,
  ];

  static const Map<String, String> tableByEntityType = {
    SyncEntityType.doctorProfile: 'doctor_profiles',
    SyncEntityType.patient: 'patients',
    SyncEntityType.previousMedicalInformation: 'previous_medical_informations',
    SyncEntityType.previousMedication: 'previous_medications',
    SyncEntityType.previousTestResult: 'previous_test_results',
    SyncEntityType.medicalDocument: 'medical_documents',
    SyncEntityType.examination: 'examinations',
    SyncEntityType.medicalImage: 'medical_images',
    SyncEntityType.modelRun: 'model_runs',
    SyncEntityType.modelRunResult: 'model_run_results',
    SyncEntityType.modelFinding: 'model_findings',
    SyncEntityType.aiAnalysis: 'ai_analyses',
    SyncEntityType.evidence: 'evidence',
    SyncEntityType.doctorReview: 'doctor_reviews',
    SyncEntityType.finalReport: 'final_reports',
    SyncEntityType.examinationAmendment: 'examination_amendments',
  };

  static const Set<String> mutableEntityTypes = {
    SyncEntityType.doctorProfile,
    SyncEntityType.patient,
    SyncEntityType.previousMedicalInformation,
    SyncEntityType.previousMedication,
    SyncEntityType.previousTestResult,
    SyncEntityType.medicalDocument,
    SyncEntityType.examination, // Draft only — COMPLETED is immutable.
  };

  static const Set<String> immutableEntityTypes = {
    SyncEntityType.medicalImage,
    SyncEntityType.modelRun,
    SyncEntityType.modelRunResult,
    SyncEntityType.modelFinding,
    SyncEntityType.aiAnalysis,
    SyncEntityType.evidence,
    SyncEntityType.doctorReview,
    SyncEntityType.finalReport,
    SyncEntityType.examinationAmendment,
  };

  static const Set<String> archivableEntityTypes = {
    SyncEntityType.patient,
    SyncEntityType.medicalDocument,
  };

  static const Set<String> localOnlyKeys = {
    'workspace_id',
    'cloud_id',
    'local_revision',
    'last_synced_version',
    'sync_status',
    'last_synced_at',
    'document_path',
    'file_path',
    'pages_json',
    'failure',
    'file_sync_status',
    'document_file_sync_status',
  };

  /// Normalizes singular `SyncEntityType` names and plural SQLite table names
  /// (e.g. `'examinations'` recorded by `PRAGMA foreign_key_check`) to a single
  /// canonical entity type identifier.
  static String normalizeEntityType(String raw) {
    final lower = raw.trim().toLowerCase();
    return switch (lower) {
      'doctor_profiles' || 'doctor_profile' => SyncEntityType.doctorProfile,
      'patients' || 'patient' => SyncEntityType.patient,
      'previous_medical_informations' ||
      'previous_medical_information' => SyncEntityType.previousMedicalInformation,
      'previous_medications' ||
      'previous_medication' => SyncEntityType.previousMedication,
      'previous_test_results' ||
      'previous_test_result' => SyncEntityType.previousTestResult,
      'medical_documents' ||
      'medical_document' => SyncEntityType.medicalDocument,
      'examinations' || 'examination' => SyncEntityType.examination,
      'examination_amendments' ||
      'examination_amendment' => SyncEntityType.examinationAmendment,
      'medical_images' || 'medical_image' => SyncEntityType.medicalImage,
      'model_runs' || 'model_run' => SyncEntityType.modelRun,
      'model_run_results' || 'model_run_result' => SyncEntityType.modelRunResult,
      'model_findings' || 'model_finding' => SyncEntityType.modelFinding,
      'ai_analyses' || 'ai_analysis' => SyncEntityType.aiAnalysis,
      'evidence' => SyncEntityType.evidence,
      'doctor_reviews' || 'doctor_review' => SyncEntityType.doctorReview,
      'final_reports' || 'final_report' => SyncEntityType.finalReport,
      _ => lower,
    };
  }

  static int orderOf(String entityType) {
    final idx = entityDependencyOrder.indexOf(entityType);
    return idx < 0 ? 999 : idx;
  }

  static bool isMutable(String entityType) =>
      mutableEntityTypes.contains(entityType);

  static bool isImmutable(String entityType) =>
      immutableEntityTypes.contains(entityType);

  static bool supportsArchiveOrDelete(String entityType) =>
      archivableEntityTypes.contains(entityType);

  /// Loads a raw local row map for `(entityType, localId)`.
  static Future<Map<String, dynamic>?> readLocalRow(
    WisteriaDatabase db,
    String entityType,
    String localId,
  ) async {
    final table = tableByEntityType[entityType];
    if (table == null) return null;
    final row = await db
        .customSelect(
          'SELECT * FROM $table WHERE id = ? LIMIT 1',
          variables: [Variable.withString(localId)],
        )
        .getSingleOrNull();
    return row?.data;
  }

  /// Resolves a local foreign key to its persistent cloud UUID using
  /// `cloud_id_mappings`, creating one if missing.
  static Future<String?> resolveCloudIdForFk(
    WisteriaDatabase db,
    SyncOutboxService outbox, {
    required String entityType,
    required String? localId,
    required String workspaceId,
  }) async {
    if (localId == null || localId.trim().isEmpty) return null;
    final table = tableByEntityType[entityType];
    if (table != null) {
      final row = await db
          .customSelect(
            'SELECT cloud_id FROM $table WHERE id = ? LIMIT 1',
            variables: [Variable.withString(localId)],
          )
          .getSingleOrNull();
      final existing = row?.readNullable<String>('cloud_id');
      if (existing != null && existing.isNotEmpty) {
        return existing;
      }
    }
    return outbox.getOrCreateCloudId(
      entityType: entityType,
      localId: localId,
      workspaceId: workspaceId,
    );
  }

  /// Resolves a remote cloud UUID back to the existing local primary key
  /// (preserving legacy IDs like `local-doctor`), or returns `cloudId` when
  /// creating a new record from the cloud.
  static Future<String?> findLocalIdForCloudId(
    WisteriaDatabase db, {
    required String entityType,
    required String? cloudId,
  }) async {
    if (cloudId == null || cloudId.isEmpty) return null;
    final mapped = await (db.select(db.cloudIdMappings)
          ..where(
            (m) => m.entityType.equals(entityType) & m.cloudId.equals(cloudId),
          ))
        .getSingleOrNull();
    if (mapped != null) return mapped.localId;

    final table = tableByEntityType[entityType];
    if (table != null) {
      final byCloud = await db
          .customSelect(
            'SELECT id FROM $table WHERE cloud_id = ? OR id = ? LIMIT 1',
            variables: [Variable.withString(cloudId), Variable.withString(cloudId)],
          )
          .getSingleOrNull();
      if (byCloud != null) return byCloud.read<String>('id');
    }
    return null;
  }

  /// Builds an explicit, cloud-safe RPC payload for [entityType] from a local
  /// Drift row map. All absolute paths and local-only columns are excluded.
  static Future<Map<String, dynamic>> toCloudPayload(
    WisteriaDatabase db,
    SyncOutboxService outbox, {
    required String entityType,
    required String cloudId,
    required String workspaceId,
    required Map<String, dynamic> row,
    bool forceDraftStatus = false,
  }) async {
    switch (entityType) {
      case SyncEntityType.doctorProfile:
        return {
          'id': cloudId,
          'doctor_name': row['doctor_name'],
          'specialization': row['specialization'],
          'clinic_name': row['clinic_name'],
          'clinic_address': row['clinic_address'],
          'clinic_phone_number': row['clinic_phone_number'],
          'email': row['email'],
          'signature': row['signature'],
          'document_file_name': row['document_file_name'],
          'document_relative_path': row['document_relative_path'],
          'document_storage_path': row['document_storage_path'],
          'document_checksum': row['document_checksum'],
          'document_byte_count': row['document_byte_count'],
          'created_at': epochToIso(row['created_at']),
        };

      case SyncEntityType.patient:
        return {
          'id': cloudId,
          'name': row['name'],
          'phone_number': row['phone_number'],
          'age': row['age'],
          'date_of_birth': epochToIso(row['date_of_birth']),
          'blood_group': row['blood_group'],
          'gender': row['gender'],
          'other_contact': row['other_contact'],
          'address': row['address'],
          'created_at': epochToIso(row['created_at']),
        };

      case SyncEntityType.previousMedicalInformation:
        return {
          'id': cloudId,
          'patient_id': await resolveCloudIdForFk(
            db,
            outbox,
            entityType: SyncEntityType.patient,
            localId: row['patient_id'] as String?,
            workspaceId: workspaceId,
          ),
          'title': row['title'],
          'description': row['description'],
          'source': row['source'],
          'date_or_period': epochToIso(row['date_or_period']),
          'created_at': epochToIso(row['created_at']),
        };

      case SyncEntityType.previousMedication:
        return {
          'id': cloudId,
          'patient_id': await resolveCloudIdForFk(
            db,
            outbox,
            entityType: SyncEntityType.patient,
            localId: row['patient_id'] as String?,
            workspaceId: workspaceId,
          ),
          'medicine_name': row['medicine_name'],
          'dosage': row['dosage'],
          'duration': row['duration'],
          'reason_or_condition': row['reason_or_condition'],
          'source': row['source'],
          'date_or_period': epochToIso(row['date_or_period']),
          'created_at': epochToIso(row['created_at']),
        };

      case SyncEntityType.previousTestResult:
        return {
          'id': cloudId,
          'patient_id': await resolveCloudIdForFk(
            db,
            outbox,
            entityType: SyncEntityType.patient,
            localId: row['patient_id'] as String?,
            workspaceId: workspaceId,
          ),
          'test_name': row['test_name'],
          'category': row['category'],
          'date_taken': epochToIso(row['date_taken']),
          'hospital_or_clinic': row['hospital_or_clinic'],
          'summary': row['summary'],
          'key_findings': row['key_findings'],
          'created_at': epochToIso(row['created_at']),
        };

      case SyncEntityType.medicalDocument:
        return {
          'id': cloudId,
          'patient_id': await resolveCloudIdForFk(
            db,
            outbox,
            entityType: SyncEntityType.patient,
            localId: row['patient_id'] as String?,
            workspaceId: workspaceId,
          ),
          'original_name': row['original_name'],
          'format': row['format'],
          'byte_count': row['byte_count'],
          'checksum': row['checksum'],
          'imported_at': epochToIso(row['imported_at']),
          'clinical_date': epochToIso(row['clinical_date']),
          'title': row['title'],
          'category': row['category'],
          'status': row['status'],
          // Explicit decision from Phase 3: pages_json stays LOCAL-ONLY.
          'extraction_json': parseJsonField(row['extraction_json']),
          'reviewed_json': parseJsonField(row['reviewed_json']),
          'notes': row['notes'],
          'verified_at': epochToIso(row['verified_at']),
          'relative_path': row['relative_path'],
          'storage_object_path': row['storage_object_path'],
          'created_at': epochToIso(row['created_at']),
        };

      case SyncEntityType.examination:
        final status = forceDraftStatus
            ? 'DRAFT'
            : ((row['status'] as String?) ?? 'DRAFT').toUpperCase();
        return {
          'id': cloudId,
          'patient_id': await resolveCloudIdForFk(
            db,
            outbox,
            entityType: SyncEntityType.patient,
            localId: row['patient_id'] as String?,
            workspaceId: workspaceId,
          ),
          'examination_type': row['examination_type'],
          'examination_date': epochToIso(row['examination_date']),
          'doctor_notes': row['doctor_notes'],
          'previous_data_range': row['previous_data_range'],
          'status': status,
          'created_at': epochToIso(row['created_at']),
        };

      case SyncEntityType.examinationAmendment:
        return {
          'id': cloudId,
          'examination_id': await resolveCloudIdForFk(
            db,
            outbox,
            entityType: SyncEntityType.examination,
            localId: row['examination_id'] as String?,
            workspaceId: workspaceId,
          ),
          'author_doctor_id': await resolveCloudIdForFk(
            db,
            outbox,
            entityType: SyncEntityType.doctorProfile,
            localId: row['author_doctor_id'] as String?,
            workspaceId: workspaceId,
          ),
          'amendment_type': row['amendment_type'],
          'reason': row['reason'],
          'content': row['content'],
          'authored_at': epochToIso(row['authored_at']),
          'created_at': epochToIso(row['created_at']),
        };

      case SyncEntityType.medicalImage:
        return {
          'id': cloudId,
          'examination_id': await resolveCloudIdForFk(
            db,
            outbox,
            entityType: SyncEntityType.examination,
            localId: row['examination_id'] as String?,
            workspaceId: workspaceId,
          ),
          'original_file_name': row['original_file_name'],
          'file_format': row['file_format'],
          'modality': row['modality'],
          'clinical_date': epochToIso(row['clinical_date']),
          'relative_path': row['relative_path'],
          'checksum': row['checksum'],
          'byte_count': row['byte_count'],
          'storage_object_path': row['storage_object_path'],
          'created_at': epochToIso(row['created_at']),
        };

      case SyncEntityType.modelRun:
        return {
          'id': cloudId,
          'examination_id': await resolveCloudIdForFk(
            db,
            outbox,
            entityType: SyncEntityType.examination,
            localId: row['examination_id'] as String?,
            workspaceId: workspaceId,
          ),
          // Deterministic catalog IDs preserved verbatim.
          'model_id': row['model_id'],
          'model_version_id': row['model_version_id'],
          'input_image_id': await resolveCloudIdForFk(
            db,
            outbox,
            entityType: SyncEntityType.medicalImage,
            localId: row['input_image_id'] as String?,
            workspaceId: workspaceId,
          ),
          'input_image_date': epochToIso(row['input_image_date']),
          'execution_timestamp': epochToIso(row['execution_timestamp']),
          'created_at': epochToIso(row['created_at']),
        };

      case SyncEntityType.modelRunResult:
        return {
          'id': cloudId,
          'model_run_id': await resolveCloudIdForFk(
            db,
            outbox,
            entityType: SyncEntityType.modelRun,
            localId: row['model_run_id'] as String?,
            workspaceId: workspaceId,
          ),
          'status': row['status'],
          'confidence': row['confidence'],
          'uncertainty': row['uncertainty'],
          'raw_model_output': parseJsonField(row['raw_model_output']),
          'created_at': epochToIso(row['created_at']),
        };

      case SyncEntityType.modelFinding:
        return {
          'id': cloudId,
          'model_run_result_id': await resolveCloudIdForFk(
            db,
            outbox,
            entityType: SyncEntityType.modelRunResult,
            localId: row['model_run_result_id'] as String?,
            workspaceId: workspaceId,
          ),
          'label': row['label'],
          'value': row['value'],
          'confidence': row['confidence'],
          'created_at': epochToIso(row['created_at']),
        };

      case SyncEntityType.aiAnalysis:
        return {
          'id': cloudId,
          'examination_id': await resolveCloudIdForFk(
            db,
            outbox,
            entityType: SyncEntityType.examination,
            localId: row['examination_id'] as String?,
            workspaceId: workspaceId,
          ),
          'generated_at': epochToIso(row['generated_at']),
          'ollama_model': row['ollama_model'],
          'context_window': row['context_window'],
          'summary': row['summary'],
          'uncertainty': row['uncertainty'],
          'status': row['status'],
          'created_at': epochToIso(row['created_at']),
        };

      case SyncEntityType.evidence:
        final sourceType = (row['source_type'] as String?) ?? '';
        final sourceLocalId = row['source_id'] as String?;
        final resolvedSourceId = await _resolveEvidenceSourceCloudId(
          db,
          outbox,
          sourceType: sourceType,
          sourceLocalId: sourceLocalId,
          workspaceId: workspaceId,
        );
        return {
          'id': cloudId,
          'analysis_id': await resolveCloudIdForFk(
            db,
            outbox,
            entityType: SyncEntityType.aiAnalysis,
            localId: row['analysis_id'] as String?,
            workspaceId: workspaceId,
          ),
          'examination_id': await resolveCloudIdForFk(
            db,
            outbox,
            entityType: SyncEntityType.examination,
            localId: row['examination_id'] as String?,
            workspaceId: workspaceId,
          ),
          'source_type': sourceType,
          'source_id': resolvedSourceId ?? sourceLocalId,
          'source_date': epochToIso(row['source_date']),
          'content': parseJsonField(row['content']) ?? <String, dynamic>{},
          'relevance': row['relevance'],
          'created_at': epochToIso(row['created_at']),
        };

      case SyncEntityType.doctorReview:
        return {
          'id': cloudId,
          'examination_id': await resolveCloudIdForFk(
            db,
            outbox,
            entityType: SyncEntityType.examination,
            localId: row['examination_id'] as String?,
            workspaceId: workspaceId,
          ),
          'review_status': row['review_status'],
          'reviewed_at': epochToIso(row['reviewed_at']),
          'finalized_analysis':
              parseJsonField(row['finalized_analysis']) ?? <String, dynamic>{},
          'created_at': epochToIso(row['created_at']),
        };

      case SyncEntityType.finalReport:
        return {
          'id': cloudId,
          'examination_id': await resolveCloudIdForFk(
            db,
            outbox,
            entityType: SyncEntityType.examination,
            localId: row['examination_id'] as String?,
            workspaceId: workspaceId,
          ),
          'generated_at': epochToIso(row['generated_at']),
          'finalized_analysis': row['finalized_analysis'] ?? '',
          'relative_path': row['relative_path'],
          'checksum': row['checksum'],
          'byte_count': row['byte_count'],
          'storage_object_path': row['storage_object_path'],
          'created_at': epochToIso(row['created_at']),
        };

      default:
        throw ArgumentError('Unsupported sync entityType: $entityType');
    }
  }

  /// Applies a validated remote change payload into local Drift tables WITHOUT
  /// emitting outbound outbox mutations.
  static Future<void> applyRemoteChange(
    WisteriaDatabase db, {
    required String workspaceId,
    required String entityType,
    required String cloudId,
    required String operation,
    required int serverVersion,
    required Map<String, dynamic> payload,
    required DateTime syncedAt,
  }) async {
    final nowSec = syncedAt.toUtc().millisecondsSinceEpoch ~/ 1000;
    final existingLocalId = await findLocalIdForCloudId(
      db,
      entityType: entityType,
      cloudId: cloudId,
    );
    final localId = existingLocalId ?? cloudId;

    // Persist mapping first so child lookups inside the same transaction succeed.
    await db
        .into(db.cloudIdMappings)
        .insertOnConflictUpdate(
          CloudIdMappingsCompanion.insert(
            entityType: entityType,
            localId: localId,
            cloudId: cloudId,
            workspaceId: Value(workspaceId),
            createdAt: Value(syncedAt),
          ),
        );

    final createdAtSec = isoToEpochSec(payload['created_at']) ?? nowSec;
    final updatedAtSec = isoToEpochSec(payload['updated_at']) ?? nowSec;
    final deletedAtSec = isoToEpochSec(payload['deleted_at']);
    final archivedAtSec = isoToEpochSec(payload['archived_at']);

    final table = tableByEntityType[entityType];
    if (table == null) {
      throw FormatException('Unsupported remote entity_type: $entityType');
    }

    switch (entityType) {
      case SyncEntityType.doctorProfile:
        final hasFileMeta =
            (payload['document_relative_path'] as String?)?.isNotEmpty == true ||
            (payload['document_storage_path'] as String?)?.isNotEmpty == true;
        final existing = await readLocalRow(db, entityType, localId);
        final keepFilePath = existing?['document_path'] as String?;
        final fileSyncStatus =
            (keepFilePath != null && keepFilePath.isNotEmpty)
            ? (existing?['document_file_sync_status'] as String? ??
                  FileTransferStatus.localOnly)
            : (hasFileMeta
                  ? FileTransferStatus.metadataOnly
                  : FileTransferStatus.localOnly);
        await _upsertRaw(db, table, {
          'id': localId,
          'doctor_name': _reqString(payload, 'doctor_name', entityType),
          'specialization': payload['specialization'],
          'clinic_name': payload['clinic_name'],
          'clinic_address': payload['clinic_address'],
          'clinic_phone_number': payload['clinic_phone_number'],
          'email': payload['email'],
          'signature': payload['signature'],
          'document_path': keepFilePath,
          'document_file_name': payload['document_file_name'],
          'document_relative_path': payload['document_relative_path'],
          'document_checksum': payload['document_checksum'],
          'document_byte_count': (payload['document_byte_count'] as num?)?.toInt(),
          'document_storage_path': payload['document_storage_path'],
          'document_file_sync_status': fileSyncStatus,
          'cloud_id': cloudId,
          'workspace_id': workspaceId,
          'created_at': createdAtSec,
          'updated_at': updatedAtSec,
          'local_revision': existing?['local_revision'] ?? 1,
          'last_synced_version': serverVersion,
          'sync_status': SyncState.synced,
          'last_synced_at': nowSec,
          'deleted_at': deletedAtSec,
          'archived_at': archivedAtSec,
        });
        return;

      case SyncEntityType.patient:
        final existing = await readLocalRow(db, entityType, localId);
        await _upsertRaw(db, table, {
          'id': localId,
          'name': _reqString(payload, 'name', entityType),
          'phone_number': payload['phone_number'],
          'age': (payload['age'] as num?)?.toInt(),
          'date_of_birth': isoToEpochSec(payload['date_of_birth']),
          'blood_group': payload['blood_group'],
          'gender': payload['gender'],
          'other_contact': payload['other_contact'],
          'address': payload['address'],
          'cloud_id': cloudId,
          'workspace_id': workspaceId,
          'created_at': createdAtSec,
          'updated_at': updatedAtSec,
          'local_revision': existing?['local_revision'] ?? 1,
          'last_synced_version': serverVersion,
          'sync_status': SyncState.synced,
          'last_synced_at': nowSec,
          'deleted_at': deletedAtSec,
          'archived_at': archivedAtSec,
        });
        return;

      case SyncEntityType.previousMedicalInformation:
        final patientId = await _reqLocalFk(
          db,
          SyncEntityType.patient,
          payload['patient_id'] as String?,
          entityType,
        );
        final existing = await readLocalRow(db, entityType, localId);
        await _upsertRaw(db, table, {
          'id': localId,
          'patient_id': patientId,
          'title': _reqString(payload, 'title', entityType),
          'description': _reqString(payload, 'description', entityType),
          'source': payload['source'],
          'date_or_period': isoToEpochSec(payload['date_or_period']),
          'cloud_id': cloudId,
          'workspace_id': workspaceId,
          'created_at': createdAtSec,
          'updated_at': updatedAtSec,
          'local_revision': existing?['local_revision'] ?? 1,
          'last_synced_version': serverVersion,
          'sync_status': SyncState.synced,
          'last_synced_at': nowSec,
          'deleted_at': deletedAtSec,
          'archived_at': archivedAtSec,
        });
        return;

      case SyncEntityType.previousMedication:
        final patientId = await _reqLocalFk(
          db,
          SyncEntityType.patient,
          payload['patient_id'] as String?,
          entityType,
        );
        final existing = await readLocalRow(db, entityType, localId);
        await _upsertRaw(db, table, {
          'id': localId,
          'patient_id': patientId,
          'medicine_name': _reqString(payload, 'medicine_name', entityType),
          'dosage': payload['dosage'],
          'duration': payload['duration'],
          'reason_or_condition': payload['reason_or_condition'],
          'source': payload['source'],
          'date_or_period': isoToEpochSec(payload['date_or_period']),
          'cloud_id': cloudId,
          'workspace_id': workspaceId,
          'created_at': createdAtSec,
          'updated_at': updatedAtSec,
          'local_revision': existing?['local_revision'] ?? 1,
          'last_synced_version': serverVersion,
          'sync_status': SyncState.synced,
          'last_synced_at': nowSec,
          'deleted_at': deletedAtSec,
          'archived_at': archivedAtSec,
        });
        return;

      case SyncEntityType.previousTestResult:
        final patientId = await _reqLocalFk(
          db,
          SyncEntityType.patient,
          payload['patient_id'] as String?,
          entityType,
        );
        final existing = await readLocalRow(db, entityType, localId);
        await _upsertRaw(db, table, {
          'id': localId,
          'patient_id': patientId,
          'test_name': _reqString(payload, 'test_name', entityType),
          'category': payload['category'],
          'date_taken': isoToEpochSec(payload['date_taken']),
          'hospital_or_clinic': payload['hospital_or_clinic'],
          'summary': payload['summary'],
          'key_findings': payload['key_findings'],
          'cloud_id': cloudId,
          'workspace_id': workspaceId,
          'created_at': createdAtSec,
          'updated_at': updatedAtSec,
          'local_revision': existing?['local_revision'] ?? 1,
          'last_synced_version': serverVersion,
          'sync_status': SyncState.synced,
          'last_synced_at': nowSec,
          'deleted_at': deletedAtSec,
          'archived_at': archivedAtSec,
        });
        return;

      case SyncEntityType.medicalDocument:
        final patientId = await _reqLocalFk(
          db,
          SyncEntityType.patient,
          payload['patient_id'] as String?,
          entityType,
        );
        final existing = await readLocalRow(db, entityType, localId);
        final localPath = (existing?['file_path'] as String?) ?? '';
        final hasRemoteMeta =
            (payload['relative_path'] as String?)?.isNotEmpty == true ||
            (payload['storage_object_path'] as String?)?.isNotEmpty == true;
        final fileSyncStatus = localPath.isNotEmpty
            ? (existing?['file_sync_status'] as String? ??
                  FileTransferStatus.localOnly)
            : (hasRemoteMeta
                  ? FileTransferStatus.metadataOnly
                  : FileTransferStatus.localOnly);
        await _upsertRaw(db, table, {
          'id': localId,
          'patient_id': patientId,
          'original_name': _reqString(payload, 'original_name', entityType),
          'file_path': localPath,
          'format': _reqString(payload, 'format', entityType),
          'byte_count': (payload['byte_count'] as num?)?.toInt() ?? 0,
          'checksum': _reqString(payload, 'checksum', entityType),
          'imported_at': isoToEpochSec(payload['imported_at']) ?? nowSec,
          'clinical_date': isoToEpochSec(payload['clinical_date']),
          'title': _reqString(payload, 'title', entityType),
          'category': _reqString(payload, 'category', entityType),
          'status': _reqString(payload, 'status', entityType),
          // Preserve local-only pages_json if already extracted on this device.
          'pages_json': existing?['pages_json'],
          'extraction_json': encodeJsonField(payload['extraction_json']),
          'reviewed_json': encodeJsonField(payload['reviewed_json']),
          'notes': payload['notes'],
          'failure': existing?['failure'],
          'verified_at': isoToEpochSec(payload['verified_at']),
          'relative_path': payload['relative_path'],
          'storage_object_path': payload['storage_object_path'],
          'file_sync_status': fileSyncStatus,
          'cloud_id': cloudId,
          'workspace_id': workspaceId,
          'created_at': createdAtSec,
          'updated_at': updatedAtSec,
          'local_revision': existing?['local_revision'] ?? 1,
          'last_synced_version': serverVersion,
          'sync_status': SyncState.synced,
          'last_synced_at': nowSec,
          'deleted_at': deletedAtSec,
          'archived_at': archivedAtSec,
        });
        return;

      case SyncEntityType.examination:
        final patientId = await _reqLocalFk(
          db,
          SyncEntityType.patient,
          payload['patient_id'] as String?,
          entityType,
        );
        final existing = await readLocalRow(db, entityType, localId);
        // Never reopen a locally COMPLETED examination!
        final remoteStatus = _reqString(payload, 'status', entityType).toUpperCase();
        final existingStatus = (existing?['status'] as String?)?.toUpperCase();
        final effectiveStatus = existingStatus == 'COMPLETED'
            ? 'COMPLETED'
            : remoteStatus;
        await _upsertRaw(db, table, {
          'id': localId,
          'patient_id': patientId,
          'examination_type': _reqString(payload, 'examination_type', entityType),
          'examination_date': isoToEpochSec(payload['examination_date']) ?? nowSec,
          'doctor_notes': existingStatus == 'COMPLETED' && existing != null
              ? existing['doctor_notes']
              : payload['doctor_notes'],
          'previous_data_range':
              _reqString(payload, 'previous_data_range', entityType),
          'status': effectiveStatus,
          'cloud_id': cloudId,
          'workspace_id': workspaceId,
          'created_at': createdAtSec,
          'updated_at': updatedAtSec,
          'local_revision': existing?['local_revision'] ?? 1,
          'last_synced_version': serverVersion,
          'sync_status': SyncState.synced,
          'last_synced_at': nowSec,
          'deleted_at': deletedAtSec,
          'archived_at': archivedAtSec,
        });
        return;

      case SyncEntityType.examinationAmendment:
        final examId = await _reqLocalFk(
          db,
          SyncEntityType.examination,
          payload['examination_id'] as String?,
          entityType,
        );
        final docId = await findLocalIdForCloudId(
          db,
          entityType: SyncEntityType.doctorProfile,
          cloudId: payload['author_doctor_id'] as String?,
        );
        await _upsertRaw(db, table, {
          'id': localId,
          'examination_id': examId,
          'author_doctor_id': docId,
          'amendment_type': _reqString(payload, 'amendment_type', entityType),
          'reason': _reqString(payload, 'reason', entityType),
          'content': _reqString(payload, 'content', entityType),
          'authored_at': isoToEpochSec(payload['authored_at']) ?? nowSec,
          'cloud_id': cloudId,
          'workspace_id': workspaceId,
          'created_at': createdAtSec,
          'updated_at': updatedAtSec,
          'local_revision': 1,
          'last_synced_version': serverVersion,
          'sync_status': SyncState.synced,
          'last_synced_at': nowSec,
          'deleted_at': deletedAtSec,
          'archived_at': archivedAtSec,
        });
        return;

      case SyncEntityType.medicalImage:
        final examId = await _reqLocalFk(
          db,
          SyncEntityType.examination,
          payload['examination_id'] as String?,
          entityType,
        );
        final existing = await readLocalRow(db, entityType, localId);
        final localPath = (existing?['file_path'] as String?) ?? '';
        final hasRemoteMeta =
            (payload['relative_path'] as String?)?.isNotEmpty == true ||
            (payload['storage_object_path'] as String?)?.isNotEmpty == true;
        await _upsertRaw(db, table, {
          'id': localId,
          'examination_id': examId,
          'file_path': localPath,
          'original_file_name':
              _reqString(payload, 'original_file_name', entityType),
          'file_format': _reqString(payload, 'file_format', entityType),
          'modality': _reqString(payload, 'modality', entityType),
          'clinical_date': isoToEpochSec(payload['clinical_date']) ?? nowSec,
          'relative_path': payload['relative_path'],
          'checksum': payload['checksum'],
          'byte_count': (payload['byte_count'] as num?)?.toInt(),
          'storage_object_path': payload['storage_object_path'],
          'file_sync_status': localPath.isNotEmpty
              ? (existing?['file_sync_status'] as String? ??
                    FileTransferStatus.localOnly)
              : (hasRemoteMeta
                    ? FileTransferStatus.metadataOnly
                    : FileTransferStatus.localOnly),
          'cloud_id': cloudId,
          'workspace_id': workspaceId,
          'created_at': createdAtSec,
          'updated_at': updatedAtSec,
          'local_revision': 1,
          'last_synced_version': serverVersion,
          'sync_status': SyncState.synced,
          'last_synced_at': nowSec,
          'deleted_at': deletedAtSec,
          'archived_at': archivedAtSec,
        });
        return;

      case SyncEntityType.modelRun:
        final examId = await _reqLocalFk(
          db,
          SyncEntityType.examination,
          payload['examination_id'] as String?,
          entityType,
        );
        final imgId = await _reqLocalFk(
          db,
          SyncEntityType.medicalImage,
          payload['input_image_id'] as String?,
          entityType,
        );
        await _upsertRaw(db, table, {
          'id': localId,
          'examination_id': examId,
          'model_id': _reqString(payload, 'model_id', entityType),
          'model_version_id':
              _reqString(payload, 'model_version_id', entityType),
          'input_image_id': imgId,
          'input_image_date':
              isoToEpochSec(payload['input_image_date']) ?? nowSec,
          'execution_timestamp':
              isoToEpochSec(payload['execution_timestamp']) ?? nowSec,
          'cloud_id': cloudId,
          'workspace_id': workspaceId,
          'created_at': createdAtSec,
          'updated_at': updatedAtSec,
          'local_revision': 1,
          'last_synced_version': serverVersion,
          'sync_status': SyncState.synced,
          'last_synced_at': nowSec,
          'deleted_at': deletedAtSec,
          'archived_at': archivedAtSec,
        });
        return;

      case SyncEntityType.modelRunResult:
        final runId = await _reqLocalFk(
          db,
          SyncEntityType.modelRun,
          payload['model_run_id'] as String?,
          entityType,
        );
        await _upsertRaw(db, table, {
          'id': localId,
          'model_run_id': runId,
          'status': _reqString(payload, 'status', entityType),
          'confidence': payload['confidence'],
          'uncertainty': payload['uncertainty'],
          'raw_model_output': encodeJsonField(payload['raw_model_output']),
          'cloud_id': cloudId,
          'workspace_id': workspaceId,
          'created_at': createdAtSec,
          'updated_at': updatedAtSec,
          'local_revision': 1,
          'last_synced_version': serverVersion,
          'sync_status': SyncState.synced,
          'last_synced_at': nowSec,
          'deleted_at': deletedAtSec,
          'archived_at': archivedAtSec,
        });
        return;

      case SyncEntityType.modelFinding:
        final resultId = await _reqLocalFk(
          db,
          SyncEntityType.modelRunResult,
          payload['model_run_result_id'] as String?,
          entityType,
        );
        await _upsertRaw(db, table, {
          'id': localId,
          'model_run_result_id': resultId,
          'label': _reqString(payload, 'label', entityType),
          'value': _reqString(payload, 'value', entityType),
          'confidence': payload['confidence'],
          'cloud_id': cloudId,
          'workspace_id': workspaceId,
          'created_at': createdAtSec,
          'updated_at': updatedAtSec,
          'local_revision': 1,
          'last_synced_version': serverVersion,
          'sync_status': SyncState.synced,
          'last_synced_at': nowSec,
          'deleted_at': deletedAtSec,
          'archived_at': archivedAtSec,
        });
        return;

      case SyncEntityType.aiAnalysis:
        final examId = await _reqLocalFk(
          db,
          SyncEntityType.examination,
          payload['examination_id'] as String?,
          entityType,
        );
        await _upsertRaw(db, table, {
          'id': localId,
          'examination_id': examId,
          'generated_at': isoToEpochSec(payload['generated_at']) ?? nowSec,
          'ollama_model': _reqString(payload, 'ollama_model', entityType),
          'context_window': _reqString(payload, 'context_window', entityType),
          'summary': payload['summary'],
          'uncertainty': payload['uncertainty'],
          'status': _reqString(payload, 'status', entityType),
          'cloud_id': cloudId,
          'workspace_id': workspaceId,
          'created_at': createdAtSec,
          'updated_at': updatedAtSec,
          'local_revision': 1,
          'last_synced_version': serverVersion,
          'sync_status': SyncState.synced,
          'last_synced_at': nowSec,
          'deleted_at': deletedAtSec,
          'archived_at': archivedAtSec,
        });
        return;

      case SyncEntityType.evidence:
        final analysisId = await findLocalIdForCloudId(
          db,
          entityType: SyncEntityType.aiAnalysis,
          cloudId: payload['analysis_id'] as String?,
        );
        final examId = await findLocalIdForCloudId(
          db,
          entityType: SyncEntityType.examination,
          cloudId: payload['examination_id'] as String?,
        );
        final sourceType = _reqString(payload, 'source_type', entityType);
        final remoteSourceId = _reqString(payload, 'source_id', entityType);
        final localSourceId =
            await _resolveEvidenceSourceLocalId(
              db,
              sourceType: sourceType,
              cloudId: remoteSourceId,
            ) ??
            remoteSourceId;
        await _upsertRaw(db, table, {
          'id': localId,
          'analysis_id': analysisId,
          'examination_id': examId,
          'source_type': sourceType,
          'source_id': localSourceId,
          'source_date': isoToEpochSec(payload['source_date']),
          'content': encodeJsonField(payload['content']) ?? '{}',
          'relevance': payload['relevance'],
          'cloud_id': cloudId,
          'workspace_id': workspaceId,
          'created_at': createdAtSec,
          'updated_at': updatedAtSec,
          'local_revision': 1,
          'last_synced_version': serverVersion,
          'sync_status': SyncState.synced,
          'last_synced_at': nowSec,
          'deleted_at': deletedAtSec,
          'archived_at': archivedAtSec,
        });
        return;

      case SyncEntityType.doctorReview:
        final examId = await _reqLocalFk(
          db,
          SyncEntityType.examination,
          payload['examination_id'] as String?,
          entityType,
        );
        await _upsertRaw(db, table, {
          'id': localId,
          'examination_id': examId,
          'review_status': _reqString(payload, 'review_status', entityType),
          'reviewed_at': isoToEpochSec(payload['reviewed_at']) ?? nowSec,
          'finalized_analysis':
              encodeJsonField(payload['finalized_analysis']) ?? '{}',
          'cloud_id': cloudId,
          'workspace_id': workspaceId,
          'created_at': createdAtSec,
          'updated_at': updatedAtSec,
          'local_revision': 1,
          'last_synced_version': serverVersion,
          'sync_status': SyncState.synced,
          'last_synced_at': nowSec,
          'deleted_at': deletedAtSec,
          'archived_at': archivedAtSec,
        });
        return;

      case SyncEntityType.finalReport:
        final examId = await _reqLocalFk(
          db,
          SyncEntityType.examination,
          payload['examination_id'] as String?,
          entityType,
        );
        final existing = await readLocalRow(db, entityType, localId);
        final localPath = (existing?['file_path'] as String?) ?? '';
        final hasRemoteMeta =
            (payload['relative_path'] as String?)?.isNotEmpty == true ||
            (payload['storage_object_path'] as String?)?.isNotEmpty == true;
        await _upsertRaw(db, table, {
          'id': localId,
          'examination_id': examId,
          'generated_at': isoToEpochSec(payload['generated_at']) ?? nowSec,
          'file_path': localPath,
          'finalized_analysis': payload['finalized_analysis'] ?? '',
          'relative_path': payload['relative_path'],
          'checksum': payload['checksum'],
          'byte_count': (payload['byte_count'] as num?)?.toInt(),
          'storage_object_path': payload['storage_object_path'],
          'file_sync_status': localPath.isNotEmpty
              ? (existing?['file_sync_status'] as String? ??
                    FileTransferStatus.localOnly)
              : (hasRemoteMeta
                    ? FileTransferStatus.metadataOnly
                    : FileTransferStatus.localOnly),
          'cloud_id': cloudId,
          'workspace_id': workspaceId,
          'created_at': createdAtSec,
          'updated_at': updatedAtSec,
          'local_revision': 1,
          'last_synced_version': serverVersion,
          'sync_status': SyncState.synced,
          'last_synced_at': nowSec,
          'deleted_at': deletedAtSec,
          'archived_at': archivedAtSec,
        });
        return;
    }
  }

  /// Returns user-comparable differing fields between a local snapshot and a
  /// cloud snapshot for the Conflict Review UI.
  static List<String> diffFields(
    Map<String, dynamic> local,
    Map<String, dynamic> cloud,
  ) {
    final keys = <String>{...local.keys, ...cloud.keys}
      ..removeWhere(
        (k) =>
            localOnlyKeys.contains(k) ||
            k == 'id' ||
            k == 'created_at' ||
            k == 'updated_at' ||
            k == 'server_version' ||
            k == 'server_revision' ||
            k == 'updated_by_user_id' ||
            k == 'updated_by_device_id' ||
            k == 'completed_at' ||
            k == 'finalized_by_user_id' ||
            k == 'finalized_by_device_id',
      );
    final changed = <String>[];
    for (final k in keys.toList()..sort()) {
      final a = _normalizeForCompare(local[k]);
      final b = _normalizeForCompare(cloud[k]);
      if (a != b) changed.add(k);
    }
    return changed;
  }

  static String _normalizeForCompare(Object? value) {
    if (value == null) return '';
    if (value is String) return value.trim();
    if (value is Map || value is List) return jsonEncode(value);
    return value.toString();
  }

  static String? epochToIso(Object? value) {
    if (value == null) return null;
    if (value is DateTime) return value.toUtc().toIso8601String();
    if (value is int) {
      return DateTime.fromMillisecondsSinceEpoch(
        value * 1000,
        isUtc: true,
      ).toIso8601String();
    }
    if (value is String && value.trim().isNotEmpty) {
      return DateTime.tryParse(value.trim())?.toUtc().toIso8601String() ??
          value.trim();
    }
    return null;
  }

  static int? isoToEpochSec(Object? value) {
    if (value == null) return null;
    if (value is int) return value;
    if (value is DateTime) return value.toUtc().millisecondsSinceEpoch ~/ 1000;
    if (value is String && value.trim().isNotEmpty) {
      final dt = DateTime.tryParse(value.trim());
      if (dt != null) return dt.toUtc().millisecondsSinceEpoch ~/ 1000;
    }
    return null;
  }

  static Object? parseJsonField(Object? value) {
    if (value == null) return null;
    if (value is Map || value is List) return value;
    if (value is String && value.trim().isNotEmpty) {
      try {
        return jsonDecode(value);
      } catch (_) {
        return value;
      }
    }
    return null;
  }

  static String? encodeJsonField(Object? value) {
    if (value == null) return null;
    if (value is String) return value;
    return jsonEncode(value);
  }

  static String _reqString(
    Map<String, dynamic> map,
    String key,
    String entityType,
  ) {
    final val = map[key];
    if (val is String && val.isNotEmpty) return val;
    throw FormatException('Remote $entityType missing required field "$key".');
  }

  static Future<String> _reqLocalFk(
    WisteriaDatabase db,
    String parentEntityType,
    String? remoteCloudId,
    String childEntityType,
  ) async {
    final local = await findLocalIdForCloudId(
      db,
      entityType: parentEntityType,
      cloudId: remoteCloudId,
    );
    if (local == null) {
      throw FormatException(
        'Missing local parent $parentEntityType ($remoteCloudId) for $childEntityType.',
      );
    }
    return local;
  }

  static Future<String?> _resolveEvidenceSourceCloudId(
    WisteriaDatabase db,
    SyncOutboxService outbox, {
    required String sourceType,
    required String? sourceLocalId,
    required String workspaceId,
  }) async {
    final entityType = _entityTypeForEvidenceSource(sourceType);
    if (entityType == null) return sourceLocalId;
    return resolveCloudIdForFk(
      db,
      outbox,
      entityType: entityType,
      localId: sourceLocalId,
      workspaceId: workspaceId,
    );
  }

  static Future<String?> _resolveEvidenceSourceLocalId(
    WisteriaDatabase db, {
    required String sourceType,
    required String cloudId,
  }) async {
    final entityType = _entityTypeForEvidenceSource(sourceType);
    if (entityType == null) return cloudId;
    return findLocalIdForCloudId(db, entityType: entityType, cloudId: cloudId);
  }

  static String? _entityTypeForEvidenceSource(String sourceType) {
    final norm = sourceType.trim().toLowerCase();
    return switch (norm) {
      'medical_document' || 'document' => SyncEntityType.medicalDocument,
      'previous_medical_information' ||
      'medical_information' => SyncEntityType.previousMedicalInformation,
      'previous_medication' || 'medication' => SyncEntityType.previousMedication,
      'previous_test_result' ||
      'test_result' => SyncEntityType.previousTestResult,
      'model_run' => SyncEntityType.modelRun,
      'model_finding' => SyncEntityType.modelFinding,
      'medical_image' || 'image' => SyncEntityType.medicalImage,
      _ => null,
    };
  }

  static Future<void> _upsertRaw(
    WisteriaDatabase db,
    String table,
    Map<String, Object?> columns,
  ) async {
    final cols = columns.keys.toList();
    final placeholders = List.filled(cols.length, '?').join(', ');
    final updateAssignments = cols
        .where((c) => c != 'id')
        .map((c) => '$c = excluded.$c')
        .join(', ');
    final vars = cols.map((k) => _toVariable(columns[k])).toList();
    await db.customStatement(
      'INSERT INTO $table (${cols.join(', ')}) VALUES ($placeholders) '
      'ON CONFLICT(id) DO UPDATE SET $updateAssignments',
      vars.map((v) => v.value).toList(),
    );
  }

  static Variable<Object> _toVariable(Object? value) {
    if (value == null) return const Variable<String>(null);
    if (value is int) return Variable.withInt(value);
    if (value is double) return Variable.withReal(value);
    if (value is bool) return Variable.withBool(value);
    return Variable.withString(value.toString());
  }
}
