import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Backup and recovery utilities for local SQLite Wisteria databases.
///
/// Always captures a verified copy of an existing database file before any
/// schema upgrade without modifying or deleting the source file.
class DatabaseBackupService {
  DatabaseBackupService._();

  static const String _backupFolderName = 'backups';
  static const List<int> _sqliteHeader = [
    0x53, 0x51, 0x4c, 0x69, 0x74, 0x65, 0x20, 0x66,
    0x6f, 0x72, 0x6d, 0x61, 0x74, 0x20, 0x33, 0x00,
  ];

  /// Returns the default backup directory alongside the app database file.
  static Future<Directory> defaultBackupDirectory({File? databaseFile}) async {
    if (databaseFile != null) {
      return Directory(p.join(databaseFile.parent.path, _backupFolderName));
    }
    final appDir = await getApplicationDocumentsDirectory();
    return Directory(p.join(appDir.path, 'wisteria_backups'));
  }

  /// Creates a verified copy of [databaseFile] (plus any existing `-wal` and
  /// `-shm` sidecar files) inside [backupDir].
  ///
  /// Throws [StateError] if the copied backup fails header/size verification.
  static Future<File?> createPreMigrationBackup(
    File databaseFile, {
    required int targetVersion,
    Directory? backupDir,
  }) async {
    if (!await databaseFile.exists()) return null;
    final sourceLength = await databaseFile.length();
    if (sourceLength == 0) return null;

    final dir =
        backupDir ??
        Directory(p.join(databaseFile.parent.path, _backupFolderName));
    await dir.create(recursive: true);

    final stamp = DateTime.now()
        .toUtc()
        .toIso8601String()
        .replaceAll(':', '-')
        .replaceAll('.', '-');
    final baseName = p.basenameWithoutExtension(databaseFile.path);
    final backupFile = File(
      p.join(dir.path, '${baseName}_pre_v${targetVersion}_$stamp.sqlite'),
    );

    await databaseFile.copy(backupFile.path);

    // Preserve WAL/SHM sidecars if present so uncheckpointed writes are never
    // lost if restoring from this snapshot.
    for (final suffix in ['-wal', '-shm']) {
      final sidecar = File('${databaseFile.path}$suffix');
      if (await sidecar.exists()) {
        await sidecar.copy('${backupFile.path}$suffix');
      }
    }

    if (!await isValidSqliteFile(backupFile)) {
      throw StateError(
        'Database backup verification failed for ${backupFile.path}. '
        'Migration aborted to protect existing data.',
      );
    }

    return backupFile;
  }

  /// Verifies that [file] exists, is non-empty, and starts with the standard
  /// SQLite3 magic header.
  static Future<bool> isValidSqliteFile(File file) async {
    if (!await file.exists()) return false;
    final length = await file.length();
    if (length < 100) return false;
    final header = await file.openRead(0, 16).first;
    if (header.length < 16) return false;
    for (var i = 0; i < 16; i++) {
      if (header[i] != _sqliteHeader[i]) return false;
    }
    return true;
  }

  /// Lists backup `.sqlite` files newest first.
  static Future<List<File>> listBackups(Directory backupDir) async {
    if (!await backupDir.exists()) return const [];
    final files = <File>[];
    await for (final entity in backupDir.list(followLinks: false)) {
      if (entity is File && entity.path.toLowerCase().endsWith('.sqlite')) {
        files.add(entity);
      }
    }
    files.sort((a, b) => b.path.compareTo(a.path));
    return files;
  }

  /// Restores [targetFile] from [backupFile] after first saving a safety copy
  /// of the current [targetFile] as `.pre_restore`.
  static Future<void> restoreFromBackup({
    required File backupFile,
    required File targetFile,
  }) async {
    if (!await isValidSqliteFile(backupFile)) {
      throw StateError('Selected backup is not a valid SQLite database file.');
    }

    await targetFile.parent.create(recursive: true);

    if (await targetFile.exists()) {
      final stamp = DateTime.now()
          .toUtc()
          .toIso8601String()
          .replaceAll(':', '-')
          .replaceAll('.', '-');
      await targetFile.copy('${targetFile.path}.pre_restore_$stamp');
    }

    // Clear stale WAL/SHM sidecars before replacing target.
    for (final suffix in ['-wal', '-shm']) {
      final targetSidecar = File('${targetFile.path}$suffix');
      if (await targetSidecar.exists()) {
        await targetSidecar.delete();
      }
    }

    await backupFile.copy(targetFile.path);

    // Restore backup sidecars if they exist alongside the backup.
    for (final suffix in ['-wal', '-shm']) {
      final backupSidecar = File('${backupFile.path}$suffix');
      if (await backupSidecar.exists()) {
        await backupSidecar.copy('${targetFile.path}$suffix');
      }
    }
  }
}
