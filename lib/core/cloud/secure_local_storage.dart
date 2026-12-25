import 'package:supabase_flutter/supabase_flutter.dart';

import '../security/secure_kv_store.dart';

/// Windows-safe Supabase session storage backed by [SecureKvStore]
/// (`flutter_secure_storage` / Windows Credential Manager + AES-GCM file)
/// instead of plaintext `SharedPreferences`.
class SecureSupabaseLocalStorage extends LocalStorage {
  static const String defaultSessionKey = 'wisteria.supabase.auth.session';

  final SecureKvStore _store;
  final String persistSessionKey;

  const SecureSupabaseLocalStorage({
    SecureKvStore? store,
    this.persistSessionKey = defaultSessionKey,
  }) : _store = store ?? const FlutterSecureKvStore();

  @override
  Future<void> initialize() async {}

  @override
  Future<bool> hasAccessToken() async {
    final value = await _store.read(persistSessionKey);
    return value != null && value.isNotEmpty;
  }

  @override
  Future<String?> accessToken() => _store.read(persistSessionKey);

  @override
  Future<void> removePersistedSession() => _store.delete(persistSessionKey);

  @override
  Future<void> persistSession(String persistSessionString) =>
      _store.write(persistSessionKey, persistSessionString);
}

/// Secure PKCE async storage backed by [SecureKvStore] so OAuth/PKCE code
/// verifiers never fall back to plaintext `SharedPreferences`.
class SecureGotrueAsyncStorage extends GotrueAsyncStorage {
  static const String _prefix = 'wisteria.supabase.pkce.';

  final SecureKvStore _store;

  const SecureGotrueAsyncStorage([
    this._store = const FlutterSecureKvStore(),
  ]);

  @override
  Future<String?> getItem({required String key}) =>
      _store.read('$_prefix$key');

  @override
  Future<void> setItem({required String key, required String value}) =>
      _store.write('$_prefix$key', value);

  @override
  Future<void> removeItem({required String key}) =>
      _store.delete('$_prefix$key');
}
