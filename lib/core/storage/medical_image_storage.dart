import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import 'portable_file_storage.dart';

typedef StoredImageMetadata = ({
  String absolutePath,
  String relativePath,
  String checksum,
  int byteCount,
});

class MedicalImageStorage {
  static const _uuid = Uuid();
  final Directory? root;

  MedicalImageStorage({this.root});

  Future<String> saveImage({
    required String patientId,
    required String examinationId,
    required String originalFilePath,
  }) async {
    final saved = await saveImageWithMetadata(
      patientId: patientId,
      examinationId: examinationId,
      originalFilePath: originalFilePath,
    );
    return saved.absolutePath;
  }

  /// Saves an examination image under managed Wisteria storage and returns its
  /// absolute path, portable POSIX relative path, SHA-256 checksum, and byte
  /// count.
  Future<StoredImageMetadata> saveImageWithMetadata({
    required String patientId,
    required String examinationId,
    required String originalFilePath,
  }) async {
    final sourceFile = File(originalFilePath);

    if (!await sourceFile.exists()) {
      throw Exception('Selected image file does not exist.');
    }

    final rawExt = path.extension(originalFilePath).toLowerCase();
    final safeExt = RegExp(r'^\.[a-z0-9]{1,10}$').hasMatch(rawExt) ? rawExt : '';

    final appDirectory = root ?? await getApplicationSupportDirectory();

    final imagesDirectory = Directory(
      path.join(
        appDirectory.path,
        'Wisteria',
        'patients',
        patientId,
        'examinations',
        examinationId,
        'images',
      ),
    );

    await imagesDirectory.create(recursive: true);

    final uniqueFileName = '${_uuid.v4()}$safeExt';

    final destinationPath = path.join(imagesDirectory.path, uniqueFileName);

    await sourceFile.copy(destinationPath);

    final meta = await PortableFileStorage.computeFileMetadata(destinationPath);
    final relativePath = await PortableFileStorage.toRelativePath(
      destinationPath,
      root: root,
    );

    return (
      absolutePath: destinationPath,
      relativePath:
          relativePath ??
          'patients/$patientId/examinations/$examinationId/images/$uniqueFileName',
      checksum: meta.checksum,
      byteCount: meta.byteCount,
    );
  }

  /// Resolves a stored medical image reference preferring [relativePath] and
  /// falling back to [legacyAbsolutePath] for backward compatibility.
  Future<String?> resolveImagePath({
    String? relativePath,
    String? legacyAbsolutePath,
  }) {
    return PortableFileStorage.resolvePath(
      relativePath: relativePath,
      legacyAbsolutePath: legacyAbsolutePath,
      root: root,
    );
  }

  Future<void> deleteImage(String filePath) async {
    final file = File(filePath);

    if (await file.exists()) {
      await file.delete();
    }
  }
}
