import 'dart:io';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../security/secure_kv_store.dart';
import 'secure_local_storage.dart';
import 'supabase_config.dart';

/// Authenticated cloud user snapshot exposed to app routing and UI.
class CloudSessionUser {
  final String id;
  final String email;
  final bool emailConfirmed;
  final bool isSessionExpired;

  const CloudSessionUser({
    required this.id,
    required this.email,
    this.emailConfirmed = true,
    this.isSessionExpired = false,
  });
}

/// Summary of a cloud workspace returned by `public.list_my_workspaces()`.
class CloudWorkspaceSummary {
  final String workspaceId;
  final String name;
  final String mode;
  final int syncRevision;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  const CloudWorkspaceSummary({
    required this.workspaceId,
    required this.name,
    required this.mode,
    required this.syncRevision,
    this.createdAt,
    this.updatedAt,
  });

  factory CloudWorkspaceSummary.fromMap(Map<String, dynamic> map) {
    return CloudWorkspaceSummary(
      workspaceId: map['workspace_id'] as String,
      name: (map['name'] as String?) ?? 'Cloud Workspace',
      mode: (map['mode'] as String?) ?? 'SINGLE_DOCTOR',
      syncRevision: (map['sync_revision'] as num?)?.toInt() ?? 0,
      createdAt: DateTime.tryParse(map['created_at'] as String? ?? ''),
      updatedAt: DateTime.tryParse(map['updated_at'] as String? ?? ''),
    );
  }
}

enum CloudAuthStatus {
  authenticated,
  emailConfirmationRequired,
  invalidCredentials,
  emailNotConfirmed,
  networkError,
  notConfigured,
  error,
}

class CloudAuthResult {
  final CloudAuthStatus status;
  final CloudSessionUser? user;
  final String message;

  const CloudAuthResult({
    required this.status,
    this.user,
    required this.message,
  });

  bool get isAuthenticated =>
      status == CloudAuthStatus.authenticated && user != null;
}

class CloudWorkspaceCreateResult {
  final bool ok;
  final String status; // 'CREATED' | 'EXISTS' | 'ERROR'
  final String? workspaceId;
  final String? name;
  final String? message;

  const CloudWorkspaceCreateResult({
    required this.ok,
    required this.status,
    this.workspaceId,
    this.name,
    this.message,
  });
}

/// Abstraction over Supabase Auth + authorized tenancy RPCs so startup,
/// onboarding, PIN recovery, and account linking are cleanly testable offline.
abstract class CloudAuthService {
  bool get isConfigured;
  bool get isInitialized;
  String? get unavailableReason;
  CloudSessionUser? get currentUser;

  /// Initializes the cloud client if configured. Never throws on missing
  /// config or offline network conditions.
  Future<void> initialize();

  Future<CloudAuthResult> signInWithPassword({
    required String email,
    required String password,
  });

  Future<CloudAuthResult> signUp({
    required String email,
    required String password,
    String? fullName,
  });

  Future<CloudAuthResult> sendPasswordResetEmail(String email);

  /// Re-authenticates the active cloud account with fresh credentials.
  Future<CloudAuthResult> reauthenticate({
    required String email,
    required String password,
  });

  /// Signs out from the cloud session without deleting any local data.
  Future<void> signOut();

  Future<List<CloudWorkspaceSummary>> listMyWorkspaces();

  Future<CloudWorkspaceCreateResult> createCloudWorkspace({
    required String workspaceId,
    required String name,
    required String deviceId,
    required String deviceName,
    String platform = 'windows',
    String? appVersion,
  });

  Future<bool> registerDevice({
    required String workspaceId,
    required String deviceId,
    required String deviceName,
    String platform = 'windows',
    String? appVersion,
  });
}

/// Production [CloudAuthService] using `supabase_flutter` with Windows secure
/// session storage. Zero Realtime subscriptions and zero automatic clinical
/// synchronization.
class SupabaseCloudAuthService implements CloudAuthService {
  final SupabaseConfig config;
  final SecureKvStore _secureStore;

  bool _initialized = false;
  String? _initError;

  SupabaseCloudAuthService({
    SupabaseConfig? config,
    SecureKvStore? secureStore,
  }) : config = config ?? SupabaseConfig.fromEnvironment(),
       _secureStore = secureStore ?? const FlutterSecureKvStore();

  @override
  bool get isConfigured => config.isConfigured;

  @override
  bool get isInitialized => _initialized;

  @override
  String? get unavailableReason => _initError ?? config.unavailableReason;

  SupabaseClient get _client => Supabase.instance.client;

  @override
  CloudSessionUser? get currentUser {
    if (!_initialized) return null;
    try {
      final session = _client.auth.currentSession;
      final user = _client.auth.currentUser ?? session?.user;
      if (user == null) return null;
      final isExpired = session?.isExpired ?? true;
      return CloudSessionUser(
        id: user.id,
        email: user.email ?? '',
        emailConfirmed: user.emailConfirmedAt != null,
        isSessionExpired: isExpired,
      );
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> initialize() async {
    if (_initialized) return;
    if (!config.isConfigured) {
      _initError = config.unavailableReason;
      return;
    }
    try {
      await Supabase.initialize(
        url: config.url,
        publishableKey: config.usedLegacyAnonKey ? null : config.publishableKey,
        // Intentional fallback for builds that still pass legacy SUPABASE_ANON_KEY.
        // ignore: deprecated_member_use
        anonKey: config.usedLegacyAnonKey ? config.publishableKey : null,
        authOptions: FlutterAuthClientOptions(
          localStorage: SecureSupabaseLocalStorage(store: _secureStore),
          pkceAsyncStorage: SecureGotrueAsyncStorage(_secureStore),
          // Manual cloud operations handle re-auth if offline/expired.
          autoRefreshToken: true,
        ),
        debug: false,
      );
      _initialized = true;
      _initError = null;
    } catch (e) {
      // Never block offline startup or leak credential values in diagnostics.
      _initError =
          'Could not initialize cloud authentication (${e.runtimeType}). Offline mode remains fully available.';
    }
  }

  @override
  Future<CloudAuthResult> signInWithPassword({
    required String email,
    required String password,
  }) async {
    if (!_initialized) {
      return CloudAuthResult(
        status: CloudAuthStatus.notConfigured,
        message: unavailableReason ?? 'Cloud authentication is unavailable.',
      );
    }
    try {
      final response = await _client.auth.signInWithPassword(
        email: email.trim(),
        password: password,
      );
      final user = response.user;
      final session = response.session;
      if (user == null || session == null) {
        return const CloudAuthResult(
          status: CloudAuthStatus.invalidCredentials,
          message: 'Sign-in did not return an active session.',
        );
      }
      return CloudAuthResult(
        status: CloudAuthStatus.authenticated,
        user: CloudSessionUser(
          id: user.id,
          email: user.email ?? email.trim(),
          emailConfirmed: user.emailConfirmedAt != null,
          isSessionExpired: false,
        ),
        message: 'Signed in.',
      );
    } on AuthException catch (e) {
      return _mapAuthException(e);
    } on SocketException {
      return const CloudAuthResult(
        status: CloudAuthStatus.networkError,
        message:
            'No internet connection. Wisteria offline workspaces remain available.',
      );
    } catch (e) {
      return CloudAuthResult(
        status: CloudAuthStatus.error,
        message: _friendlyError(e),
      );
    }
  }

  @override
  Future<CloudAuthResult> signUp({
    required String email,
    required String password,
    String? fullName,
  }) async {
    if (!_initialized) {
      return CloudAuthResult(
        status: CloudAuthStatus.notConfigured,
        message: unavailableReason ?? 'Cloud authentication is unavailable.',
      );
    }
    try {
      final trimmedEmail = email.trim();
      final response = await _client.auth.signUp(
        email: trimmedEmail,
        password: password,
        data: fullName != null && fullName.trim().isNotEmpty
            ? {'full_name': fullName.trim()}
            : null,
      );
      final user = response.user;
      final session = response.session;

      if (user != null && session == null) {
        return CloudAuthResult(
          status: CloudAuthStatus.emailConfirmationRequired,
          user: CloudSessionUser(
            id: user.id,
            email: user.email ?? trimmedEmail,
            emailConfirmed: false,
            isSessionExpired: true,
          ),
          message:
              'Account created. Please check $trimmedEmail to confirm your email address, then sign in.',
        );
      }

      if (user == null || session == null) {
        return const CloudAuthResult(
          status: CloudAuthStatus.error,
          message: 'Registration did not return a user account.',
        );
      }

      return CloudAuthResult(
        status: CloudAuthStatus.authenticated,
        user: CloudSessionUser(
          id: user.id,
          email: user.email ?? trimmedEmail,
          emailConfirmed: user.emailConfirmedAt != null,
          isSessionExpired: false,
        ),
        message: 'Account created and signed in.',
      );
    } on AuthException catch (e) {
      return _mapAuthException(e);
    } on SocketException {
      return const CloudAuthResult(
        status: CloudAuthStatus.networkError,
        message:
            'No internet connection. Please reconnect or choose Start Offline.',
      );
    } catch (e) {
      return CloudAuthResult(
        status: CloudAuthStatus.error,
        message: _friendlyError(e),
      );
    }
  }

  @override
  Future<CloudAuthResult> sendPasswordResetEmail(String email) async {
    if (!_initialized) {
      return CloudAuthResult(
        status: CloudAuthStatus.notConfigured,
        message: unavailableReason ?? 'Cloud authentication is unavailable.',
      );
    }
    try {
      await _client.auth.resetPasswordForEmail(email.trim());
      return const CloudAuthResult(
        status: CloudAuthStatus.authenticated,
        message:
            'If an account exists for that email, a password reset link has been sent.',
      );
    } on AuthException catch (e) {
      return _mapAuthException(e);
    } on SocketException {
      return const CloudAuthResult(
        status: CloudAuthStatus.networkError,
        message: 'No internet connection. Password reset requires internet.',
      );
    } catch (e) {
      return CloudAuthResult(
        status: CloudAuthStatus.error,
        message: _friendlyError(e),
      );
    }
  }

  @override
  Future<CloudAuthResult> reauthenticate({
    required String email,
    required String password,
  }) => signInWithPassword(email: email, password: password);

  @override
  Future<void> signOut() async {
    if (!_initialized) return;
    try {
      await _client.auth.signOut(scope: SignOutScope.local);
    } catch (_) {
      // Ensure local session removal even when offline.
      await SecureSupabaseLocalStorage(
        store: _secureStore,
      ).removePersistedSession();
    }
  }

  @override
  Future<List<CloudWorkspaceSummary>> listMyWorkspaces() async {
    if (!_initialized) {
      throw StateError(
        unavailableReason ?? 'Cloud authentication is not configured.',
      );
    }
    final res = await _client.rpc('list_my_workspaces');
    final rows = (res as List<dynamic>? ?? const []);
    return rows
        .map((e) => CloudWorkspaceSummary.fromMap(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  @override
  Future<CloudWorkspaceCreateResult> createCloudWorkspace({
    required String workspaceId,
    required String name,
    required String deviceId,
    required String deviceName,
    String platform = 'windows',
    String? appVersion,
  }) async {
    if (!_initialized) {
      return CloudWorkspaceCreateResult(
        ok: false,
        status: 'ERROR',
        message: unavailableReason ?? 'Cloud authentication is not configured.',
      );
    }
    try {
      final res = await _client.rpc(
        'create_workspace',
        params: {
          'p_workspace_id': workspaceId,
          'p_name': name,
          'p_device_id': deviceId,
          'p_device_name': deviceName,
          'p_platform': platform,
          'p_app_version': appVersion,
        },
      );
      final map = Map<String, dynamic>.from(res as Map);
      return CloudWorkspaceCreateResult(
        ok: true,
        status: (map['status'] as String?) ?? 'CREATED',
        workspaceId: map['workspace_id'] as String?,
        name: map['name'] as String?,
      );
    } on PostgrestException catch (e) {
      return CloudWorkspaceCreateResult(
        ok: false,
        status: 'ERROR',
        message: e.message,
      );
    } catch (e) {
      return CloudWorkspaceCreateResult(
        ok: false,
        status: 'ERROR',
        message: _friendlyError(e),
      );
    }
  }

  @override
  Future<bool> registerDevice({
    required String workspaceId,
    required String deviceId,
    required String deviceName,
    String platform = 'windows',
    String? appVersion,
  }) async {
    if (!_initialized) return false;
    final res = await _client.rpc(
      'register_workspace_device',
      params: {
        'p_workspace_id': workspaceId,
        'p_device_id': deviceId,
        'p_device_name': deviceName,
        'p_platform': platform,
        'p_app_version': appVersion,
      },
    );
    return res != null;
  }

  CloudAuthResult _mapAuthException(AuthException e) {
    final lower = e.message.toLowerCase();
    final code = (e.code ?? '').toLowerCase();
    if (code == 'email_not_confirmed' || lower.contains('email not confirmed')) {
      return const CloudAuthResult(
        status: CloudAuthStatus.emailNotConfirmed,
        message:
            'Your email address has not been confirmed yet. Check your inbox and verify your email before signing in.',
      );
    }
    if (code == 'invalid_credentials' ||
        lower.contains('invalid login credentials') ||
        lower.contains('invalid credentials')) {
      return const CloudAuthResult(
        status: CloudAuthStatus.invalidCredentials,
        message: 'Incorrect email or password.',
      );
    }
    if (lower.contains('socket') || lower.contains('failed host lookup')) {
      return const CloudAuthResult(
        status: CloudAuthStatus.networkError,
        message:
            'Could not reach Wisteria Cloud. Check your internet connection or use offline mode.',
      );
    }
    return CloudAuthResult(status: CloudAuthStatus.error, message: e.message);
  }

  String _friendlyError(Object e) {
    final msg = e.toString();
    if (msg.contains('SocketException') || msg.contains('Failed host lookup')) {
      return 'Could not reach Wisteria Cloud. Check your internet connection.';
    }
    return msg;
  }
}
