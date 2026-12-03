import 'package:material_ui/material_ui.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:velasso/ui/core/velasso_theme.dart';

class VelassoWordmark extends StatelessWidget {
  const VelassoWordmark({super.key, this.compact = false});

  final bool compact;

  @override
  Widget build(BuildContext context) {
    final c = context.velasso;
    final isNarrow = MediaQuery.sizeOf(context).width < 520;
    final iconSize = compact ? (isNarrow ? 22.0 : 28.0) : 34.0;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        SvgPicture.asset(
          'assets/branding/velasso_mark.svg',
          width: iconSize,
          height: iconSize,
        ),
        SizedBox(width: isNarrow && compact ? 8 : 10),
        Text(
          'VELASSO',
          style: TextStyle(
            color: c.ink,
            fontSize: compact ? (isNarrow ? 16 : 18) : 20,
            fontWeight: FontWeight.w900,
            letterSpacing: 1.2,
          ),
        ),
      ],
    );
  }
}

class ThemeModeToggleButton extends StatelessWidget {
  const ThemeModeToggleButton({super.key, required this.controller});

  final ThemeController controller;

  @override
  Widget build(BuildContext context) {
    final isNarrow = MediaQuery.sizeOf(context).width < 520;
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final isDark = controller.isDark;
        return IconButton(
          tooltip: isDark ? 'Включить светлую тему' : 'Включить ночную тему',
          onPressed: controller.toggle,
          icon: Icon(
            isDark ? Icons.wb_sunny_outlined : Icons.nightlight_round,
            size: isNarrow ? 20 : 24,
          ),
        );
      },
    );
  }
}
