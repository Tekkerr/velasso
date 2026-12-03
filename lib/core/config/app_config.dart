class AppConfig {
  const AppConfig._();

  static const String supabaseUrl = String.fromEnvironment('SUPABASE_URL');
  static const String supabasePublishableKey =
      String.fromEnvironment('SUPABASE_PUBLISHABLE_KEY');

  static bool get isConfigured =>
      supabaseUrl.isNotEmpty && supabasePublishableKey.isNotEmpty;

  static const String productionWebUrl = 'https://tekkerr.github.io/velasso/';
  static const String androidAuthRedirectUri = 'velasso://auth-callback';

  static String currentAuthRedirectUri({required bool isWeb}) {
    if (!isWeb) return androidAuthRedirectUri;
    final base = Uri.base;
    if (!base.hasScheme || !(base.scheme == 'http' || base.scheme == 'https')) {
      return productionWebUrl;
    }
    if (base.path.startsWith('/velasso')) {
      return '${base.origin}/velasso/';
    }
    return '${base.origin}/';
  }

  static const String lightMapStyleUrl =
      'https://tiles.openfreemap.org/styles/positron';
  static const String darkMapStyleUrl =
      'https://tiles.openfreemap.org/styles/dark';

  // Default city center (Yekaterinburg) before GPS fix
  static const double defaultLat = 56.8389;
  static const double defaultLng = 60.6057;
  static const double defaultZoom = 12.2;
}
