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

  ArchiveEntry(
    this.screening,
    this.image,
    this.review,
    this.report,
    this.hasPdf,
  );

  Examination get exam => screening.exam;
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
    if (screening.muraScores != null) 'MURA',
    screening.category,
    screening.prediction,
    exam.doctorNotes,
    screening.status,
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
                r.finalized_analysis,
                ROW_NUMBER() OVER (
                  PARTITION BY r.examination_id
                  ORDER BY r.reviewed_at DESC, r.id DESC
                ) AS rn
              FROM doctor_reviews r
              INNER JOIN examinations e ON e.id = r.examination_id
              WHERE e.patient_id = ?
            )
            SELECT id, examination_id, review_status, reviewed_at, finalized_analysis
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
                f.finalized_analysis,
                ROW_NUMBER() OVER (
                  PARTITION BY f.examination_id
                  ORDER BY f.generated_at DESC, f.id DESC
                ) AS rn
              FROM final_reports f
              INNER JOIN examinations e ON e.id = f.examination_id
              WHERE e.patient_id = ?
            )
            SELECT id, examination_id, generated_at, file_path, finalized_analysis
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
    return screenings.map((screening) {
      final id = screening.exam.id;
      final report = latestReport[id];
      // Never show an unrelated scan next to a model prediction.
      final image = screening.inputImageId == null
          ? latestImage[id]
          : byImage[screening.inputImageId];
      return ArchiveEntry(
        screening,
        image?.examinationId == id ? image : null,
        latestReview[id],
        report,
        pdfs.contains(report?.id),
      );
    }).toList();
  }
}
