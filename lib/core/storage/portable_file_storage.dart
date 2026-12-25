import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Device-independent file path resolution and integrity helpers for Wisteria.
///
/// All relative paths are stored using POSIX forward slashes (`/`) anchored
/// under `<ApplicationSupportDirectory>/Wisteria/`. Resolution strictly rejects
/// directory traversal, drive-letter overrides, UNC paths, and absolute escapes
/// outside the managed storage root.
class PortableFileStorage {
  PortableFileStorage._();

  static const String managedRootFolder = 'Wisteria';

  /// Returns `<root>/Wisteria` (defaults to `getApplicationSupportDirectory()`).
  static Future<Directory> getManagedRoot({Directory? root}) async {
    final base = root ?? await getApplicationSupportDirectory();
    return Directory(p.join(base.path, managedRootFolder));
  }

  /// Normalizes a relative path using POSIX `/` separators and validates that
  /// it cannot escape the managed storage root.
  ///
  /// Throws [FormatException] on directory traversal, empty paths, drive
  /// prefixes, UNC paths, or NUL bytes.
  static String validateAndNormalizeRelativePath(String rawRelativePath) {
    final trimmed = rawRelativePath.trim();
    if (trimmed.isEmpty) {
      throw const FormatException('Relative file path cannot be empty.');
    }
    if (trimmed.contains('\u0000')) {
      throw const FormatException('Relative file path contains invalid bytes.');
    }
    // Convert Windows backslashes to forward slashes before validation.
    final posixPath = trimmed.replaceAll('\\', '/');

    if (posixPath.startsWith('/') ||
        RegExp(r'^[a-zA-Z]:').hasMatch(posixPath) ||
        posixPath.startsWith('//')) {
      throw const FormatException(
        'Portable file paths must be relative to managed Wisteria storage.',
      );
    }

    final segments = posixPath.split('/');
    for (final segment in segments) {
      if (segment.isEmpty || segment == '.' || segment == '..') {
        throw const FormatException(
          'Relative file path contains invalid traversal or empty segments.',
        );
      }
    }

    final normalized = p.posix.normalize(posixPath);
    if (normalized == '.' ||
        normalized.startsWith('..') ||
        p.posix.isAbsolute(normalized)) {
      throw const FormatException(
        'Relative file path escapes managed Wisteria storage.',
      );
    }
    return normalized;
  }

  /// Converts an absolute file path inside `<root>/Wisteria/` into a portable
  /// POSIX-style relative path. Returns `null` if [absolutePath] lies outside
  /// managed storage.
  static Future<String?> toRelativePath(
    String absolutePath, {
    Directory? root,
  }) async {
    final trimmed = absolutePath.trim();
    if (trimmed.isEmpty) return null;
    final managed = await getManagedRoot(root: root);
    final managedCanonical = p.normalize(p.absolute(managed.path));
    final fileCanonical = p.normalize(p.absolute(trimmed));

    final isInside = _isStrictlyInside(
      parent: managedCanonical,
      child: fileCanonical,
    );
    if (!isInside) return null;

    final relative = p.relative(fileCanonical, from: managedCanonical);
    final posix = relative.replaceAll('\\', '/');
    try {
      return validateAndNormalizeRelativePath(posix);
    } on FormatException {
      return null;
    }
  }

  /// Resolves a stored file reference to a local path.
  ///
  /// - If [relativePath] is provided, it is validated against directory
  ///   traversal and resolved under `<root>/Wisteria/`.
  /// - If [relativePath] is absent or missing on disk, falls back to
  ///   [legacyAbsolutePath] for backward compatibility with pre-v6 records.
  /// - Throws [FormatException] if [relativePath] attempts traversal.
  static Future<String?> resolvePath({
    String? relativePath,
    String? legacyAbsolutePath,
    Directory? root,
    bool preferExisting = true,
  }) async {
    String? resolvedRelative;
    if (relativePath != null && relativePath.trim().isNotEmpty) {
      final safeRel = validateAndNormalizeRelativePath(relativePath);
      final managed = await getManagedRoot(root: root);
      final managedCanonical = p.normalize(p.absolute(managed.path));
      final candidate = p.normalize(
        p.joinAll([managedCanonical, ...safeRel.split('/')]),
      );

      if (!_isStrictlyInside(parent: managedCanonical, child: candidate)) {
        throw const FormatException(
          'Resolved file path escapes managed Wisteria storage.',
        );
      }

      // Guard against symlink escapes when the file exists on disk.
      final candidateFile = File(candidate);
      if (await candidateFile.exists()) {
        final realManaged = await _safeResolveSymbolicLinks(managedCanonical);
        final realFile = await _safeResolveSymbolicLinks(candidate);
        if (!_isStrictlyInside(parent: realManaged, child: realFile)) {
          throw const FormatException(
            'Resolved symlink target escapes managed Wisteria storage.',
          );
        }
        return candidate;
      }
      resolvedRelative = candidate;
    }

    if (legacyAbsolutePath != null && legacyAbsolutePath.trim().isNotEmpty) {
      if (!preferExisting) {
        return resolvedRelative ?? legacyAbsolutePath;
      }
      if (await File(legacyAbsolutePath).exists()) {
        return legacyAbsolutePath;
      }
      return resolvedRelative ?? legacyAbsolutePath;
    }

    return resolvedRelative;
  }

  /// Computes SHA-256 hex digest and byte count of a local file off the UI
  /// thread.
  static Future<({String checksum, int byteCount})> computeFileMetadata(
    String filePath,
  ) async {
    final file = File(filePath);
    if (!await file.exists()) {
      throw FileSystemException('File does not exist.', filePath);
    }
    final byteCount = await file.length();
    final checksum = await Isolate.run(
      () async => (await sha256.bind(File(filePath).openRead()).first).toString(),
    );
    return (checksum: checksum, byteCount: byteCount);
  }

  /// Sanitizes a single path segment (e.g., patient ID) so legacy IDs remain
  /// safe on Windows filesystems without rewriting existing folders.
  static String encodeSegment(String raw) {
    if (raw.isEmpty || raw == '.' || raw == '..') {
      throw const FormatException('Invalid path segment.');
    }
    return Uri.encodeComponent(raw).replaceAll('.', '%2E');
  }

  static bool _isStrictlyInside({
    required String parent,
    required String child,
  }) {
    final normalizedParent = Platform.isWindows
        ? p.normalize(parent).toLowerCase()
        : p.normalize(parent);
    final normalizedChild = Platform.isWindows
        ? p.normalize(child).toLowerCase()
        : p.normalize(child);
    if (normalizedParent == normalizedChild) return false;
    final prefix = normalizedParent.endsWith(p.separator)
        ? normalizedParent
        : '$normalizedParent${p.separator}';
    return normalizedChild.startsWith(prefix);
  }

  static Future<String> _safeResolveSymbolicLinks(String target) async {
    try {
      return p.normalize(await File(target).resolveSymbolicLinks());
    } catch (_) {
      return p.normalize(target);
    }
  }
}
