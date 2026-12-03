import 'package:material_ui/material_ui.dart';
import 'package:go_router/go_router.dart';
import 'package:velasso/ui/core/velasso_brand.dart';
import 'package:velasso/ui/core/velasso_theme.dart';

class VelassoAppShell extends StatelessWidget {
  const VelassoAppShell({
    super.key,
    required this.navigationShell,
    required this.themeController,
  });

  final StatefulNavigationShell navigationShell;
  final ThemeController themeController;

  void _goBranch(int index) {
    navigationShell.goBranch(
      index,
      initialLocation: index == navigationShell.currentIndex,
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.velasso;

    return LayoutBuilder(
      builder: (context, constraints) {
        final isWide = constraints.maxWidth >= 840;
        if (isWide) {
          return Scaffold(
            body: Row(
              children: <Widget>[
                Container(
                  width: 224,
                  decoration: BoxDecoration(
                    color: c.surface,
                    border: Border(right: BorderSide(color: c.border)),
                  ),
                  child: Column(
                    children: <Widget>[
                      Container(
                        height: 56,
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        decoration: BoxDecoration(
                          border: Border(bottom: BorderSide(color: c.border)),
                        ),
                        child: Row(
                          children: <Widget>[
                            const Expanded(child: VelassoWordmark(compact: true)),
                            ThemeModeToggleButton(controller: themeController),
                          ],
                        ),
                      ),
                      Expanded(
                        child: NavigationRail(
                          extended: true,
                          backgroundColor: c.surface,
                          selectedIndex: navigationShell.currentIndex,
                          onDestinationSelected: _goBranch,
                          indicatorColor: c.emerald.withValues(alpha: 0.14),
                          selectedIconTheme: IconThemeData(color: c.emerald),
                          selectedLabelTextStyle: TextStyle(
                            color: c.ink,
                            fontWeight: FontWeight.w700,
                          ),
                          unselectedLabelTextStyle: TextStyle(color: c.mutedInk),
                          destinations: const <NavigationRailDestination>[
                            NavigationRailDestination(
                              icon: Icon(Icons.map_outlined),
                              selectedIcon: Icon(Icons.map),
                              label: Text('Карта'),
                            ),
                            NavigationRailDestination(
                              icon: Icon(Icons.radio_button_checked),
                              selectedIcon: Icon(Icons.directions_bike),
                              label: Text('Запись GPS'),
                            ),
                            NavigationRailDestination(
                              icon: Icon(Icons.show_chart),
                              selectedIcon: Icon(Icons.analytics),
                              label: Text('Заезды'),
                            ),
                            NavigationRailDestination(
                              icon: Icon(Icons.groups_outlined),
                              selectedIcon: Icon(Icons.groups),
                              label: Text('Профиль'),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(child: navigationShell),
              ],
            ),
          );
        }

        return Scaffold(
          appBar: AppBar(
            toolbarHeight: 50,
            actionsPadding: const EdgeInsets.only(right: 6),
            title: const VelassoWordmark(compact: true),
            actions: <Widget>[
              ThemeModeToggleButton(controller: themeController),
            ],
          ),
          body: navigationShell,
          bottomNavigationBar: NavigationBarTheme(
            data: NavigationBarThemeData(
              height: 60,
              iconTheme: const WidgetStatePropertyAll<IconThemeData>(
                IconThemeData(size: 20),
              ),
              labelTextStyle: WidgetStatePropertyAll<TextStyle>(
                TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: c.ink,
                ),
              ),
            ),
            child: NavigationBar(
              selectedIndex: navigationShell.currentIndex,
              backgroundColor: c.surface,
              indicatorColor: c.emerald.withValues(alpha: 0.16),
              onDestinationSelected: _goBranch,
              destinations: const <NavigationDestination>[
                NavigationDestination(
                  icon: Icon(Icons.map_outlined),
                  selectedIcon: Icon(Icons.map),
                  label: 'Карта',
                ),
                NavigationDestination(
                  icon: Icon(Icons.radio_button_checked),
                  selectedIcon: Icon(Icons.directions_bike),
                  label: 'Запись',
                ),
                NavigationDestination(
                  icon: Icon(Icons.show_chart),
                  selectedIcon: Icon(Icons.analytics),
                  label: 'Заезды',
                ),
                NavigationDestination(
                  icon: Icon(Icons.groups_outlined),
                  selectedIcon: Icon(Icons.groups),
                  label: 'Профиль',
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
