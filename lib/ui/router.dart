import 'package:go_router/go_router.dart';
import 'package:velasso/ui/app_shell.dart';
import 'package:velasso/ui/core/velasso_theme.dart';
import 'package:velasso/ui/features/map/map_screen.dart';
import 'package:velasso/ui/features/map/map_view_model.dart';
import 'package:velasso/ui/features/profile/profile_screen.dart';
import 'package:velasso/ui/features/profile/profile_view_model.dart';
import 'package:velasso/ui/features/record/record_screen.dart';
import 'package:velasso/ui/features/record/record_view_model.dart';
import 'package:velasso/ui/features/rides/rides_screen.dart';
import 'package:velasso/ui/features/rides/rides_view_model.dart';

GoRouter createVelassoRouter({
  required ThemeController themeController,
  required MapViewModel mapViewModel,
  required RecordViewModel recordViewModel,
  required RidesViewModel ridesViewModel,
  required ProfileViewModel profileViewModel,
  bool enableNativeMap = true,
}) {
  return GoRouter(
    initialLocation: '/map',
    errorBuilder: (context, state) => MapScreen(
      viewModel: mapViewModel,
      themeController: themeController,
      enableNativeMap: enableNativeMap,
    ),
    routes: <RouteBase>[
      GoRoute(
        path: '/',
        redirect: (_, state) =>
            (state.uri.queryParameters.containsKey('velasso_token_hash') ||
                    state.uri.queryParameters.containsKey('tg_state'))
                ? '/profile'
                : '/map',
      ),
      StatefulShellRoute.indexedStack(
        builder: (context, state, navigationShell) {
          return VelassoAppShell(
            navigationShell: navigationShell,
            themeController: themeController,
          );
        },
        branches: <StatefulShellBranch>[
          StatefulShellBranch(
            routes: <RouteBase>[
              GoRoute(
                path: '/map',
                builder: (context, state) => MapScreen(
                  viewModel: mapViewModel,
                  themeController: themeController,
                  enableNativeMap: enableNativeMap,
                ),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: <RouteBase>[
              GoRoute(
                path: '/record',
                builder: (context, state) => RecordScreen(
                  viewModel: recordViewModel,
                  onRidePrepared: (prepared) {
                    mapViewModel.setPendingRide(prepared);
                    context.go('/map');
                  },
                ),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: <RouteBase>[
              GoRoute(
                path: '/rides',
                builder: (context, state) => RidesScreen(
                  viewModel: ridesViewModel,
                  onShowRideOnMap: (ride) {
                    mapViewModel.inspectRider(ride.userId, initialRideId: ride.id);
                    context.go('/map');
                  },
                ),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: <RouteBase>[
              GoRoute(
                path: '/profile',
                builder: (context, state) => ProfileScreen(
                  viewModel: profileViewModel,
                  onInspectRider: (userId, {String? rideId}) {
                    mapViewModel.inspectRider(userId, initialRideId: rideId);
                    context.go('/map');
                  },
                ),
              ),
            ],
          ),
        ],
      ),
    ],
  );
}
