import 'package:material_ui/material_ui.dart';

class ThemeController extends ChangeNotifier {
  ThemeMode _mode = ThemeMode.light;

  ThemeMode get mode => _mode;
  bool get isDark => _mode == ThemeMode.dark;

  void toggle() {
    _mode = isDark ? ThemeMode.light : ThemeMode.dark;
    notifyListeners();
  }
}

@immutable
class VelassoColors extends ThemeExtension<VelassoColors> {
  const VelassoColors({
    required this.canvas,
    required this.surface,
    required this.border,
    required this.ink,
    required this.mutedInk,
    required this.emerald,
    required this.cyan,
    required this.rivalOrange,
    required this.rivalPurple,
    required this.heartCoral,
  });

  final Color canvas;
  final Color surface;
  final Color border;
  final Color ink;
  final Color mutedInk;
  final Color emerald;
  final Color cyan;
  final Color rivalOrange;
  final Color rivalPurple;
  final Color heartCoral;

  static const light = VelassoColors(
    canvas: Color(0xFFF8FAFC),
    surface: Color(0xFFFFFFFF),
    border: Color(0xFFDCE3EC),
    ink: Color(0xFF0F172A),
    mutedInk: Color(0xFF475569),
    emerald: Color(0xFF059669),
    cyan: Color(0xFF0284C7),
    rivalOrange: Color(0xFFEA580C),
    rivalPurple: Color(0xFF9333EA),
    heartCoral: Color(0xFFE11D48),
  );

  static const dark = VelassoColors(
    canvas: Color(0xFF0B0F17),
    surface: Color(0xFF111827),
    border: Color(0xFF243044),
    ink: Color(0xFFF8FAFC),
    mutedInk: Color(0xFF94A3B8),
    emerald: Color(0xFF10B981),
    cyan: Color(0xFF22D3EE),
    rivalOrange: Color(0xFFF97316),
    rivalPurple: Color(0xFFA855F7),
    heartCoral: Color(0xFFFB7185),
  );

  @override
  VelassoColors copyWith({
    Color? canvas,
    Color? surface,
    Color? border,
    Color? ink,
    Color? mutedInk,
    Color? emerald,
    Color? cyan,
    Color? rivalOrange,
    Color? rivalPurple,
    Color? heartCoral,
  }) {
    return VelassoColors(
      canvas: canvas ?? this.canvas,
      surface: surface ?? this.surface,
      border: border ?? this.border,
      ink: ink ?? this.ink,
      mutedInk: mutedInk ?? this.mutedInk,
      emerald: emerald ?? this.emerald,
      cyan: cyan ?? this.cyan,
      rivalOrange: rivalOrange ?? this.rivalOrange,
      rivalPurple: rivalPurple ?? this.rivalPurple,
      heartCoral: heartCoral ?? this.heartCoral,
    );
  }

  @override
  VelassoColors lerp(covariant VelassoColors? other, double t) {
    if (other == null) return this;
    return VelassoColors(
      canvas: Color.lerp(canvas, other.canvas, t)!,
      surface: Color.lerp(surface, other.surface, t)!,
      border: Color.lerp(border, other.border, t)!,
      ink: Color.lerp(ink, other.ink, t)!,
      mutedInk: Color.lerp(mutedInk, other.mutedInk, t)!,
      emerald: Color.lerp(emerald, other.emerald, t)!,
      cyan: Color.lerp(cyan, other.cyan, t)!,
      rivalOrange: Color.lerp(rivalOrange, other.rivalOrange, t)!,
      rivalPurple: Color.lerp(rivalPurple, other.rivalPurple, t)!,
      heartCoral: Color.lerp(heartCoral, other.heartCoral, t)!,
    );
  }
}

class VelassoTheme {
  const VelassoTheme._();

  static ThemeData light() => _build(Brightness.light, VelassoColors.light);
  static ThemeData dark() => _build(Brightness.dark, VelassoColors.dark);

  static const TextStyle tabularMetricStyle = TextStyle(
    fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
    fontWeight: FontWeight.w700,
  );

  static ThemeData _build(Brightness brightness, VelassoColors c) {
    final scheme = ColorScheme.fromSeed(
      seedColor: c.emerald,
      brightness: brightness,
      primary: c.emerald,
      secondary: c.cyan,
      surface: c.surface,
    );

    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: scheme,
      scaffoldBackgroundColor: c.canvas,
      extensions: <ThemeExtension<dynamic>>[c],
      appBarTheme: AppBarTheme(
        toolbarHeight: 56,
        actionsPadding: const EdgeInsets.only(right: 8),
        backgroundColor: c.surface,
        foregroundColor: c.ink,
        elevation: 0,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent,
        shape: Border(bottom: BorderSide(color: c.border)),
      ),
      cardTheme: CardThemeData(
        color: c.surface,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: c.border),
        ),
      ),
      dividerTheme: DividerThemeData(color: c.border, thickness: 1),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: c.emerald,
          foregroundColor: Colors.white,
          minimumSize: const Size(48, 48),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          textStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: c.ink,
          minimumSize: const Size(48, 48),
          side: BorderSide(color: c.border),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: c.canvas,
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: c.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: c.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: c.emerald, width: 1.6),
        ),
      ),
    );
  }
}

extension VelassoThemeBuildContext on BuildContext {
  VelassoColors get velasso =>
      Theme.of(this).extension<VelassoColors>() ?? VelassoColors.light;
}
