import 'dart:convert';

/// Build-time routing guard. Authorization still belongs to the backend.
class BuildTarget {
  const BuildTarget({
    required this.environment,
    required this.url,
    required this.clientKey,
    this.testTallyUrl = '',
  });

  // The previously embedded project is reserved for explicit production use.
  // It is never selected as a fallback.
  static const protectedHost = 'rhyayyhodpsrzmqnlhvi.supabase.co';
  static const _testEndpoint = 'http://127.0.0.1:19000';
  final String environment;
  final String url;
  final String clientKey;
  final String testTallyUrl;

  bool get isProduction => environment == 'production';

  String? get error {
    final uri = Uri.tryParse(url);
    if (uri == null ||
        !uri.hasAuthority ||
        url != '${uri.scheme}://${uri.authority}') {
      return 'Provide a Supabase origin without a path, query or credentials.';
    }
    final allowed = switch (environment) {
      'local' => const {
        'http://localhost:54321',
        'http://127.0.0.1:54321',
        'http://10.0.2.2:54321',
      }.contains(url),
      'staging' =>
        url == 'https://${uri.host}' &&
            uri.host != protectedHost &&
            RegExp(r'^[a-z0-9]{20}\.supabase\.co$').hasMatch(uri.host),
      'production' => url == 'https://$protectedHost',
      _ => false,
    };
    if (!allowed) {
      return 'Check APP_ENV and SUPABASE_URL for this installation.';
    }
    if (!_clientKeyMatches(uri)) {
      return 'Supply a public client key for this environment.';
    }
    if (testTallyUrl.isNotEmpty &&
        (isProduction || testTallyUrl != _testEndpoint)) {
      return 'Invalid test Tally endpoint for this build.';
    }
    return null;
  }

  // Reject accidental server secrets and mismatched legacy project keys.
  // This is a configuration check, not JWT authentication.
  bool _clientKeyMatches(Uri uri) {
    if (RegExp(r'^sb_publishable_[A-Za-z0-9_-]{16,}$').hasMatch(clientKey)) {
      return true;
    }
    final parts = clientKey.split('.');
    if (parts.length != 3 || parts.any((s) => s.isEmpty)) return false;
    try {
      final claims = jsonDecode(
        utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))),
      );
      if (claims is! Map || claims['role'] != 'anon') return false;
      final ref = claims['ref'];
      return environment == 'local'
          ? ref == null || ref == 'local'
          : ref == uri.host.split('.').first;
    } on FormatException {
      return false;
    }
  }

  // Preserve installed production databases and cart keys on upgrade.
  String get _suffix => isProduction && error == null
      ? ''
      : '_${environment}_${Uri.tryParse(url)?.host.replaceAll('.', '_') ?? 'unset'}';
  String get databaseName => 'jay_polymers$_suffix.db';
  String get cartKey => 'active_cart_v1$_suffix';

  bool allowsTally(Uri uri) =>
      error == null &&
      (isProduction ||
          (testTallyUrl.isNotEmpty && uri.toString() == testTallyUrl));
}
