import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import 'portable_file_storage.dart';

typedef StoredFileMetadata = ({
  String absolutePath,
  String relativePath,
  String checksum,
  int byteCount,
});

class DoctorDocumentStorage {
  static const _uuid = Uuid();
  final Directory? root;

  DoctorDocumentStorage({this.root});

  /// Saves a doctor document using a collision-resistant UUID filename and
  /// returns its local absolute path.
  Future<String> saveDocument(String sourcePath) async {
    final saved = await saveDocumentWithMetadata(sourcePath);
    return saved.absolutePath;
  }

  /// Saves a doctor document using a collision-resistant UUID filename and
  /// returns portable relative path, SHA-256 checksum, and byte count.
  Future<StoredFileMetadata> saveDocumentWithMetadata(String sourcePath) async {
    final appDirectory = root ?? await getApplicationSupportDirectory();

    final documentsDirectory = Directory(
      path.join(appDirectory.path, 'Wisteria', 'doctor', 'documents'),
    );

    if (!await documentsDirectory.exists()) {
      await documentsDirectory.create(recursive: true);
    }

    final sourceFile = File(sourcePath);

    if (!await sourceFile.exists()) {
      throw Exception('Selected PDF does not exist.');
    }

    final extension = path.extension(sourcePath).toLowerCase();
    final safeExtension = RegExp(r'^\.[a-z0-9]{1,10}$').hasMatch(extension)
        ? extension
        : '.pdf';
    final uniqueFileName = '${_uuid.v4()}$safeExtension';

    final destinationPath = path.join(documentsDirectory.path, uniqueFileName);

    await sourceFile.copy(destinationPath);

    final meta = await PortableFileStorage.computeFileMetadata(destinationPath);
    final relativePath = await PortableFileStorage.toRelativePath(
      destinationPath,
      root: root,
    );

    return (
      absolutePath: destinationPath,
      relativePath: relativePath ?? 'doctor/documents/$uniqueFileName',
      checksum: meta.checksum,
      byteCount: meta.byteCount,
    );
  }

  /// Resolves a stored doctor document reference preferring [relativePath] and
  /// falling back to [legacyAbsolutePath] for backward compatibility.
  Future<String?> resolveDocumentPath({
    String? relativePath,
    String? legacyAbsolutePath,
  }) {
    return PortableFileStorage.resolvePath(
      relativePath: relativePath,
      legacyAbsolutePath: legacyAbsolutePath,
      root: root,
    );
  }

  Future<void> deleteDocument(String filePath) async {
    final file = File(filePath);

    if (await file.exists()) {
      await file.delete();
    }
  }
}
