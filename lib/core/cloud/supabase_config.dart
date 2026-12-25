/// Build-time configuration for optional Wisteria Cloud (Supabase) integration.
///
/// Provide values via `--dart-define-from-file=config/supabase.local.json`:
/// ```json
/// {
///   "SUPABASE_URL": "https://<project-ref>.supabase.co",
///   "SUPABASE_PUBLISHABLE_KEY": "sb_publishable_..."
/// }
/// ```
/// Never embed `service_role`, `sb_secret_`, or database passwords in the
/// Flutter application. If configuration is missing or invalid, Wisteria
/// continues running completely offline.
class SupabaseConfig {
  final String url;
  final String publishableKey;
  final bool usedLegacyAnonKey;

  const SupabaseConfig({
    required this.url,
    required this.publishableKey,
    this.usedLegacyAnonKey = false,
  });

  static const String _envUrl = String.fromEnvironment('SUPABASE_URL');
  static const String _envPublishableKey = String.fromEnvironment(
    'SUPABASE_PUBLISHABLE_KEY',
  );
  static const String _envAnonKey = String.fromEnvironment('SUPABASE_ANON_KEY');

  factory SupabaseConfig.fromEnvironment() {
    final usePublishable = _envPublishableKey.trim().isNotEmpty;
    final key = usePublishable
        ? _envPublishableKey.trim()
        : _envAnonKey.trim();
    return SupabaseConfig(
      url: _envUrl.trim(),
      publishableKey: key,
      usedLegacyAnonKey: !usePublishable && key.isNotEmpty,
    );
  }

  /// Returns `null` when valid, or a credential-free user-facing diagnostic
  /// explaining why cloud auth is disabled while offline mode stays available.
  String? get unavailableReason {
    final hasUrl = url.isNotEmpty;
    final hasKey = publishableKey.isNotEmpty;
    if (!hasUrl && !hasKey) {
      return 'Cloud configuration is missing: SUPABASE_URL and SUPABASE_PUBLISHABLE_KEY were not provided at build time. Launch with --dart-define-from-file=config/supabase.local.json. Offline mode remains fully available.';
    }
    if (!hasUrl) {
      return 'Cloud configuration is incomplete: SUPABASE_URL is missing or empty. Offline mode remains fully available.';
    }
    if (!hasKey) {
      return 'Cloud configuration is incomplete: SUPABASE_PUBLISHABLE_KEY (or legacy SUPABASE_ANON_KEY) is missing or empty. Offline mode remains fully available.';
    }
    if (url.contains('your-project-ref') ||
        publishableKey.contains('your-publishable-key') ||
        publishableKey.contains('REPLACE_ME')) {
      return 'Cloud configuration contains placeholder values. Update config/supabase.local.json with real project values. Offline mode remains fully available.';
    }
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.hasScheme || !uri.hasAuthority) {
      return 'SUPABASE_URL is not a valid absolute URL. Offline mode remains fully available.';
    }
    final isLocalHttp =
        uri.scheme == 'http' &&
        (uri.host == 'localhost' || uri.host == '127.0.0.1');
    if (uri.scheme != 'https' && !isLocalHttp) {
      return 'SUPABASE_URL must use HTTPS (only localhost/127.0.0.1 may use HTTP). Offline mode remains fully available.';
    }
    final lowerKey = publishableKey.toLowerCase();
    if (lowerKey.startsWith('sb_secret_') ||
        lowerKey.contains('service_role')) {
      return 'Refused unsafe secret key in client configuration. Use SUPABASE_PUBLISHABLE_KEY only.';
    }
    return null;
  }

  bool get isConfigured => unavailableReason == null;
}
