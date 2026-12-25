import 'dart:convert';

import 'package:drift/drift.dart';

import '../../models/system_model_catalog.dart';
import '../database.dart';

String? _text(String? value) =>
    value == null || value.trim().isEmpty ? null : value.trim();

/// One exam, with its latest run. Never replace a failure with an older score.
class Screening {
  final Examination exam;
  final String category;
  final String? modelId;
  final String? inputImageId;
  final String? model;
  final String? version;
  final String? runStatus;
  final String? prediction;
  final double? confidence;
  final Map<String, double>? muraScores;

  const Screening({
    required this.exam,
    required this.category,
    this.modelId,
    this.inputImageId,
    this.model,
    this.version,
    this.runStatus,
    this.prediction,
    this.confidence,
    this.muraScores,
  });

  String get status => _text(exam.status)?.toUpperCase() ?? 'UNKNOWN';
  bool get completed => status == 'COMPLETED';
  bool get pending =>
      const {'DRAFT', 'PENDING', 'IN_PROGRESS'}.contains(status);
  String get classification {
    if (modelId == null) return 'No run';
    if (runStatus == null) return 'No result';
    if (runStatus != 'SUCCESS') return 'Run: $runStatus';
    return prediction ?? '—';
  }

  String get confidenceLabel =>
      confidence == null ? '—' : '${(confidence! * 100).toStringAsFixed(1)}%';
}

Map<String, double>? _muraScores(String? raw) {
  if (raw == null) return null;
  try {
    final parsed = jsonDecode(raw);
    if (parsed case {
      'Normal': final num normal,
      'Abnormal': final num abnormal,
    }) {
      if (normal >= 0 &&
          abnormal >= 0 &&
          (normal + abnormal - 1).abs() <= 1e-6) {
        return {'Normal': normal.toDouble(), 'Abnormal': abnormal.toDouble()};
      }
    }
  } on FormatException {
    return null;
  }
  return null;
}

class PatientAnalyticsRepository {
  final WisteriaDatabase db;
  PatientAnalyticsRepository(this.db);

  Future<List<Screening>> load(
    String patientId, {
    bool includeMuraScores = true,
  }) async {
    final muraSelect = includeMuraScores
        ? "CASE WHEN r.model_id = '${SystemModelCatalog.muraId}' AND s.status = 'SUCCESS' THEN s.raw_model_output ELSE NULL END"
        : 'NULL';
    final rows = await db
        .customSelect(
          '''
          WITH ranked AS (
            SELECT
              e.id,
              e.patient_id,
              e.examination_type,
              e.examination_date,
              e.doctor_notes,
              e.previous_data_range,
              e.status,
              e.cloud_id,
              e.workspace_id,
              e.created_at,
              e.updated_at,
              e.local_revision,
              e.last_synced_version,
              e.sync_status,
              e.last_synced_at,
              e.deleted_at,
              e.archived_at,
              $muraSelect AS mura_output,
              r.model_id,
              r.input_image_id,
              m.name AS model_name,
              m.task AS model_task,
              v.version AS model_version,
              s.status AS run_status,
              s.confidence AS result_confidence,
              f.value AS finding_value,
              f.confidence AS finding_confidence,
              ROW_NUMBER() OVER (
                PARTITION BY e.id
                ORDER BY
                  r.execution_timestamp DESC,
                  r.id DESC,
                  f.id ASC
              ) AS rn
            FROM examinations e
            LEFT JOIN model_runs r
              ON r.examination_id = e.id
            LEFT JOIN medical_models m
              ON m.id = r.model_id
            LEFT JOIN model_versions v
              ON v.id = r.model_version_id AND v.model_id = r.model_id
            LEFT JOIN model_run_results s
              ON s.model_run_id = r.id
            LEFT JOIN model_findings f
              ON f.model_run_result_id = s.id AND f.label = 'classification'
            WHERE e.patient_id = ?
          )
          SELECT
            id,
            patient_id,
            examination_type,
            examination_date,
            doctor_notes,
            previous_data_range,
            status,
            cloud_id,
            workspace_id,
            created_at,
            updated_at,
            local_revision,
            last_synced_version,
            sync_status,
            last_synced_at,
            deleted_at,
            archived_at,
            mura_output,
            model_id,
            input_image_id,
            model_name,
            model_task,
            model_version,
            run_status,
            result_confidence,
            finding_value,
            finding_confidence
          FROM ranked
          WHERE rn = 1
          ORDER BY examination_date DESC, id DESC
          ''',
          variables: [Variable.withString(patientId)],
          readsFrom: {
            db.examinations,
            db.modelRuns,
            db.medicalModels,
            db.modelVersions,
            db.modelRunResults,
            db.modelFindings,
          },
        )
        .get();
    final screenings = <Screening>[];
    for (final row in rows) {
      final exam = db.examinations.map(row.data);
      final id = row.readNullable<String>('model_id');
      final catalog = id == null ? null : SystemModelCatalog.getById(id);
      final model = _text(row.readNullable<String>('model_name')) ?? catalog?.displayName;
      final type = _text(exam.examinationType) ?? 'Unspecified';
      final task = _text(row.readNullable<String>('model_task')) ?? catalog?.task;
      // Prefer the full screening name to abbreviated tasks in the catalog.
      final category = catalog != null
          ? _text(
              catalog.displayName.replaceFirst(
                RegExp(
                  r'\s+(?:—\s+)?ResNet-?\d+(?:\s+V\d+)?$',
                  caseSensitive: false,
                ),
                '',
              ),
            )
          : _text(
              task?.replaceFirst(
                RegExp(r'\bclassification$', caseSensitive: false),
                '',
              ),
            );
      final status = _text(row.readNullable<String>('run_status'))?.toUpperCase();
      final score = double.tryParse(
        _text(row.readNullable<String>('finding_confidence')) ??
            row.readNullable<String>('result_confidence') ??
            '',
      );
      final isMixed = type.toUpperCase() == 'MIXED';
      screenings.add(
        Screening(
          exam: exam,
          category: isMixed ? 'Mixed' : (category ?? model ?? type),
          muraScores: includeMuraScores
              ? _muraScores(row.readNullable<String>('mura_output'))
              : null,
          modelId: id,
          inputImageId: row.readNullable<String>('input_image_id'),
          model: model ?? id,
          version: _text(row.readNullable<String>('model_version')),
          runStatus: status,
          prediction: status == 'SUCCESS'
              ? _text(row.readNullable<String>('finding_value'))
              : null,
          confidence:
              status == 'SUCCESS' && score != null && score >= 0 && score <= 1
              ? score
              : null,
        ),
      );
    }
    return screenings;
  }
}
