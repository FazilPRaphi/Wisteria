import 'dart:convert';

import 'package:drift/drift.dart' hide Column;
import 'package:flutter/material.dart';

import '../../core/database/database.dart';
import '../../core/theme/wisteria_theme.dart';
import '../shared/wisteria_back_button.dart';

class _IssueDiagnostics {
  final bool rowExistsLocally;
  final bool hasActiveFkViolation;
  final String dependencySummary;
  final String? relinkableExamId;
  final Map<String, String> safeMetadata;

  const _IssueDiagnostics({
    required this.rowExistsLocally,
    required this.hasActiveFkViolation,
    required this.dependencySummary,
    required this.relinkableExamId,
    required this.safeMetadata,
  });
}

/// Safe review & remediation screen for records recorded in `integrity_issues`.
///
/// Guarantees:
/// - Never auto-deletes quarantined or orphaned records.
/// - Never disables SQLite foreign-key checks or force-uploads invalid records.
/// - Never logs or exposes sensitive clinical payloads (names, notes, OCR text).
class IntegrityIssuesPage extends StatefulWidget {
  final WisteriaDatabase database;

  const IntegrityIssuesPage({super.key, required this.database});

  @override
  State<IntegrityIssuesPage> createState() => _IntegrityIssuesPageState();
}

class _IntegrityIssuesPageState extends State<IntegrityIssuesPage> {
  static const Set<String> _allowedMetadataKeys = {
    'id',
    'patient_id',
    'examination_id',
    'analysis_id',
    'model_run_id',
    'model_run_result_id',
    'input_image_id',
    'author_doctor_id',
    'source_type',
    'source_id',
    'status',
    'format',
    'modality',
    'created_at',
    'updated_at',
    'archived_at',
    'deleted_at',
  };

  static const Set<String> _allowedTables = {
    'doctor_profiles',
    'patients',
    'previous_medical_informations',
    'previous_medications',
    'previous_test_results',
    'medical_documents',
    'examinations',
    'examination_amendments',
    'medical_images',
    'model_runs',
    'model_run_results',
    'model_findings',
    'ai_analyses',
    'evidence',
    'doctor_reviews',
    'final_reports',
  };

  List<IntegrityIssue> _issues = [];
  Map<String, _IssueDiagnostics> _diagnostics = {};
  bool _isLoading = true;
  bool _isBusy = false;
  String? _statusMessage;

  @override
  void initState() {
    super.initState();
    _loadAndAudit();
  }

  Future<void> _loadAndAudit() async {
    setState(() {
      _isLoading = true;
    });

    final db = widget.database;
    final issues = await (db.select(db.integrityIssues)
          ..orderBy([(i) => OrderingTerm.desc(i.detectedAt)]))
        .get();

    // Run fresh read-only PRAGMA foreign_key_check without modifying rows.
    final fkRows = await db.customSelect('PRAGMA foreign_key_check').get();
    final activeViolationTables = <String>{};
    for (final r in fkRows) {
      final tbl = r.readNullable<String>('table');
      if (tbl != null) activeViolationTables.add(tbl);
    }

    final diagMap = <String, _IssueDiagnostics>{};
    for (final issue in issues) {
      diagMap[issue.id] = await _inspectIssue(
        db,
        issue,
        activeViolationTables,
      );
    }

    if (!mounted) return;
    setState(() {
      _issues = issues;
      _diagnostics = diagMap;
      _isLoading = false;
    });
  }

  Future<_IssueDiagnostics> _inspectIssue(
    WisteriaDatabase db,
    IntegrityIssue issue,
    Set<String> activeViolationTables,
  ) async {
    final table = _tableNameFor(issue.entityType);
    var rowExists = false;
    final deps = <String>[];
    String? relinkableExamId;
    final safeMeta = <String, String>{};

    // Extract structural IDs ONLY from preserved rawRecordJson (redact PHI).
    Map<String, dynamic> rawMap = const {};
    if (issue.rawRecordJson != null && issue.rawRecordJson!.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(issue.rawRecordJson!);
        if (decoded is Map) {
          rawMap = Map<String, dynamic>.from(decoded);
        }
      } catch (_) {}
    }

    for (final entry in rawMap.entries) {
      if (_allowedMetadataKeys.contains(entry.key) && entry.value != null) {
        safeMeta[entry.key] = entry.value.toString();
      }
    }

    if (table != null &&
        _allowedTables.contains(table) &&
        issue.entityId != null &&
        issue.entityId!.isNotEmpty) {
      final hit = await db
          .customSelect(
            'SELECT id FROM $table WHERE id = ? LIMIT 1',
            variables: [Variable.withString(issue.entityId!)],
          )
          .getSingleOrNull();
      rowExists = hit != null;

      if (table == 'patients') {
        final exCnt = await _countWhere(db, 'examinations', 'patient_id', issue.entityId!);
        final docCnt = await _countWhere(db, 'medical_documents', 'patient_id', issue.entityId!);
        deps.add('$exCnt examination(s), $docCnt document(s) depend on this patient.');
      } else if (table == 'examinations') {
        final imgCnt = await _countWhere(db, 'medical_images', 'examination_id', issue.entityId!);
        final evCnt = await _countWhere(db, 'evidence', 'examination_id', issue.entityId!);
        deps.add('$imgCnt image(s), $evCnt evidence row(s) depend on this examination.');
      }
    }

    if (issue.parentTable != null &&
        _allowedTables.contains(issue.parentTable!)) {
      final parentId = _guessParentId(issue.parentTable!, rawMap);
      if (parentId != null && parentId.isNotEmpty) {
        final parentHit = await db
            .customSelect(
              'SELECT id FROM ${issue.parentTable!} WHERE id = ? LIMIT 1',
              variables: [Variable.withString(parentId)],
            )
            .getSingleOrNull();
        deps.add(
          parentHit != null
              ? 'Parent ${issue.parentTable} ($parentId) exists locally.'
              : 'Parent ${issue.parentTable} ($parentId) is missing locally.',
        );
      } else {
        deps.add('Referenced parent table: ${issue.parentTable}.');
      }
    }

    // Check if an orphan evidence record's analysis_id actually matches an examination.
    if (issue.entityType == 'evidence' && rowExists) {
      final oldAnalysisId = rawMap['analysis_id']?.toString();
      if (oldAnalysisId != null && oldAnalysisId.isNotEmpty) {
        final examHit = await db
            .customSelect(
              'SELECT id FROM examinations WHERE id = ? LIMIT 1',
              variables: [Variable.withString(oldAnalysisId)],
            )
            .getSingleOrNull();
        if (examHit != null) {
          relinkableExamId = oldAnalysisId;
          deps.add(
            'Safe repair available: matching examination ($oldAnalysisId) exists locally.',
          );
        }
      }
    }

    if (!rowExists && issue.entityId != null) {
      deps.add('Record is not present in live table (snapshot preserved locally).');
    }

    final hasViolation =
        table != null && activeViolationTables.contains(table);
    return _IssueDiagnostics(
      rowExistsLocally: rowExists,
      hasActiveFkViolation: hasViolation,
      dependencySummary: deps.isEmpty
          ? 'No active child dependencies detected.'
          : deps.join(' '),
      relinkableExamId: relinkableExamId,
      safeMetadata: safeMeta,
    );
  }

  Future<int> _countWhere(
    WisteriaDatabase db,
    String table,
    String col,
    String id,
  ) async {
    try {
      final row = await db
          .customSelect(
            'SELECT COUNT(*) AS c FROM $table WHERE $col = ?',
            variables: [Variable.withString(id)],
          )
          .getSingle();
      return row.read<int>('c');
    } catch (_) {
      return 0;
    }
  }

  String? _tableNameFor(String entityType) => switch (entityType) {
    'doctor_profile' || 'doctor_profiles' => 'doctor_profiles',
    'patient' || 'patients' => 'patients',
    'previous_medical_information' ||
    'previous_medical_informations' => 'previous_medical_informations',
    'previous_medication' || 'previous_medications' => 'previous_medications',
    'previous_test_result' || 'previous_test_results' => 'previous_test_results',
    'medical_document' || 'medical_documents' => 'medical_documents',
    'examination' || 'examinations' => 'examinations',
    'examination_amendment' ||
    'examination_amendments' => 'examination_amendments',
    'medical_image' || 'medical_images' => 'medical_images',
    'model_run' || 'model_runs' => 'model_runs',
    'model_run_result' || 'model_run_results' => 'model_run_results',
    'model_finding' || 'model_findings' => 'model_findings',
    'ai_analysis' || 'ai_analyses' => 'ai_analyses',
    'evidence' => 'evidence',
    'doctor_review' || 'doctor_reviews' => 'doctor_reviews',
    'final_report' || 'final_reports' => 'final_reports',
    _ => null,
  };

  String? _guessParentId(String parentTable, Map<String, dynamic> rawMap) =>
      switch (parentTable) {
        'patients' => rawMap['patient_id']?.toString(),
        'examinations' => rawMap['examination_id']?.toString(),
        'ai_analyses' => rawMap['analysis_id']?.toString(),
        'model_runs' => rawMap['model_run_id']?.toString(),
        'model_run_results' => rawMap['model_run_result_id']?.toString(),
        'medical_images' => rawMap['input_image_id']?.toString(),
        'doctor_profiles' => rawMap['author_doctor_id']?.toString(),
        _ => null,
      };

  Future<void> _keepQuarantined(IntegrityIssue issue) async {
    setState(() {
      _isBusy = true;
      _statusMessage = null;
    });
    final stamp = DateTime.now().toUtc().toIso8601String();
    final updatedDetails =
        '${issue.details}\n[$stamp] Kept quarantined (local-only; upload remains blocked).';
    await (widget.database.update(widget.database.integrityIssues)
          ..where((i) => i.id.equals(issue.id)))
        .write(
      IntegrityIssuesCompanion(
        resolutionStatus: const Value('QUARANTINED'),
        details: Value(updatedDetails),
      ),
    );
    await _loadAndAudit();
    if (mounted) {
      setState(() {
        _isBusy = false;
        _statusMessage =
            'Record kept quarantined locally and remains blocked from cloud upload.';
      });
    }
  }

  Future<void> _relinkEvidenceToExamination(
    IntegrityIssue issue,
    String examId,
  ) async {
    if (issue.entityId == null) return;
    setState(() {
      _isBusy = true;
      _statusMessage = null;
    });
    try {
      await widget.database.transaction(() async {
        await widget.database.customStatement(
          "UPDATE evidence SET analysis_id = NULL, examination_id = ?, sync_status = 'PENDING' WHERE id = ?",
          [examId, issue.entityId!],
        );
        final stamp = DateTime.now().toUtc().toIso8601String();
        await (widget.database.update(widget.database.integrityIssues)
              ..where((i) => i.id.equals(issue.id)))
            .write(
          IntegrityIssuesCompanion(
            resolutionStatus: const Value('REPAIRED'),
            parentTable: const Value('examinations'),
            details: Value(
              '${issue.details}\n[$stamp] Relinked evidence to existing examination parent.',
            ),
          ),
        );
      });
      await _loadAndAudit();
      if (mounted) {
        setState(() {
          _statusMessage = 'Evidence record safely relinked to examination.';
        });
      }
    } finally {
      if (mounted) setState(() => _isBusy = false);
    }
  }

  Future<void> _markRepairedWhenVerified(IntegrityIssue issue) async {
    final diag = _diagnostics[issue.id];
    if (diag == null || (diag.rowExistsLocally && diag.hasActiveFkViolation)) {
      setState(() {
        _statusMessage =
            'Cannot mark repaired while an active foreign-key violation remains on this table.';
      });
      return;
    }

    setState(() {
      _isBusy = true;
      _statusMessage = null;
    });
    final stamp = DateTime.now().toUtc().toIso8601String();
    await (widget.database.update(widget.database.integrityIssues)
          ..where((i) => i.id.equals(issue.id)))
        .write(
      IntegrityIssuesCompanion(
        resolutionStatus: const Value('REPAIRED'),
        details: Value(
          '${issue.details}\n[$stamp] Verified no active foreign-key violation; marked repaired.',
        ),
      ),
    );
    await _loadAndAudit();
    if (mounted) {
      setState(() {
        _isBusy = false;
        _statusMessage = 'Issue verified and marked repaired.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = WisteriaColors.of(context);
    final blockedCount = _issues
        .where(
          (i) =>
              i.resolutionStatus == 'UNRESOLVED' ||
              i.resolutionStatus == 'QUARANTINED',
        )
        .length;

    return Scaffold(
      backgroundColor: colors.background,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
              child: Row(
                children: [
                  const WisteriaBackButton(label: 'Back to Sync'),
                  const Spacer(),
                  OutlinedButton.icon(
                    key: const Key('integrity_recheck_btn'),
                    style: OutlinedButton.styleFrom(
                      shape: const RoundedRectangleBorder(
                        borderRadius: BorderRadius.zero,
                      ),
                      side: BorderSide(color: colors.border),
                    ),
                    onPressed: _isBusy ? null : _loadAndAudit,
                    icon: const Icon(Icons.refresh_rounded, size: 16),
                    label: const Text('Re-check Integrity'),
                  ),
                ],
              ),
            ),
            Expanded(
              child: _isLoading
                  ? Center(
                      child: CircularProgressIndicator(color: colors.primary),
                    )
                  : SingleChildScrollView(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 32,
                        vertical: 8,
                      ),
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 920),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Text(
                                'Database Integrity Issues',
                                style: TextStyle(
                                  fontSize: 22,
                                  fontWeight: FontWeight.w700,
                                  color: colors.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                '$blockedCount blocked record(s). Quarantined and unresolved records are preserved locally and blocked from cloud upload until safely repaired.',
                                style: TextStyle(
                                  fontSize: 13.5,
                                  color: colors.textMuted,
                                ),
                              ),
                              const SizedBox(height: 14),
                              Container(
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: colors.surfaceLowest,
                                  border: Border.all(color: colors.border),
                                ),
                                child: Text(
                                  'Safety policy: Wisteria never auto-deletes quarantined records, never disables foreign-key checks, and never force-uploads invalid records. Clinical text fields are redacted from metadata previews.',
                                  style: TextStyle(
                                    fontSize: 12,
                                    height: 1.4,
                                    color: colors.textSecondary,
                                  ),
                                ),
                              ),
                              if (_statusMessage != null) ...[
                                const SizedBox(height: 14),
                                Container(
                                  padding: const EdgeInsets.all(12),
                                  decoration: BoxDecoration(
                                    color: colors.surfaceLowest,
                                    border: Border.all(
                                      color: colors.primary.withValues(
                                        alpha: 0.6,
                                      ),
                                    ),
                                  ),
                                  child: Text(
                                    _statusMessage!,
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      color: colors.textPrimary,
                                    ),
                                  ),
                                ),
                              ],
                              const SizedBox(height: 20),
                              if (_issues.isEmpty)
                                Container(
                                  padding: const EdgeInsets.all(32),
                                  decoration: BoxDecoration(
                                    color: colors.surfaceLow,
                                    border: Border.all(color: colors.border),
                                  ),
                                  child: Column(
                                    children: [
                                      Icon(
                                        Icons.verified_outlined,
                                        size: 32,
                                        color: colors.success,
                                      ),
                                      const SizedBox(height: 10),
                                      Text(
                                        'No integrity issues recorded.',
                                        style: TextStyle(
                                          fontSize: 14,
                                          color: colors.textSecondary,
                                        ),
                                      ),
                                    ],
                                  ),
                                )
                              else
                                ..._issues.map(
                                  (issue) => _buildIssueCard(colors, issue),
                                ),
                              const SizedBox(height: 32),
                            ],
                          ),
                        ),
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildIssueCard(WisteriaColorPalette colors, IntegrityIssue issue) {
    final diag = _diagnostics[issue.id];
    final isBlocked =
        issue.resolutionStatus == 'UNRESOLVED' ||
        issue.resolutionStatus == 'QUARANTINED';
    final badgeColor = isBlocked
        ? (issue.resolutionStatus == 'QUARANTINED'
              ? colors.warning
              : colors.error)
        : colors.success;
    final canMarkRepaired =
        isBlocked &&
        diag != null &&
        (!diag.rowExistsLocally || !diag.hasActiveFkViolation);

    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: colors.surfaceLow,
        border: Border.all(color: badgeColor.withValues(alpha: 0.55)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${issue.issueType}  •  ${issue.entityType}',
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w700,
                        color: colors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      'ID: ${issue.entityId ?? '(none)'}  •  Parent: ${issue.parentTable ?? '(none)'}  •  Schema v${issue.schemaVersion}  •  ${issue.detectedAt.toLocal()}',
                      style: TextStyle(fontSize: 12, color: colors.textMuted),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  border: Border.all(color: badgeColor),
                ),
                child: Text(
                  issue.resolutionStatus,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: badgeColor,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            issue.details,
            style: TextStyle(
              fontSize: 12.5,
              height: 1.45,
              color: colors.textSecondary,
            ),
          ),
          if (diag != null) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: colors.surfaceLowest,
                border: Border.all(color: colors.borderSubtle),
              ),
              child: Text(
                'Dependency check: ${diag.dependencySummary}'
                '${diag.hasActiveFkViolation ? " Active foreign-key violation still present on ${issue.entityType}." : ""}',
                style: TextStyle(fontSize: 12, color: colors.textSecondary),
              ),
            ),
            if (diag.safeMetadata.isNotEmpty) ...[
              const SizedBox(height: 8),
              Material(
                type: MaterialType.transparency,
                child: ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  title: Text(
                    'Structural Metadata (clinical fields redacted)',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: colors.primary,
                    ),
                  ),
                  children: [
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(10),
                      color: colors.surfaceLowest,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: diag.safeMetadata.entries
                            .map(
                              (e) => Padding(
                                padding: const EdgeInsets.only(bottom: 3),
                                child: Text(
                                  '${e.key}: ${e.value}',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontFamily: 'monospace',
                                    color: colors.textSecondary,
                                  ),
                                ),
                              ),
                            )
                            .toList(),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
          if (isBlocked) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              children: [
                if (diag?.relinkableExamId != null)
                  FilledButton.icon(
                    key: Key('integrity_relink_${issue.id}'),
                    onPressed: _isBusy
                        ? null
                        : () => _relinkEvidenceToExamination(
                            issue,
                            diag!.relinkableExamId!,
                          ),
                    icon: const Icon(Icons.link_rounded, size: 16),
                    label: const Text('Relink to Examination Parent'),
                  ),
                if (issue.resolutionStatus == 'UNRESOLVED')
                  OutlinedButton(
                    key: Key('integrity_quarantine_${issue.id}'),
                    style: OutlinedButton.styleFrom(
                      shape: const RoundedRectangleBorder(
                        borderRadius: BorderRadius.zero,
                      ),
                      side: BorderSide(color: colors.warning),
                      foregroundColor: colors.warning,
                    ),
                    onPressed: _isBusy ? null : () => _keepQuarantined(issue),
                    child: const Text('Keep Quarantined (Local-Only)'),
                  ),
                if (canMarkRepaired)
                  OutlinedButton(
                    key: Key('integrity_mark_repaired_${issue.id}'),
                    style: OutlinedButton.styleFrom(
                      shape: const RoundedRectangleBorder(
                        borderRadius: BorderRadius.zero,
                      ),
                      side: BorderSide(color: colors.success),
                      foregroundColor: colors.success,
                    ),
                    onPressed: _isBusy
                        ? null
                        : () => _markRepairedWhenVerified(issue),
                    child: const Text('Mark Verified & Repaired'),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
