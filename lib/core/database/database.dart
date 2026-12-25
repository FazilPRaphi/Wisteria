import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import 'database_backup.dart';
import 'tables.dart';

part 'database.g.dart';

@DriftDatabase(
  tables: [
    DoctorProfiles,
    Patients,
    PreviousMedicalInformations,
    PreviousMedications,
    PreviousTestResults,
    MedicalDocuments,
    Examinations,
    ExaminationAmendments,
    MedicalImages,
    MedicalModels,
    ModelVersions,
    ModelRuns,
    ModelRunResults,
    ModelFindings,
    AiAnalyses,
    Evidence,
    DoctorReviews,
    FinalReports,
    LocalWorkspaces,
    CloudIdMappings,
    SyncItems,
    SyncConflicts,
    SyncMetadata,
    IntegrityIssues,
  ],
)
class WisteriaDatabase extends _$WisteriaDatabase {
  static const int currentSchemaVersion = 6;
  static const String defaultDatabaseName = 'wisteria_v2';
  static const _uuid = Uuid();

  /// Whether SQLite `PRAGMA foreign_keys = ON` was successfully enabled after
  /// passing `PRAGMA foreign_key_check` on open.
  bool foreignKeysEnabled = false;

  /// Number of unresolved or quarantined integrity issues detected during the
  /// most recent open/audit.
  int unresolvedIntegrityIssueCount = 0;

  WisteriaDatabase([QueryExecutor? executor])
    : super(executor ?? driftDatabase(name: defaultDatabaseName));

  /// Opens the default file-backed Wisteria database after capturing a
  /// verified pre-migration backup whenever an existing database is at an
  /// older schema version (or has an active WAL file).
  static Future<WisteriaDatabase> openWithBackup({
    String name = defaultDatabaseName,
  }) async {
    try {
      final dbDir = await getApplicationDocumentsDirectory();
      final dbFile = File(p.join(dbDir.path, '$name.sqlite'));
      if (await dbFile.exists() && await dbFile.length() >= 100) {
        final headerVersion = await _readSqliteUserVersion(dbFile);
        final hasWal = await File('${dbFile.path}-wal').exists();
        if (headerVersion < currentSchemaVersion || hasWal) {
          await DatabaseBackupService.createPreMigrationBackup(
            dbFile,
            targetVersion: currentSchemaVersion,
          );
        }
      }
    } catch (e) {
      // Surface backup failure loudly instead of risking an unbacked upgrade.
      if (e is StateError) rethrow;
    }
    return WisteriaDatabase(driftDatabase(name: name));
  }

  /// Reads the big-endian `user_version` field from bytes 60..63 of a SQLite3
  /// file header without acquiring a database lock.
  static Future<int> _readSqliteUserVersion(File file) async {
    final raf = await file.open();
    try {
      await raf.setPosition(60);
      final bytes = await raf.read(4);
      if (bytes.length < 4) return 0;
      return (bytes[0] << 24) | (bytes[1] << 16) | (bytes[2] << 8) | bytes[3];
    } finally {
      await raf.close();
    }
  }

  @override
  int get schemaVersion => currentSchemaVersion;

  static const Map<String, ({String entityType, String? timestampColumn})>
  _syncedTables = {
    'doctor_profiles': (entityType: 'doctor_profile', timestampColumn: null),
    'patients': (entityType: 'patient', timestampColumn: null),
    'previous_medical_informations': (
      entityType: 'previous_medical_information',
      timestampColumn: 'date_or_period',
    ),
    'previous_medications': (
      entityType: 'previous_medication',
      timestampColumn: 'date_or_period',
    ),
    'previous_test_results': (
      entityType: 'previous_test_result',
      timestampColumn: 'date_taken',
    ),
    'medical_documents': (
      entityType: 'medical_document',
      timestampColumn: 'imported_at',
    ),
    'examinations': (
      entityType: 'examination',
      timestampColumn: 'examination_date',
    ),
    'examination_amendments': (
      entityType: 'examination_amendment',
      timestampColumn: 'authored_at',
    ),
    'medical_images': (
      entityType: 'medical_image',
      timestampColumn: 'clinical_date',
    ),
    'model_runs': (
      entityType: 'model_run',
      timestampColumn: 'execution_timestamp',
    ),
    'model_run_results': (
      entityType: 'model_run_result',
      timestampColumn: null,
    ),
    'model_findings': (entityType: 'model_finding', timestampColumn: null),
    'ai_analyses': (
      entityType: 'ai_analysis',
      timestampColumn: 'generated_at',
    ),
    'evidence': (entityType: 'evidence', timestampColumn: 'source_date'),
    'doctor_reviews': (
      entityType: 'doctor_review',
      timestampColumn: 'reviewed_at',
    ),
    'final_reports': (
      entityType: 'final_report',
      timestampColumn: 'generated_at',
    ),
  };

  @override
  MigrationStrategy get migration {
    return MigrationStrategy(
      onCreate: (Migrator m) async {
        await m.createAll();
        await _ensureDefaultWorkspace();
      },
      onUpgrade: (Migrator m, int from, int to) async {
        if (from < 2) {
          await _addColumnIfMissing(
            'doctor_profiles',
            'email',
            'TEXT',
          );
          await _addColumnIfMissing(
            'doctor_profiles',
            'document_path',
            'TEXT',
          );
          await _addColumnIfMissing(
            'doctor_profiles',
            'document_file_name',
            'TEXT',
          );
        }

        if (from < 3) {
          await _addColumnIfMissing('patients', 'gender', 'TEXT');
        }

        if (from < 4) {
          await _addColumnIfMissing('patients', 'date_of_birth', 'INTEGER');
        }

        if (from < 5) {
          await m.createTable(medicalDocuments);
        }

        if (from < 6) {
          await _upgradeToV6(m);
        }
      },
      beforeOpen: (details) async {
        await _createIndexes();
        await _ensureDefaultWorkspace();

        // Check foreign key integrity before enabling strict enforcement.
        final violations = await customSelect('PRAGMA foreign_key_check').get();
        if (violations.isEmpty) {
          await customStatement('PRAGMA foreign_keys = ON');
          foreignKeysEnabled = true;
        } else {
          await _recordForeignKeyViolations(violations);
          foreignKeysEnabled = false;
        }

        final unresolvedRow = await customSelect(
          "SELECT COUNT(*) AS cnt FROM integrity_issues WHERE resolution_status IN ('UNRESOLVED', 'QUARANTINED')",
        ).getSingle();
        unresolvedIntegrityIssueCount = unresolvedRow.read<int>('cnt');
      },
    );
  }

  Future<void> _upgradeToV6(Migrator m) async {
    // 1. Create new infrastructure & addendum tables.
    await _createTableIfMissing(m, localWorkspaces, 'local_workspaces');
    await _createTableIfMissing(m, cloudIdMappings, 'cloud_id_mappings');
    await _createTableIfMissing(m, syncConflicts, 'sync_conflicts');
    await _createTableIfMissing(m, syncMetadata, 'sync_metadata');
    await _createTableIfMissing(m, integrityIssues, 'integrity_issues');
    await _createTableIfMissing(
      m,
      examinationAmendments,
      'examination_amendments',
    );

    // 2. Ensure default offline workspace exists before backfilling rows.
    final workspaceId = await _ensureDefaultWorkspace();

    // 3. Add sync metadata columns to all existing clinical tables (except
    //    `evidence`, which is rebuilt cleanly in step 6).
    for (final entry in _syncedTables.entries) {
      final tableName = entry.key;
      if (tableName == 'evidence' || tableName == 'examination_amendments') {
        continue;
      }
      if (!await _tableExists(tableName)) continue;
      await _addSyncColumns(tableName);
      await _backfillTimestamps(tableName, entry.value.timestampColumn);
    }

    // 4. Add portable file metadata columns.
    if (await _tableExists('doctor_profiles')) {
      await _addColumnIfMissing(
        'doctor_profiles',
        'document_relative_path',
        'TEXT',
      );
      await _addColumnIfMissing(
        'doctor_profiles',
        'document_checksum',
        'TEXT',
      );
      await _addColumnIfMissing(
        'doctor_profiles',
        'document_byte_count',
        'INTEGER',
      );
      await _addColumnIfMissing(
        'doctor_profiles',
        'document_storage_path',
        'TEXT',
      );
      await _addColumnIfMissing(
        'doctor_profiles',
        'document_file_sync_status',
        "TEXT NOT NULL DEFAULT 'LOCAL_ONLY'",
      );
    }

    if (await _tableExists('medical_documents')) {
      await _addColumnIfMissing('medical_documents', 'relative_path', 'TEXT');
      await _addColumnIfMissing(
        'medical_documents',
        'storage_object_path',
        'TEXT',
      );
      await _addColumnIfMissing(
        'medical_documents',
        'file_sync_status',
        "TEXT NOT NULL DEFAULT 'LOCAL_ONLY'",
      );
    }

    if (await _tableExists('medical_images')) {
      await _addColumnIfMissing('medical_images', 'relative_path', 'TEXT');
      await _addColumnIfMissing('medical_images', 'checksum', 'TEXT');
      await _addColumnIfMissing('medical_images', 'byte_count', 'INTEGER');
      await _addColumnIfMissing(
        'medical_images',
        'storage_object_path',
        'TEXT',
      );
      await _addColumnIfMissing(
        'medical_images',
        'file_sync_status',
        "TEXT NOT NULL DEFAULT 'LOCAL_ONLY'",
      );
    }

    if (await _tableExists('final_reports')) {
      await _addColumnIfMissing('final_reports', 'relative_path', 'TEXT');
      await _addColumnIfMissing('final_reports', 'checksum', 'TEXT');
      await _addColumnIfMissing('final_reports', 'byte_count', 'INTEGER');
      await _addColumnIfMissing(
        'final_reports',
        'storage_object_path',
        'TEXT',
      );
      await _addColumnIfMissing(
        'final_reports',
        'file_sync_status',
        "TEXT NOT NULL DEFAULT 'LOCAL_ONLY'",
      );
    }

    // 5. Upgrade unused `sync_items` table into durable outbox.
    if (await _tableExists('sync_items')) {
      await _addColumnIfMissing('sync_items', 'cloud_id', 'TEXT');
      await _addColumnIfMissing('sync_items', 'workspace_id', 'TEXT');
      await _addColumnIfMissing(
        'sync_items',
        'operation',
        "TEXT NOT NULL DEFAULT 'UPSERT'",
      );
      await _addColumnIfMissing('sync_items', 'base_cloud_version', 'INTEGER');
      await _addColumnIfMissing('sync_items', 'payload_json', 'TEXT');
      await _addColumnIfMissing(
        'sync_items',
        'retry_count',
        'INTEGER NOT NULL DEFAULT 0',
      );
      await _addColumnIfMissing('sync_items', 'last_error', 'TEXT');
      await _addColumnIfMissing(
        'sync_items',
        'created_at',
        'INTEGER NOT NULL DEFAULT 0',
      );
      await _addColumnIfMissing('sync_items', 'next_attempt_at', 'INTEGER');
      await customStatement(
        'UPDATE sync_items SET created_at = updated_at WHERE created_at = 0',
      );
    } else {
      await m.createTable(syncItems);
    }

    // 6. Rebuild `evidence` with nullable `analysis_id`, explicit
    //    `examination_id` FK, CHECK constraint, and sync metadata columns.
    if (await _tableExists('evidence')) {
      await _migrateEvidenceTable(workspaceId);
    } else {
      await m.createTable(evidence);
    }

    // 7. Backfill stable cloud UUIDs & workspace IDs idempotently across all
    //    existing clinical rows without modifying any local primary keys.
    await backfillSyncIdentifiers(defaultWorkspaceId: workspaceId);

    // 8. Audit any remaining foreign key issues without deleting records.
    final remainingFk = await customSelect('PRAGMA foreign_key_check').get();
    if (remainingFk.isNotEmpty) {
      await _recordForeignKeyViolations(remainingFk);
    }
  }

  /// Safely rebuilds the `evidence` table inside the migration transaction:
  /// - Rows pointing to an existing `ai_analyses.id` retain `analysis_id` and
  ///   receive their parent's `examination_id`.
  /// - Legacy mixed-exam rows whose `analysis_id` actually references an
  ///   existing `examinations.id` are unambiguously repaired (`analysis_id = NULL`,
  ///   `examination_id = old.analysis_id`) and logged as `REPAIRED`.
  /// - Ambiguous orphaned rows referencing neither table are NOT deleted or
  ///   guessed: their full raw JSON snapshot is quarantined in
  ///   `integrity_issues` for explicit review.
  Future<void> _migrateEvidenceTable(String workspaceId) async {
    final existingColumns = await _getColumnNames('evidence');
    final hasExaminationId = existingColumns.contains('examination_id');

    // Skip rebuild only if already in v6 shape.
    if (hasExaminationId && existingColumns.contains('cloud_id')) {
      return;
    }

    await customStatement('DROP TABLE IF EXISTS evidence_v6_new');
    await customStatement('''
      CREATE TABLE evidence_v6_new (
        id TEXT NOT NULL PRIMARY KEY,
        analysis_id TEXT REFERENCES ai_analyses (id),
        examination_id TEXT REFERENCES examinations (id),
        source_type TEXT NOT NULL,
        source_id TEXT NOT NULL,
        source_date INTEGER,
        content TEXT NOT NULL,
        relevance TEXT,
        cloud_id TEXT,
        workspace_id TEXT,
        created_at INTEGER NOT NULL DEFAULT 0,
        updated_at INTEGER NOT NULL DEFAULT 0,
        local_revision INTEGER NOT NULL DEFAULT 1,
        last_synced_version INTEGER,
        sync_status TEXT NOT NULL DEFAULT 'PENDING',
        last_synced_at INTEGER,
        deleted_at INTEGER,
        archived_at INTEGER,
        CHECK (analysis_id IS NOT NULL OR examination_id IS NOT NULL)
      )
    ''');

    final rows = await customSelect('SELECT * FROM evidence').get();
    final nowSeconds = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;

    for (final row in rows) {
      final id = row.read<String>('id');
      final oldAnalysisId = row.readNullable<String>('analysis_id');
      final sourceType = row.read<String>('source_type');
      final sourceId = row.read<String>('source_id');
      final sourceDate = row.readNullable<int>('source_date');
      final content = row.read<String>('content');
      final relevance = row.readNullable<String>('relevance');
      final rowCreatedAt = sourceDate ?? nowSeconds;

      String? newAnalysisId;
      String? newExaminationId;

      if (oldAnalysisId != null && oldAnalysisId.isNotEmpty) {
        final analysisRow = await customSelect(
          'SELECT examination_id FROM ai_analyses WHERE id = ? LIMIT 1',
          variables: [Variable.withString(oldAnalysisId)],
        ).getSingleOrNull();

        if (analysisRow != null) {
          newAnalysisId = oldAnalysisId;
          newExaminationId = analysisRow.read<String>('examination_id');
        } else {
          final examRow = await customSelect(
            'SELECT id FROM examinations WHERE id = ? LIMIT 1',
            variables: [Variable.withString(oldAnalysisId)],
          ).getSingleOrNull();

          if (examRow != null) {
            // Unambiguous legacy mixed-exam supporting evidence row.
            newAnalysisId = null;
            newExaminationId = oldAnalysisId;
            await _insertIntegrityIssue(
              issueType: 'LEGACY_MIXED_EVIDENCE_REPAIRED',
              entityType: 'evidence',
              entityId: id,
              parentTable: 'examinations',
              details:
                  'Moved legacy evidence.analysis_id ($oldAnalysisId) to examination_id because it references an existing examination rather than an ai_analyses row.',
              rawRecordJson: jsonEncode(row.data),
              resolutionStatus: 'REPAIRED',
            );
          } else {
            // Ambiguous orphan: preserve verbatim in integrity_issues; do not guess.
            await _insertIntegrityIssue(
              issueType: 'ORPHAN_EVIDENCE',
              entityType: 'evidence',
              entityId: id,
              parentTable: 'ai_analyses',
              details:
                  'Evidence row references missing parent ID ($oldAnalysisId) in both ai_analyses and examinations. Full row preserved verbatim in raw_record_json.',
              rawRecordJson: jsonEncode(row.data),
              resolutionStatus: 'QUARANTINED',
            );
            continue;
          }
        }
      } else if (hasExaminationId) {
        newExaminationId = row.readNullable<String>('examination_id');
      }

      if (newAnalysisId == null && newExaminationId == null) {
        await _insertIntegrityIssue(
          issueType: 'ORPHAN_EVIDENCE',
          entityType: 'evidence',
          entityId: id,
          parentTable: null,
          details:
              'Evidence row has neither analysis_id nor examination_id. Full row preserved verbatim in raw_record_json.',
          rawRecordJson: jsonEncode(row.data),
          resolutionStatus: 'QUARANTINED',
        );
        continue;
      }

      final cloudId = _isValidUuid(id) ? id : _uuid.v4();
      await customStatement(
        '''
        INSERT INTO evidence_v6_new (
          id, analysis_id, examination_id, source_type, source_id,
          source_date, content, relevance, cloud_id, workspace_id,
          created_at, updated_at, local_revision, last_synced_version,
          sync_status, last_synced_at, deleted_at, archived_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 1, NULL, 'PENDING', NULL, NULL, NULL)
        ''',
        [
          id,
          newAnalysisId,
          newExaminationId,
          sourceType,
          sourceId,
          sourceDate,
          content,
          relevance,
          cloudId,
          workspaceId,
          rowCreatedAt,
          rowCreatedAt,
        ],
      );
    }

    await customStatement('DROP TABLE evidence');
    await customStatement('ALTER TABLE evidence_v6_new RENAME TO evidence');
  }

  /// Idempotently assigns a stable `cloud_id` (UUID v4) and `workspace_id` to
  /// every row across all synchronized clinical tables without modifying any
  /// existing primary keys. Calling this repeatedly never alters an existing
  /// `cloud_id`.
  Future<int> backfillSyncIdentifiers({String? defaultWorkspaceId}) async {
    final workspaceId = defaultWorkspaceId ?? await _ensureDefaultWorkspace();
    final nowSeconds = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
    var assigned = 0;

    for (final entry in _syncedTables.entries) {
      final tableName = entry.key;
      final entityType = entry.value.entityType;
      if (!await _tableExists(tableName)) continue;

      final cols = await _getColumnNames(tableName);
      if (!cols.contains('cloud_id') || !cols.contains('workspace_id')) {
        continue;
      }

      final rows = await customSelect(
        'SELECT id, cloud_id, workspace_id FROM $tableName',
      ).get();

      for (final row in rows) {
        final localId = row.read<String>('id');
        final existingCloudId = row.readNullable<String>('cloud_id');
        final existingWorkspaceId = row.readNullable<String>('workspace_id');

        String resolvedCloudId;
        if (existingCloudId != null && existingCloudId.trim().isNotEmpty) {
          resolvedCloudId = existingCloudId.trim();
        } else {
          // Check persistent mapping table first so repeated migrations or
          // restores always yield the exact same cloud UUID.
          final mapped = await customSelect(
            'SELECT cloud_id FROM cloud_id_mappings WHERE entity_type = ? AND local_id = ? LIMIT 1',
            variables: [
              Variable.withString(entityType),
              Variable.withString(localId),
            ],
          ).getSingleOrNull();

          if (mapped != null) {
            resolvedCloudId = mapped.read<String>('cloud_id');
          } else {
            resolvedCloudId = _isValidUuid(localId) ? localId : _uuid.v4();
          }
          assigned++;
        }

        final resolvedWorkspaceId =
            (existingWorkspaceId != null &&
                existingWorkspaceId.trim().isNotEmpty)
            ? existingWorkspaceId.trim()
            : workspaceId;

        await customStatement(
          '''
          INSERT OR IGNORE INTO cloud_id_mappings (
            entity_type, local_id, cloud_id, workspace_id, created_at
          ) VALUES (?, ?, ?, ?, ?)
          ''',
          [entityType, localId, resolvedCloudId, resolvedWorkspaceId, nowSeconds],
        );

        if (existingCloudId != resolvedCloudId ||
            existingWorkspaceId != resolvedWorkspaceId) {
          await customStatement(
            'UPDATE $tableName SET cloud_id = ?, workspace_id = ? WHERE id = ?',
            [resolvedCloudId, resolvedWorkspaceId, localId],
          );
        }
      }
    }

    return assigned;
  }

  /// Runs SQLite `PRAGMA foreign_key_check` and optionally records any
  /// detected violations in `integrity_issues` without modifying or deleting
  /// offending rows.
  Future<List<QueryRow>> runForeignKeyAudit({bool recordIssues = true}) async {
    final violations = await customSelect('PRAGMA foreign_key_check').get();
    if (recordIssues && violations.isNotEmpty) {
      await _recordForeignKeyViolations(violations);
    }
    final unresolvedRow = await customSelect(
      "SELECT COUNT(*) AS cnt FROM integrity_issues WHERE resolution_status IN ('UNRESOLVED', 'QUARANTINED')",
    ).getSingle();
    unresolvedIntegrityIssueCount = unresolvedRow.read<int>('cnt');
    return violations;
  }

  Future<void> _recordForeignKeyViolations(List<QueryRow> violations) async {
    for (final v in violations) {
      final childTable = v.read<String>('table');
      final rowId = v.readNullable<int>('rowid');
      final parentTable = v.read<String>('parent');

      String? entityId;
      String? rawJson;
      if (rowId != null && await _tableExists(childTable)) {
        final rawRow = await customSelect(
          'SELECT * FROM $childTable WHERE rowid = ? LIMIT 1',
          variables: [Variable.withInt(rowId)],
        ).getSingleOrNull();
        if (rawRow != null) {
          entityId = rawRow.data['id']?.toString();
          rawJson = jsonEncode(rawRow.data);
        }
      }

      // Avoid duplicating identical unresolved issue records on every open.
      final existing = await customSelect(
        '''
        SELECT id FROM integrity_issues
        WHERE issue_type = 'FK_VIOLATION'
          AND entity_type = ?
          AND COALESCE(entity_id, '') = COALESCE(?, '')
          AND COALESCE(parent_table, '') = COALESCE(?, '')
          AND resolution_status = 'UNRESOLVED'
        LIMIT 1
        ''',
        variables: [
          Variable.withString(childTable),
          Variable(entityId),
          Variable(parentTable),
        ],
      ).getSingleOrNull();

      if (existing != null) continue;

      await _insertIntegrityIssue(
        issueType: 'FK_VIOLATION',
        entityType: childTable,
        entityId: entityId ?? rowId?.toString(),
        parentTable: parentTable,
        details:
            'Foreign key violation in $childTable referencing $parentTable (rowid: $rowId). Row preserved untouched.',
        rawRecordJson: rawJson,
        resolutionStatus: 'UNRESOLVED',
      );
    }
  }

  Future<void> _insertIntegrityIssue({
    required String issueType,
    required String entityType,
    required String? entityId,
    required String? parentTable,
    required String details,
    required String? rawRecordJson,
    required String resolutionStatus,
  }) async {
    final nowSeconds = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
    await customStatement(
      '''
      INSERT INTO integrity_issues (
        id, detected_at, schema_version, issue_type, entity_type,
        entity_id, parent_table, details, raw_record_json, resolution_status
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      ''',
      [
        _uuid.v4(),
        nowSeconds,
        currentSchemaVersion,
        issueType,
        entityType,
        entityId,
        parentTable,
        details,
        rawRecordJson,
        resolutionStatus,
      ],
    );
  }

  Future<String> _ensureDefaultWorkspace() async {
    final existing = await customSelect(
      'SELECT id FROM local_workspaces WHERE is_active = 1 LIMIT 1',
    ).getSingleOrNull();
    if (existing != null) {
      return existing.read<String>('id');
    }

    final anyRow = await customSelect(
      'SELECT id FROM local_workspaces LIMIT 1',
    ).getSingleOrNull();
    if (anyRow != null) {
      final id = anyRow.read<String>('id');
      await customStatement(
        'UPDATE local_workspaces SET is_active = 1 WHERE id = ?',
        [id],
      );
      return id;
    }

    final id = _uuid.v4();
    final nowSeconds = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
    await customStatement(
      '''
      INSERT INTO local_workspaces (
        id, name, mode, is_active, created_at, updated_at
      ) VALUES (?, 'Local Workspace', 'OFFLINE', 1, ?, ?)
      ''',
      [id, nowSeconds, nowSeconds],
    );
    await customStatement(
      '''
      INSERT OR REPLACE INTO sync_metadata (
        key, workspace_id, value, updated_at
      ) VALUES ('active_workspace_id', ?, ?, ?)
      ''',
      [id, id, nowSeconds],
    );
    return id;
  }

  Future<void> _addSyncColumns(String tableName) async {
    await _addColumnIfMissing(tableName, 'cloud_id', 'TEXT');
    await _addColumnIfMissing(tableName, 'workspace_id', 'TEXT');
    await _addColumnIfMissing(
      tableName,
      'created_at',
      'INTEGER NOT NULL DEFAULT 0',
    );
    await _addColumnIfMissing(
      tableName,
      'updated_at',
      'INTEGER NOT NULL DEFAULT 0',
    );
    await _addColumnIfMissing(
      tableName,
      'local_revision',
      'INTEGER NOT NULL DEFAULT 1',
    );
    await _addColumnIfMissing(tableName, 'last_synced_version', 'INTEGER');
    await _addColumnIfMissing(
      tableName,
      'sync_status',
      "TEXT NOT NULL DEFAULT 'PENDING'",
    );
    await _addColumnIfMissing(tableName, 'last_synced_at', 'INTEGER');
    await _addColumnIfMissing(tableName, 'deleted_at', 'INTEGER');
    await _addColumnIfMissing(tableName, 'archived_at', 'INTEGER');
  }

  Future<void> _backfillTimestamps(
    String tableName,
    String? sourceColumn,
  ) async {
    final nowSeconds = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
    final expr = sourceColumn != null
        ? 'COALESCE($sourceColumn, $nowSeconds)'
        : '$nowSeconds';
    await customStatement(
      'UPDATE $tableName SET created_at = $expr WHERE created_at = 0',
    );
    await customStatement(
      'UPDATE $tableName SET updated_at = created_at WHERE updated_at = 0',
    );
  }

  Future<void> _createIndexes() async {
    final indexes = <String>[
      // Existing performance indexes
      'CREATE INDEX IF NOT EXISTS idx_examinations_patient_date ON examinations (patient_id, examination_date DESC, id DESC)',
      'CREATE INDEX IF NOT EXISTS idx_medical_images_exam_date ON medical_images (examination_id, clinical_date, id)',
      'CREATE INDEX IF NOT EXISTS idx_model_runs_exam_ts ON model_runs (examination_id, execution_timestamp DESC, id DESC)',
      'CREATE INDEX IF NOT EXISTS idx_model_run_results_run ON model_run_results (model_run_id)',
      'CREATE INDEX IF NOT EXISTS idx_model_findings_result_label ON model_findings (model_run_result_id, label, id)',
      'CREATE INDEX IF NOT EXISTS idx_doctor_reviews_exam_date ON doctor_reviews (examination_id, reviewed_at DESC, id DESC)',
      'CREATE INDEX IF NOT EXISTS idx_final_reports_exam_date ON final_reports (examination_id, generated_at DESC, id DESC)',
      'CREATE INDEX IF NOT EXISTS idx_medical_documents_patient_date ON medical_documents (patient_id, clinical_date DESC, imported_at DESC)',
      'CREATE INDEX IF NOT EXISTS idx_prev_med_info_patient ON previous_medical_informations (patient_id)',
      'CREATE INDEX IF NOT EXISTS idx_prev_meds_patient ON previous_medications (patient_id)',
      'CREATE INDEX IF NOT EXISTS idx_prev_tests_patient ON previous_test_results (patient_id)',
      'CREATE INDEX IF NOT EXISTS idx_evidence_analysis ON evidence (analysis_id)',
      'CREATE INDEX IF NOT EXISTS idx_evidence_examination ON evidence (examination_id)',
      'CREATE INDEX IF NOT EXISTS idx_evidence_source ON evidence (source_id)',
      // v6 indexes
      'CREATE INDEX IF NOT EXISTS idx_exam_amendments_exam_date ON examination_amendments (examination_id, authored_at DESC, id DESC)',
      'CREATE INDEX IF NOT EXISTS idx_patients_active ON patients (archived_at, deleted_at, name)',
      'CREATE INDEX IF NOT EXISTS idx_sync_items_status_created ON sync_items (sync_status, created_at ASC)',
      'CREATE INDEX IF NOT EXISTS idx_sync_items_entity ON sync_items (entity_type, entity_id, operation)',
      'CREATE INDEX IF NOT EXISTS idx_sync_conflicts_status ON sync_conflicts (status, detected_at DESC)',
      'CREATE INDEX IF NOT EXISTS idx_integrity_issues_status ON integrity_issues (resolution_status, detected_at DESC)',
      'CREATE UNIQUE INDEX IF NOT EXISTS idx_cloud_id_mappings_cloud ON cloud_id_mappings (entity_type, cloud_id)',
      // Unique partial cloud_id indexes on all synced tables
      for (final tableName in _syncedTables.keys)
        'CREATE UNIQUE INDEX IF NOT EXISTS idx_${tableName}_cloud_id ON $tableName (cloud_id) WHERE cloud_id IS NOT NULL',
    ];
    for (final sql in indexes) {
      await customStatement(sql);
    }
  }

  Future<bool> _tableExists(String tableName) async {
    final row = await customSelect(
      "SELECT name FROM sqlite_master WHERE type = 'table' AND name = ? LIMIT 1",
      variables: [Variable.withString(tableName)],
    ).getSingleOrNull();
    return row != null;
  }

  Future<Set<String>> _getColumnNames(String tableName) async {
    final rows = await customSelect('PRAGMA table_info($tableName)').get();
    return rows.map((r) => r.read<String>('name')).toSet();
  }

  Future<void> _addColumnIfMissing(
    String tableName,
    String columnName,
    String columnDefinition,
  ) async {
    final cols = await _getColumnNames(tableName);
    if (!cols.contains(columnName)) {
      await customStatement(
        'ALTER TABLE $tableName ADD COLUMN $columnName $columnDefinition',
      );
    }
  }

  Future<void> _createTableIfMissing(
    Migrator m,
    TableInfo table,
    String tableName,
  ) async {
    if (!await _tableExists(tableName)) {
      await m.createTable(table);
    }
  }

  static bool _isValidUuid(String value) {
    try {
      return Uuid.isValidUUID(fromString: value.trim());
    } catch (_) {
      return false;
    }
  }
}
