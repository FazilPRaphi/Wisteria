import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';

import 'secure_kv_store.dart';

enum PinVerifyStatus { success, invalid, lockedOut, notConfigured }

class PinVerificationResult {
  final PinVerifyStatus status;
  final int failedAttempts;
  final DateTime? lockedUntil;
  final String message;

  const PinVerificationResult({
    required this.status,
    required this.failedAttempts,
    this.lockedUntil,
    required this.message,
  });

  bool get isSuccess => status == PinVerifyStatus.success;
}

class PinLockoutState {
  final int failedAttempts;
  final DateTime? lockedUntil;

  const PinLockoutState({
    required this.failedAttempts,
    this.lockedUntil,
  });

  bool isLockedAt(DateTime now) =>
      lockedUntil != null && lockedUntil!.isAfter(now);

  Duration remainingAt(DateTime now) {
    if (lockedUntil == null || !lockedUntil!.isAfter(now)) {
      return Duration.zero;
    }
    return lockedUntil!.difference(now);
  }
}

/// Device-specific, workspace-bound local PIN protection using PBKDF2-HMAC-SHA256
/// with unique CSPRNG salt and persistent failed-attempt throttling.
///
/// NOTE: PIN material is NEVER synced to Supabase and NEVER stored in plaintext.
/// PIN protection restricts application UI access only; it does NOT encrypt
/// the local SQLite database or medical files at rest.
class PinSecurityService {
  static const int _iterations = 120000;
  static const int _saltBytes = 16;
  static const int _hashBits = 256;

  final SecureKvStore _store;
  final DateTime Function() _now;
  final Random _random = Random.secure();

  PinSecurityService({
    SecureKvStore? store,
    DateTime Function()? clock,
  }) : _store = store ?? const FlutterSecureKvStore(),
       _now = clock ?? DateTime.now;

  static String _verifierKey(String workspaceId) =>
      'wisteria.pin.$workspaceId.verifier';
  static String _lockoutKey(String workspaceId) =>
      'wisteria.pin.$workspaceId.lockout';
  static String _settingsKey(String workspaceId) =>
      'wisteria.pin.$workspaceId.settings';

  static bool isValidPinFormat(String pin) =>
      RegExp(r'^\d{4,8}$').hasMatch(pin);

  Future<bool> isPinEnabled(String workspaceId) async {
    final raw = await _store.read(_verifierKey(workspaceId));
    return raw != null && raw.isNotEmpty;
  }

  /// Auto-lock timeout in minutes (`0` = disabled / manual lock only).
  Future<int> getAutoLockMinutes(String workspaceId) async {
    final raw = await _store.read(_settingsKey(workspaceId));
    if (raw == null || raw.isEmpty) return 0;
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final val = decoded['auto_lock_minutes'];
      if (val is int && val >= 0) return val;
    } catch (_) {}
    return 0;
  }

  Future<void> setAutoLockMinutes(String workspaceId, int minutes) async {
    final clamped = minutes < 0 ? 0 : minutes;
    await _store.write(
      _settingsKey(workspaceId),
      jsonEncode({'auto_lock_minutes': clamped}),
    );
  }

  Future<PinLockoutState> getLockoutState(String workspaceId) async {
    final raw = await _store.read(_lockoutKey(workspaceId));
    if (raw == null || raw.isEmpty) {
      return const PinLockoutState(failedAttempts: 0);
    }
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final attempts = (decoded['failed_attempts'] as int?) ?? 0;
      final lockedMs = decoded['locked_until_ms'] as int?;
      return PinLockoutState(
        failedAttempts: attempts,
        lockedUntil: lockedMs == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch(lockedMs, isUtc: true),
      );
    } catch (_) {
      return const PinLockoutState(failedAttempts: 0);
    }
  }

  Future<void> enablePin(String workspaceId, String pin) async {
    if (!isValidPinFormat(pin)) {
      throw const FormatException('PIN must be 4 to 8 digits.');
    }
    final salt = List<int>.generate(_saltBytes, (_) => _random.nextInt(256));
    final derived = await _deriveKey(pin, salt, _iterations);
    final payload = jsonEncode({
      'kdf': 'PBKDF2-HMAC-SHA256',
      'iterations': _iterations,
      'salt': base64Encode(salt),
      'hash': base64Encode(derived),
      'length': pin.length,
    });
    await _store.write(_verifierKey(workspaceId), payload);
    await _clearLockout(workspaceId);
  }

  Future<PinVerificationResult> verifyPin(
    String workspaceId,
    String pin,
  ) async {
    final raw = await _store.read(_verifierKey(workspaceId));
    if (raw == null || raw.isEmpty) {
      return const PinVerificationResult(
        status: PinVerifyStatus.notConfigured,
        failedAttempts: 0,
        message: 'PIN protection is not enabled for this workspace.',
      );
    }

    final now = _now().toUtc();
    final lockout = await getLockoutState(workspaceId);
    if (lockout.isLockedAt(now)) {
      final secs = lockout.remainingAt(now).inSeconds.clamp(1, 36000);
      return PinVerificationResult(
        status: PinVerifyStatus.lockedOut,
        failedAttempts: lockout.failedAttempts,
        lockedUntil: lockout.lockedUntil,
        message: 'Too many failed attempts. Try again in ${_formatWait(secs)}.',
      );
    }

    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final iterations = (decoded['iterations'] as int?) ?? _iterations;
      final salt = base64Decode(decoded['salt'] as String);
      final expectedHash = base64Decode(decoded['hash'] as String);
      final actualHash = await _deriveKey(pin, salt, iterations);

      if (_constantTimeEquals(expectedHash, actualHash)) {
        await _clearLockout(workspaceId);
        return const PinVerificationResult(
          status: PinVerifyStatus.success,
          failedAttempts: 0,
          message: 'Unlocked.',
        );
      }
    } catch (_) {
      // Treat malformed verifier safely as failed verification.
    }

    final nextAttempts = lockout.failedAttempts + 1;
    final cooldown = _cooldownForAttempts(nextAttempts);
    final lockedUntil = cooldown == Duration.zero ? null : now.add(cooldown);

    await _store.write(
      _lockoutKey(workspaceId),
      jsonEncode({
        'failed_attempts': nextAttempts,
        'locked_until_ms': lockedUntil?.millisecondsSinceEpoch,
      }),
    );

    if (lockedUntil != null) {
      final secs = cooldown.inSeconds;
      return PinVerificationResult(
        status: PinVerifyStatus.lockedOut,
        failedAttempts: nextAttempts,
        lockedUntil: lockedUntil,
        message: 'Incorrect PIN. Locked for ${_formatWait(secs)}.',
      );
    }

    final remainingBeforeLock = 5 - nextAttempts;
    return PinVerificationResult(
      status: PinVerifyStatus.invalid,
      failedAttempts: nextAttempts,
      message:
          'Incorrect PIN ($remainingBeforeLock attempt${remainingBeforeLock == 1 ? '' : 's'} left before temporary lockout).',
    );
  }

  Future<PinVerificationResult> changePin({
    required String workspaceId,
    required String currentPin,
    required String newPin,
  }) async {
    if (!isValidPinFormat(newPin)) {
      throw const FormatException('New PIN must be 4 to 8 digits.');
    }
    final check = await verifyPin(workspaceId, currentPin);
    if (!check.isSuccess) return check;
    await enablePin(workspaceId, newPin);
    return check;
  }

  Future<PinVerificationResult> disablePin({
    required String workspaceId,
    required String currentPin,
  }) async {
    final check = await verifyPin(workspaceId, currentPin);
    if (!check.isSuccess) return check;
    await _store.delete(_verifierKey(workspaceId));
    await _clearLockout(workspaceId);
    return check;
  }

  /// Resets the local PIN **only** after the caller has freshly verified the
  /// owning cloud account's email/password via Supabase re-authentication.
  Future<void> resetPinAfterCloudReauth({
    required String workspaceId,
    required bool cloudReauthVerified,
    String? newPin,
  }) async {
    if (!cloudReauthVerified) {
      throw StateError(
        'Cloud account re-authentication is required before resetting the local PIN.',
      );
    }
    if (newPin != null) {
      await enablePin(workspaceId, newPin);
    } else {
      await _store.delete(_verifierKey(workspaceId));
      await _clearLockout(workspaceId);
    }
  }

  Future<void> _clearLockout(String workspaceId) =>
      _store.delete(_lockoutKey(workspaceId));

  Duration _cooldownForAttempts(int attempts) {
    if (attempts < 5) return Duration.zero;
    if (attempts == 5) return const Duration(seconds: 30);
    if (attempts == 6) return const Duration(minutes: 2);
    if (attempts == 7) return const Duration(minutes: 10);
    return const Duration(minutes: 30);
  }

  String _formatWait(int seconds) {
    if (seconds < 60) return '${seconds}s';
    final minutes = (seconds / 60).ceil();
    return '${minutes}m';
  }

  Future<List<int>> _deriveKey(
    String pin,
    List<int> salt,
    int iterations,
  ) async {
    final pbkdf2 = Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: iterations,
      bits: _hashBits,
    );
    final secretKey = await pbkdf2.deriveKeyFromPassword(
      password: pin,
      nonce: salt,
    );
    return secretKey.extractBytes();
  }

  bool _constantTimeEquals(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }
}
