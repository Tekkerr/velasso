import 'dart:ui';

import 'package:flutter_web_plugins/url_strategy.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:velasso/data/repositories/velasso_repository.dart';
import 'package:velasso/data/services/supabase_service.dart';
import 'package:velasso/ui/core/velasso_theme.dart';
import 'package:velasso/ui/features/map/map_view_model.dart';
import 'package:velasso/ui/features/profile/profile_view_model.dart';
import 'package:velasso/ui/features/record/record_view_model.dart';
import 'package:velasso/ui/features/rides/rides_view_model.dart';
import 'package:velasso/ui/router.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  usePathUrlStrategy();

  final supabaseService = SupabaseService();
  try {
    await supabaseService.initializeIfConfigured();
    await supabaseService.completePendingRedirectAuthIfAny();
    supabaseService.startAuthDeepLinkListener();
  } catch (e) {
    debugPrint('Supabase init warning: $e');
  }

  final repository = VelassoRepository(supabaseService: supabaseService);
  runApp(VelassoApp(repository: repository));
}

class VelassoApp extends StatefulWidget {
  const VelassoApp({
    super.key,
    required this.repository,
    this.enableNativeMap = true,
  });

  final VelassoRepository repository;
  final bool enableNativeMap;

  @override
  State<VelassoApp> createState() => _VelassoAppState();
}

class _VelassoAppState extends State<VelassoApp> {
  late final ThemeController _themeController;
  late final MapViewModel _mapViewModel;
  late final RecordViewModel _recordViewModel;
  late final RidesViewModel _ridesViewModel;
  late final ProfileViewModel _profileViewModel;
  late final GoRouter _router;
  final GlobalKey<ScaffoldMessengerState> _messengerKey =
      GlobalKey<ScaffoldMessengerState>();

  void _onProfileChanged() {
    final banner = _profileViewModel.consumeOnelapBanner();
    if (banner == null) return;
    _messengerKey.currentState?.showSnackBar(
      SnackBar(
        content: Text(banner),
        duration: const Duration(seconds: 5),
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    _themeController = ThemeController();
    _recordViewModel = RecordViewModel(repository: widget.repository);
    late final MapViewModel mapVm;
    late final RidesViewModel ridesVm;
    _profileViewModel = ProfileViewModel(
      repository: widget.repository,
      onDataMutated: () {
        mapVm.loadTerritories();
        ridesVm.loadRides();
      },
    );
    ridesVm = RidesViewModel(
      repository: widget.repository,
      onRideDeleted: () {
        mapVm.loadTerritories();
        _profileViewModel.loadAll();
      },
    );
    _ridesViewModel = ridesVm;
    mapVm = MapViewModel(
      repository: widget.repository,
      onRideSubmitted: () {
        _ridesViewModel.loadRides();
        _profileViewModel.loadAll();
      },
    );
    _mapViewModel = mapVm;
    _profileViewModel.addListener(_onProfileChanged);
    if (widget.repository.isCloudConfigured && widget.repository.isAuthenticated) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _profileViewModel.initializeAutoSync();
      });
    }
    _router = createVelassoRouter(
      themeController: _themeController,
      mapViewModel: _mapViewModel,
      recordViewModel: _recordViewModel,
      ridesViewModel: _ridesViewModel,
      profileViewModel: _profileViewModel,
      enableNativeMap: widget.enableNativeMap,
    );
  }

  @override
  void dispose() {
    _profileViewModel.removeListener(_onProfileChanged);
    _router.dispose();
    _themeController.dispose();
    _mapViewModel.dispose();
    _recordViewModel.dispose();
    _ridesViewModel.dispose();
    _profileViewModel.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _themeController,
      builder: (context, _) {
        return MaterialApp.router(
          title: 'Velasso',
          scaffoldMessengerKey: _messengerKey,
          debugShowCheckedModeBanner: false,
          scrollBehavior: const MaterialScrollBehavior().copyWith(
            dragDevices: <PointerDeviceKind>{
              PointerDeviceKind.touch,
              PointerDeviceKind.mouse,
              PointerDeviceKind.stylus,
              PointerDeviceKind.trackpad,
            },
          ),
          theme: VelassoTheme.light(),
          darkTheme: VelassoTheme.dark(),
          themeMode: _themeController.mode,
          routerConfig: _router,
        );
      },
    );
  }
}
