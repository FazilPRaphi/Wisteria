import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:path/path.dart' as p;

import '../database/database.dart';
import '../database/sync/sync_outbox_service.dart';
import '../storage/portable_file_storage.dart';
import 'file_sync_interfaces.dart';
import 'storage_path_builder.dart';
import 'sync_engine.dart';
import 'sync_entity_mapper.dart';

class FileSyncCounts {
  final int pendingUploads;
  final int pendingDownloads;
  final int syncedFiles;
  final int failedFiles;
  final int blockedFiles;
  final int missingFiles;
  final int localOnlyFiles;

  const FileSyncCounts({
    this.pendingUploads = 0,
    this.pendingDownloads = 0,
    this.syncedFiles = 0,
    this.failedFiles = 0,
    this.blockedFiles = 0,
    this.missingFiles = 0,
    this.localOnlyFiles = 0,
  });
}

/// Manual binary medical file upload & download engine operating strictly
/// under the active isolated workspace storage root and private Supabase
/// Storage buckets.
///
/// Guarantees:
/// - Never uploads files for quarantined/blocked clinical records.
/// - Never uploads categories disabled in [FileBackupPreferences].
/// - Never transmits absolute local paths or `pages_json`.
/// - Never modifies immutable clinical examination content on the server.
/// - Never marks a file `SYNCED` without verified checksum & byte count.
class BinaryFileSyncEngine {
  final WisteriaDatabase db;
  final FileSyncAdapter adapter;
  final Directory? storageRoot;
  final SyncEngine syncEngine;
  final SyncOutboxService _outbox;

  BinaryFileSyncEngine({
    required this.db,
    required this.adapter,
    required this.storageRoot,
    required this.syncEngine,
  }) : _outbox = SyncOutboxService(db);

  static String _prefsKey(String wsId) => 'backup_prefs.$wsId';
  static String _lastFullBackupKey(String wsId) => 'last_full_backup.$wsId';

  Future<FileBackupPreferences> loadPreferences(String wsId) async {
    final raw = await _outbox.getMetadata(_prefsKey(wsId));
    if (raw == null || raw.isEmpty) return const FileBackupPreferences();
    try {
      return FileBackupPreferences.fromJson(
        jsonDecode(raw) as Map<String, dynamic>,
      );
    } catch (_) {
      return const FileBackupPreferences();
    }
  }

  Future<void> savePreferences(
    String wsId,
    FileBackupPreferences prefs,
  ) => _outbox.setMetadata(
    _prefsKey(wsId),
    jsonEncode(prefs.toJson()),
    workspaceId: wsId,
  );

  Future<DateTime?> loadLastFullBackupAt(String wsId) async {
    final raw = await _outbox.getMetadata(_lastFullBackupKey(wsId));
    return raw == null ? null : DateTime.tryParse(raw);
  }

  Future<void> recordLastFullBackupAt(String wsId, DateTime at) =>
      _outbox.setMetadata(
        _lastFullBackupKey(wsId),
        at.toUtc().toIso8601String(),
        workspaceId: wsId,
      );

  Future<FileSyncCounts> loadCounts({required String wsId}) async {
    final prefs = await loadPreferences(wsId);
    final blockedReasons = await syncEngine.loadBlockedEntityReasons();

    var pendingUp = 0;
    var pendingDown = 0;
    var synced = 0;
    var failed = 0;
    var blocked = 0;
    var missing = 0;
    var localOnly = 0;

    final targets = <(String, String, String, String, FileBackupCategory)>[
      (
        'doctor_profiles',
        SyncEntityType.doctorProfile,
        'document_path',
        'document_file_sync_status',
        FileBackupCategory.doctorAssets,
      ),
      (
        'medical_documents',
        SyncEntityType.medicalDocument,
        'file_path',
        'file_sync_status',
        FileBackupCategory.medicalDocuments,
      ),
      (
        'medical_images',
        SyncEntityType.medicalImage,
        'file_path',
        'file_sync_status',
        FileBackupCategory.medicalImages,
      ),
      (
        'final_reports',
        SyncEntityType.finalReport,
        'file_path',
        'file_sync_status',
        FileBackupCategory.finalReports,
      ),
    ];

    for (final (table, entityType, pathCol, statusCol, cat) in targets) {
      final rows = await db
          .customSelect(
            'SELECT id, $pathCol AS lp, $statusCol AS fs, last_synced_version FROM $table',
          )
          .get();
      for (final r in rows) {
        final id = r.read<String>('id');
        final lp = r.readNullable<String>('lp') ?? '';
        final status = (r.read<String>('fs')).toUpperCase();
        final syncedVer = r.readNullable<int>('last_synced_version');

        if (blockedReasons.containsKey('$entityType:$id') ||
            status == FileTransferStatus.blocked) {
          blocked++;
          continue;
        }
        if (status == FileTransferStatus.synced) {
          synced++;
        } else if (status == FileTransferStatus.failed) {
          failed++;
        } else if (status == FileTransferStatus.missing) {
          missing++;
        } else if (status == FileTransferStatus.metadataOnly ||
            status == FileTransferStatus.pendingDownload) {
          if (lp.isEmpty) {
            pendingDown++;
          } else {
            pendingUp++;
          }
        } else if (lp.isNotEmpty) {
          if (!prefs.includes(cat)) {
            localOnly++;
          } else if (syncedVer != null) {
            pendingUp++;
          } else {
            localOnly++;
          }
        }
      }
    }

    return FileSyncCounts(
      pendingUploads: pendingUp,
      pendingDownloads: pendingDown,
      syncedFiles: synced,
      failedFiles: failed,
      blockedFiles: blocked,
      missingFiles: missing,
      localOnlyFiles: localOnly,
    );
  }

  /// Executes manual binary upload & download for all eligible records in [wsId].
  Future<FileTransferSummary> syncFiles({
    required String wsId,
    SyncCancellationToken? cancel,
    bool uploadsEnabled = true,
    bool downloadsEnabled = true,
    void Function(String message, int done, int total, int bytes)? onProgress,
  }) async {
    final token = cancel ?? SyncCancellationToken();
    final prefs = await loadPreferences(wsId);
    final blockedReasons = await syncEngine.loadBlockedEntityReasons();

    var uploaded = 0;
    var downloaded = 0;
    var failed = 0;
    var blocked = 0;
    var missing = 0;
    var excluded = 0;
    var bytesUp = 0;
    var bytesDown = 0;
    final diagnostics = <String>[];

    final uploadQueue = uploadsEnabled
        ? await _collectFileCandidates(wsId, prefs, blockedReasons, forUpload: true)
        : const <_ResolvedFileItem>[];
    final downloadQueue = downloadsEnabled
        ? await _collectFileCandidates(
            wsId,
            prefs,
            blockedReasons,
            forUpload: false,
          )
        : const <_ResolvedFileItem>[];

    // Count blocked/excluded files honestly.
    for (final item in uploadQueue) {
      if (item.isBlocked) blocked++;
      if (item.isExcluded) excluded++;
    }

    final actionableUp = uploadQueue
        .where((i) => !i.isBlocked && !i.isExcluded && i.needsTransfer)
        .toList();
    final actionableDown = downloadQueue
        .where((i) => !i.isBlocked && !i.isExcluded && i.needsTransfer)
        .toList();
    final total = actionableUp.length + actionableDown.length;
    var processed = 0;

    // ── Uploads ──
    for (final item in actionableUp) {
      if (token.isCancelled) {
        return FileTransferSummary(
          uploadedFiles: uploaded,
          downloadedFiles: downloaded,
          failedFiles: failed,
          blockedFiles: blocked,
          missingFiles: missing,
          excludedFiles: excluded,
          bytesUploaded: bytesUp,
          bytesDownloaded: bytesDown,
          cancelled: true,
          diagnostics: diagnostics,
        );
      }
      onProgress?.call(
        'Uploading ${item.entityType} file (${processed + 1}/$total)...',
        processed,
        total,
        bytesUp + bytesDown,
      );

      try {
        await _setFileStatus(
          item.table,
          item.statusCol,
          item.localId,
          FileTransferStatus.uploading,
        );
        final res = await _uploadOne(wsId, item);
        uploaded++;
        bytesUp += res.byteCount;
      } on FileSystemException {
        missing++;
        await _setFileStatus(
          item.table,
          item.statusCol,
          item.localId,
          FileTransferStatus.missing,
        );
        diagnostics.add('${item.entityType} ${item.localId}: local file missing.');
      } catch (e) {
        failed++;
        await _setFileStatus(
          item.table,
          item.statusCol,
          item.localId,
          FileTransferStatus.failed,
        );
        diagnostics.add('${item.entityType} ${item.localId}: upload failed (${e.runtimeType}).');
      }
      processed++;
    }

    // ── Downloads ──
    for (final item in actionableDown) {
      if (token.isCancelled) {
        return FileTransferSummary(
          uploadedFiles: uploaded,
          downloadedFiles: downloaded,
          failedFiles: failed,
          blockedFiles: blocked,
          missingFiles: missing,
          excludedFiles: excluded,
          bytesUploaded: bytesUp,
          bytesDownloaded: bytesDown,
          cancelled: true,
          diagnostics: diagnostics,
        );
      }
      onProgress?.call(
        'Downloading ${item.entityType} file (${processed + 1}/$total)...',
        processed,
        total,
        bytesUp + bytesDown,
      );

      try {
        await _setFileStatus(
          item.table,
          item.statusCol,
          item.localId,
          FileTransferStatus.downloading,
        );
        final res = await _downloadOne(wsId, item);
        if (res.missingOnServer) {
          missing++;
          await _setFileStatus(
            item.table,
            item.statusCol,
            item.localId,
            FileTransferStatus.missing,
          );
          diagnostics.add(
            '${item.entityType} ${item.localId}: file unavailable in cloud backup.',
          );
        } else {
          downloaded++;
          bytesDown += res.byteCount;
        }
      } catch (e) {
        failed++;
        await _setFileStatus(
          item.table,
          item.statusCol,
          item.localId,
          FileTransferStatus.failed,
        );
        diagnostics.add(
          '${item.entityType} ${item.localId}: download failed (${e.runtimeType}).',
        );
      }
      processed++;
    }

    if (failed == 0 && missing == 0 && blocked == 0 && excluded == 0 && prefs.includesAll) {
      await recordLastFullBackupAt(wsId, DateTime.now().toUtc());
    }

    return FileTransferSummary(
      uploadedFiles: uploaded,
      downloadedFiles: downloaded,
      failedFiles: failed,
      blockedFiles: blocked,
      missingFiles: missing,
      excludedFiles: excluded,
      bytesUploaded: bytesUp,
      bytesDownloaded: bytesDown,
      diagnostics: diagnostics,
    );
  }

  Future<({int byteCount})> _uploadOne(
    String wsId,
    _ResolvedFileItem item,
  ) async {
    final absPath = await _resolveExistingLocalPath(item);
    if (absPath == null || !await File(absPath).exists()) {
      throw const FileSystemException('Local file not found.');
    }

    final fileMeta = await PortableFileStorage.computeFileMetadata(absPath);
    final ext = WisteriaStorageBuckets.normalizeExt(
      absPath,
      fallback: item.bucket == WisteriaStorageBuckets.medicalMedia ? 'png' : 'pdf',
    );
    final mime = WisteriaStorageBuckets.mimeTypeForExtension(item.bucket, ext);
    if (mime == null) {
      throw FormatException('Unsupported extension ".$ext" for ${item.bucket}.');
    }

    final relativePath =
        item.relativePath?.isNotEmpty == true
        ? PortableFileStorage.validateAndNormalizeRelativePath(item.relativePath!)
        : (await PortableFileStorage.toRelativePath(absPath, root: storageRoot) ??
              item.fallbackRelativePath(ext));

    final objectPath = await _buildObjectPathFor(
      wsId: wsId,
      item: item,
      sha256: fileMeta.checksum,
      ext: ext,
    );

    final descriptor = FileTransferDescriptor(
      entityType: item.entityType,
      entityId: item.localId,
      cloudId: item.cloudId,
      bucket: item.bucket,
      relativePath: relativePath,
      storageObjectPath: objectPath,
      checksum: fileMeta.checksum,
      byteCount: fileMeta.byteCount,
      mimeType: mime,
      fileSyncStatus: FileTransferStatus.uploading,
    );

    await adapter.uploadObject(
      workspaceId: wsId,
      descriptor: descriptor,
      localAbsolutePath: absPath,
    );

    // Update local portable metadata & mark SYNCED ONLY after verified upload.
    await _persistUploadedMetadata(
      item: item,
      relativePath: relativePath,
      checksum: fileMeta.checksum,
      byteCount: fileMeta.byteCount,
      storageObjectPath: objectPath,
    );
    return (byteCount: fileMeta.byteCount);
  }

  Future<({int byteCount, bool missingOnServer})> _downloadOne(
    String wsId,
    _ResolvedFileItem item,
  ) async {
    String? objectPath = item.storageObjectPath;
    if (objectPath == null || objectPath.isEmpty) {
      // Discover immutable content-addressed filename inside owner folder.
      final prefix = await _buildFolderPrefixFor(wsId: wsId, item: item);
      if (prefix == null) {
        return (byteCount: 0, missingOnServer: true);
      }
      final found = await adapter.listObjects(
        bucket: item.bucket,
        prefix: prefix,
      );
      if (found.isEmpty) {
        return (byteCount: 0, missingOnServer: true);
      }
      objectPath = found.first;
    }

    final ext = WisteriaStorageBuckets.normalizeExt(
      objectPath,
      fallback: item.bucket == WisteriaStorageBuckets.medicalMedia ? 'png' : 'pdf',
    );
    final relPath =
        (item.relativePath != null && item.relativePath!.isNotEmpty)
        ? PortableFileStorage.validateAndNormalizeRelativePath(item.relativePath!)
        : item.fallbackRelativePath(ext);

    final destPath = await WisteriaStorageBuckets.resolveSafeDestination(
      storageRoot: storageRoot,
      relativePath: relPath,
    );

    final descriptor = FileTransferDescriptor(
      entityType: item.entityType,
      entityId: item.localId,
      cloudId: item.cloudId,
      bucket: item.bucket,
      relativePath: relPath,
      storageObjectPath: objectPath,
      checksum: item.checksum,
      byteCount: item.byteCount,
      fileSyncStatus: FileTransferStatus.downloading,
    );

    final downloaded = await adapter.downloadObject(
      workspaceId: wsId,
      descriptor: descriptor,
      destinationAbsolutePath: destPath,
    );

    await _persistDownloadedMetadata(
      item: item,
      localAbsolutePath: destPath,
      relativePath: relPath,
      checksum: downloaded.checksum,
      byteCount: downloaded.byteCount,
      storageObjectPath: objectPath,
    );
    return (byteCount: downloaded.byteCount, missingOnServer: false);
  }

  Future<String?> _resolveExistingLocalPath(_ResolvedFileItem item) async {
    try {
      return await PortableFileStorage.resolvePath(
        relativePath: item.relativePath,
        legacyAbsolutePath: item.localPath,
        root: storageRoot,
        preferExisting: true,
      );
    } catch (_) {
      return item.localPath;
    }
  }

  Future<String> _buildObjectPathFor({
    required String wsId,
    required _ResolvedFileItem item,
    required String sha256,
    required String ext,
  }) async {
    return switch (item.entityType) {
      SyncEntityType.doctorProfile =>
        WisteriaStorageBuckets.buildDoctorAssetObjectPath(
          workspaceId: wsId,
          doctorId: item.cloudId,
          sha256: sha256,
        ),
      SyncEntityType.medicalDocument =>
        WisteriaStorageBuckets.buildDocumentObjectPath(
          workspaceId: wsId,
          patientId: await _reqParentCloudId(
            SyncEntityType.patient,
            item.patientLocalId!,
            wsId,
          ),
          documentId: item.cloudId,
          sha256: sha256,
          ext: ext,
        ),
      SyncEntityType.medicalImage =>
        WisteriaStorageBuckets.buildMediaObjectPath(
          workspaceId: wsId,
          patientId: await _reqPatientCloudIdForExam(item.examLocalId!, wsId),
          examinationId: await _reqParentCloudId(
            SyncEntityType.examination,
            item.examLocalId!,
            wsId,
          ),
          imageId: item.cloudId,
          sha256: sha256,
          ext: ext,
        ),
      SyncEntityType.finalReport =>
        WisteriaStorageBuckets.buildReportObjectPath(
          workspaceId: wsId,
          patientId: await _reqPatientCloudIdForExam(item.examLocalId!, wsId),
          examinationId: await _reqParentCloudId(
            SyncEntityType.examination,
            item.examLocalId!,
            wsId,
          ),
          reportId: item.cloudId,
          sha256: sha256,
        ),
      _ => throw FormatException('Unsupported file entity: ${item.entityType}'),
    };
  }

  Future<String?> _buildFolderPrefixFor({
    required String wsId,
    required _ResolvedFileItem item,
  }) async {
    try {
      return switch (item.entityType) {
        SyncEntityType.doctorProfile =>
          WisteriaStorageBuckets.buildDoctorAssetFolderPrefix(
            workspaceId: wsId,
            doctorId: item.cloudId,
          ),
        SyncEntityType.medicalDocument =>
          WisteriaStorageBuckets.buildDocumentFolderPrefix(
            workspaceId: wsId,
            patientId: await _reqParentCloudId(
              SyncEntityType.patient,
              item.patientLocalId!,
              wsId,
            ),
            documentId: item.cloudId,
          ),
        SyncEntityType.medicalImage =>
          WisteriaStorageBuckets.buildMediaFolderPrefix(
            workspaceId: wsId,
            patientId: await _reqPatientCloudIdForExam(item.examLocalId!, wsId),
            examinationId: await _reqParentCloudId(
              SyncEntityType.examination,
              item.examLocalId!,
              wsId,
            ),
            imageId: item.cloudId,
          ),
        SyncEntityType.finalReport =>
          WisteriaStorageBuckets.buildReportFolderPrefix(
            workspaceId: wsId,
            patientId: await _reqPatientCloudIdForExam(item.examLocalId!, wsId),
            examinationId: await _reqParentCloudId(
              SyncEntityType.examination,
              item.examLocalId!,
              wsId,
            ),
            reportId: item.cloudId,
          ),
        _ => null,
      };
    } catch (_) {
      return null;
    }
  }

  Future<String> _reqParentCloudId(
    String entityType,
    String localId,
    String wsId,
  ) async {
    final cid = await SyncEntityMapper.resolveCloudIdForFk(
      db,
      _outbox,
      entityType: entityType,
      localId: localId,
      workspaceId: wsId,
    );
    if (cid == null || cid.isEmpty) {
      throw StateError('Missing cloud UUID for $entityType:$localId');
    }
    return cid;
  }

  Future<String> _reqPatientCloudIdForExam(String examLocalId, String wsId) async {
    final row = await db
        .customSelect(
          'SELECT patient_id FROM examinations WHERE id = ? LIMIT 1',
          variables: [Variable.withString(examLocalId)],
        )
        .getSingleOrNull();
    final patLocalId = row?.read<String>('patient_id');
    if (patLocalId == null || patLocalId.isEmpty) {
      throw StateError('Missing patient for examination $examLocalId');
    }
    return _reqParentCloudId(SyncEntityType.patient, patLocalId, wsId);
  }

  Future<List<_ResolvedFileItem>> _collectFileCandidates(
    String wsId,
    FileBackupPreferences prefs,
    Map<String, String> blockedReasons, {
    required bool forUpload,
  }) async {
    final list = <_ResolvedFileItem>[];

    // 1. Doctor credential PDF
    final docRows = await db
        .customSelect(
          'SELECT id, cloud_id, document_path, document_relative_path, document_checksum, '
          'document_byte_count, document_storage_path, document_file_sync_status, last_synced_version '
          'FROM doctor_profiles',
        )
        .get();
    for (final r in docRows) {
      final id = r.read<String>('id');
      final lp = r.readNullable<String>('document_path') ?? '';
      final status = r.read<String>('document_file_sync_status').toUpperCase();
      final isBlocked = blockedReasons.containsKey('${SyncEntityType.doctorProfile}:$id');
      final isExcluded = !prefs.includeDoctorAssets;
      final cloudId = r.readNullable<String>('cloud_id') ?? '';
      final syncedVer = r.readNullable<int>('last_synced_version');
      final needs = forUpload
          ? (lp.isNotEmpty &&
                syncedVer != null &&
                cloudId.isNotEmpty &&
                status != FileTransferStatus.synced)
          : (lp.isEmpty &&
                cloudId.isNotEmpty &&
                status != FileTransferStatus.synced);
      if (!isBlocked && !isExcluded && !needs) continue;
      list.add(
        _ResolvedFileItem(
          table: 'doctor_profiles',
          entityType: SyncEntityType.doctorProfile,
          bucket: WisteriaStorageBuckets.doctorAssets,
          statusCol: 'document_file_sync_status',
          localId: id,
          cloudId: cloudId,
          localPath: lp,
          relativePath: r.readNullable<String>('document_relative_path'),
          checksum: r.readNullable<String>('document_checksum'),
          byteCount: r.readNullable<int>('document_byte_count'),
          storageObjectPath: r.readNullable<String>('document_storage_path'),
          isBlocked: isBlocked,
          isExcluded: isExcluded,
          needsTransfer: needs,
        ),
      );
    }

    // 2. Patient medical documents (PDF / JPG / PNG)
    final medDocRows = await db
        .customSelect(
          'SELECT id, patient_id, cloud_id, file_path, relative_path, checksum, byte_count, '
          'storage_object_path, file_sync_status, last_synced_version FROM medical_documents',
        )
        .get();
    for (final r in medDocRows) {
      final id = r.read<String>('id');
      final lp = r.readNullable<String>('file_path') ?? '';
      final status = r.read<String>('file_sync_status').toUpperCase();
      final isBlocked = blockedReasons.containsKey('${SyncEntityType.medicalDocument}:$id');
      final isExcluded = !prefs.includeMedicalDocuments;
      final cloudId = r.readNullable<String>('cloud_id') ?? '';
      final syncedVer = r.readNullable<int>('last_synced_version');
      final needs = forUpload
          ? (lp.isNotEmpty &&
                syncedVer != null &&
                cloudId.isNotEmpty &&
                status != FileTransferStatus.synced)
          : (lp.isEmpty &&
                cloudId.isNotEmpty &&
                status != FileTransferStatus.synced);
      if (!isBlocked && !isExcluded && !needs) continue;
      list.add(
        _ResolvedFileItem(
          table: 'medical_documents',
          entityType: SyncEntityType.medicalDocument,
          bucket: WisteriaStorageBuckets.medicalDocs,
          statusCol: 'file_sync_status',
          localId: id,
          cloudId: cloudId,
          patientLocalId: r.read<String>('patient_id'),
          localPath: lp,
          relativePath: r.readNullable<String>('relative_path'),
          checksum: r.readNullable<String>('checksum'),
          byteCount: r.readNullable<int>('byte_count'),
          storageObjectPath: r.readNullable<String>('storage_object_path'),
          isBlocked: isBlocked,
          isExcluded: isExcluded,
          needsTransfer: needs,
        ),
      );
    }

    // 3. Medical examination images
    final imgRows = await db
        .customSelect(
          'SELECT id, examination_id, cloud_id, file_path, relative_path, checksum, byte_count, '
          'storage_object_path, file_sync_status, last_synced_version FROM medical_images',
        )
        .get();
    for (final r in imgRows) {
      final id = r.read<String>('id');
      final lp = r.readNullable<String>('file_path') ?? '';
      final status = r.read<String>('file_sync_status').toUpperCase();
      final isBlocked = blockedReasons.containsKey('${SyncEntityType.medicalImage}:$id');
      final isExcluded = !prefs.includeMedicalImages;
      final cloudId = r.readNullable<String>('cloud_id') ?? '';
      final syncedVer = r.readNullable<int>('last_synced_version');
      final needs = forUpload
          ? (lp.isNotEmpty &&
                syncedVer != null &&
                cloudId.isNotEmpty &&
                status != FileTransferStatus.synced)
          : (lp.isEmpty &&
                cloudId.isNotEmpty &&
                status != FileTransferStatus.synced);
      if (!isBlocked && !isExcluded && !needs) continue;
      list.add(
        _ResolvedFileItem(
          table: 'medical_images',
          entityType: SyncEntityType.medicalImage,
          bucket: WisteriaStorageBuckets.medicalMedia,
          statusCol: 'file_sync_status',
          localId: id,
          cloudId: cloudId,
          examLocalId: r.read<String>('examination_id'),
          localPath: lp,
          relativePath: r.readNullable<String>('relative_path'),
          checksum: r.readNullable<String>('checksum'),
          byteCount: r.readNullable<int>('byte_count'),
          storageObjectPath: r.readNullable<String>('storage_object_path'),
          isBlocked: isBlocked,
          isExcluded: isExcluded,
          needsTransfer: needs,
        ),
      );
    }

    // 4. Final report PDFs
    final repRows = await db
        .customSelect(
          'SELECT id, examination_id, cloud_id, file_path, relative_path, checksum, byte_count, '
          'storage_object_path, file_sync_status, last_synced_version FROM final_reports',
        )
        .get();
    for (final r in repRows) {
      final id = r.read<String>('id');
      final lp = r.readNullable<String>('file_path') ?? '';
      final status = r.read<String>('file_sync_status').toUpperCase();
      final isBlocked = blockedReasons.containsKey('${SyncEntityType.finalReport}:$id');
      final isExcluded = !prefs.includeFinalReports;
      final cloudId = r.readNullable<String>('cloud_id') ?? '';
      final syncedVer = r.readNullable<int>('last_synced_version');
      final needs = forUpload
          ? (lp.isNotEmpty &&
                syncedVer != null &&
                cloudId.isNotEmpty &&
                status != FileTransferStatus.synced)
          : (lp.isEmpty &&
                cloudId.isNotEmpty &&
                status != FileTransferStatus.synced);
      if (!isBlocked && !isExcluded && !needs) continue;
      list.add(
        _ResolvedFileItem(
          table: 'final_reports',
          entityType: SyncEntityType.finalReport,
          bucket: WisteriaStorageBuckets.reports,
          statusCol: 'file_sync_status',
          localId: id,
          cloudId: cloudId,
          examLocalId: r.read<String>('examination_id'),
          localPath: lp,
          relativePath: r.readNullable<String>('relative_path'),
          checksum: r.readNullable<String>('checksum'),
          byteCount: r.readNullable<int>('byte_count'),
          storageObjectPath: r.readNullable<String>('storage_object_path'),
          isBlocked: isBlocked,
          isExcluded: isExcluded,
          needsTransfer: needs,
        ),
      );
    }

    return list;
  }

  Future<void> _setFileStatus(
    String table,
    String statusCol,
    String id,
    String status,
  ) => db.customStatement(
    'UPDATE $table SET $statusCol = ? WHERE id = ?',
    [status, id],
  );

  Future<void> _persistUploadedMetadata({
    required _ResolvedFileItem item,
    required String relativePath,
    required String checksum,
    required int byteCount,
    required String storageObjectPath,
  }) async {
    if (item.table == 'doctor_profiles') {
      await db.customStatement(
        'UPDATE doctor_profiles SET document_relative_path = ?, document_checksum = ?, '
        'document_byte_count = ?, document_storage_path = ?, document_file_sync_status = ? WHERE id = ?',
        [
          relativePath,
          checksum,
          byteCount,
          storageObjectPath,
          FileTransferStatus.synced,
          item.localId,
        ],
      );
    } else {
      await db.customStatement(
        'UPDATE ${item.table} SET relative_path = ?, checksum = ?, byte_count = ?, '
        'storage_object_path = ?, file_sync_status = ? WHERE id = ?',
        [
          relativePath,
          checksum,
          byteCount,
          storageObjectPath,
          FileTransferStatus.synced,
          item.localId,
        ],
      );
    }
  }

  Future<void> _persistDownloadedMetadata({
    required _ResolvedFileItem item,
    required String localAbsolutePath,
    required String relativePath,
    required String checksum,
    required int byteCount,
    required String storageObjectPath,
  }) async {
    if (item.table == 'doctor_profiles') {
      await db.customStatement(
        'UPDATE doctor_profiles SET document_path = ?, document_relative_path = ?, '
        'document_checksum = ?, document_byte_count = ?, document_storage_path = ?, '
        'document_file_sync_status = ? WHERE id = ?',
        [
          localAbsolutePath,
          relativePath,
          checksum,
          byteCount,
          storageObjectPath,
          FileTransferStatus.synced,
          item.localId,
        ],
      );
    } else {
      await db.customStatement(
        'UPDATE ${item.table} SET file_path = ?, relative_path = ?, checksum = ?, '
        'byte_count = ?, storage_object_path = ?, file_sync_status = ? WHERE id = ?',
        [
          localAbsolutePath,
          relativePath,
          checksum,
          byteCount,
          storageObjectPath,
          FileTransferStatus.synced,
          item.localId,
        ],
      );
    }
  }
}

class _ResolvedFileItem {
  final String table;
  final String entityType;
  final String bucket;
  final String statusCol;
  final String localId;
  final String cloudId;
  final String? patientLocalId;
  final String? examLocalId;
  final String localPath;
  final String? relativePath;
  final String? checksum;
  final int? byteCount;
  final String? storageObjectPath;
  final bool isBlocked;
  final bool isExcluded;
  final bool needsTransfer;

  const _ResolvedFileItem({
    required this.table,
    required this.entityType,
    required this.bucket,
    required this.statusCol,
    required this.localId,
    required this.cloudId,
    this.patientLocalId,
    this.examLocalId,
    required this.localPath,
    this.relativePath,
    this.checksum,
    this.byteCount,
    this.storageObjectPath,
    required this.isBlocked,
    required this.isExcluded,
    required this.needsTransfer,
  });

  String fallbackRelativePath(String ext) {
    final safeId = p.basenameWithoutExtension(localId).isEmpty ? cloudId : localId;
    return switch (entityType) {
      SyncEntityType.doctorProfile => 'doctor/documents/$safeId.$ext',
      SyncEntityType.medicalDocument =>
        'patients/${patientLocalId ?? "unknown"}/documents/$safeId.$ext',
      SyncEntityType.medicalImage =>
        'patients/examinations/${examLocalId ?? "unknown"}/images/$safeId.$ext',
      SyncEntityType.finalReport =>
        'patients/examinations/${examLocalId ?? "unknown"}/reports/$safeId.pdf',
      _ => 'misc/$safeId.$ext',
    };
  }
}
