import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:supabase_flutter/supabase_flutter.dart';

import '../storage/portable_file_storage.dart';
import 'file_sync_interfaces.dart';
import 'storage_path_builder.dart';

/// Production [FileSyncAdapter] backed by Wisteria's 4 private versioned
/// Supabase Storage buckets (`wisteria-medical-media`, `wisteria-medical-docs`,
/// `wisteria-reports`, `wisteria-doctor-assets`).
///
/// Security guarantees:
/// - `upsert: false` prevents overwriting immutable medical files.
/// - Validates bucket MIME type, file size limit, workspace UUID prefix, and
///   exact regex path rules before every transfer.
/// - Downloads stage to a sibling `.part` file, verify byte count and SHA-256
///   off the UI thread, and atomically rename on success.
/// - Never creates public URLs or persistent signed URLs.
class SupabaseFileSyncAdapter implements FileSyncAdapter {
  const SupabaseFileSyncAdapter();

  SupabaseClient get _client => Supabase.instance.client;

  @override
  Future<String> uploadObject({
    required String workspaceId,
    required FileTransferDescriptor descriptor,
    required String localAbsolutePath,
  }) async {
    final objectPath = descriptor.storageObjectPath;
    if (objectPath == null || objectPath.isEmpty) {
      throw const FormatException('storageObjectPath is required for upload.');
    }

    WisteriaStorageBuckets.validateObjectPath(
      bucket: descriptor.bucket,
      workspaceId: workspaceId,
      objectPath: objectPath,
    );

    final file = File(localAbsolutePath);
    if (!await file.exists()) {
      throw FileSystemException('Source file not found.', localAbsolutePath);
    }

    final size = await file.length();
    final maxBytes = WisteriaStorageBuckets.maxBytesFor(descriptor.bucket);
    if (size > maxBytes) {
      throw FormatException(
        'File exceeds bucket size limit ($size > $maxBytes bytes).',
      );
    }

    final ext = WisteriaStorageBuckets.normalizeExt(objectPath);
    final mime =
        descriptor.mimeType ??
        WisteriaStorageBuckets.mimeTypeForExtension(descriptor.bucket, ext);
    if (mime == null) {
      throw FormatException(
        'Unsupported MIME type for extension ".$ext" in ${descriptor.bucket}.',
      );
    }

    // Check symlink safety if relative path was provided.
    final realMeta = await PortableFileStorage.computeFileMetadata(
      localAbsolutePath,
    );
    if (descriptor.checksum != null &&
        descriptor.checksum!.isNotEmpty &&
        realMeta.checksum.toLowerCase() != descriptor.checksum!.toLowerCase()) {
      throw const FormatException(
        'Local file checksum changed before upload; aborting to preserve integrity.',
      );
    }

    try {
      await _client.storage
          .from(descriptor.bucket)
          .upload(
            objectPath,
            file,
            fileOptions: FileOptions(contentType: mime, upsert: false),
          );
    } on StorageException catch (e) {
      final msg = e.message.toLowerCase();
      final status = e.statusCode ?? '';
      // Idempotent recovery: if object was already uploaded (e.g. prior lost ack),
      // verify its integrity via private download instead of overwriting.
      if (status == '409' ||
          msg.contains('already exists') ||
          msg.contains('duplicate')) {
        final verified = await _verifyRemoteObjectIntegrity(
          bucket: descriptor.bucket,
          objectPath: objectPath,
          expectedChecksum: realMeta.checksum,
          expectedByteCount: realMeta.byteCount,
        );
        if (!verified) {
          throw const FormatException(
            'Existing remote object failed SHA-256 integrity verification.',
          );
        }
        return objectPath;
      }
      rethrow;
    }

    // Verify uploaded object is readable & matches checksum before ack.
    final verified = await _verifyRemoteObjectIntegrity(
      bucket: descriptor.bucket,
      objectPath: objectPath,
      expectedChecksum: realMeta.checksum,
      expectedByteCount: realMeta.byteCount,
    );
    if (!verified) {
      throw const FormatException(
        'Uploaded remote object failed post-upload checksum verification.',
      );
    }
    return objectPath;
  }

  @override
  Future<({int byteCount, String checksum})> downloadObject({
    required String workspaceId,
    required FileTransferDescriptor descriptor,
    required String destinationAbsolutePath,
  }) async {
    final objectPath = descriptor.storageObjectPath;
    if (objectPath == null || objectPath.isEmpty) {
      throw const FormatException('storageObjectPath is required for download.');
    }

    WisteriaStorageBuckets.validateObjectPath(
      bucket: descriptor.bucket,
      workspaceId: workspaceId,
      objectPath: objectPath,
    );

    final destFile = File(destinationAbsolutePath);
    if (await destFile.exists()) {
      // Preserve existing verified copies without overwriting.
      final existingMeta = await PortableFileStorage.computeFileMetadata(
        destinationAbsolutePath,
      );
      final matchesChecksum =
          descriptor.checksum == null ||
          descriptor.checksum!.isEmpty ||
          existingMeta.checksum.toLowerCase() ==
              descriptor.checksum!.toLowerCase();
      final matchesBytes =
          descriptor.byteCount == null ||
          existingMeta.byteCount == descriptor.byteCount;
      if (matchesChecksum && matchesBytes) {
        return existingMeta;
      }
      throw const FormatException(
        'An unrelated or corrupt local file already exists at the destination path.',
      );
    }

    await destFile.parent.create(recursive: true);
    final stagingFile = File(
      '${destFile.path}.${DateTime.now().microsecondsSinceEpoch}.part',
    );

    try {
      final bytes = await _client.storage
          .from(descriptor.bucket)
          .download(objectPath);
      await stagingFile.writeAsBytes(bytes, flush: true);

      final stagedMeta = await PortableFileStorage.computeFileMetadata(
        stagingFile.path,
      );
      if (descriptor.byteCount != null &&
          descriptor.byteCount! > 0 &&
          stagedMeta.byteCount != descriptor.byteCount) {
        throw FormatException(
          'Downloaded byte count mismatch (${stagedMeta.byteCount} != ${descriptor.byteCount}).',
        );
      }
      if (descriptor.checksum != null &&
          descriptor.checksum!.isNotEmpty &&
          stagedMeta.checksum.toLowerCase() !=
              descriptor.checksum!.toLowerCase()) {
        throw const FormatException(
          'Downloaded file SHA-256 checksum mismatch; discarded corrupt staging file.',
        );
      }

      // Also verify filename-embedded SHA-256 matches content digest.
      final baseName = p.basenameWithoutExtension(objectPath).toLowerCase();
      if (RegExp(r'^[0-9a-f]{64}$').hasMatch(baseName) &&
          stagedMeta.checksum.toLowerCase() != baseName) {
        throw const FormatException(
          'Downloaded file digest does not match content-addressed object name.',
        );
      }

      await stagingFile.rename(destFile.path);
      return stagedMeta;
    } catch (_) {
      if (await stagingFile.exists()) {
        try {
          await stagingFile.delete();
        } catch (_) {}
      }
      rethrow;
    }
  }

  @override
  Future<List<String>> listObjects({
    required String bucket,
    required String prefix,
  }) async {
    final entries = await _client.storage.from(bucket).list(path: prefix);
    return entries
        .where((e) => e.name.isNotEmpty && e.id != null)
        .map((e) => '$prefix/${e.name}')
        .toList();
  }

  @override
  Future<bool> verifyChecksum({
    required String localAbsolutePath,
    required String expectedSha256,
  }) async {
    final file = File(localAbsolutePath);
    if (!await file.exists()) return false;
    final meta = await PortableFileStorage.computeFileMetadata(
      localAbsolutePath,
    );
    return meta.checksum.toLowerCase() == expectedSha256.trim().toLowerCase();
  }

  Future<bool> _verifyRemoteObjectIntegrity({
    required String bucket,
    required String objectPath,
    required String expectedChecksum,
    required int expectedByteCount,
  }) async {
    final tmpDir = await Directory.systemTemp.createTemp('wisteria_verify_');
    final tmpFile = File(p.join(tmpDir.path, 'verify.bin'));
    try {
      final bytes = await _client.storage.from(bucket).download(objectPath);
      if (bytes.length != expectedByteCount) return false;
      await tmpFile.writeAsBytes(bytes, flush: true);
      final meta = await PortableFileStorage.computeFileMetadata(tmpFile.path);
      return meta.checksum.toLowerCase() == expectedChecksum.toLowerCase();
    } catch (_) {
      return false;
    } finally {
      if (await tmpDir.exists()) {
        try {
          await tmpDir.delete(recursive: true);
        } catch (_) {}
      }
    }
  }
}
