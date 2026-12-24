import 'dart:convert';

import 'package:drift/drift.dart';

import '../../models/system_model_catalog.dart';
import '../database.dart';
import 'examination_repository.dart';

class ModelRunRepository {
  final WisteriaDatabase database;

  ModelRunRepository(this.database);

  Future<void> _ensureNotFinalized(String examinationId) async {
    final exam =
        await (database.select(
          database.examinations,
        )..where((e) => e.id.equals(examinationId))).getSingleOrNull();
    if (exam != null && ExaminationRepository.isFinalizedStatus(exam.status)) {
      throw StateError(
        'Cannot run or record inference on a finalized examination.',
      );
    }
  }

  /// Saves a successful Pneumonia Classification run.
  Future<void> saveSuccessfulRun({
    required String runId,
    required String resultId,
    required String findingId,
    required String examinationId,
    required String modelId,
    required String modelVersionId,
    required String inputImageId,
    required DateTime inputImageDate,
    required DateTime executionTimestamp,
    required String prediction,
    required double confidence,
    required double normalProbability,
    required double pneumoniaProbability,
  }) {
    return database.transaction(() async {
      await _ensureNotFinalized(examinationId);
      await database
          .into(database.modelRuns)
          .insert(
            ModelRunsCompanion.insert(
              id: runId,
              examinationId: examinationId,
              modelId: modelId,
              modelVersionId: modelVersionId,
              inputImageId: inputImageId,
              inputImageDate: inputImageDate,
              executionTimestamp: executionTimestamp,
            ),
          );

      await database
          .into(database.modelRunResults)
          .insert(
            ModelRunResultsCompanion.insert(
              id: resultId,
              modelRunId: runId,
              status: 'SUCCESS',
              confidence: Value(confidence.toString()),
              rawModelOutput: Value(
                jsonEncode({
                  'prediction': prediction,
                  'normalProbability': normalProbability,
                  'pneumoniaProbability': pneumoniaProbability,
                }),
              ),
            ),
          );

      await database
          .into(database.modelFindings)
          .insert(
            ModelFindingsCompanion.insert(
              id: findingId,
              modelRunResultId: resultId,
              label: 'classification',
              value: prediction,
              confidence: Value(confidence.toString()),
            ),
          );
    });
  }

  /// Saves a successful Brain Tumor Classification run.
  ///
  /// [scores] is a map of class label → probability, e.g.
  ///   {'glioma': 0.87, 'meningioma': 0.05, 'notumor': 0.04, 'pituitary': 0.04}
  Future<void> saveSuccessfulBrainTumorRun({
    required String runId,
    required String resultId,
    required String findingId,
    required String examinationId,
    required String modelId,
    required String modelVersionId,
    required String inputImageId,
    required DateTime inputImageDate,
    required DateTime executionTimestamp,
    required String prediction,
    required double confidence,
    required Map<String, double> scores,
  }) {
    return database.transaction(() async {
      await _ensureNotFinalized(examinationId);
      await database
          .into(database.modelRuns)
          .insert(
            ModelRunsCompanion.insert(
              id: runId,
              examinationId: examinationId,
              modelId: modelId,
              modelVersionId: modelVersionId,
              inputImageId: inputImageId,
              inputImageDate: inputImageDate,
              executionTimestamp: executionTimestamp,
            ),
          );

      await database
          .into(database.modelRunResults)
          .insert(
            ModelRunResultsCompanion.insert(
              id: resultId,
              modelRunId: runId,
              status: 'SUCCESS',
              confidence: Value(confidence.toString()),
              rawModelOutput: Value(
                jsonEncode({
                  'prediction': prediction,
                  'modelType': 'brain_tumor',
                  ...scores,
                }),
              ),
            ),
          );

      await database
          .into(database.modelFindings)
          .insert(
            ModelFindingsCompanion.insert(
              id: findingId,
              modelRunResultId: resultId,
              label: 'classification',
              value: prediction,
              confidence: Value(confidence.toString()),
            ),
          );
    });
  }

  /// Saves a successful Diabetic Retinopathy Classification run.
  ///
  /// [scores] is a map of class label → probability, e.g.
  ///   {'Mild': 0.1, 'Moderate': 0.2, 'No_DR': 0.6, 'Proliferate_DR': 0.05, 'Severe': 0.05}
  Future<void> saveSuccessfulDiabeticRetinopathyRun({
    required String runId,
    required String resultId,
    required String findingId,
    required String examinationId,
    required String modelId,
    required String modelVersionId,
    required String inputImageId,
    required DateTime inputImageDate,
    required DateTime executionTimestamp,
    required String prediction,
    required double confidence,
    required Map<String, double> scores,
  }) {
    return database.transaction(() async {
      await _ensureNotFinalized(examinationId);
      await database
          .into(database.modelRuns)
          .insert(
            ModelRunsCompanion.insert(
              id: runId,
              examinationId: examinationId,
              modelId: modelId,
              modelVersionId: modelVersionId,
              inputImageId: inputImageId,
              inputImageDate: inputImageDate,
              executionTimestamp: executionTimestamp,
            ),
          );

      await database
          .into(database.modelRunResults)
          .insert(
            ModelRunResultsCompanion.insert(
              id: resultId,
              modelRunId: runId,
              status: 'SUCCESS',
              confidence: Value(confidence.toString()),
              rawModelOutput: Value(
                jsonEncode({
                  'prediction': prediction,
                  'modelType': 'diabetic_retinopathy',
                  ...scores,
                }),
              ),
            ),
          );

      await database
          .into(database.modelFindings)
          .insert(
            ModelFindingsCompanion.insert(
              id: findingId,
              modelRunResultId: resultId,
              label: 'classification',
              value: prediction,
              confidence: Value(confidence.toString()),
            ),
          );
    });
  }

  /// Saves a successful Skin Lesion Classification run.
  ///
  /// [scores] is a map of class label → probability in training order:
  ///   {'akiec': ..., 'bcc': ..., 'bkl': ..., 'df': ..., 'mel': ..., 'nv': ..., 'vasc': ...}
  Future<void> saveSuccessfulSkinLesionRun({
    required String runId,
    required String resultId,
    required String findingId,
    required String examinationId,
    required String modelId,
    required String modelVersionId,
    required String inputImageId,
    required DateTime inputImageDate,
    required DateTime executionTimestamp,
    required String prediction,
    required double confidence,
    required Map<String, double> scores,
  }) {
    return _saveClassification(
      modelType: 'skin_lesion',
      runId: runId,
      resultId: resultId,
      findingId: findingId,
      examinationId: examinationId,
      modelId: modelId,
      modelVersionId: modelVersionId,
      inputImageId: inputImageId,
      inputImageDate: inputImageDate,
      executionTimestamp: executionTimestamp,
      prediction: prediction,
      confidence: confidence,
      scores: scores,
    );
  }

  Future<void> saveSuccessfulMuraRun({
    required String runId,
    required String resultId,
    required String findingId,
    required String examinationId,
    required String modelId,
    required String modelVersionId,
    required String inputImageId,
    required DateTime inputImageDate,
    required DateTime executionTimestamp,
    required String prediction,
    required double confidence,
    required Map<String, double> scores,
  }) {
    if (modelId != SystemModelCatalog.muraId ||
        scores.length != 2 ||
        !scores.keys.toSet().containsAll(SystemModelCatalog.muraClasses) ||
        scores.values.any(
          (value) => !value.isFinite || value < 0 || value > 1,
        ) ||
        (scores['Normal']! + scores['Abnormal']! - 1).abs() > 1e-6 ||
        prediction != (scores['Abnormal']! >= .5 ? 'Abnormal' : 'Normal') ||
        scores[prediction] != confidence) {
      throw ArgumentError('Invalid MURA classification.');
    }
    return _saveClassification(
      modelType: 'mura',
      runId: runId,
      resultId: resultId,
      findingId: findingId,
      examinationId: examinationId,
      modelId: modelId,
      modelVersionId: modelVersionId,
      inputImageId: inputImageId,
      inputImageDate: inputImageDate,
      executionTimestamp: executionTimestamp,
      prediction: prediction,
      confidence: confidence,
      scores: scores,
    );
  }

  Future<void> _saveClassification({
    required String modelType,
    required String runId,
    required String resultId,
    required String findingId,
    required String examinationId,
    required String modelId,
    required String modelVersionId,
    required String inputImageId,
    required DateTime inputImageDate,
    required DateTime executionTimestamp,
    required String prediction,
    required double confidence,
    required Map<String, double> scores,
  }) {
    return database.transaction(() async {
      await _ensureNotFinalized(examinationId);
      await database
          .into(database.modelRuns)
          .insert(
            ModelRunsCompanion.insert(
              id: runId,
              examinationId: examinationId,
              modelId: modelId,
              modelVersionId: modelVersionId,
              inputImageId: inputImageId,
              inputImageDate: inputImageDate,
              executionTimestamp: executionTimestamp,
            ),
          );

      await database
          .into(database.modelRunResults)
          .insert(
            ModelRunResultsCompanion.insert(
              id: resultId,
              modelRunId: runId,
              status: 'SUCCESS',
              confidence: Value(confidence.toString()),
              rawModelOutput: Value(
                jsonEncode({
                  'prediction': prediction,
                  'modelType': modelType,
                  ...scores,
                }),
              ),
            ),
          );

      await database
          .into(database.modelFindings)
          .insert(
            ModelFindingsCompanion.insert(
              id: findingId,
              modelRunResultId: resultId,
              label: 'classification',
              value: prediction,
              confidence: Value(confidence.toString()),
            ),
          );
    });
  }

  /// Saves a failed inference run so partial failures remain auditable and retryable.
  Future<void> saveFailedRun({
    required String runId,
    required String resultId,
    required String examinationId,
    required String modelId,
    required String modelVersionId,
    required String inputImageId,
    required DateTime inputImageDate,
    required DateTime executionTimestamp,
    required String errorMessage,
  }) {
    return database.transaction(() async {
      await _ensureNotFinalized(examinationId);
      await database
          .into(database.modelRuns)
          .insert(
            ModelRunsCompanion.insert(
              id: runId,
              examinationId: examinationId,
              modelId: modelId,
              modelVersionId: modelVersionId,
              inputImageId: inputImageId,
              inputImageDate: inputImageDate,
              executionTimestamp: executionTimestamp,
            ),
          );

      await database
          .into(database.modelRunResults)
          .insert(
            ModelRunResultsCompanion.insert(
              id: resultId,
              modelRunId: runId,
              status: 'FAILED',
              uncertainty: Value(errorMessage),
            ),
          );
    });
  }

  Future<List<ModelRun>> getRunsForExamination(String examinationId) {
    return (database.select(database.modelRuns)
          ..where((run) => run.examinationId.equals(examinationId))
          ..orderBy([(run) => OrderingTerm.desc(run.executionTimestamp)]))
        .get();
  }

  Future<ModelRunResult?> getResultForRun(String runId) {
    return (database.select(
      database.modelRunResults,
    )..where((result) => result.modelRunId.equals(runId))).getSingleOrNull();
  }

  Future<List<ModelFinding>> getFindingsForResult(String resultId) {
    return (database.select(
      database.modelFindings,
    )..where((finding) => finding.modelRunResultId.equals(resultId))).get();
  }
}
