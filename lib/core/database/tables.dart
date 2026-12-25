import 'package:drift/drift.dart';

// ============================================================
// SHARED SYNC METADATA MIXIN (added in schema v6)
// ============================================================

/// Common local-first synchronization metadata attached to every clinical
/// entity table. Local revision counters (`localRevision`) are strictly
/// separated from server-acknowledged versions (`lastSyncedVersion`).
mixin SyncMetadataColumns on Table {
  /// Stable, device-independent UUID v4 identifier used for cloud sync.
  /// Never replaces legacy local primary keys (e.g. `local-doctor`,
  /// `patient-<microseconds>`).
  TextColumn get cloudId => text().nullable()();

  /// Workspace UUID owning this record (local offline workspace until linked).
  TextColumn get workspaceId => text().nullable()();

  /// Local creation timestamp (defaults to current timestamp for backward
  /// compatibility with legacy inserts).
  DateTimeColumn get createdAt =>
      dateTime().withDefault(currentDateAndTime)();

  /// Local modification timestamp.
  DateTimeColumn get updatedAt =>
      dateTime().withDefault(currentDateAndTime)();

  /// Monotonically incremented local edit revision (starts at 1).
  IntColumn get localRevision => integer().withDefault(const Constant(1))();

  /// Last server-acknowledged integer version (null until synced).
  IntColumn get lastSyncedVersion => integer().nullable()();

  /// Synchronization state: PENDING | SYNCED | CONFLICT | FAILED | LOCAL_ONLY.
  TextColumn get syncStatus =>
      text().withDefault(const Constant('PENDING'))();

  /// Timestamp of last successful cloud synchronization acknowledgement.
  DateTimeColumn get lastSyncedAt => dateTime().nullable()();

  /// Soft-delete tombstone timestamp (null when active).
  DateTimeColumn get deletedAt => dateTime().nullable()();

  /// Archive timestamp (preserves record and child history without hard delete).
  DateTimeColumn get archivedAt => dateTime().nullable()();
}

// ============================================================
// DOCTOR PROFILE
// ============================================================

class DoctorProfiles extends Table with SyncMetadataColumns {
  TextColumn get id => text()();

  TextColumn get doctorName => text()();

  TextColumn get specialization => text().nullable()();

  TextColumn get clinicName => text().nullable()();

  TextColumn get clinicAddress => text().nullable()();

  TextColumn get clinicPhoneNumber => text().nullable()();

  TextColumn get email => text().nullable()();

  TextColumn get signature => text().nullable()();

  TextColumn get documentPath => text().nullable()();

  TextColumn get documentFileName => text().nullable()();

  // Portable file metadata (v6)
  TextColumn get documentRelativePath => text().nullable()();

  TextColumn get documentChecksum => text().nullable()();

  IntColumn get documentByteCount => integer().nullable()();

  TextColumn get documentStoragePath => text().nullable()();

  TextColumn get documentFileSyncStatus =>
      text().withDefault(const Constant('LOCAL_ONLY'))();

  @override
  Set<Column> get primaryKey => {id};
}

// ============================================================
// PATIENT
// ============================================================

class Patients extends Table with SyncMetadataColumns {
  TextColumn get id => text()();

  TextColumn get name => text()();

  TextColumn get phoneNumber => text().nullable()();

  IntColumn get age => integer().nullable()();

  DateTimeColumn get dateOfBirth => dateTime().nullable()();

  TextColumn get bloodGroup => text().nullable()();

  TextColumn get gender => text().nullable()();

  TextColumn get otherContact => text().nullable()();

  TextColumn get address => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

// ============================================================
// PREVIOUS MEDICAL INFORMATION
// ============================================================

class PreviousMedicalInformations extends Table with SyncMetadataColumns {
  TextColumn get id => text()();

  TextColumn get patientId => text().references(Patients, #id)();

  TextColumn get title => text()();

  TextColumn get description => text()();

  TextColumn get source => text().nullable()();

  DateTimeColumn get dateOrPeriod => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

// ============================================================
// PREVIOUS MEDICATION
// ============================================================

class PreviousMedications extends Table with SyncMetadataColumns {
  TextColumn get id => text()();

  TextColumn get patientId => text().references(Patients, #id)();

  TextColumn get medicineName => text()();

  TextColumn get dosage => text().nullable()();

  TextColumn get duration => text().nullable()();

  TextColumn get reasonOrCondition => text().nullable()();

  TextColumn get source => text().nullable()();

  DateTimeColumn get dateOrPeriod => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

// ============================================================
// PREVIOUS TEST RESULTS
// ============================================================

class PreviousTestResults extends Table with SyncMetadataColumns {
  TextColumn get id => text()();

  TextColumn get patientId => text().references(Patients, #id)();

  TextColumn get testName => text()();

  TextColumn get category => text().nullable()();

  DateTimeColumn get dateTaken => dateTime().nullable()();

  TextColumn get hospitalOrClinic => text().nullable()();

  TextColumn get summary => text().nullable()();

  TextColumn get keyFindings => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

// ============================================================
// PATIENT MEDICAL DOCUMENTS
// ============================================================

class MedicalDocuments extends Table with SyncMetadataColumns {
  TextColumn get id => text()();
  TextColumn get patientId => text().references(Patients, #id)();
  TextColumn get originalName => text()();
  TextColumn get filePath => text()();
  TextColumn get format => text()();
  IntColumn get byteCount => integer()();
  TextColumn get checksum => text()();
  DateTimeColumn get importedAt => dateTime()();
  DateTimeColumn get clinicalDate => dateTime().nullable()();
  TextColumn get title => text()();
  TextColumn get category => text()();
  TextColumn get status => text()();
  TextColumn get pagesJson => text().nullable()();
  TextColumn get extractionJson => text().nullable()();
  TextColumn get reviewedJson => text().nullable()();
  TextColumn get notes => text().nullable()();
  TextColumn get failure => text().nullable()();
  DateTimeColumn get verifiedAt => dateTime().nullable()();

  // Portable file metadata (v6)
  TextColumn get relativePath => text().nullable()();
  TextColumn get storageObjectPath => text().nullable()();
  TextColumn get fileSyncStatus =>
      text().withDefault(const Constant('LOCAL_ONLY'))();

  @override
  Set<Column> get primaryKey => {id};
  @override
  List<Set<Column>> get uniqueKeys => [
    {patientId, checksum},
  ];
}

// ============================================================
// EXAMINATION
// ============================================================

class Examinations extends Table with SyncMetadataColumns {
  TextColumn get id => text()();

  TextColumn get patientId => text().references(Patients, #id)();

  TextColumn get examinationType => text()();

  DateTimeColumn get examinationDate => dateTime()();

  TextColumn get doctorNotes => text().nullable()();

  TextColumn get previousDataRange => text()();

  TextColumn get status => text()();

  @override
  Set<Column> get primaryKey => {id};
}

// ============================================================
// EXAMINATION AMENDMENTS (append-only addenda for completed exams, v6)
// ============================================================

class ExaminationAmendments extends Table with SyncMetadataColumns {
  TextColumn get id => text()();

  TextColumn get examinationId => text().references(Examinations, #id)();

  TextColumn get authorDoctorId =>
      text().nullable().references(DoctorProfiles, #id)();

  TextColumn get amendmentType => text()();

  TextColumn get reason => text()();

  TextColumn get content => text()();

  DateTimeColumn get authoredAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

// ============================================================
// MEDICAL IMAGE
// ============================================================

class MedicalImages extends Table with SyncMetadataColumns {
  TextColumn get id => text()();

  TextColumn get examinationId => text().references(Examinations, #id)();

  TextColumn get filePath => text()();

  TextColumn get originalFileName => text()();

  TextColumn get fileFormat => text()();

  TextColumn get modality => text()();

  DateTimeColumn get clinicalDate => dateTime()();

  // Portable file metadata (v6)
  TextColumn get relativePath => text().nullable()();

  TextColumn get checksum => text().nullable()();

  IntColumn get byteCount => integer().nullable()();

  TextColumn get storageObjectPath => text().nullable()();

  TextColumn get fileSyncStatus =>
      text().withDefault(const Constant('LOCAL_ONLY'))();

  @override
  Set<Column> get primaryKey => {id};
}

// ============================================================
// MEDICAL MODEL (local reference catalog)
// ============================================================

class MedicalModels extends Table {
  TextColumn get id => text()();

  TextColumn get name => text()();

  TextColumn get description => text().nullable()();

  TextColumn get task => text()();

  TextColumn get modality => text()();

  TextColumn get runtime => text()();

  @override
  Set<Column> get primaryKey => {id};
}

// ============================================================
// MODEL VERSION (local reference catalog)
// ============================================================

class ModelVersions extends Table {
  TextColumn get id => text()();

  TextColumn get modelId => text().references(MedicalModels, #id)();

  TextColumn get version => text()();

  TextColumn get filePath => text()();

  TextColumn get checksum => text()();

  TextColumn get compatibility => text().nullable()();

  TextColumn get installationStatus => text()();

  @override
  Set<Column> get primaryKey => {id};
}

// ============================================================
// MODEL RUN
// ============================================================

class ModelRuns extends Table with SyncMetadataColumns {
  TextColumn get id => text()();

  TextColumn get examinationId => text().references(Examinations, #id)();

  TextColumn get modelId => text().references(MedicalModels, #id)();

  TextColumn get modelVersionId => text().references(ModelVersions, #id)();

  TextColumn get inputImageId => text().references(MedicalImages, #id)();

  DateTimeColumn get inputImageDate => dateTime()();

  DateTimeColumn get executionTimestamp => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

// ============================================================
// MODEL RUN RESULT
// ============================================================

class ModelRunResults extends Table with SyncMetadataColumns {
  TextColumn get id => text()();

  TextColumn get modelRunId => text().references(ModelRuns, #id)();

  TextColumn get status => text()();

  TextColumn get confidence => text().nullable()();

  TextColumn get uncertainty => text().nullable()();

  TextColumn get rawModelOutput => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

// ============================================================
// MODEL FINDING
// ============================================================

class ModelFindings extends Table with SyncMetadataColumns {
  TextColumn get id => text()();

  TextColumn get modelRunResultId => text().references(ModelRunResults, #id)();

  TextColumn get label => text()();

  TextColumn get value => text()();

  TextColumn get confidence => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

// ============================================================
// AI ANALYSIS
// ============================================================

class AiAnalyses extends Table with SyncMetadataColumns {
  TextColumn get id => text()();

  TextColumn get examinationId => text().references(Examinations, #id)();

  DateTimeColumn get generatedAt => dateTime()();

  TextColumn get ollamaModel => text()();

  TextColumn get contextWindow => text()();

  TextColumn get summary => text().nullable()();

  TextColumn get uncertainty => text().nullable()();

  TextColumn get status => text()();

  @override
  Set<Column> get primaryKey => {id};
}

// ============================================================
// EVIDENCE
// ============================================================

/// Supports both LLM-backed AI analyses (`analysisId` → `AiAnalyses.id`) and
/// non-LLM mixed examination supporting history (`examinationId` →
/// `Examinations.id`). At least one parent reference must be non-null.
class Evidence extends Table with SyncMetadataColumns {
  TextColumn get id => text()();

  TextColumn get analysisId =>
      text().nullable().references(AiAnalyses, #id)();

  TextColumn get examinationId =>
      text().nullable().references(Examinations, #id)();

  TextColumn get sourceType => text()();

  TextColumn get sourceId => text()();

  DateTimeColumn get sourceDate => dateTime().nullable()();

  TextColumn get content => text()();

  TextColumn get relevance => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};

  @override
  List<String> get customConstraints => [
    'CHECK (analysis_id IS NOT NULL OR examination_id IS NOT NULL)',
  ];
}

// ============================================================
// DOCTOR REVIEW
// ============================================================

class DoctorReviews extends Table with SyncMetadataColumns {
  TextColumn get id => text()();

  TextColumn get examinationId => text().references(Examinations, #id)();

  TextColumn get reviewStatus => text()();

  DateTimeColumn get reviewedAt => dateTime()();

  TextColumn get finalizedAnalysis => text()();

  @override
  Set<Column> get primaryKey => {id};
}

// ============================================================
// FINAL REPORT
// ============================================================

class FinalReports extends Table with SyncMetadataColumns {
  TextColumn get id => text()();

  TextColumn get examinationId => text().references(Examinations, #id)();

  DateTimeColumn get generatedAt => dateTime()();

  TextColumn get filePath => text()();

  TextColumn get finalizedAnalysis => text()();

  // Portable file metadata (v6)
  TextColumn get relativePath => text().nullable()();

  TextColumn get checksum => text().nullable()();

  IntColumn get byteCount => integer().nullable()();

  TextColumn get storageObjectPath => text().nullable()();

  TextColumn get fileSyncStatus =>
      text().withDefault(const Constant('LOCAL_ONLY'))();

  @override
  Set<Column> get primaryKey => {id};
}

// ============================================================
// LOCAL INFRASTRUCTURE & SYNC TABLES (v6)
// ============================================================

/// Tracks local offline and future cloud-linked workspaces on this device.
class LocalWorkspaces extends Table {
  TextColumn get id => text()();

  TextColumn get name => text().withDefault(const Constant('Local Workspace'))();

  /// OFFLINE | CLOUD
  TextColumn get mode => text().withDefault(const Constant('OFFLINE'))();

  TextColumn get cloudWorkspaceId => text().nullable()();

  TextColumn get cloudUserId => text().nullable()();

  BoolColumn get isActive => boolean().withDefault(const Constant(true))();

  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();

  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();

  @override
  Set<Column> get primaryKey => {id};
}

/// Persistent, idempotent mapping between local primary keys (including legacy
/// non-UUID IDs like `local-doctor` and `patient-<microseconds>`) and stable
/// cloud UUID v4 identifiers.
class CloudIdMappings extends Table {
  TextColumn get entityType => text()();

  TextColumn get localId => text()();

  TextColumn get cloudId => text()();

  TextColumn get workspaceId => text().nullable()();

  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();

  @override
  Set<Column> get primaryKey => {entityType, localId};

  @override
  List<Set<Column>> get uniqueKeys => [
    {entityType, cloudId},
  ];
}

/// Durable local synchronization outbox (upgraded from legacy SyncItems).
class SyncItems extends Table {
  TextColumn get id => text()();

  TextColumn get entityId => text()();

  TextColumn get entityType => text()();

  IntColumn get localVersion => integer()();

  IntColumn get cloudVersion => integer().nullable()();

  TextColumn get syncStatus => text()();

  DateTimeColumn get updatedAt => dateTime()();

  // Upgraded outbox columns (v6)
  TextColumn get cloudId => text().nullable()();

  TextColumn get workspaceId => text().nullable()();

  /// UPSERT | DELETE | ARCHIVE | MEDIA_UPLOAD
  TextColumn get operation => text().withDefault(const Constant('UPSERT'))();

  IntColumn get baseCloudVersion => integer().nullable()();

  TextColumn get payloadJson => text().nullable()();

  IntColumn get retryCount => integer().withDefault(const Constant(0))();

  TextColumn get lastError => text().nullable()();

  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();

  DateTimeColumn get nextAttemptAt => dateTime().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

/// Local conflict log storing both local and server snapshots for manual
/// resolution in future sync phases.
class SyncConflicts extends Table {
  TextColumn get id => text()();

  TextColumn get workspaceId => text().nullable()();

  TextColumn get entityType => text()();

  TextColumn get entityId => text()();

  TextColumn get cloudId => text().nullable()();

  IntColumn get localRevision => integer()();

  IntColumn get cloudVersion => integer()();

  TextColumn get localSnapshotJson => text()();

  TextColumn get cloudSnapshotJson => text()();

  /// OPEN | RESOLVED_LOCAL | RESOLVED_CLOUD | DISMISSED
  TextColumn get status => text().withDefault(const Constant('OPEN'))();

  DateTimeColumn get detectedAt => dateTime().withDefault(currentDateAndTime)();

  DateTimeColumn get resolvedAt => dateTime().nullable()();

  TextColumn get resolutionNote => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

/// Key/value local synchronization cursors and device metadata.
class SyncMetadata extends Table {
  TextColumn get key => text()();

  TextColumn get workspaceId => text().nullable()();

  TextColumn get value => text()();

  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();

  @override
  Set<Column> get primaryKey => {key};
}

/// Quarantined/audited database integrity issues detected during migration or
/// integrity verification. Preserves full row JSON so ambiguous records are
/// never silently deleted.
class IntegrityIssues extends Table {
  TextColumn get id => text()();

  DateTimeColumn get detectedAt => dateTime().withDefault(currentDateAndTime)();

  IntColumn get schemaVersion => integer()();

  TextColumn get issueType => text()();

  TextColumn get entityType => text()();

  TextColumn get entityId => text().nullable()();

  TextColumn get parentTable => text().nullable()();

  TextColumn get details => text()();

  TextColumn get rawRecordJson => text().nullable()();

  /// REPAIRED | QUARANTINED | UNRESOLVED
  TextColumn get resolutionStatus =>
      text().withDefault(const Constant('UNRESOLVED'))();

  @override
  Set<Column> get primaryKey => {id};
}
