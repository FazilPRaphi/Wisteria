import 'dart:io';

import 'package:path/path.dart' as p;

import '../storage/portable_file_storage.dart';

/// Authoritative Supabase private Storage bucket names, MIME restrictions,
/// size limits, and immutable content-addressed path rules matching deployed
/// migration `20261225100007_wisteria_private_storage.sql`.
class WisteriaStorageBuckets {
  WisteriaStorageBuckets._();

  static const String medicalMedia = 'wisteria-medical-media';
  static const String medicalDocs = 'wisteria-medical-docs';
  static const String reports = 'wisteria-reports';
  static const String doctorAssets = 'wisteria-doctor-assets';

  static const int mediaMaxBytes = 26214400; // 25 MiB
  static const int docsMaxBytes = 52428800; // 50 MiB
  static const int reportsMaxBytes = 26214400; // 25 MiB
  static const int doctorAssetsMaxBytes = 26214400; // 25 MiB

  static final RegExp _uuidRe = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
    caseSensitive: false,
  );
  static final RegExp _sha256Re = RegExp(r'^[0-9a-f]{64}$', caseSensitive: false);

  static int maxBytesFor(String bucket) => switch (bucket) {
    medicalMedia => mediaMaxBytes,
    medicalDocs => docsMaxBytes,
    reports => reportsMaxBytes,
    doctorAssets => doctorAssetsMaxBytes,
    _ => throw FormatException('Unknown Wisteria storage bucket: $bucket'),
  };

  static String? mimeTypeForExtension(String bucket, String rawExt) {
    final ext = rawExt.toLowerCase().replaceFirst(RegExp(r'^\.'), '');
    final mime = switch (ext) {
      'jpg' || 'jpeg' => 'image/jpeg',
      'png' => 'image/png',
      'webp' => 'image/webp',
      'bmp' => 'image/bmp',
      'pdf' => 'application/pdf',
      _ => null,
    };
    if (mime == null) return null;
    final allowed = switch (bucket) {
      medicalMedia => const {
        'image/jpeg',
        'image/png',
        'image/webp',
        'image/bmp',
      },
      medicalDocs => const {'application/pdf', 'image/jpeg', 'image/png'},
      reports => const {'application/pdf'},
      doctorAssets => const {'application/pdf'},
      _ => const <String>{},
    };
    return allowed.contains(mime) ? mime : null;
  }

  static String normalizeExt(String rawNameOrPath, {String fallback = 'bin'}) {
    final ext = p.extension(rawNameOrPath).toLowerCase().replaceFirst('.', '');
    return ext.isEmpty ? fallback : ext;
  }

  static String buildMediaObjectPath({
    required String workspaceId,
    required String patientId,
    required String examinationId,
    required String imageId,
    required String sha256,
    required String ext,
  }) {
    _reqUuid(workspaceId, 'workspaceId');
    _reqUuid(patientId, 'patientId');
    _reqUuid(examinationId, 'examinationId');
    _reqUuid(imageId, 'imageId');
    _reqSha(sha256);
    final e = _reqExt(medicalMedia, ext);
    return '$workspaceId/patients/$patientId/examinations/$examinationId/images/$imageId/${sha256.toLowerCase()}.$e';
  }

  static String buildMediaFolderPrefix({
    required String workspaceId,
    required String patientId,
    required String examinationId,
    required String imageId,
  }) =>
      '$workspaceId/patients/$patientId/examinations/$examinationId/images/$imageId';

  static String buildDocumentObjectPath({
    required String workspaceId,
    required String patientId,
    required String documentId,
    required String sha256,
    required String ext,
  }) {
    _reqUuid(workspaceId, 'workspaceId');
    _reqUuid(patientId, 'patientId');
    _reqUuid(documentId, 'documentId');
    _reqSha(sha256);
    final e = _reqExt(medicalDocs, ext);
    return '$workspaceId/patients/$patientId/documents/$documentId/${sha256.toLowerCase()}.$e';
  }

  static String buildDocumentFolderPrefix({
    required String workspaceId,
    required String patientId,
    required String documentId,
  }) => '$workspaceId/patients/$patientId/documents/$documentId';

  static String buildReportObjectPath({
    required String workspaceId,
    required String patientId,
    required String examinationId,
    required String reportId,
    required String sha256,
  }) {
    _reqUuid(workspaceId, 'workspaceId');
    _reqUuid(patientId, 'patientId');
    _reqUuid(examinationId, 'examinationId');
    _reqUuid(reportId, 'reportId');
    _reqSha(sha256);
    return '$workspaceId/patients/$patientId/examinations/$examinationId/reports/$reportId/${sha256.toLowerCase()}.pdf';
  }

  static String buildReportFolderPrefix({
    required String workspaceId,
    required String patientId,
    required String examinationId,
    required String reportId,
  }) =>
      '$workspaceId/patients/$patientId/examinations/$examinationId/reports/$reportId';

  static String buildDoctorAssetObjectPath({
    required String workspaceId,
    required String doctorId,
    required String sha256,
  }) {
    _reqUuid(workspaceId, 'workspaceId');
    _reqUuid(doctorId, 'doctorId');
    _reqSha(sha256);
    return '$workspaceId/doctor/$doctorId/documents/${sha256.toLowerCase()}.pdf';
  }

  static String buildDoctorAssetFolderPrefix({
    required String workspaceId,
    required String doctorId,
  }) => '$workspaceId/doctor/$doctorId/documents';

  /// Validates that [objectPath] stays strictly inside [workspaceId], contains
  /// no traversal segments, and matches the deployed RLS policy regex shape.
  static void validateObjectPath({
    required String bucket,
    required String workspaceId,
    required String objectPath,
  }) {
    if (objectPath.contains('..') ||
        objectPath.contains('\\') ||
        objectPath.startsWith('/') ||
        objectPath.contains('\u0000')) {
      throw const FormatException('Storage object path contains unsafe characters.');
    }
    if (!objectPath.toLowerCase().startsWith('${workspaceId.toLowerCase()}/')) {
      throw const FormatException(
        'Cross-workspace storage object path rejected.',
      );
    }
    final pattern = switch (bucket) {
      medicalMedia => RegExp(
        r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/patients/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/examinations/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/images/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{64}\.(jpg|jpeg|png|webp|bmp)$',
        caseSensitive: false,
      ),
      medicalDocs => RegExp(
        r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/patients/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/documents/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{64}\.(pdf|jpg|jpeg|png)$',
        caseSensitive: false,
      ),
      reports => RegExp(
        r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/patients/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/examinations/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/reports/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{64}\.pdf$',
        caseSensitive: false,
      ),
      doctorAssets => RegExp(
        r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/doctor/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/documents/[0-9a-f]{64}\.pdf$',
        caseSensitive: false,
      ),
      _ => throw FormatException('Unknown bucket: $bucket'),
    };
    if (!pattern.hasMatch(objectPath)) {
      throw FormatException(
        'Object path does not match immutable path rules for $bucket.',
      );
    }
  }

  /// Resolves a portable relative path inside the given isolated workspace root
  /// and guarantees it cannot escape via traversal or symlinks.
  static Future<String> resolveSafeDestination({
    required Directory? storageRoot,
    required String relativePath,
  }) async {
    final safeRel = PortableFileStorage.validateAndNormalizeRelativePath(
      relativePath,
    );
    final resolved = await PortableFileStorage.resolvePath(
      relativePath: safeRel,
      root: storageRoot,
      preferExisting: false,
    );
    if (resolved == null) {
      throw const FormatException('Could not resolve destination path.');
    }
    return resolved;
  }

  static void _reqUuid(String val, String label) {
    if (!_uuidRe.hasMatch(val)) {
      throw FormatException('$label must be a valid UUID.');
    }
  }

  static void _reqSha(String val) {
    if (!_sha256Re.hasMatch(val)) {
      throw const FormatException('Checksum must be a 64-character hex SHA-256.');
    }
  }

  static String _reqExt(String bucket, String rawExt) {
    final e = rawExt.toLowerCase().replaceFirst(RegExp(r'^\.'), '');
    if (mimeTypeForExtension(bucket, e) == null) {
      throw FormatException('Unsupported file extension ".$e" for $bucket.');
    }
    return e;
  }
}
