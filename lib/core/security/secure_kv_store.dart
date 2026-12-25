import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Minimal key/value abstraction over platform secure storage so PIN verifiers,
/// lockout counters, and Supabase session tokens can be tested deterministically
/// without touching Windows Credential Manager during unit tests.
abstract class SecureKvStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
  Future<Map<String, String>> readAll();
}

/// Production Windows/desktop secure storage backed by `flutter_secure_storage`
/// (AES-GCM encrypted local file with key stored in Windows Credential Manager).
class FlutterSecureKvStore implements SecureKvStore {
  final FlutterSecureStorage _storage;

  const FlutterSecureKvStore([
    this._storage = const FlutterSecureStorage(
      wOptions: WindowsOptions(),
    ),
  ]);

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);

  @override
  Future<Map<String, String>> readAll() => _storage.readAll();
}

/// Test-only in-memory implementation of [SecureKvStore].
class InMemorySecureKvStore implements SecureKvStore {
  final Map<String, String> _data = {};

  @override
  Future<String?> read(String key) async => _data[key];

  @override
  Future<void> write(String key, String value) async {
    _data[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    _data.remove(key);
  }

  @override
  Future<Map<String, String>> readAll() async => Map.unmodifiable(_data);
}
