class AppConfig {
  const AppConfig._();

  static const String supabaseUrl = String.fromEnvironment('SUPABASE_URL');
  static const String supabasePublishableKey =
      String.fromEnvironment('SUPABASE_PUBLISHABLE_KEY');

  static bool get isConfigured =>
      supabaseUrl.isNotEmpty && supabasePublishableKey.isNotEmpty;

  static const String lightMapStyleUrl =
      'https://tiles.openfreemap.org/styles/positron';
  static const String darkMapStyleUrl =
      'https://tiles.openfreemap.org/styles/dark';

  // Default city center (Yekaterinburg) before GPS fix
  static const double defaultLat = 56.8389;
  static const double defaultLng = 60.6057;
  static const double defaultZoom = 12.2;
}
