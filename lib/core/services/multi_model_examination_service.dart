import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../database/database.dart';
import '../database/sync/sync_outbox_service.dart';
import '../database/repositories/examination_repository.dart';
import '../database/repositories/medical_image_repository.dart';
import '../database/repositories/medical_model_repository.dart';
import '../database/repositories/model_run_repository.dart';
import '../models/system_model_catalog.dart';
import '../storage/medical_image_storage.dart';
import '../storage/portable_file_storage.dart';
import 'examination_context.dart';
import 'onnx_inference_service.dart';

/// Examination type identifier stored in `examinations.examination_type`
/// for combined multi-model examinations.
const String mixedExaminationType = 'Mixed';

/// Supported image file extensions reused across examination upload flows.
const List<String> supportedMedicalImageExtensions = [
  'jpg',
  'jpeg',
  'png',
  'webp',
  'bmp',
];

/// Dynamically resolved model entry combining the Drift registry row,
/// installed version (if any), and catalog metadata (if present).
class RegisteredExamModel {
  final MedicalModel model;
  final ModelVersion? installedVersion;
  final CatalogModel? catalog;

  const RegisteredExamModel({
    required this.model,
    required this.installedVersion,
    this.catalog,
  });

  bool get isInstalled =>
      installedVersion != null &&
      installedVersion!.installationStatus == 'INSTALLED';

  bool get isOperational =>
      isInstalled &&
      (catalog?.isSupported ?? false) &&
      MultiModelExaminationService.supportsModelId(model.id);

  String get availabilityLabel {
    if (isOperational) return 'Installed';
    if (!isInstalled) return 'Not installed';
    if (catalog != null && !catalog!.isSupported) return 'Unsupported';
    return 'Unavailable';
  }

  String get supportedFormatsLabel =>
      supportedMedicalImageExtensions.map((e) => e.toUpperCase()).join(', ');

  String get versionLabel =>
      installedVersion?.version ?? catalog?.version ?? '—';

  String get description =>
      model.description?.trim().isNotEmpty == true
          ? model.description!.trim()
          : (catalog?.description ?? 'Registered local medical AI model.');

  String get modality =>
      model.modality.trim().isNotEmpty
          ? model.modality.trim()
          : (catalog?.modality ?? 'Unspecified');

  bool get isExperimental =>
      model.id == SystemModelCatalog.muraId ||
      model.id == MedicalModelRepository.skinLesionModelId;
}

/// Execution status for a single model slot in a combined examination.
enum ModelSlotStatus {
  pending,
  running,
  completed,
  failed,
  cancelled,
}

/// Normalized output returned by invoking an existing ONNX inference service.
///
/// The raw typed result is retained so model-specific persistence reuses
/// the exact existing [ModelRunRepository] methods without duplicating logic.
class ModelExecutionOutput {
  final String modelId;
  final String prediction;
  final double confidence;
  final Map<String, double> scores;
  final DateTime executedAt;
  final Object rawResult;

  const ModelExecutionOutput({
    required this.modelId,
    required this.prediction,
    required this.confidence,
    required this.scores,
    required this.executedAt,
    required this.rawResult,
  });
}

/// Injectable delegate for executing a single model's inference on [imageFile].
/// Defaults to Wisteria's existing ONNX inference services.
typedef ModelInferenceRunner = Future<ModelExecutionOutput> Function(
  RegisteredExamModel entry,
  File imageFile,
);

/// Input slot pairing one selected model with its explicitly uploaded image.
class MultiModelSlotInput {
  final RegisteredExamModel entry;
  final File imageFile;
  final String originalFileName;
  String? savedImageId;
  String? savedImagePath;
  DateTime? imageDate;
  ModelSlotStatus status;
  ModelExecutionOutput? output;
  String? errorMessage;
  String? lastRunId;

  MultiModelSlotInput({
    required this.entry,
    required this.imageFile,
    required this.originalFileName,
    this.savedImageId,
    this.savedImagePath,
    this.imageDate,
    this.status = ModelSlotStatus.pending,
    this.output,
    this.errorMessage,
    this.lastRunId,
  });

  String get modelId => entry.model.id;
}

/// Snapshot emitted during sequential multi-model orchestration.
class MultiModelExecutionProgress {
  final String examinationId;
  final List<MultiModelSlotInput> slots;
  final String? activeModelId;
  final bool cancelled;

  const MultiModelExecutionProgress({
    required this.examinationId,
    required this.slots,
    this.activeModelId,
    this.cancelled = false,
  });

  int get total => slots.length;
  int get completed =>
      slots.where((s) => s.status == ModelSlotStatus.completed).length;
  int get failed =>
      slots.where((s) => s.status == ModelSlotStatus.failed).length;
  int get cancelledCount =>
      slots.where((s) => s.status == ModelSlotStatus.cancelled).length;
  int get finished => completed + failed + cancelledCount;

  String get overallStatus {
    if (finished < total && activeModelId != null) return 'IN_PROGRESS';
    if (completed == total) return 'COMPLETED';
    if (completed > 0) return 'PARTIALLY_COMPLETED';
    if (cancelledCount == total) return 'CANCELLED';
    if (failed > 0) return 'FAILED';
    return 'DRAFT';
  }
}

/// Parsed doctor acknowledgement persisted in `doctor_reviews`.
class DoctorAcknowledgement {
  final String reviewId;
  final bool acknowledged;
  final String observations;
  final String corrections;
  final String reviewStatus;
  final DateTime reviewedAt;
  final int failedRunCount;
  final int incompleteRunCount;

  const DoctorAcknowledgement({
    required this.reviewId,
    required this.acknowledged,
    required this.observations,
    required this.corrections,
    required this.reviewStatus,
    required this.reviewedAt,
    required this.failedRunCount,
    required this.incompleteRunCount,
  });

  factory DoctorAcknowledgement.fromRow(DoctorReview row) {
    var acknowledged = true;
    var observations = row.finalizedAnalysis;
    var corrections = '';
    var failedRuns = 0;
    var incompleteRuns = 0;
    try {
      final parsed = jsonDecode(row.finalizedAnalysis);
      if (parsed is Map<String, dynamic>) {
        acknowledged = parsed['acknowledged'] as bool? ?? true;
        observations = (parsed['observations'] ?? '').toString();
        corrections = (parsed['corrections'] ?? '').toString();
        failedRuns = (parsed['failedRunCount'] as num?)?.toInt() ?? 0;
        incompleteRuns = (parsed['incompleteRunCount'] as num?)?.toInt() ?? 0;
      }
    } catch (_) {
      // Plain-text review rows remain readable verbatim.
    }
    return DoctorAcknowledgement(
      reviewId: row.id,
      acknowledged: acknowledged,
      observations: observations,
      corrections: corrections,
      reviewStatus: row.reviewStatus,
      reviewedAt: row.reviewedAt,
      failedRunCount: failedRuns,
      incompleteRunCount: incompleteRuns,
    );
  }
}

/// Persisted model run entry loaded for the combined examination details view.
class MixedRunDetail {
  final ModelRun run;
  final ModelRunResult? result;
  final List<ModelFinding> findings;
  final MedicalModel? model;
  final ModelVersion? version;
  final MedicalImage? image;

  const MixedRunDetail({
    required this.run,
    required this.result,
    required this.findings,
    required this.model,
    required this.version,
    required this.image,
  });

  bool get isSuccess => result?.status.toUpperCase() == 'SUCCESS';
  bool get isFailed => result?.status.toUpperCase() == 'FAILED';
  String get modelName =>
      model?.name ??
      SystemModelCatalog.getById(run.modelId)?.displayName ??
      run.modelId;
  String get versionLabel =>
      version?.version ??
      SystemModelCatalog.getById(run.modelId)?.version ??
      '—';
  String get modality =>
      image?.modality ??
      model?.modality ??
      SystemModelCatalog.getById(run.modelId)?.modality ??
      'Unspecified';
  String? get prediction {
    if (!isSuccess) return null;
    for (final f in findings) {
      if (f.label == 'classification') return f.value;
    }
    return null;
  }

  double? get confidence {
    if (!isSuccess) return null;
    final raw =
        findings.where((f) => f.label == 'classification').firstOrNull?.confidence ??
        result?.confidence;
    final parsed = double.tryParse(raw ?? '');
    if (parsed == null || !parsed.isFinite || parsed < 0 || parsed > 1) {
      return null;
    }
    return parsed;
  }

  Map<String, double> get classScores {
    final raw = result?.rawModelOutput;
    if (raw == null || raw.trim().isEmpty) return const {};
    try {
      final parsed = jsonDecode(raw);
      if (parsed is! Map<String, dynamic>) return const {};
      final scores = <String, double>{};
      for (final entry in parsed.entries) {
        if (entry.key == 'prediction' || entry.key == 'modelType') continue;
        final val = entry.value;
        if (val is num && val.isFinite) {
          final label = switch (entry.key) {
            'normalProbability' => 'NORMAL',
            'pneumoniaProbability' => 'PNEUMONIA',
            _ => entry.key,
          };
          scores[label] = val.toDouble();
        }
      }
      return scores;
    } catch (_) {
      return const {};
    }
  }

  String? get errorMessage => isFailed ? result?.uncertainty : null;
  bool get isExperimental =>
      run.modelId == SystemModelCatalog.muraId ||
      run.modelId == MedicalModelRepository.skinLesionModelId;
}

/// Supporting historical record linked to a mixed examination via `evidence`.
class SupportingEvidenceItem {
  final String id;
  final String sourceType;
  final String sourceId;
  final DateTime? sourceDate;
  final String title;
  final String detail;
  final MedicalDocument? document;

  const SupportingEvidenceItem({
    required this.id,
    required this.sourceType,
    required this.sourceId,
    required this.sourceDate,
    required this.title,
    required this.detail,
    this.document,
  });
}

/// Complete hydrated dataset for `MixedExaminationDetailsPage`.
class MixedExaminationBundle {
  final Examination examination;
  final Patient? patient;
  final List<MedicalImage> images;
  final List<MixedRunDetail> latestRunsByModel;
  final List<MixedRunDetail> allRuns;
  final List<SupportingEvidenceItem> evidence;
  final DoctorAcknowledgement? acknowledgement;

  const MixedExaminationBundle({
    required this.examination,
    required this.patient,
    required this.images,
    required this.latestRunsByModel,
    required this.allRuns,
    required this.evidence,
    required this.acknowledgement,
  });

  bool get isFinalized =>
      ExaminationRepository.isFinalizedStatus(examination.status);
  int get completedModelCount =>
      latestRunsByModel.where((r) => r.isSuccess).length;
  int get failedModelCount =>
      latestRunsByModel.where((r) => r.isFailed).length;
  int get incompleteModelCount =>
      latestRunsByModel.where((r) => !r.isSuccess && !r.isFailed).length;
}

/// Orchestrates multi-model examinations by reusing Wisteria's existing
/// ONNX inference services, repositories, and database tables sequentially.
///
/// Explicitly contains NO LLM / Ollama / Gemma / WisChat integration.
class MultiModelExaminationService {
  static const _uuid = Uuid();

  final WisteriaDatabase db;
  final MedicalImageStorage imageStorage;
  final ModelInferenceRunner _runner;

  bool _cancelRequested = false;

  MultiModelExaminationService(
    this.db, {
    MedicalImageStorage? imageStorage,
    ModelInferenceRunner? runner,
  }) : imageStorage = imageStorage ?? MedicalImageStorage(),
       _runner = runner ?? runExistingService;

  void requestCancel() {
    _cancelRequested = true;
  }

  void resetCancel() {
    _cancelRequested = false;
  }

  /// Returns true when [modelId] has an implemented local ONNX service.
  static bool supportsModelId(String modelId) {
    return modelId == MedicalModelRepository.bundledModelId ||
        modelId == MedicalModelRepository.brainTumorModelId ||
        modelId == MedicalModelRepository.diabeticRetinopathyModelId ||
        modelId == MedicalModelRepository.skinLesionModelId ||
        modelId == MedicalModelRepository.muraModelId;
  }

  /// Dynamically loads all registered models from `medical_models` and
  /// resolves their installed version and catalog metadata.
  Future<List<RegisteredExamModel>> loadRegisteredModels() async {
    final modelRepo = MedicalModelRepository(db);
    final models = await modelRepo.getAllModels();
    final entries = <RegisteredExamModel>[];
    for (final model in models) {
      final installed = await modelRepo.getInstalledVersion(model.id);
      final catalog = SystemModelCatalog.getById(model.id);
      entries.add(
        RegisteredExamModel(
          model: model,
          installedVersion: installed,
          catalog: catalog,
        ),
      );
    }
    return entries;
  }

  /// Executes the existing ONNX inference service for [entry], disposing
  /// its session immediately after inference so models are not kept in RAM/VRAM.
  static Future<ModelExecutionOutput> runExistingService(
    RegisteredExamModel entry,
    File imageFile,
  ) async {
    final modelId = entry.model.id;
    if (modelId == MedicalModelRepository.brainTumorModelId) {
      final service = BrainTumorInferenceService.instance;
      try {
        await service.initialize();
        final result = await service.analyzeImage(imageFile);
        return ModelExecutionOutput(
          modelId: modelId,
          prediction: result.prediction,
          confidence: result.confidence,
          scores: {
            'glioma': result.gliomaScore,
            'meningioma': result.meningiomaScore,
            'notumor': result.noTumorScore,
            'pituitary': result.pituitaryScore,
          },
          executedAt: result.executedAt,
          rawResult: result,
        );
      } finally {
        await service.dispose();
      }
    }

    if (modelId == MedicalModelRepository.diabeticRetinopathyModelId) {
      final service = DiabeticRetinopathyInferenceService.instance;
      try {
        await service.initialize();
        final result = await service.analyzeImage(imageFile);
        return ModelExecutionOutput(
          modelId: modelId,
          prediction: result.prediction,
          confidence: result.confidence,
          scores: result.scores,
          executedAt: result.executedAt,
          rawResult: result,
        );
      } finally {
        await service.dispose();
      }
    }

    if (modelId == MedicalModelRepository.skinLesionModelId) {
      final service = SkinLesionInferenceService.instance;
      try {
        await service.initialize();
        final result = await service.analyzeImage(imageFile);
        return ModelExecutionOutput(
          modelId: modelId,
          prediction: result.prediction,
          confidence: result.confidence,
          scores: result.scores,
          executedAt: result.executedAt,
          rawResult: result,
        );
      } finally {
        await service.dispose();
      }
    }

    if (modelId == MedicalModelRepository.muraModelId) {
      // MuraInferenceService creates and closes its session inside analyzeImage.
      final result = await MuraInferenceService.instance.analyzeImage(imageFile);
      return ModelExecutionOutput(
        modelId: modelId,
        prediction: result.prediction,
        confidence: result.confidence,
        scores: result.scores,
        executedAt: result.executedAt,
        rawResult: result,
      );
    }

    if (modelId == MedicalModelRepository.bundledModelId) {
      final service = OnnxInferenceService.instance;
      try {
        await service.initialize();
        final result = await service.analyzeImage(imageFile);
        return ModelExecutionOutput(
          modelId: modelId,
          prediction: result.prediction,
          confidence: result.confidence,
          scores: {
            'NORMAL': result.normalProbability,
            'PNEUMONIA': result.pneumoniaProbability,
          },
          executedAt: result.executedAt,
          rawResult: result,
        );
      } finally {
        await service.dispose();
      }
    }

    throw UnsupportedError(
      'No ONNX inference implementation registered for model "$modelId".',
    );
  }

  /// Creates the parent `Mixed` examination row (if [existingExaminationId] is null),
  /// saves each slot's image and selected supporting history evidence, and runs
  /// selected (or failed-only) models sequentially.
  Future<MultiModelExecutionProgress> executeCombinedExamination({
    String? existingExaminationId,
    required String patientId,
    required DateTime examinationDate,
    required String? doctorNotes,
    required String historyWindow,
    required Set<String> selectedOlderDocIds,
    required List<MultiModelSlotInput> slots,
    List<ClinicalEvent>? preloadedHistory,
    bool retryFailedOnly = false,
    void Function(MultiModelExecutionProgress progress)? onProgress,
  }) async {
    resetCancel();
    if (slots.length < 2) {
      throw const FormatException(
        'Select at least two operational models for a combined examination.',
      );
    }

    final examRepo = ExaminationRepository(db);
    final imageRepo = MedicalImageRepository(db);
    final runRepo = ModelRunRepository(db);

    final examId = existingExaminationId ?? _uuid.v4();
    if (existingExaminationId == null) {
      await db.transaction(() async {
        await examRepo.createExamination(
          id: examId,
          patientId: patientId,
          examinationType: mixedExaminationType,
          dateTime: examinationDate,
          doctorNotes: doctorNotes?.trim().isEmpty == true
              ? null
              : doctorNotes?.trim(),
          previousDataRange: historyWindow,
        );
        await examRepo.updateExamination(
          examinationId: examId,
          status: 'IN_PROGRESS',
        );
      });

      // Snapshot selected supporting history into `evidence` (non-LLM, audit-only).
      await _persistSupportingEvidence(
        examinationId: examId,
        patientId: patientId,
        examinationDate: examinationDate,
        historyWindow: historyWindow,
        selectedOlderDocIds: selectedOlderDocIds,
        preloadedHistory: preloadedHistory,
      );
    } else {
      if (await examRepo.isFinalized(examId)) {
        throw StateError(
          'This examination is already finalized and cannot execute additional inference.',
        );
      }
      await examRepo.updateExamination(
        examinationId: examId,
        doctorNotes: doctorNotes?.trim().isEmpty == true
            ? null
            : doctorNotes?.trim(),
        status: 'IN_PROGRESS',
      );
    }

    for (final slot in slots) {
      if (retryFailedOnly && slot.status == ModelSlotStatus.completed) {
        continue;
      }

      if (_cancelRequested) {
        slot.status = ModelSlotStatus.cancelled;
        slot.errorMessage = 'Execution cancelled before model started.';
        onProgress?.call(
          MultiModelExecutionProgress(
            examinationId: examId,
            slots: List.unmodifiable(slots),
            cancelled: true,
          ),
        );
        continue;
      }

      slot.status = ModelSlotStatus.running;
      slot.errorMessage = null;
      onProgress?.call(
        MultiModelExecutionProgress(
          examinationId: examId,
          slots: List.unmodifiable(slots),
          activeModelId: slot.modelId,
        ),
      );

      try {
        if (!slot.entry.isOperational || slot.entry.installedVersion == null) {
          throw StateError(
            'Model "${slot.entry.model.name}" is unavailable or not installed.',
          );
        }
        if (!await slot.imageFile.exists()) {
          throw FormatException(
            'Image file for "${slot.entry.model.name}" is missing.',
          );
        }

        // Persist the uploaded image under this single parent examination once.
        if (slot.savedImageId == null || slot.savedImagePath == null) {
          final String savedPath;
          String? relativePath;
          String? checksum;
          int? byteCount;
          if (imageStorage.runtimeType == MedicalImageStorage) {
            final meta = await imageStorage.saveImageWithMetadata(
              patientId: patientId,
              examinationId: examId,
              originalFilePath: slot.imageFile.path,
            );
            savedPath = meta.absolutePath;
            relativePath = meta.relativePath;
            checksum = meta.checksum;
            byteCount = meta.byteCount;
          } else {
            savedPath = await imageStorage.saveImage(
              patientId: patientId,
              examinationId: examId,
              originalFilePath: slot.imageFile.path,
            );
            final fileMeta = await PortableFileStorage.computeFileMetadata(
              savedPath,
            );
            checksum = fileMeta.checksum;
            byteCount = fileMeta.byteCount;
            relativePath = await PortableFileStorage.toRelativePath(
              savedPath,
              root: imageStorage.root,
            );
          }
          final imageId = _uuid.v4();
          final imageDate = DateTime.now();
          final ext =
              slot.originalFileName.contains('.')
                  ? slot.originalFileName.split('.').last.toLowerCase()
                  : 'unknown';
          await imageRepo.createMedicalImage(
            id: imageId,
            examinationId: examId,
            filePath: savedPath,
            originalFileName: slot.originalFileName,
            fileFormat: ext,
            modality: slot.entry.modality,
            clinicalDate: imageDate,
            relativePath: relativePath,
            checksum: checksum,
            byteCount: byteCount,
          );
          slot.savedImageId = imageId;
          slot.savedImagePath = savedPath;
          slot.imageDate = imageDate;
        }

        final output = await _runner(slot.entry, File(slot.savedImagePath!));
        final runId = _uuid.v4();
        final resultId = _uuid.v4();
        final findingId = _uuid.v4();
        await _persistSuccessfulRun(
          runRepo: runRepo,
          runId: runId,
          resultId: resultId,
          findingId: findingId,
          examinationId: examId,
          slot: slot,
          output: output,
        );
        slot.lastRunId = runId;
        slot.output = output;
        slot.status = ModelSlotStatus.completed;
        slot.errorMessage = null;
      } catch (e) {
        final message = e.toString().replaceFirst('Exception: ', '');
        slot.status = ModelSlotStatus.failed;
        slot.errorMessage = message;
        if (slot.savedImageId != null && slot.entry.installedVersion != null) {
          final runId = _uuid.v4();
          slot.lastRunId = runId;
          await runRepo.saveFailedRun(
            runId: runId,
            resultId: _uuid.v4(),
            examinationId: examId,
            modelId: slot.modelId,
            modelVersionId: slot.entry.installedVersion!.id,
            inputImageId: slot.savedImageId!,
            inputImageDate: slot.imageDate ?? DateTime.now(),
            executionTimestamp: DateTime.now(),
            errorMessage: message,
          );
        }
      }

      onProgress?.call(
        MultiModelExecutionProgress(
          examinationId: examId,
          slots: List.unmodifiable(slots),
          cancelled: _cancelRequested,
        ),
      );
    }

    final finalProgress = MultiModelExecutionProgress(
      examinationId: examId,
      slots: List.unmodifiable(slots),
      cancelled: _cancelRequested,
    );
    await examRepo.updateExamination(
      examinationId: examId,
      // Keep the parent examination open until the clinician explicitly
      // reviews and acknowledges the combined results (`finalize: true`).
      status:
          finalProgress.overallStatus == 'COMPLETED'
              ? 'AWAITING_REVIEW'
              : finalProgress.overallStatus,
    );
    onProgress?.call(finalProgress);
    return finalProgress;
  }

  Future<void> _persistSuccessfulRun({
    required ModelRunRepository runRepo,
    required String runId,
    required String resultId,
    required String findingId,
    required String examinationId,
    required MultiModelSlotInput slot,
    required ModelExecutionOutput output,
  }) async {
    final versionId = slot.entry.installedVersion!.id;
    final imageId = slot.savedImageId!;
    final imageDate = slot.imageDate ?? DateTime.now();

    if (output.rawResult case final MuraInferenceResult r) {
      await runRepo.saveSuccessfulMuraRun(
        runId: runId,
        resultId: resultId,
        findingId: findingId,
        examinationId: examinationId,
        modelId: slot.modelId,
        modelVersionId: versionId,
        inputImageId: imageId,
        inputImageDate: imageDate,
        executionTimestamp: r.executedAt,
        prediction: r.prediction,
        confidence: r.confidence,
        scores: r.scores,
      );
    } else if (output.rawResult case final BrainTumorInferenceResult r) {
      await runRepo.saveSuccessfulBrainTumorRun(
        runId: runId,
        resultId: resultId,
        findingId: findingId,
        examinationId: examinationId,
        modelId: slot.modelId,
        modelVersionId: versionId,
        inputImageId: imageId,
        inputImageDate: imageDate,
        executionTimestamp: r.executedAt,
        prediction: r.prediction,
        confidence: r.confidence,
        scores: {
          'glioma': r.gliomaScore,
          'meningioma': r.meningiomaScore,
          'notumor': r.noTumorScore,
          'pituitary': r.pituitaryScore,
        },
      );
    } else if (output.rawResult case final DiabeticRetinopathyInferenceResult r) {
      await runRepo.saveSuccessfulDiabeticRetinopathyRun(
        runId: runId,
        resultId: resultId,
        findingId: findingId,
        examinationId: examinationId,
        modelId: slot.modelId,
        modelVersionId: versionId,
        inputImageId: imageId,
        inputImageDate: imageDate,
        executionTimestamp: r.executedAt,
        prediction: r.prediction,
        confidence: r.confidence,
        scores: r.scores,
      );
    } else if (output.rawResult case final SkinLesionInferenceResult r) {
      await runRepo.saveSuccessfulSkinLesionRun(
        runId: runId,
        resultId: resultId,
        findingId: findingId,
        examinationId: examinationId,
        modelId: slot.modelId,
        modelVersionId: versionId,
        inputImageId: imageId,
        inputImageDate: imageDate,
        executionTimestamp: r.executedAt,
        prediction: r.prediction,
        confidence: r.confidence,
        scores: r.scores,
      );
    } else if (output.rawResult case final PneumoniaInferenceResult r) {
      await runRepo.saveSuccessfulRun(
        runId: runId,
        resultId: resultId,
        findingId: findingId,
        examinationId: examinationId,
        modelId: slot.modelId,
        modelVersionId: versionId,
        inputImageId: imageId,
        inputImageDate: imageDate,
        executionTimestamp: r.executedAt,
        prediction: r.prediction,
        confidence: r.confidence,
        normalProbability: r.normalProbability,
        pneumoniaProbability: r.pneumoniaProbability,
      );
    } else {
      throw UnsupportedError(
        'Unsupported inference result type for model "${slot.modelId}".',
      );
    }
  }

  /// Persists selected patient medical history records as immutable supporting
  /// evidence rows inside `evidence` keyed explicitly by `examinationId` (with
  /// `analysisId = NULL`, so no synthetic `ai_analyses` LLM row is created).
  Future<void> _persistSupportingEvidence({
    required String examinationId,
    required String patientId,
    required DateTime examinationDate,
    required String historyWindow,
    required Set<String> selectedOlderDocIds,
    List<ClinicalEvent>? preloadedHistory,
  }) async {
    final contextHelper = ExaminationContext(db);
    final history = preloadedHistory ?? await contextHelper.history(patientId);
    final dummyExam = Examination(
      id: examinationId,
      patientId: patientId,
      examinationType: mixedExaminationType,
      examinationDate: examinationDate,
      doctorNotes: null,
      previousDataRange: historyWindow,
      status: 'IN_PROGRESS',
      createdAt: examinationDate,
      updatedAt: examinationDate,
      localRevision: 1,
      syncStatus: SyncState.pending,
    );
    final selected = contextHelper.select(
      dummyExam,
      history,
      historyWindow,
      selectedOlderDocIds,
      '',
    );
    if (selected.isEmpty) return;

    await db.transaction(() async {
      final outbox = SyncOutboxService(db);
      final workspaceId = await outbox.getOrCreateDefaultWorkspaceId();
      final nowUtc = DateTime.now().toUtc();
      for (final event in selected) {
        final evId = _uuid.v4();
        final cloudId = await outbox.getOrCreateCloudId(
          entityType: SyncEntityType.evidence,
          localId: evId,
          workspaceId: workspaceId,
        );
        await db
            .into(db.evidence)
            .insert(
              EvidenceCompanion.insert(
                id: evId,
                analysisId: const Value(null),
                examinationId: Value(examinationId),
                sourceType: event.type,
                sourceId: event.id,
                sourceDate: Value(event.date),
                content: jsonEncode({
                  'title': event.title,
                  'detail': event.detail,
                  'type': event.type,
                }),
                relevance: const Value('supporting_record'),
                cloudId: Value(cloudId),
                workspaceId: Value(workspaceId),
                createdAt: Value(nowUtc),
                updatedAt: Value(nowUtc),
                localRevision: const Value(1),
                syncStatus: const Value(SyncState.pending),
              ),
            );
        await outbox.enqueueMutation(
          entityType: SyncEntityType.evidence,
          entityId: evId,
          cloudId: cloudId,
          workspaceId: workspaceId,
          localRevision: 1,
        );
      }
    });
  }

  /// Loads everything needed for `MixedExaminationDetailsPage`.
  Future<MixedExaminationBundle?> loadBundle(String examinationId) async {
    final exam =
        await (db.select(
          db.examinations,
        )..where((e) => e.id.equals(examinationId))).getSingleOrNull();
    if (exam == null) return null;

    final results = await Future.wait([
      (db.select(
        db.patients,
      )..where((p) => p.id.equals(exam.patientId))).getSingleOrNull(),
      MedicalImageRepository(db).getImagesForExamination(examinationId),
      ModelRunRepository(db).getRunsForExamination(examinationId),
      (db.select(db.evidence)
            ..where(
              (ev) =>
                  ev.examinationId.equals(examinationId) &
                  ev.analysisId.isNull(),
            )
            ..orderBy([(ev) => OrderingTerm.desc(ev.sourceDate)]))
          .get(),
      (db.select(db.doctorReviews)
            ..where((r) => r.examinationId.equals(examinationId))
            ..orderBy([
              (r) => OrderingTerm.desc(r.reviewedAt),
              (r) => OrderingTerm.desc(r.id),
            ])
            ..limit(1))
          .getSingleOrNull(),
      MedicalModelRepository(db).getAllModels(),
      db.select(db.modelVersions).get(),
      (db.select(
        db.medicalDocuments,
      )..where((d) => d.patientId.equals(exam.patientId))).get(),
    ]);

    final patient = results[0] as Patient?;
    final images = results[1] as List<MedicalImage>;
    final runs = results[2] as List<ModelRun>;
    final evidenceRows = results[3] as List<EvidenceData>;
    final reviewRow = results[4] as DoctorReview?;
    final models = results[5] as List<MedicalModel>;
    final versions = results[6] as List<ModelVersion>;
    final documents = results[7] as List<MedicalDocument>;

    final imageById = {for (final img in images) img.id: img};
    final modelById = {for (final m in models) m.id: m};
    final versionById = {for (final v in versions) v.id: v};
    final docById = {for (final d in documents) d.id: d};

    final runDetails = <MixedRunDetail>[];
    final latestByModel = <String, MixedRunDetail>{};
    final runRepo = ModelRunRepository(db);
    for (final run in runs) {
      final result = await runRepo.getResultForRun(run.id);
      final findings =
          result == null
              ? const <ModelFinding>[]
              : await runRepo.getFindingsForResult(result.id);
      final detail = MixedRunDetail(
        run: run,
        result: result,
        findings: findings,
        model: modelById[run.modelId],
        version: versionById[run.modelVersionId],
        image: imageById[run.inputImageId],
      );
      runDetails.add(detail);
      latestByModel.putIfAbsent(run.modelId, () => detail);
    }

    final evidenceItems = <SupportingEvidenceItem>[];
    for (final ev in evidenceRows) {
      var title = ev.sourceType;
      var detail = ev.content;
      try {
        final parsed = jsonDecode(ev.content);
        if (parsed is Map<String, dynamic>) {
          title = (parsed['title'] ?? ev.sourceType).toString();
          detail = (parsed['detail'] ?? '').toString();
        }
      } catch (_) {}
      evidenceItems.add(
        SupportingEvidenceItem(
          id: ev.id,
          sourceType: ev.sourceType,
          sourceId: ev.sourceId,
          sourceDate: ev.sourceDate,
          title: title,
          detail: detail,
          document: ev.sourceType == 'Document' ? docById[ev.sourceId] : null,
        ),
      );
    }

    return MixedExaminationBundle(
      examination: exam,
      patient: patient,
      images: images,
      latestRunsByModel: latestByModel.values.toList(),
      allRuns: runDetails,
      evidence: evidenceItems,
      acknowledgement:
          reviewRow == null ? null : DoctorAcknowledgement.fromRow(reviewRow),
    );
  }

  /// Retries one or more failed model runs inside an existing saved `Mixed`
  /// examination using their already-stored input images.
  Future<List<MixedRunDetail>> retryFailedPersistedRuns({
    required String examinationId,
    required List<MixedRunDetail> failedRuns,
  }) async {
    if (await ExaminationRepository(db).isFinalized(examinationId)) {
      throw StateError(
        'Cannot retry models on a finalized examination.',
      );
    }
    final modelEntries = await loadRegisteredModels();
    final entryById = {for (final e in modelEntries) e.model.id: e};
    final runRepo = ModelRunRepository(db);
    final updated = <MixedRunDetail>[];

    for (final failed in failedRuns) {
      final entry = entryById[failed.run.modelId];
      final image = failed.image;
      if (entry == null || !entry.isOperational || image == null) continue;
      final slot = MultiModelSlotInput(
        entry: entry,
        imageFile: File(image.filePath),
        originalFileName: image.originalFileName,
        savedImageId: image.id,
        savedImagePath: image.filePath,
        imageDate: image.clinicalDate,
      );
      try {
        if (!await slot.imageFile.exists()) {
          throw FormatException(
            'Stored image for "${entry.model.name}" is unavailable.',
          );
        }
        final output = await _runner(entry, slot.imageFile);
        final runId = _uuid.v4();
        final resultId = _uuid.v4();
        final findingId = _uuid.v4();
        await _persistSuccessfulRun(
          runRepo: runRepo,
          runId: runId,
          resultId: resultId,
          findingId: findingId,
          examinationId: examinationId,
          slot: slot,
          output: output,
        );
      } catch (e) {
        await runRepo.saveFailedRun(
          runId: _uuid.v4(),
          resultId: _uuid.v4(),
          examinationId: examinationId,
          modelId: slot.modelId,
          modelVersionId: entry.installedVersion!.id,
          inputImageId: image.id,
          inputImageDate: image.clinicalDate,
          executionTimestamp: DateTime.now(),
          errorMessage: e.toString().replaceFirst('Exception: ', ''),
        );
      }
    }

    final bundle = await loadBundle(examinationId);
    if (bundle != null) {
      final nextStatus =
          bundle.failedModelCount == 0 && bundle.incompleteModelCount == 0
              ? 'COMPLETED'
              : bundle.completedModelCount > 0
              ? 'PARTIALLY_COMPLETED'
              : 'FAILED';
      await ExaminationRepository(db).updateExamination(
        examinationId: examinationId,
        status: nextStatus,
      );
      updated.addAll(bundle.latestRunsByModel);
    }
    return updated;
  }

  /// Persists a doctor acknowledgement row in `doctor_reviews`.
  ///
  /// Acknowledgement confirms the clinician reviewed all results and supporting
  /// evidence; it does not assert that AI predictions are clinically correct.
  Future<DoctorAcknowledgement> saveAcknowledgement({
    required String examinationId,
    required String observations,
    required String corrections,
    required int failedRunCount,
    required int incompleteRunCount,
    bool finalize = false,
  }) async {
    final now = DateTime.now();
    final id = _uuid.v4();
    final status =
        failedRunCount > 0 || incompleteRunCount > 0
            ? 'PARTIALLY_ACKNOWLEDGED'
            : 'ACKNOWLEDGED';
    final payload = jsonEncode({
      'acknowledged': true,
      'observations': observations.trim(),
      'corrections': corrections.trim(),
      'failedRunCount': failedRunCount,
      'incompleteRunCount': incompleteRunCount,
      'statement':
          'Clinician reviewed all individual model results and supporting evidence.',
    });

    await db.transaction(() async {
      final exam =
          await (db.select(
            db.examinations,
          )..where((e) => e.id.equals(examinationId))).getSingleOrNull();
      if (exam != null && ExaminationRepository.isFinalizedStatus(exam.status)) {
        throw StateError(
          'This examination is finalized and read-only. Further edits are blocked.',
        );
      }
      final outbox = SyncOutboxService(db);
      final workspaceId =
          exam?.workspaceId ?? await outbox.getOrCreateDefaultWorkspaceId();
      final reviewCloudId = await outbox.getOrCreateCloudId(
        entityType: SyncEntityType.doctorReview,
        localId: id,
        workspaceId: workspaceId,
      );
      final nowUtc = now.toUtc();
      await db
          .into(db.doctorReviews)
          .insert(
            DoctorReviewsCompanion.insert(
              id: id,
              examinationId: examinationId,
              reviewStatus: status,
              reviewedAt: now,
              finalizedAnalysis: payload,
              cloudId: Value(reviewCloudId),
              workspaceId: Value(workspaceId),
              createdAt: Value(nowUtc),
              updatedAt: Value(nowUtc),
              localRevision: const Value(1),
              syncStatus: const Value(SyncState.pending),
            ),
          );
      await outbox.enqueueMutation(
        entityType: SyncEntityType.doctorReview,
        entityId: id,
        cloudId: reviewCloudId,
        workspaceId: workspaceId,
        localRevision: 1,
      );
      if (finalize && exam != null) {
        final examCloudId = exam.cloudId ??
            await outbox.getOrCreateCloudId(
              entityType: SyncEntityType.examination,
              localId: examinationId,
              workspaceId: workspaceId,
            );
        final nextRevision = exam.localRevision + 1;
        await (db.update(
          db.examinations,
        )..where((e) => e.id.equals(examinationId))).write(
          ExaminationsCompanion(
            status: const Value('COMPLETED'),
            cloudId: Value(examCloudId),
            workspaceId: Value(workspaceId),
            updatedAt: Value(nowUtc),
            localRevision: Value(nextRevision),
            syncStatus: const Value(SyncState.pending),
          ),
        );
        await outbox.enqueueMutation(
          entityType: SyncEntityType.examination,
          entityId: examinationId,
          cloudId: examCloudId,
          workspaceId: workspaceId,
          localRevision: nextRevision,
          baseCloudVersion: exam.lastSyncedVersion,
        );
      }
    });

    return DoctorAcknowledgement(
      reviewId: id,
      acknowledged: true,
      observations: observations.trim(),
      corrections: corrections.trim(),
      reviewStatus: status,
      reviewedAt: now,
      failedRunCount: failedRunCount,
      incompleteRunCount: incompleteRunCount,
    );
  }
}
