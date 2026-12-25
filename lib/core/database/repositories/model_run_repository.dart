import 'dart:convert';

import 'package:drift/drift.dart';

import '../../models/system_model_catalog.dart';
import '../database.dart';
import '../sync/sync_outbox_service.dart';
import 'examination_repository.dart';

class ModelRunRepository {
  final WisteriaDatabase database;
  final SyncOutboxService _outbox;

  ModelRunRepository(this.database) : _outbox = SyncOutboxService(database);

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
    return _insertSuccessfulRun(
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
      rawOutput: {
        'prediction': prediction,
        'normalProbability': normalProbability,
        'pneumoniaProbability': pneumoniaProbability,
      },
    );
  }

  /// Saves a successful Brain Tumor Classification run.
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
    return _saveClassification(
      modelType: 'brain_tumor',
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

  /// Saves a successful Diabetic Retinopathy Classification run.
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
    return _saveClassification(
      modelType: 'diabetic_retinopathy',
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

  /// Saves a successful Skin Lesion Classification run.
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
    return _insertSuccessfulRun(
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
      rawOutput: {
        'prediction': prediction,
        'modelType': modelType,
        ...scores,
      },
    );
  }

  Future<void> _insertSuccessfulRun({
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
    required Map<String, dynamic> rawOutput,
  }) {
    return database.transaction(() async {
      await _ensureNotFinalized(examinationId);
      final now = DateTime.now().toUtc();
      final workspaceId = await _outbox.getOrCreateDefaultWorkspaceId();

      final runCloudId = await _outbox.getOrCreateCloudId(
        entityType: SyncEntityType.modelRun,
        localId: runId,
        workspaceId: workspaceId,
      );
      final resultCloudId = await _outbox.getOrCreateCloudId(
        entityType: SyncEntityType.modelRunResult,
        localId: resultId,
        workspaceId: workspaceId,
      );
      final findingCloudId = await _outbox.getOrCreateCloudId(
        entityType: SyncEntityType.modelFinding,
        localId: findingId,
        workspaceId: workspaceId,
      );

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
              cloudId: Value(runCloudId),
              workspaceId: Value(workspaceId),
              createdAt: Value(now),
              updatedAt: Value(now),
              localRevision: const Value(1),
              syncStatus: const Value(SyncState.pending),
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
              rawModelOutput: Value(jsonEncode(rawOutput)),
              cloudId: Value(resultCloudId),
              workspaceId: Value(workspaceId),
              createdAt: Value(now),
              updatedAt: Value(now),
              localRevision: const Value(1),
              syncStatus: const Value(SyncState.pending),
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
              cloudId: Value(findingCloudId),
              workspaceId: Value(workspaceId),
              createdAt: Value(now),
              updatedAt: Value(now),
              localRevision: const Value(1),
              syncStatus: const Value(SyncState.pending),
            ),
          );

      await _outbox.enqueueMutation(
        entityType: SyncEntityType.modelRun,
        entityId: runId,
        cloudId: runCloudId,
        workspaceId: workspaceId,
        localRevision: 1,
      );
      await _outbox.enqueueMutation(
        entityType: SyncEntityType.modelRunResult,
        entityId: resultId,
        cloudId: resultCloudId,
        workspaceId: workspaceId,
        localRevision: 1,
      );
      await _outbox.enqueueMutation(
        entityType: SyncEntityType.modelFinding,
        entityId: findingId,
        cloudId: findingCloudId,
        workspaceId: workspaceId,
        localRevision: 1,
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
      final now = DateTime.now().toUtc();
      final workspaceId = await _outbox.getOrCreateDefaultWorkspaceId();

      final runCloudId = await _outbox.getOrCreateCloudId(
        entityType: SyncEntityType.modelRun,
        localId: runId,
        workspaceId: workspaceId,
      );
      final resultCloudId = await _outbox.getOrCreateCloudId(
        entityType: SyncEntityType.modelRunResult,
        localId: resultId,
        workspaceId: workspaceId,
      );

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
              cloudId: Value(runCloudId),
              workspaceId: Value(workspaceId),
              createdAt: Value(now),
              updatedAt: Value(now),
              localRevision: const Value(1),
              syncStatus: const Value(SyncState.pending),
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
              cloudId: Value(resultCloudId),
              workspaceId: Value(workspaceId),
              createdAt: Value(now),
              updatedAt: Value(now),
              localRevision: const Value(1),
              syncStatus: const Value(SyncState.pending),
            ),
          );

      await _outbox.enqueueMutation(
        entityType: SyncEntityType.modelRun,
        entityId: runId,
        cloudId: runCloudId,
        workspaceId: workspaceId,
        localRevision: 1,
      );
      await _outbox.enqueueMutation(
        entityType: SyncEntityType.modelRunResult,
        entityId: resultId,
        cloudId: resultCloudId,
        workspaceId: workspaceId,
        localRevision: 1,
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
