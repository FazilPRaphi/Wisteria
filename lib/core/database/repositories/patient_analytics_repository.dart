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

class PatientAnalyticsRepository {
  final WisteriaDatabase db;
  PatientAnalyticsRepository(this.db);

  Future<List<Screening>> load(String patientId) async {
    final e = db.examinations;
    final r = db.modelRuns;
    final m = db.medicalModels;
    final v = db.modelVersions;
    final s = db.modelRunResults;
    final f = db.modelFindings;
    // Keep drafts and incomplete runs. Skip raw model output.
    final query =
        db.select(e).join([
            leftOuterJoin(
              r,
              r.examinationId.equalsExp(e.id),
              useColumns: false,
            ),
            leftOuterJoin(m, m.id.equalsExp(r.modelId), useColumns: false),
            leftOuterJoin(
              v,
              v.id.equalsExp(r.modelVersionId) & v.modelId.equalsExp(r.modelId),
              useColumns: false,
            ),
            leftOuterJoin(s, s.modelRunId.equalsExp(r.id), useColumns: false),
            leftOuterJoin(
              f,
              f.modelRunResultId.equalsExp(s.id) &
                  f.label.equals('classification'),
              useColumns: false,
            ),
          ])
          ..addColumns([
            r.modelId,
            r.inputImageId,
            m.name,
            m.task,
            v.version,
            s.status,
            s.confidence,
            f.value,
            f.confidence,
          ])
          ..where(e.patientId.equals(patientId))
          ..orderBy([
            OrderingTerm.desc(e.examinationDate),
            OrderingTerm.desc(e.id),
            OrderingTerm.desc(r.executionTimestamp),
            OrderingTerm.desc(r.id),
            OrderingTerm.asc(f.id),
          ]);
    final byExam = <String, Screening>{};
    for (final row in await query.get()) {
      final exam = row.readTable(e);
      if (byExam.containsKey(exam.id)) continue;
      final id = row.read(r.modelId);
      final catalog = id == null ? null : SystemModelCatalog.getById(id);
      final model = _text(row.read(m.name)) ?? catalog?.displayName;
      final type = _text(exam.examinationType) ?? 'Unspecified';
      final task = _text(row.read(m.task)) ?? catalog?.task;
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
      final status = _text(row.read(s.status))?.toUpperCase();
      final score = double.tryParse(
        _text(row.read(f.confidence)) ?? row.read(s.confidence) ?? '',
      );
      byExam[exam.id] = Screening(
        exam: exam,
        category: category ?? model ?? type,
        modelId: id,
        inputImageId: row.read(r.inputImageId),
        model: model ?? id,
        version: _text(row.read(v.version)),
        runStatus: status,
        prediction: status == 'SUCCESS' ? _text(row.read(f.value)) : null,
        confidence:
            status == 'SUCCESS' && score != null && score >= 0 && score <= 1
            ? score
            : null,
      );
    }
    return byExam.values.toList();
  }
}
