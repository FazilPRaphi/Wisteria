import 'dart:io';

import 'package:path/path.dart' as p;

/// Result of checking free disk space on the volume hosting a workspace.
class DiskSpaceCheckResult {
  final bool hasEnoughSpace;
  final int? freeBytes;
  final int requiredBytes;
  final String? volumeLabel;

  const DiskSpaceCheckResult({
    required this.hasEnoughSpace,
    required this.requiredBytes,
    this.freeBytes,
    this.volumeLabel,
  });

  String formatActionableError() {
    final freeStr = freeBytes == null
        ? 'unknown'
        : '${(freeBytes! / (1024 * 1024)).toStringAsFixed(1)} MB';
    final reqStr = '${(requiredBytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    final vol = volumeLabel == null ? 'target drive' : 'drive $volumeLabel:';
    return 'Insufficient free disk space on $vol ($freeStr available, '
        '$reqStr required including safety buffer). Free up space on this '
        'workstation and resume the operation.';
  }
}

/// Abstraction for querying free space on the destination volume before large
/// binary downloads or workspace restorations.
abstract class DiskSpaceChecker {
  const DiskSpaceChecker();

  Future<int?> getFreeBytes(Directory directory);

  Future<DiskSpaceCheckResult> check({
    required Directory directory,
    required int requiredBytes,
    int safetyMarginBytes = 100 * 1024 * 1024, // 100 MiB default margin
  }) async {
    final totalNeeded = requiredBytes + safetyMarginBytes;
    final free = await getFreeBytes(directory);
    final vol = _extractDriveLetter(directory.path);
    if (free == null) {
      // Unknown free space (e.g. virtual drive or non-Windows test host):
      // do not block falsely, allow OS write errors to surface cleanly.
      return DiskSpaceCheckResult(
        hasEnoughSpace: true,
        requiredBytes: totalNeeded,
        freeBytes: null,
        volumeLabel: vol,
      );
    }
    return DiskSpaceCheckResult(
      hasEnoughSpace: free >= totalNeeded,
      requiredBytes: totalNeeded,
      freeBytes: free,
      volumeLabel: vol,
    );
  }

  static String? _extractDriveLetter(String rawPath) {
    final normalized = p.normalize(rawPath);
    final match = RegExp(r'^([A-Za-z]):').firstMatch(normalized);
    return match?.group(1)?.toUpperCase();
  }
}

/// Production Windows disk-space checker using `Get-PSDrive`.
/// Strictly validates the single ASCII drive letter before invoking PowerShell
/// (zero command-injection surface). Returns `null` on non-Windows hosts or
/// when the volume cannot be queried.
class WindowsDiskSpaceChecker extends DiskSpaceChecker {
  const WindowsDiskSpaceChecker();

  @override
  Future<int?> getFreeBytes(Directory directory) async {
    if (!Platform.isWindows) return null;
    final drive = DiskSpaceChecker._extractDriveLetter(directory.path);
    if (drive == null || !RegExp(r'^[A-Z]$').hasMatch(drive)) return null;
    try {
      final res = await Process.run(
        'powershell.exe',
        [
          '-NoProfile',
          '-NonInteractive',
          '-Command',
          '(Get-PSDrive -Name $drive -ErrorAction Stop).Free',
        ],
      );
      if (res.exitCode != 0) return null;
      final out = res.stdout.toString().trim();
      return int.tryParse(out);
    } catch (_) {
      return null;
    }
  }
}
