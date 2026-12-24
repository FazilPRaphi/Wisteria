import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';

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
    SyncItems,
  ],
)
class WisteriaDatabase extends _$WisteriaDatabase {
  WisteriaDatabase([QueryExecutor? executor])
    : super(executor ?? driftDatabase(name: 'wisteria_v2'));

  @override
  int get schemaVersion => 5;

  @override
  MigrationStrategy get migration {
    return MigrationStrategy(
      onCreate: (Migrator m) async {
        await m.createAll();
      },
      onUpgrade: (Migrator m, int from, int to) async {
        if (from < 2) {
          await m.addColumn(doctorProfiles, doctorProfiles.email);

          await m.addColumn(doctorProfiles, doctorProfiles.documentPath);

          await m.addColumn(doctorProfiles, doctorProfiles.documentFileName);
        }

        if (from < 3) {
          await m.addColumn(patients, patients.gender);
        }

        if (from < 4) {
          await m.addColumn(patients, patients.dateOfBirth);
        }
        if (from < 5) {
          await m.createTable(medicalDocuments);
        }
      },
      beforeOpen: (details) async {
        const indexes = [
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
          'CREATE INDEX IF NOT EXISTS idx_evidence_source ON evidence (source_id)',
        ];
        for (final sql in indexes) {
          await customStatement(sql);
        }
      },
    );
  }
}
