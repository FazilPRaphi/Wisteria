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
    screening.category,
    screening.prediction,
    exam.doctorNotes,
    screening.status,
  ].whereType<String>().join(' ').toLowerCase();
}

class ExaminationArchiveRepository {
  final WisteriaDatabase db;
  ExaminationArchiveRepository(this.db);

  // Use separate patient-scoped joins to avoid multiplying exam rows when
  // a single exam has multiple images, reports and model runs.
  Future<List<ArchiveEntry>> load(String patientId) async {
    final e = db.examinations;
    final i = db.medicalImages;
    final r = db.doctorReviews;
    final f = db.finalReports;
    final screenings = await PatientAnalyticsRepository(db).load(patientId);
    if (screenings.isEmpty) return [];
    final images =
        await (db.select(i).join([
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
            .get();
    final reviews =
        await (db.select(r).join([
                innerJoin(
                  e,
                  e.id.equalsExp(r.examinationId),
                  useColumns: false,
                ),
              ])
              ..where(e.patientId.equals(patientId))
              ..orderBy([
                OrderingTerm.asc(r.reviewedAt),
                OrderingTerm.asc(r.id),
              ]))
            .get();
    final reports =
        await (db.select(f).join([
                innerJoin(
                  e,
                  e.id.equalsExp(f.examinationId),
                  useColumns: false,
                ),
              ])
              ..where(e.patientId.equals(patientId))
              ..orderBy([
                OrderingTerm.asc(f.generatedAt),
                OrderingTerm.asc(f.id),
              ]))
            .get();

    final byImage = <String, MedicalImage>{};
    final latestImage = <String, MedicalImage>{};
    for (final row in images) {
      final image = row.readTable(i);
      byImage[image.id] = image;
      latestImage[image.examinationId] = image;
    }
    final latestReview = {
      for (final row in reviews)
        row.readTable(r).examinationId: row.readTable(r),
    };
    final latestReport = {
      for (final row in reports)
        row.readTable(f).examinationId: row.readTable(f),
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
