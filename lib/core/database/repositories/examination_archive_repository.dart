import 'dart:io';

import 'package:drift/drift.dart';

import '../database.dart';
import 'patient_analytics_repository.dart';

class ArchiveEntry {
  final Screening screening;
  final MedicalImage? image;
  final DoctorReview? review;
  final FinalReport? report;
  final bool hasPdf;
  final List<String> includedModels;
  final int totalModels;
  final int completedModels;
  final int failedModels;

  ArchiveEntry(
    this.screening,
    this.image,
    this.review,
    this.report,
    this.hasPdf, {
    this.includedModels = const [],
    this.totalModels = 0,
    this.completedModels = 0,
    this.failedModels = 0,
  });

  Examination get exam => screening.exam;
  bool get isMixed => exam.examinationType.trim().toUpperCase() == 'MIXED';
  String get acknowledgementLabel {
    final s = review?.reviewStatus.toUpperCase();
    if (s == null || s.isEmpty) return 'Pending review';
    if (s == 'ACKNOWLEDGED') return 'Acknowledged';
    if (s == 'PARTIALLY_ACKNOWLEDGED') return 'Partial review';
    return review!.reviewStatus;
  }
  bool get hasReport =>
      hasPdf || (report?.finalizedAnalysis.trim().isNotEmpty ?? false);
  String get reportLabel => hasPdf
      ? 'PDF'
      : hasReport
      ? 'Text'
      : report == null
      ? 'None'
      : 'Missing';
  String get modality {
    if (isMixed) return 'Mixed';
    final label = image?.modality.trim() ?? '';
    final type = exam.examinationType.trim();
    if (screening.muraScores != null) return 'Musculoskeletal X-Ray';
    if (label.toUpperCase() == 'X-RAY' && type.toUpperCase() == 'CHEST X-RAY') {
      return type;
    }
    return label.isNotEmpty
        ? label
        : type.isNotEmpty
        ? type
        : 'Unspecified';
  }

  late final String searchText = [
    exam.id,
    exam.examinationType,
    modality,
    screening.model,
    ...includedModels,
    if (screening.muraScores != null) 'MURA',
    screening.category,
    screening.prediction,
    exam.doctorNotes,
    screening.status,
    if (isMixed) acknowledgementLabel,
  ].whereType<String>().join(' ').toLowerCase();
}

class ExaminationArchiveRepository {
  final WisteriaDatabase db;
  ExaminationArchiveRepository(this.db);

  // Use separate parallel patient-scoped queries to avoid multiplying exam
  // rows when a single exam has multiple images, reports and model runs.
  Future<List<ArchiveEntry>> load(String patientId) async {
    final e = db.examinations;
    final i = db.medicalImages;
    final r = db.doctorReviews;
    final f = db.finalReports;
    final results = await Future.wait([
      PatientAnalyticsRepository(db).load(patientId),
      (db.select(i).join([
              innerJoin(
                e,
                e.id.equalsExp(i.examinationId),
                useColumns: false,
              ),
            ])
            ..where(e.patientId.equals(patientId))
            ..orderBy([
              OrderingTerm.asc(i.clinicalDate),
              OrderingTerm.asc(i.id),
            ]))
          .get(),
      db
          .customSelect(
            '''
            WITH ranked AS (
              SELECT
                r.id, r.examination_id, r.review_status, r.reviewed_at,
                r.finalized_analysis, r.cloud_id, r.workspace_id, r.created_at,
                r.updated_at, r.local_revision, r.last_synced_version,
                r.sync_status, r.last_synced_at, r.deleted_at, r.archived_at,
                ROW_NUMBER() OVER (
                  PARTITION BY r.examination_id
                  ORDER BY r.reviewed_at DESC, r.id DESC
                ) AS rn
              FROM doctor_reviews r
              INNER JOIN examinations e ON e.id = r.examination_id
              WHERE e.patient_id = ?
            )
            SELECT id, examination_id, review_status, reviewed_at,
              finalized_analysis, cloud_id, workspace_id, created_at,
              updated_at, local_revision, last_synced_version, sync_status,
              last_synced_at, deleted_at, archived_at
            FROM ranked
            WHERE rn = 1
            ''',
            variables: [Variable.withString(patientId)],
            readsFrom: {r, e},
          )
          .get(),
      db
          .customSelect(
            '''
            WITH ranked AS (
              SELECT
                f.id, f.examination_id, f.generated_at, f.file_path,
                f.finalized_analysis, f.relative_path, f.checksum, f.byte_count,
                f.storage_object_path, f.file_sync_status, f.cloud_id,
                f.workspace_id, f.created_at, f.updated_at, f.local_revision,
                f.last_synced_version, f.sync_status, f.last_synced_at,
                f.deleted_at, f.archived_at,
                ROW_NUMBER() OVER (
                  PARTITION BY f.examination_id
                  ORDER BY f.generated_at DESC, f.id DESC
                ) AS rn
              FROM final_reports f
              INNER JOIN examinations e ON e.id = f.examination_id
              WHERE e.patient_id = ?
            )
            SELECT id, examination_id, generated_at, file_path,
              finalized_analysis, relative_path, checksum, byte_count,
              storage_object_path, file_sync_status, cloud_id, workspace_id,
              created_at, updated_at, local_revision, last_synced_version,
              sync_status, last_synced_at, deleted_at, archived_at
            FROM ranked
            WHERE rn = 1
            ''',
            variables: [Variable.withString(patientId)],
            readsFrom: {f, e},
          )
          .get(),
    ]);
    final screenings = results[0] as List<Screening>;
    if (screenings.isEmpty) return [];
    final images = results[1] as List<TypedResult>;
    final reviews = results[2] as List<QueryRow>;
    final reports = results[3] as List<QueryRow>;

    final byImage = <String, MedicalImage>{};
    final latestImage = <String, MedicalImage>{};
    for (final row in images) {
      final image = row.readTable(i);
      byImage[image.id] = image;
      latestImage[image.examinationId] = image;
    }
    final latestReview = <String, DoctorReview>{
      for (final row in reviews)
        row.read<String>('examination_id'): r.map(row.data),
    };
    final latestReport = <String, FinalReport>{
      for (final row in reports)
        row.read<String>('examination_id'): f.map(row.data),
    };
    final pdfs = <String>{};
    final candidates = latestReport.values
        .where((report) => report.filePath.toLowerCase().endsWith('.pdf'))
        .toList();
    for (var offset = 0; offset < candidates.length; offset += 16) {
      final batch = candidates.skip(offset).take(16);
      await Future.wait(
        batch.map((report) async {
          try {
            if (await File(report.filePath).exists()) pdfs.add(report.id);
          } on FileSystemException {
            // Keep the saved text accessible even when the file is unavailable.
          }
        }),
      );
    }
    final mixedIds = screenings
        .where((s) => s.exam.examinationType.trim().toUpperCase() == 'MIXED')
        .map((s) => s.exam.id)
        .toList();
    final mixedSummaryByExam = <String, ({List<String> models, int total, int completed, int failed})>{};
    if (mixedIds.isNotEmpty) {
      final placeholders = List.filled(mixedIds.length, '?').join(',');
      final mixedRows = await db
          .customSelect(
            '''
            WITH ranked AS (
              SELECT
                r.examination_id,
                r.model_id,
                COALESCE(m.name, r.model_id) AS model_name,
                s.status AS run_status,
                ROW_NUMBER() OVER (
                  PARTITION BY r.examination_id, r.model_id
                  ORDER BY r.execution_timestamp DESC, r.rowid DESC
                ) AS rn
              FROM model_runs r
              LEFT JOIN medical_models m ON m.id = r.model_id
              LEFT JOIN model_run_results s ON s.model_run_id = r.id
              WHERE r.examination_id IN ($placeholders)
            )
            SELECT examination_id, model_name, run_status
            FROM ranked
            WHERE rn = 1
            ORDER BY examination_id, model_name
            ''',
            variables: [for (final id in mixedIds) Variable.withString(id)],
            readsFrom: {db.modelRuns, db.medicalModels, db.modelRunResults},
          )
          .get();
      final grouped = <String, List<QueryRow>>{};
      for (final row in mixedRows) {
        final eid = row.read<String>('examination_id');
        (grouped[eid] ??= []).add(row);
      }
      for (final entry in grouped.entries) {
        final models = <String>[];
        var completed = 0;
        var failed = 0;
        for (final row in entry.value) {
          models.add(row.read<String>('model_name'));
          final st = (row.readNullable<String>('run_status') ?? '').toUpperCase();
          if (st == 'SUCCESS') {
            completed++;
          } else if (st == 'FAILED') {
            failed++;
          }
        }
        mixedSummaryByExam[entry.key] = (
          models: models,
          total: entry.value.length,
          completed: completed,
          failed: failed,
        );
      }
    }

    return screenings.map((screening) {
      final id = screening.exam.id;
      final report = latestReport[id];
      // Never show an unrelated scan next to a model prediction.
      final image = screening.inputImageId == null
          ? latestImage[id]
          : byImage[screening.inputImageId];
      final summary = mixedSummaryByExam[id];
      return ArchiveEntry(
        screening,
        image?.examinationId == id ? image : null,
        latestReview[id],
        report,
        pdfs.contains(report?.id),
        includedModels: summary?.models ?? const [],
        totalModels: summary?.total ?? 0,
        completedModels: summary?.completed ?? 0,
        failedModels: summary?.failed ?? 0,
      );
    }).toList();
  }
}
