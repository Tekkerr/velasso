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
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 18, 12, 14),
                        child: Row(
                          children: <Widget>[
                            const Expanded(child: VelassoWordmark(compact: true)),
                            ThemeModeToggleButton(controller: themeController),
                          ],
                        ),
                      ),
                      const Divider(height: 1),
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
            title: const VelassoWordmark(compact: true),
            actions: <Widget>[
              ThemeModeToggleButton(controller: themeController),
            ],
          ),
          body: navigationShell,
          bottomNavigationBar: NavigationBar(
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
        );
      },
    );
  }
}
