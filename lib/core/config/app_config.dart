enum VelassoMapStyle {
  atlas('Схема (Атлас)', 'Контрастные кварталы'),
  liberty('Улицы и парки (OSM)', 'Детали и тропы как в Maps.me'),
  cyclosm('Велотропы (CyclOSM)', 'Тропинки, грунты и велодорожки'),
  dark('Ночная', 'Для вечерних заездов');

  const VelassoMapStyle(this.label, this.subtitle);
  final String label;
  final String subtitle;
}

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
  static const String libertyMapStyleUrl =
      'https://tiles.openfreemap.org/styles/liberty';
  static const String darkMapStyleUrl =
      'https://tiles.openfreemap.org/styles/dark';

  static const String cyclOsmStyleJson = '''
{
  "version": 8,
  "sources": {
    "cyclosm": {
      "type": "raster",
      "tiles": [
        "https://a.tile-cyclosm.openstreetmap.fr/cyclosm/{z}/{x}/{y}.png",
        "https://b.tile-cyclosm.openstreetmap.fr/cyclosm/{z}/{x}/{y}.png",
        "https://c.tile-cyclosm.openstreetmap.fr/cyclosm/{z}/{x}/{y}.png"
      ],
      "tileSize": 256,
      "maxzoom": 19,
      "attribution": "© OpenStreetMap contributors, CyclOSM"
    }
  },
  "layers": [
    {
      "id": "cyclosm-tiles",
      "type": "raster",
      "source": "cyclosm",
      "minzoom": 0,
      "maxzoom": 20
    }
  ]
}
''';

  // Neutral overview center before GPS fix
  static const double defaultLat = 55.7558;
  static const double defaultLng = 49.1088;
  static const double defaultZoom = 4.2;

  static const int territoryFreshnessDays = 14;
}
