/// File synchronization statuses (strictly independent from structured-record
/// `sync_status`).
class FileTransferStatus {
  FileTransferStatus._();

  static const String localOnly = 'LOCAL_ONLY';
  static const String metadataOnly = 'METADATA_ONLY';
  static const String pendingUpload = 'PENDING_UPLOAD';
  static const String uploading = 'UPLOADING';
  static const String pendingDownload = 'PENDING_DOWNLOAD';
  static const String downloading = 'DOWNLOADING';
  static const String synced = 'SYNCED';
  static const String failed = 'FAILED';
  static const String blocked = 'BLOCKED';
  static const String missing = 'MISSING';
}

/// Configurable cloud backup file categories (stored locally per workspace).
enum FileBackupCategory {
  medicalImages,
  medicalDocuments,
  doctorAssets,
  finalReports,
}

class FileBackupPreferences {
  final bool includeMedicalImages;
  final bool includeMedicalDocuments;
  final bool includeDoctorAssets;
  final bool includeFinalReports;

  const FileBackupPreferences({
    this.includeMedicalImages = true,
    this.includeMedicalDocuments = true,
    this.includeDoctorAssets = true,
    this.includeFinalReports = true,
  });

  bool includes(FileBackupCategory category) => switch (category) {
    FileBackupCategory.medicalImages => includeMedicalImages,
    FileBackupCategory.medicalDocuments => includeMedicalDocuments,
    FileBackupCategory.doctorAssets => includeDoctorAssets,
    FileBackupCategory.finalReports => includeFinalReports,
  };

  bool get includesAll =>
      includeMedicalImages &&
      includeMedicalDocuments &&
      includeDoctorAssets &&
      includeFinalReports;

  FileBackupPreferences copyWith({
    bool? includeMedicalImages,
    bool? includeMedicalDocuments,
    bool? includeDoctorAssets,
    bool? includeFinalReports,
  }) => FileBackupPreferences(
    includeMedicalImages: includeMedicalImages ?? this.includeMedicalImages,
    includeMedicalDocuments:
        includeMedicalDocuments ?? this.includeMedicalDocuments,
    includeDoctorAssets: includeDoctorAssets ?? this.includeDoctorAssets,
    includeFinalReports: includeFinalReports ?? this.includeFinalReports,
  );

  Map<String, dynamic> toJson() => {
    'includeMedicalImages': includeMedicalImages,
    'includeMedicalDocuments': includeMedicalDocuments,
    'includeDoctorAssets': includeDoctorAssets,
    'includeFinalReports': includeFinalReports,
  };

  factory FileBackupPreferences.fromJson(Map<String, dynamic> json) =>
      FileBackupPreferences(
        includeMedicalImages: (json['includeMedicalImages'] as bool?) ?? true,
        includeMedicalDocuments:
            (json['includeMedicalDocuments'] as bool?) ?? true,
        includeDoctorAssets: (json['includeDoctorAssets'] as bool?) ?? true,
        includeFinalReports: (json['includeFinalReports'] as bool?) ?? true,
      );
}

class FileTransferDescriptor {
  final String entityType;
  final String entityId;
  final String cloudId;
  final String bucket;
  final String relativePath;
  final String? storageObjectPath;
  final String? checksum;
  final int? byteCount;
  final String? mimeType;
  final String fileSyncStatus;

  const FileTransferDescriptor({
    required this.entityType,
    required this.entityId,
    required this.cloudId,
    required this.bucket,
    required this.relativePath,
    this.storageObjectPath,
    this.checksum,
    this.byteCount,
    this.mimeType,
    required this.fileSyncStatus,
  });
}

class FileTransferSummary {
  final int uploadedFiles;
  final int downloadedFiles;
  final int failedFiles;
  final int blockedFiles;
  final int missingFiles;
  final int excludedFiles;
  final int bytesUploaded;
  final int bytesDownloaded;
  final bool cancelled;
  final List<String> diagnostics;

  const FileTransferSummary({
    this.uploadedFiles = 0,
    this.downloadedFiles = 0,
    this.failedFiles = 0,
    this.blockedFiles = 0,
    this.missingFiles = 0,
    this.excludedFiles = 0,
    this.bytesUploaded = 0,
    this.bytesDownloaded = 0,
    this.cancelled = false,
    this.diagnostics = const [],
  });
}

/// Abstract adapter implemented over private versioned Supabase Storage buckets
/// (`wisteria-medical-media`, `wisteria-medical-docs`, `wisteria-reports`,
/// `wisteria-doctor-assets`).
abstract class FileSyncAdapter {
  Future<String> uploadObject({
    required String workspaceId,
    required FileTransferDescriptor descriptor,
    required String localAbsolutePath,
  });

  Future<({int byteCount, String checksum})> downloadObject({
    required String workspaceId,
    required FileTransferDescriptor descriptor,
    required String destinationAbsolutePath,
  });

  Future<List<String>> listObjects({
    required String bucket,
    required String prefix,
  });

  Future<bool> verifyChecksum({
    required String localAbsolutePath,
    required String expectedSha256,
  });
}

/// Restoration stage descriptor shared by `WorkspaceRestorationEngine` and
/// `WorkspaceRestorePage`.
enum WorkspaceRestoreStage {
  connecting,
  doctorProfile,
  patients,
  medicalHistory,
  examinationsAndFindings,
  medicalFiles,
  databaseVerification,
}

class WorkspaceRestoreProgress {
  final WorkspaceRestoreStage stage;
  final String message;
  final int structuredRecordsRestored;
  final int filesDownloaded;
  final int totalFiles;
  final int bytesTransferred;
  final int failedFiles;
  final int unavailableFiles;
  final bool isComplete;
  final bool isCancelled;

  const WorkspaceRestoreProgress({
    required this.stage,
    required this.message,
    this.structuredRecordsRestored = 0,
    this.filesDownloaded = 0,
    this.totalFiles = 0,
    this.bytesTransferred = 0,
    this.failedFiles = 0,
    this.unavailableFiles = 0,
    this.isComplete = false,
    this.isCancelled = false,
  });
}

/// Contract for full checkpointed cloud workspace restoration.
/// A workspace must NEVER be marked ready until required database integrity and
/// restoration verification checks succeed.
abstract class WorkspaceRestorationService {
  Future<bool> restoreWorkspace({
    required String workspaceId,
    required void Function(WorkspaceRestoreStage stage, int done, int total)
    onProgress,
  });
}
