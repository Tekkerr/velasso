import 'dart:async';
import 'dart:math' as math;

import 'package:geolocator/geolocator.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:maplibre/maplibre.dart';
import 'package:velasso/core/config/app_config.dart';
import 'package:velasso/core/utils/formatters.dart';
import 'package:velasso/data/repositories/velasso_repository.dart';
import 'package:velasso/domain/models/loop_capture_result.dart';
import 'package:velasso/domain/models/territory_models.dart';
import 'package:velasso/ui/core/route_mini_map.dart';
import 'package:velasso/ui/core/velasso_theme.dart';
import 'package:velasso/ui/features/map/map_view_model.dart';

class MapScreen extends StatefulWidget {
  const MapScreen({
    super.key,
    required this.viewModel,
    required this.themeController,
    this.enableNativeMap = true,
  });

  final MapViewModel viewModel;
  final ThemeController themeController;
  final bool enableNativeMap;

  @override
  State<MapScreen> createState() => _MapScreenState();
}

class _MapScreenState extends State<MapScreen> with WidgetsBindingObserver {
  MapController? _mapController;
  Timer? _cameraDebounce;
  CameraPosition? _savedCamera;
  bool _isAppPaused = false;
  bool _hasUserLocation = false;
  bool _isClubsPanelOpen = true;
  String? _lastFocusedShowcaseKey;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.viewModel.addListener(_onViewModelChanged);
    widget.viewModel.loadTerritories();
  }

  @override
  void dispose() {
    _cameraDebounce?.cancel();
    widget.viewModel.removeListener(_onViewModelChanged);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _onViewModelChanged() {
    final showcase = widget.viewModel.inspectedRider;
    if (showcase == null) {
      _lastFocusedShowcaseKey = null;
      return;
    }
    final key = '${showcase.userId}:${widget.viewModel.selectedShowcaseRideId ?? "all"}';
    if (key != _lastFocusedShowcaseKey && _mapController != null) {
      _lastFocusedShowcaseKey = key;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _focusInspectedRider();
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final paused = state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden;
    if (paused != _isAppPaused && mounted) {
      setState(() => _isAppPaused = paused);
    }
  }

  void _onCameraMoveEnd() {
    _savedCamera = _mapController?.getCamera();
    _cameraDebounce?.cancel();
    _cameraDebounce = Timer(const Duration(milliseconds: 400), () {
      final bounds = _mapController?.getVisibleBounds();
      if (bounds == null) return;
      widget.viewModel.loadTerritories(
        minLng: bounds.west,
        minLat: bounds.south,
        maxLng: bounds.east,
        maxLat: bounds.north,
      );
    });
  }

  List<Layer> _buildMapLayers(VelassoColors c) {
    final layers = <Layer>[];
    final showcase = widget.viewModel.inspectedRider;

    if (showcase != null) {
      final selectedRideId = widget.viewModel.selectedShowcaseRideId;
      final selectedRide = selectedRideId != null
          ? showcase.rides.where((r) => r.id == selectedRideId).firstOrNull
          : null;

      final displayPolys = (selectedRide != null && selectedRide.polygons.isNotEmpty)
          ? selectedRide.polygons
          : showcase.fullPolygons;

      if (displayPolys.isNotEmpty) {
        final polyFeatures = displayPolys
            .where((rings) => rings.isNotEmpty)
            .map(
              (polyRings) => Feature<Polygon>(
                geometry: Polygon.from(
                  polyRings
                      .map(
                        (ring) => ring
                            .map((p) => Geographic(lon: p.lng, lat: p.lat))
                            .toList(growable: false),
                      )
                      .toList(growable: false),
                ),
              ),
            )
            .toList(growable: false);
        if (polyFeatures.isNotEmpty) {
          final riderColor = _parseHexColor(showcase.colorHex, fallback: c.emerald);
          layers.add(
            PolygonLayer(
              id: 'showcase-territory',
              polygons: polyFeatures,
              color: Literal(riderColor.withValues(alpha: 0.30)),
              outlineColor: Literal(riderColor),
            ),
          );
        }
      }

      final secondaryLines = <Feature<LineString>>[];
      final primaryLines = <Feature<LineString>>[];

      for (final ride in showcase.rides) {
        if (ride.routePoints.length < 2) continue;
        final feature = Feature<LineString>(
          geometry: LineString.from(
            ride.routePoints
                .map((p) => Geographic(lon: p.lng, lat: p.lat))
                .toList(growable: false),
          ),
        );
        if (selectedRideId == null || ride.id == selectedRideId) {
          primaryLines.add(feature);
        } else {
          secondaryLines.add(feature);
        }
      }

      if (secondaryLines.isNotEmpty) {
        layers.add(
          PolylineLayer(
            id: 'showcase-routes-secondary',
            polylines: secondaryLines,
            color: Literal(c.cyan.withValues(alpha: 0.32)),
            width: const Literal(2.5),
          ),
        );
      }
      if (primaryLines.isNotEmpty) {
        layers.add(
          PolylineLayer(
            id: 'showcase-routes-primary',
            polylines: primaryLines,
            color: Literal(c.cyan),
            width: Literal(selectedRideId != null ? 4.5 : 3.2),
          ),
        );
      }
      return layers;
    }

    final territories = widget.viewModel.territories;
    final selectedTerritory = widget.viewModel.selectedTerritory;
    final byId = <String, TerritoryFeature>{};
    final territoryFeatures = <Feature<Polygon>>[];

    for (final t in territories) {
      byId[t.id] = t;
      final style = computeTerritoryVisualStyle(
        baseColorHex: t.colorHex,
        ageDays: t.ageDays,
      );
      final isSelected = selectedTerritory != null && selectedTerritory.id == t.id;
      final effectiveOpacity = selectedTerritory == null
          ? style.opacity
          : (isSelected ? 0.52 : style.opacity * 0.50);
      for (final polyRings in t.polygons) {
        if (polyRings.isEmpty) continue;
        territoryFeatures.add(
          Feature<Polygon>(
            geometry: Polygon.from(
              polyRings
                  .map(
                    (ring) => ring
                        .map((p) => Geographic(lon: p.lng, lat: p.lat))
                        .toList(growable: false),
                  )
                  .toList(growable: false),
            ),
            properties: <String, Object?>{
              'territoryId': t.id,
              'color': style.colorHex,
              'opacity': effectiveOpacity,
            },
          ),
        );
      }
    }

    if (territoryFeatures.isNotEmpty) {
      layers.add(
        PolygonLayer(
          id: 'velasso-territories',
          polygons: territoryFeatures,
          color: Expression.get('color')
              .convertToColor(<Expression<Object?>>[Expression.literal(c.emerald)]),
          opacity: Expression.get('opacity')
              .asNumber(<Expression<Object?>>[const Literal(0.34)]),
          outlineColor: Expression.get('color')
              .convertToColor(<Expression<Object?>>[Expression.literal(c.emerald)]),
          onClick: (event) {
            final id = event.feature.properties['territoryId'] as String?;
            final selected = id != null ? byId[id] : null;
            if (selected != null) {
              widget.viewModel.selectTerritory(selected);
            }
          },
        ),
      );
    }

    if (selectedTerritory != null && selectedTerritory.polygons.isNotEmpty) {
      final outlineFeatures = <Feature<LineString>>[];
      for (final polyRings in selectedTerritory.polygons) {
        for (final ring in polyRings) {
          if (ring.length < 2) continue;
          final coords = ring
              .map((p) => Geographic(lon: p.lng, lat: p.lat))
              .toList(growable: true);
          if (coords.first != coords.last) {
            coords.add(coords.first);
          }
          outlineFeatures.add(
            Feature<LineString>(geometry: LineString.from(coords)),
          );
        }
      }
      if (outlineFeatures.isNotEmpty) {
        final highlightColor = _parseHexColor(
          selectedTerritory.colorHex,
          fallback: c.cyan,
        );
        layers.add(
          PolylineLayer(
            id: 'selected-territory-halo',
            polylines: outlineFeatures,
            color: Literal(Colors.white.withValues(alpha: 0.92)),
            width: const Literal(6),
          ),
        );
        layers.add(
          PolylineLayer(
            id: 'selected-territory-outline',
            polylines: outlineFeatures,
            color: Literal(highlightColor),
            width: const Literal(3),
          ),
        );
      }
    }

    if (widget.viewModel.showReclaimOverlay &&
        widget.viewModel.reclaimTargets.isNotEmpty) {
      final reclaimFill = <Feature<Polygon>>[];
      final reclaimLines = <Feature<LineString>>[];
      final activeTarget = widget.viewModel.selectedReclaimTarget;

      for (final target in widget.viewModel.reclaimTargets) {
        final isFocused = activeTarget != null &&
            activeTarget.rivalUserId == target.rivalUserId &&
            activeTarget.lostAreaM2 == target.lostAreaM2;
        for (final polyRings in target.polygons) {
          if (polyRings.isEmpty) continue;
          final geoRings = polyRings
              .map(
                (ring) => ring
                    .map((p) => Geographic(lon: p.lng, lat: p.lat))
                    .toList(growable: false),
              )
              .toList(growable: false);
          reclaimFill.add(Feature<Polygon>(geometry: Polygon.from(geoRings)));

          if (isFocused) {
            for (final ring in polyRings) {
              if (ring.length < 2) continue;
              final coords = ring
                  .map((p) => Geographic(lon: p.lng, lat: p.lat))
                  .toList(growable: true);
              if (coords.first != coords.last) {
                coords.add(coords.first);
              }
              reclaimLines.add(
                Feature<LineString>(geometry: LineString.from(coords)),
              );
            }
          }
        }
      }

      if (reclaimFill.isNotEmpty) {
        layers.add(
          PolygonLayer(
            id: 'reclaim-targets-fill',
            polygons: reclaimFill,
            color: Literal(c.rivalOrange.withValues(alpha: 0.38)),
            outlineColor: Literal(c.rivalOrange),
          ),
        );
      }
      if (reclaimLines.isNotEmpty) {
        layers.add(
          PolylineLayer(
            id: 'reclaim-target-halo',
            polylines: reclaimLines,
            color: Literal(Colors.white.withValues(alpha: 0.92)),
            width: const Literal(5),
          ),
        );
        layers.add(
          PolylineLayer(
            id: 'reclaim-target-outline',
            polylines: reclaimLines,
            color: Literal(c.rivalOrange),
            width: const Literal(3),
            dashArray: const Literal<List<num>>(<num>[2, 2]),
          ),
        );
      }
    }

    final pending = widget.viewModel.pendingImport;
    if (pending != null) {
      final canClaim = widget.viewModel.canRideClaimTerritory(pending.ride);
      if (pending.loopResult case final LoopCaptured captured when canClaim) {
        final previewPolys = captured.polygons
            .map(
              (ring) => Feature<Polygon>(
                geometry: Polygon.from(<List<Geographic>>[
                  ring
                      .map((p) => Geographic(lon: p.lng, lat: p.lat))
                      .toList(growable: false),
                ]),
              ),
            )
            .toList(growable: false);
        layers.add(
          PolygonLayer(
            id: 'pending-loop-fill',
            polygons: previewPolys,
            color: Literal(c.emerald.withValues(alpha: 0.36)),
            outlineColor: Literal(c.emerald),
          ),
        );
        if (captured.closingChord case final chord?) {
          layers.add(
            PolylineLayer(
              id: 'pending-closing-chord',
              polylines: <Feature<LineString>>[
                Feature<LineString>(
                  geometry: LineString.from(<Geographic>[
                    Geographic(lon: chord.$1.lng, lat: chord.$1.lat),
                    Geographic(lon: chord.$2.lng, lat: chord.$2.lat),
                  ]),
                ),
              ],
              color: Literal(c.emerald),
              width: const Literal(3),
              dashArray: const Literal<List<num>>(<num>[2, 2]),
            ),
          );
        }
      }

      final routeCoords = pending.ride.points
          .map((p) => Geographic(lon: p.lng, lat: p.lat))
          .toList(growable: false);
      if (routeCoords.length >= 2) {
        layers.add(
          PolylineLayer(
            id: 'pending-route-line',
            polylines: <Feature<LineString>>[
              Feature<LineString>(geometry: LineString.from(routeCoords)),
            ],
            color: Literal(c.cyan),
            width: const Literal(4),
          ),
        );
      }
    }

    return layers;
  }

  void _focusPendingRide() {
    final pending = widget.viewModel.pendingImport;
    if (pending == null || pending.ride.points.isEmpty) return;

    final pts = pending.ride.points
        .map((p) => Geographic(lon: p.lng, lat: p.lat))
        .toList(growable: false);
    _focusOnPoints(pts, maxZoom: 15.2);
  }

  void _focusSelectedTerritory() {
    final selected = widget.viewModel.selectedTerritory;
    if (selected == null) return;
    final pts = <Geographic>[];
    for (final poly in selected.polygons) {
      for (final ring in poly) {
        for (final p in ring) {
          pts.add(Geographic(lon: p.lng, lat: p.lat));
        }
      }
    }
    _focusOnPoints(pts, maxZoom: 14.5);
  }

  void _focusReclaimTarget(ReclaimTarget? target) {
    if (target == null) return;
    final pts = <Geographic>[
      for (final poly in target.polygons)
        for (final ring in poly)
          for (final p in ring) Geographic(lon: p.lng, lat: p.lat),
    ];
    if (pts.isNotEmpty) {
      _focusOnPoints(pts, maxZoom: 15.0);
    }
  }

  void _focusClub(ClubMapOverview club) {
    widget.viewModel.selectClub(club);
    final bbox = club.bbox;
    if (bbox != null && bbox.length == 4) {
      _focusOnPoints(
        <Geographic>[
          Geographic(lon: bbox[0], lat: bbox[1]),
          Geographic(lon: bbox[2], lat: bbox[3]),
        ],
        maxZoom: 13.8,
      );
      return;
    }
    final terr =
        widget.viewModel.territories.where((t) => t.id == club.id).firstOrNull;
    if (terr != null) {
      final pts = <Geographic>[
        for (final poly in terr.polygons)
          for (final ring in poly)
            for (final p in ring) Geographic(lon: p.lng, lat: p.lat),
      ];
      _focusOnPoints(pts, maxZoom: 13.8);
    }
  }

  void _openClubsMobileSheet(MapViewModel vm) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheetCtx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.62,
        minChildSize: 0.38,
        maxChildSize: 0.88,
        builder: (_, scrollCtrl) => _ClubsListSheetBody(
          clubs: vm.clubs,
          selectedClubId: vm.selectedClub?.id,
          scrollController: scrollCtrl,
          onSelectClub: (club) {
            Navigator.of(sheetCtx).pop();
            _focusClub(club);
          },
        ),
      ),
    );
  }

  void _focusInspectedRider() {
    final showcase = widget.viewModel.inspectedRider;
    if (showcase == null) return;

    final selectedId = widget.viewModel.selectedShowcaseRideId;
    final pts = <Geographic>[];

    if (selectedId != null) {
      final ride = showcase.rides.where((r) => r.id == selectedId).firstOrNull;
      if (ride != null) {
        for (final p in ride.routePoints) {
          pts.add(Geographic(lon: p.lng, lat: p.lat));
        }
        for (final poly in ride.polygons) {
          for (final ring in poly) {
            for (final p in ring) {
              pts.add(Geographic(lon: p.lng, lat: p.lat));
            }
          }
        }
      }
    }
    if (pts.isEmpty) {
      for (final ride in showcase.rides) {
        for (final p in ride.routePoints) {
          pts.add(Geographic(lon: p.lng, lat: p.lat));
        }
      }
    }
    if (pts.isEmpty) {
      for (final poly in showcase.fullPolygons) {
        for (final ring in poly) {
          for (final p in ring) {
            pts.add(Geographic(lon: p.lng, lat: p.lat));
          }
        }
      }
    }
    _focusOnPoints(pts, maxZoom: 14.5);
  }

  void _focusOnPoints(List<Geographic> pts, {double maxZoom = 14.8}) {
    final ctrl = _mapController;
    if (ctrl == null || pts.isEmpty || !mounted) return;

    var minLat = pts.first.lat;
    var maxLat = minLat;
    var minLng = pts.first.lon;
    var maxLng = minLng;
    for (final p in pts.skip(1)) {
      if (p.lat < minLat) minLat = p.lat;
      if (p.lat > maxLat) maxLat = p.lat;
      if (p.lon < minLng) minLng = p.lon;
      if (p.lon > maxLng) maxLng = p.lon;
    }

    final renderSize = context.size ?? MediaQuery.sizeOf(context);
    const topPad = 88.0;
    const bottomPad = 230.0;
    const sidePad = 44.0;

    final availW = math.max(120.0, renderSize.width - sidePad * 2);
    final availH = math.max(120.0, renderSize.height - topPad - bottomPad);

    final lngSpan = math.max((maxLng - minLng).abs(), 0.0025);
    final latSpan = math.max((maxLat - minLat).abs(), 0.0020);
    final midLat = (minLat + maxLat) / 2.0;
    final cosLat = math.cos(midLat * math.pi / 180.0).clamp(0.1, 1.0);

    final zoomX = math.log(availW * 360.0 / (512.0 * lngSpan)) / math.ln2;
    final zoomY = math.log(availH * 360.0 * cosLat / (512.0 * latSpan)) / math.ln2;
    final zoom = (math.min(zoomX, zoomY) - 0.20).clamp(3.0, maxZoom);

    final degLatPerPx = (360.0 * cosLat) / (512.0 * math.pow(2.0, zoom));
    final shiftedLat =
        (midLat - ((bottomPad - topPad) / 2.0) * degLatPerPx).clamp(-85.0, 85.0);
    final targetCenter = Geographic(lon: (minLng + maxLng) / 2.0, lat: shiftedLat);

    _savedCamera = CameraPosition(
      center: targetCenter,
      zoom: zoom,
      bearing: 0,
      pitch: 0,
    );
    ctrl.moveCamera(
      CameraUpdate.position(
        center: targetCenter,
        zoom: zoom,
        bearing: 0,
        pitch: 0,
      ),
    );
  }

  Color _parseHexColor(String hex, {required Color fallback}) {
    final clean = hex.replaceFirst('#', '');
    final parsed = clean.length == 6 ? int.tryParse(clean, radix: 16) : null;
    if (parsed == null) return fallback;
    return Color(0xFF000000 | parsed);
  }

  Future<void> _trySilentAutoLocate() async {
    if (_savedCamera != null) return;
    try {
      final perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.whileInUse ||
          perm == LocationPermission.always) {
        await _centerOnCurrentPosition(zoom: 12.6);
      }
    } catch (_) {}
  }

  Future<void> _locateUser() async {
    try {
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) {
        perm = await Geolocator.requestPermission();
      }
      if (perm == LocationPermission.denied ||
          perm == LocationPermission.deniedForever) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Разрешите доступ к геолокации в браузере или настройках телефона.',
            ),
          ),
        );
        return;
      }
      await _centerOnCurrentPosition(zoom: 13.0);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Не удалось определить местоположение.')),
      );
    }
  }

  Future<void> _centerOnCurrentPosition({required double zoom}) async {
    final pos = await Geolocator.getCurrentPosition(
      locationSettings: const LocationSettings(
        accuracy: LocationAccuracy.medium,
        timeLimit: Duration(seconds: 8),
      ),
    );
    if (!mounted) return;
    setState(() => _hasUserLocation = true);
    await _mapController?.animateCamera(
      CameraUpdate.position(
        center: Geographic(lon: pos.longitude, lat: pos.latitude),
        zoom: zoom,
      ),
    );
    await widget.viewModel.loadTerritories(
      minLng: pos.longitude - 0.15,
      minLat: pos.latitude - 0.12,
      maxLng: pos.longitude + 0.15,
      maxLat: pos.latitude + 0.12,
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.velasso;
    final isNarrow = MediaQuery.sizeOf(context).width < 520;

    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[
        widget.viewModel,
        widget.themeController,
      ]),
      builder: (context, _) {
        final vm = widget.viewModel;
        final isDark = widget.themeController.isDark;
        final activeStyle = vm.effectiveMapStyle(isDarkTheme: isDark);
        final mapStyle = switch (activeStyle) {
          VelassoMapStyle.cyclosm =>
            const MapStyle.json(AppConfig.cyclOsmStyleJson),
          VelassoMapStyle.liberty =>
            const MapStyle.url(AppConfig.libertyMapStyleUrl),
          VelassoMapStyle.dark => const MapStyle.url(AppConfig.darkMapStyleUrl),
          VelassoMapStyle.atlas =>
            const MapStyle.url(AppConfig.lightMapStyleUrl),
        };

        return Stack(
          children: <Widget>[
            Positioned.fill(
              child: widget.enableNativeMap
                  ? MapLibreMap(
                      key: ValueKey<VelassoMapStyle>(activeStyle),
                      paused: _isAppPaused,
                      options: MapOptions(
                        style: mapStyle,
                        initCamera: _savedCamera?.toCameraUpdate() ??
                            const CameraUpdate.position(
                              center: Geographic(
                                lon: AppConfig.defaultLng,
                                lat: AppConfig.defaultLat,
                              ),
                              zoom: AppConfig.defaultZoom,
                            ),
                        maxPitch: 45,
                      ),
                      onMapCreated: (controller) {
                        _mapController = controller;
                        if (widget.viewModel.inspectedRider != null) {
                          _onViewModelChanged();
                        } else {
                          _trySilentAutoLocate();
                        }
                      },
                      onCameraMoveEnd: (_) => _onCameraMoveEnd(),
                      layers: _buildMapLayers(c),
                      children: <Widget>[
                        MapScalebar(
                          alignment: Alignment.topLeft,
                          padding: EdgeInsets.only(
                            top: vm.isCloudConfigured
                                ? (isNarrow ? 114 : 76)
                                : (isNarrow ? 172 : 136),
                            left: isNarrow ? 12 : 16,
                          ),
                          backgroundColor: c.surface.withValues(alpha: 0.90),
                          lineColor: c.ink,
                          textStyle: TextStyle(
                            color: c.ink,
                            fontSize: isNarrow ? 11 : 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        MapCompass(
                          alignment: Alignment.topRight,
                          padding: EdgeInsets.only(
                            top: isNarrow ? 68 : 76,
                            right: isNarrow ? 12 : 16,
                          ),
                          radius: isNarrow ? 16 : 20,
                          backgroundColor: c.surface.withValues(alpha: 0.94),
                          borderColor: c.border,
                          needleColor: c.heartCoral,
                        ),
                        MapControlButtons(
                          alignment: Alignment.centerRight,
                          padding: EdgeInsets.only(right: isNarrow ? 12 : 16),
                          backgroundColor: c.surface,
                          iconColor: c.ink,
                          tracking: _hasUserLocation
                              ? UserLocationTracking.position
                              : UserLocationTracking.none,
                          onTrackingPressed: _locateUser,
                        ),
                      ],
                    )
                  : Container(
                      color: c.canvas,
                      alignment: Alignment.center,
                      child: Text(
                        'Карта Velasso (${isDark ? "Ночь" : "День"})',
                        style: TextStyle(color: c.mutedInk),
                      ),
                    ),
            ),

            // Top floating HUD: layer toggle + stats + map mode + refresh
            Positioned(
              top: isNarrow ? 10 : 16,
              left: isNarrow ? 12 : 16,
              right: isNarrow ? 12 : 16,
              child: SafeArea(
                bottom: false,
                child: Wrap(
                  spacing: isNarrow ? 6 : 10,
                  runSpacing: isNarrow ? 6 : 10,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        _LayerSwitchPill(
                          mode: vm.layerMode,
                          isCompact: isNarrow,
                          onChanged: vm.setLayerMode,
                        ),
                        if (vm.layerMode == MapLayerMode.clubs) ...<Widget>[
                          SizedBox(width: isNarrow ? 6 : 8),
                          OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              backgroundColor: c.surface,
                              visualDensity: VisualDensity.compact,
                              padding: EdgeInsets.symmetric(
                                horizontal: isNarrow ? 10 : 12,
                                vertical: isNarrow ? 8 : 10,
                              ),
                            ),
                            onPressed: () {
                              if (MediaQuery.sizeOf(context).width >= 760) {
                                setState(() => _isClubsPanelOpen = !_isClubsPanelOpen);
                              } else {
                                _openClubsMobileSheet(vm);
                              }
                            },
                            icon: Icon(
                              Icons.shield_outlined,
                              size: 16,
                              color: c.emerald,
                            ),
                            label: Text(
                              'Кланы (${vm.clubs.length})',
                              style: TextStyle(
                                fontSize: isNarrow ? 12 : 13,
                                fontWeight: FontWeight.w600,
                                color: c.ink,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (vm.viewportAreaKing != null && !vm.isLoading)
                      _KingOfAreaPill(
                        king: vm.viewportAreaKing!,
                        isClubMode: vm.layerMode == MapLayerMode.clubs,
                        isCompact: isNarrow,
                        onTap: () {
                          final terr =
                              vm.findTerritoryById(vm.viewportAreaKing!.id);
                          if (terr != null) {
                            vm.selectTerritory(terr);
                            _focusSelectedTerritory();
                          }
                        },
                      ),
                    if (vm.isAuthenticated && vm.reclaimTargets.isNotEmpty)
                      _ReclaimTogglePill(
                        count: vm.reclaimTargets.length,
                        isActive: vm.showReclaimOverlay,
                        isCompact: isNarrow,
                        onTap: () {
                          vm.toggleReclaimOverlay();
                          if (vm.showReclaimOverlay) {
                            _focusReclaimTarget(vm.selectedReclaimTarget);
                          }
                        },
                      ),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        _HudInfoBadge(
                          icon: Icons.layers_outlined,
                          isCompact: isNarrow,
                          label: vm.isLoading
                              ? 'Обновление...'
                              : '${vm.territories.length} зон · ${formatArea(vm.visibleAreaM2)}',
                        ),
                        SizedBox(width: isNarrow ? 6 : 8),
                        _MapStyleMenuButton(
                          activeStyle: activeStyle,
                          isCompact: isNarrow,
                          onSelected: (style) {
                            _savedCamera = _mapController?.getCamera();
                            vm.setMapStyle(style);
                          },
                        ),
                        SizedBox(width: isNarrow ? 6 : 8),
                        Material(
                          color: c.surface,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                            side: BorderSide(color: c.border),
                          ),
                          child: IconButton(
                            tooltip: 'Обновить карту',
                            padding: EdgeInsets.all(isNarrow ? 6 : 8),
                            constraints: isNarrow
                                ? const BoxConstraints.tightFor(width: 38, height: 38)
                                : const BoxConstraints.tightFor(width: 44, height: 44),
                            onPressed: vm.loadTerritories,
                            icon: Icon(Icons.refresh, size: isNarrow ? 18 : 22),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),

            // Cloud config banner if keys were not passed
            if (!vm.isCloudConfigured)
              Positioned(
                top: 76,
                left: 16,
                right: 16,
                child: SafeArea(
                  child: Card(
                    color: c.surface,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      child: Text(
                        'Демо-режим без облака: передайте SUPABASE_URL и SUPABASE_PUBLISHABLE_KEY через scripts/run_web.ps1 для синхронизации с базой.',
                        style: TextStyle(fontSize: 13, color: c.mutedInk),
                      ),
                    ),
                  ),
                ),
              ),

            // Desktop slide-out Clans list panel on the left when Сообщества layer is active
            if (vm.layerMode == MapLayerMode.clubs &&
                _isClubsPanelOpen &&
                MediaQuery.sizeOf(context).width >= 760 &&
                vm.inspectedRider == null &&
                vm.pendingImport == null)
              Positioned(
                top: vm.isCloudConfigured ? 76 : 136,
                left: 16,
                width: 288,
                bottom: 92,
                child: Align(
                  alignment: Alignment.topLeft,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 440),
                    child: _ClubsSidebarCard(
                      clubs: vm.clubs,
                      selectedClubId: vm.selectedClub?.id,
                      onSelectClub: _focusClub,
                      onClose: () => setState(() => _isClubsPanelOpen = false),
                    ),
                  ),
                ),
              ),

            // Bottom action bar & preview sheet
            Positioned(
              left: 16,
              right: 16,
              bottom: 16,
              child: SafeArea(
                top: false,
                child: Align(
                  alignment: Alignment.bottomCenter,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 560),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        if (vm.errorMessage != null)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: Card(
                              child: Padding(
                                padding: const EdgeInsets.all(12),
                                child: Text(
                                  vm.errorMessage!,
                                  style: TextStyle(color: c.heartCoral, fontSize: 13),
                                ),
                              ),
                            ),
                          ),
                        if (vm.lastSubmission != null)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: _SubmissionBanner(
                              result: vm.lastSubmission!,
                              onOpenRides: () => context.go('/rides'),
                              onDismiss: vm.clearPendingImport,
                            ),
                          ),
                        if (vm.layerMode == MapLayerMode.clubs &&
                            vm.selectedClub != null &&
                            vm.pendingImport == null &&
                            vm.inspectedRider == null)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: _SelectedClubCard(
                              club: vm.selectedClub!,
                              onFocus: () => _focusClub(vm.selectedClub!),
                              onInspectMember: (member) {
                                if (member.isPublicProfile ||
                                    member.id == vm.currentUserId ||
                                    vm.isCurrentUserAdmin) {
                                  vm.inspectRider(member.id);
                                }
                              },
                              onClose: () => vm.selectClub(null),
                            ),
                          )
                        else if (vm.selectedReclaimTarget != null &&
                            vm.pendingImport == null &&
                            vm.inspectedRider == null)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: _ReclaimTargetCard(
                              target: vm.selectedReclaimTarget!,
                              totalTargets: vm.reclaimTargets.length,
                              totalLostAreaM2: vm.totalReclaimableAreaM2,
                              onFocus: () =>
                                  _focusReclaimTarget(vm.selectedReclaimTarget),
                              onNext: () {
                                vm.nextReclaimTarget();
                                _focusReclaimTarget(vm.selectedReclaimTarget);
                              },
                              onClose: vm.closeReclaimOverlay,
                            ),
                          )
                        else if (vm.selectedTerritory != null &&
                            vm.pendingImport == null &&
                            vm.inspectedRider == null)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: _SelectedTerritoryCard(
                              feature: vm.selectedTerritory!,
                              canInspectRoutes:
                                  vm.canInspectFeatureRoutes(vm.selectedTerritory!),
                              isPrivacyLocked: vm.layerMode == MapLayerMode.players &&
                                  !vm.canInspectFeatureRoutes(vm.selectedTerritory!),
                              onFocus: _focusSelectedTerritory,
                              onInspectRoutes: () =>
                                  vm.inspectRider(vm.selectedTerritory!.id),
                              onClose: () => vm.selectTerritory(null),
                            ),
                          ),
                        if (vm.isLoadingShowcase)
                          const Padding(
                            padding: EdgeInsets.only(bottom: 8),
                            child: Card(
                              child: Padding(
                                padding: EdgeInsets.all(14),
                                child: Row(
                                  children: <Widget>[
                                    SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: CircularProgressIndicator(strokeWidth: 2),
                                    ),
                                    SizedBox(width: 12),
                                    Text('Загружаем маршруты и полную территорию...'),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        if (vm.pendingImport != null)
                          _PendingRideSheet(
                            prepared: vm.pendingImport!,
                            loopMessage: vm.describePendingImport(vm.pendingImport!),
                            isArchival: !vm.canRideClaimTerritory(vm.pendingImport!.ride) ||
                                vm.pendingImport!.loopResult is! LoopCaptured ||
                                vm.pendingImport!.ride.recommendedModerationStatus !=
                                    'approved',
                            isSubmitting: vm.isSubmitting,
                            isAuthenticated: vm.isAuthenticated,
                            onZoomToLoop: _focusPendingRide,
                            onCancel: vm.clearPendingImport,
                            onSubmit: vm.isAuthenticated
                                ? vm.submitPendingImport
                                : () => context.go('/profile'),
                          )
                        else if (vm.inspectedRider != null)
                          _RiderShowcaseSheet(
                            showcase: vm.inspectedRider!,
                            selectedRideId: vm.selectedShowcaseRideId,
                            isCompact: isNarrow,
                            onSelectRide: vm.selectShowcaseRide,
                            onFocus: _focusInspectedRider,
                            onClose: vm.clearInspectedRider,
                          )
                        else
                          _ImportActionBar(
                            isCompact: isNarrow,
                            onPickFile: () async {
                              await vm.pickAndParseRideFile();
                              _focusPendingRide();
                            },
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _LayerSwitchPill extends StatelessWidget {
  const _LayerSwitchPill({
    required this.mode,
    required this.isCompact,
    required this.onChanged,
  });

  final MapLayerMode mode;
  final bool isCompact;
  final ValueChanged<MapLayerMode> onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.velasso;
    final textStyle = TextStyle(fontSize: isCompact ? 12 : 13, fontWeight: FontWeight.w600);
    return Container(
      padding: EdgeInsets.all(isCompact ? 3 : 4),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: c.border),
      ),
      child: SegmentedButton<MapLayerMode>(
        showSelectedIcon: false,
        style: SegmentedButton.styleFrom(
          selectedBackgroundColor: c.emerald,
          selectedForegroundColor: Colors.white,
          backgroundColor: Colors.transparent,
          foregroundColor: c.ink,
          side: BorderSide.none,
          visualDensity: VisualDensity.compact,
          padding: EdgeInsets.symmetric(
            horizontal: isCompact ? 8 : 12,
            vertical: isCompact ? 4 : 6,
          ),
          textStyle: textStyle,
        ),
        segments: <ButtonSegment<MapLayerMode>>[
          ButtonSegment<MapLayerMode>(
            value: MapLayerMode.players,
            label: Text('Игроки', style: textStyle),
            icon: Icon(Icons.directions_bike, size: isCompact ? 14 : 16),
          ),
          ButtonSegment<MapLayerMode>(
            value: MapLayerMode.clubs,
            label: Text('Сообщества', style: textStyle),
            icon: Icon(Icons.groups_outlined, size: isCompact ? 14 : 16),
          ),
        ],
        selected: <MapLayerMode>{mode},
        onSelectionChanged: (set) => onChanged(set.first),
      ),
    );
  }
}

class _HudInfoBadge extends StatelessWidget {
  const _HudInfoBadge({
    required this.icon,
    required this.label,
    required this.isCompact,
  });

  final IconData icon;
  final String label;
  final bool isCompact;

  @override
  Widget build(BuildContext context) {
    final c = context.velasso;
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: isCompact ? 9 : 12,
        vertical: isCompact ? 7 : 10,
      ),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(icon, size: isCompact ? 14 : 16, color: c.emerald),
          const SizedBox(width: 6),
          Text(
            label,
            style: VelassoTheme.tabularMetricStyle.copyWith(
              fontSize: isCompact ? 12 : 13,
              color: c.ink,
            ),
          ),
        ],
      ),
    );
  }
}

class _MapStyleMenuButton extends StatelessWidget {
  const _MapStyleMenuButton({
    required this.activeStyle,
    required this.isCompact,
    required this.onSelected,
  });

  final VelassoMapStyle activeStyle;
  final bool isCompact;
  final ValueChanged<VelassoMapStyle> onSelected;

  @override
  Widget build(BuildContext context) {
    final c = context.velasso;
    return Material(
      color: c.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: c.border),
      ),
      child: PopupMenuButton<VelassoMapStyle>(
        tooltip: 'Слой и тропинки карты',
        initialValue: activeStyle,
        onSelected: onSelected,
        borderRadius: BorderRadius.circular(12),
        constraints: const BoxConstraints(minWidth: 250, maxWidth: 320),
        itemBuilder: (context) => VelassoMapStyle.values
            .map(
              (style) => PopupMenuItem<VelassoMapStyle>(
                value: style,
                child: Row(
                  children: <Widget>[
                    Icon(
                      style == activeStyle
                          ? Icons.radio_button_checked
                          : Icons.radio_button_off,
                      size: 18,
                      color: style == activeStyle ? c.emerald : c.mutedInk,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Text(
                            style.label,
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 13,
                              color: c.ink,
                            ),
                          ),
                          Text(
                            style.subtitle,
                            style: TextStyle(fontSize: 11, color: c.mutedInk),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            )
            .toList(growable: false),
        child: SizedBox(
          width: isCompact ? 38 : 44,
          height: isCompact ? 38 : 44,
          child: Center(
            child: Icon(
              Icons.map_outlined,
              size: isCompact ? 18 : 22,
              color: activeStyle == VelassoMapStyle.cyclosm ||
                      activeStyle == VelassoMapStyle.liberty
                  ? c.emerald
                  : c.ink,
            ),
          ),
        ),
      ),
    );
  }
}

class _ImportActionBar extends StatelessWidget {
  const _ImportActionBar({
    required this.onPickFile,
    required this.isCompact,
  });

  final VoidCallback onPickFile;
  final bool isCompact;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: EdgeInsets.all(isCompact ? 6 : 10),
        child: SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            style: isCompact
                ? FilledButton.styleFrom(
                    minimumSize: const Size(48, 42),
                    textStyle: const TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 14,
                    ),
                  )
                : null,
            onPressed: onPickFile,
            icon: Icon(Icons.upload_file, size: isCompact ? 18 : 20),
            label: const Text('Импорт .FIT / .GPX'),
          ),
        ),
      ),
    );
  }
}

class _PendingRideSheet extends StatelessWidget {
  const _PendingRideSheet({
    required this.prepared,
    required this.loopMessage,
    required this.isArchival,
    required this.isSubmitting,
    required this.isAuthenticated,
    required this.onZoomToLoop,
    required this.onCancel,
    required this.onSubmit,
  });

  final ParsedRideWithLoop prepared;
  final String loopMessage;
  final bool isArchival;
  final bool isSubmitting;
  final bool isAuthenticated;
  final VoidCallback onZoomToLoop;
  final VoidCallback onCancel;
  final VoidCallback onSubmit;

  @override
  Widget build(BuildContext context) {
    final c = context.velasso;
    final ride = prepared.ride;
    final noticeColor = isArchival ? const Color(0xFFD97706) : c.emerald;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    ride.title,
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: c.ink,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Показать на карте',
                  onPressed: onZoomToLoop,
                  icon: Icon(Icons.center_focus_strong, color: c.cyan),
                ),
                IconButton(
                  tooltip: 'Отмена',
                  onPressed: onCancel,
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              '${formatDistance(ride.distanceM)} · ${formatDuration(ride.durationSec)} · ${ride.avgSpeedKmh?.toStringAsFixed(1) ?? "0.0"} км/ч'
              '${ride.avgHr != null ? " · ${ride.avgHr} уд/мин" : ""}',
              style: VelassoTheme.tabularMetricStyle.copyWith(
                fontSize: 13,
                color: c.mutedInk,
              ),
            ),
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: noticeColor.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                loopMessage,
                style: TextStyle(
                  color: noticeColor,
                  fontWeight: FontWeight.w600,
                  fontSize: 13,
                ),
              ),
            ),
            const SizedBox(height: 10),
            FilledButton.icon(
              onPressed: isSubmitting ? null : onSubmit,
              icon: isSubmitting
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                    )
                  : Icon(isArchival ? Icons.history : Icons.flag_outlined),
              label: Text(
                !isAuthenticated
                    ? 'Войдите в «Профиль» для захвата в облаке'
                    : (isArchival
                        ? 'Сохранить в историю заездов'
                        : 'Сохранить заезд и захватить кварталы'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SelectedTerritoryCard extends StatelessWidget {
  const _SelectedTerritoryCard({
    required this.feature,
    required this.canInspectRoutes,
    required this.isPrivacyLocked,
    required this.onFocus,
    required this.onInspectRoutes,
    required this.onClose,
  });

  final TerritoryFeature feature;
  final bool canInspectRoutes;
  final bool isPrivacyLocked;
  final VoidCallback onFocus;
  final VoidCallback onInspectRoutes;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final c = context.velasso;
    final ageInt = feature.ageDays.floor();
    final freshnessLabel = switch (feature.freshness) {
      TerritoryFreshness.fresh => 'Активная зона',
      TerritoryFreshness.fading => 'Остывает ($ageInt дн. без обновления)',
      TerritoryFreshness.stale => 'Серая зона ($ageInt дн. · легко перехватить)',
    };
    final freshnessColor = switch (feature.freshness) {
      TerritoryFreshness.fresh => c.emerald,
      TerritoryFreshness.fading => const Color(0xFFD97706),
      TerritoryFreshness.stale => c.mutedInk,
    };

    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(
          children: <Widget>[
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    feature.title,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: c.ink,
                    ),
                  ),
                  if (feature.subtitle != null)
                    Text(
                      feature.subtitle!,
                      style: TextStyle(fontSize: 13, color: c.mutedInk),
                    ),
                  Text(
                    freshnessLabel,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: freshnessColor,
                    ),
                  ),
                ],
              ),
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  formatArea(feature.areaM2),
                  style: VelassoTheme.tabularMetricStyle.copyWith(
                    fontSize: 15,
                    color: c.emerald,
                  ),
                ),
                if (canInspectRoutes) ...<Widget>[
                  const SizedBox(height: 4),
                  TextButton.icon(
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: onInspectRoutes,
                    icon: const Icon(Icons.route_outlined, size: 15),
                    label: const Text('Маршруты', style: TextStyle(fontSize: 12)),
                  ),
                ] else if (isPrivacyLocked) ...<Widget>[
                  const SizedBox(height: 4),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(Icons.lock_outline, size: 12, color: c.mutedInk),
                      const SizedBox(width: 4),
                      Text(
                        'Закрытый профиль',
                        style: TextStyle(fontSize: 11, color: c.mutedInk),
                      ),
                    ],
                  ),
                ],
              ],
            ),
            IconButton(
              tooltip: 'Показать зону целиком',
              visualDensity: VisualDensity.compact,
              onPressed: onFocus,
              icon: Icon(Icons.center_focus_strong, color: c.cyan, size: 19),
            ),
            IconButton(
              onPressed: onClose,
              icon: const Icon(Icons.close, size: 18),
            ),
          ],
        ),
      ),
    );
  }
}

class _RiderShowcaseSheet extends StatefulWidget {
  const _RiderShowcaseSheet({
    required this.showcase,
    required this.selectedRideId,
    required this.isCompact,
    required this.onSelectRide,
    required this.onFocus,
    required this.onClose,
  });

  final RiderShowcase showcase;
  final String? selectedRideId;
  final bool isCompact;
  final ValueChanged<String?> onSelectRide;
  final VoidCallback onFocus;
  final VoidCallback onClose;

  @override
  State<_RiderShowcaseSheet> createState() => _RiderShowcaseSheetState();
}

class _RiderShowcaseSheetState extends State<_RiderShowcaseSheet> {
  bool _onlyClosed = false;

  Color _parseColor(String hex, Color fallback) {
    final clean = hex.replaceFirst('#', '');
    final parsed = clean.length == 6 ? int.tryParse(clean, radix: 16) : null;
    if (parsed == null) return fallback;
    return Color(0xFF000000 | parsed);
  }

  String _shortDate(DateTime dt) {
    final l = dt.toLocal();
    return '${l.day.toString().padLeft(2, "0")}.${l.month.toString().padLeft(2, "0")}';
  }

  void _openAllRidesPicker(BuildContext context, List<RiderShowcaseRide> rides) {
    var query = '';
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheetCtx) => StatefulBuilder(
        builder: (ctx, setModalState) {
          final c = ctx.velasso;
          final filtered = rides.where((r) {
            if (query.trim().isEmpty) return true;
            return r.title.toLowerCase().contains(query.trim().toLowerCase());
          }).toList(growable: false);
          return DraggableScrollableSheet(
            expand: false,
            initialChildSize: 0.70,
            minChildSize: 0.45,
            maxChildSize: 0.92,
            builder: (_, scrollCtrl) => Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: Text(
                          'Маршруты (${rides.length})',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                            color: c.ink,
                          ),
                        ),
                      ),
                      IconButton(
                        onPressed: () => Navigator.of(sheetCtx).pop(),
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                  TextField(
                    decoration: const InputDecoration(
                      prefixIcon: Icon(Icons.search, size: 18),
                      hintText: 'Поиск по названию заезда...',
                      isDense: true,
                    ),
                    onChanged: (v) => setModalState(() => query = v),
                  ),
                  const SizedBox(height: 10),
                  Expanded(
                    child: ListView.separated(
                      controller: scrollCtrl,
                      itemCount: filtered.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 8),
                      itemBuilder: (_, idx) {
                        final ride = filtered[idx];
                        final selected = widget.selectedRideId == ride.id;
                        return InkWell(
                          borderRadius: BorderRadius.circular(12),
                          onTap: () {
                            Navigator.of(sheetCtx).pop();
                            widget.onSelectRide(ride.id);
                          },
                          child: Container(
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: selected
                                  ? c.emerald.withValues(alpha: 0.10)
                                  : c.surface,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: selected ? c.emerald : c.border,
                              ),
                            ),
                            child: Row(
                              children: <Widget>[
                                RouteMiniMapPreview(
                                  points: ride.routePoints,
                                  polygons: ride.polygons,
                                  width: 52,
                                  height: 52,
                                  lineColor: c.cyan,
                                  fillColor: ride.capturedAreaM2 > 0
                                      ? c.emerald
                                      : c.mutedInk,
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: <Widget>[
                                      Text(
                                        ride.title,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontWeight: FontWeight.w700,
                                          color: c.ink,
                                          fontSize: 13,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        '${_shortDate(ride.startedAt)} · ${formatDistance(ride.distanceM)} · ${ride.capturedAreaM2 > 0 ? "+${formatArea(ride.capturedAreaM2)}" : "не замкнут"}',
                                        style: VelassoTheme.tabularMetricStyle
                                            .copyWith(fontSize: 12, color: c.mutedInk),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.velasso;
    final showcase = widget.showcase;
    final riderColor = _parseColor(showcase.colorHex, c.emerald);
    final visibleRides = _onlyClosed
        ? showcase.rides.where((r) => r.capturedAreaM2 > 0).toList(growable: false)
        : showcase.rides;

    return Card(
      child: Padding(
        padding: EdgeInsets.all(widget.isCompact ? 12 : 14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              children: <Widget>[
                Container(
                  width: 12,
                  height: 12,
                  decoration: BoxDecoration(
                    color: riderColor,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        showcase.displayName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                          color: c.ink,
                        ),
                      ),
                      Text(
                        '${showcase.username.isNotEmpty ? "@${showcase.username} · " : ""}'
                        '${showcase.clubName != null ? "${showcase.clubName} · " : ""}'
                        '${showcase.isPublicProfile ? "без перекрытий" : "закрытый профиль"}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12, color: c.mutedInk),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Показать маршруты целиком',
                  visualDensity: VisualDensity.compact,
                  onPressed: widget.onFocus,
                  icon: Icon(Icons.center_focus_strong, color: c.cyan, size: 20),
                ),
                IconButton(
                  tooltip: 'Вернуться к общей карте',
                  visualDensity: VisualDensity.compact,
                  onPressed: widget.onClose,
                  icon: const Icon(Icons.close, size: 20),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 12,
              runSpacing: 4,
              children: <Widget>[
                Text(
                  'Полная зона: ${formatArea(showcase.fullUnclippedAreaM2)}',
                  style: VelassoTheme.tabularMetricStyle.copyWith(
                    fontSize: 12,
                    color: c.emerald,
                  ),
                ),
                Text(
                  'На общей карте: ${formatArea(showcase.activeAreaM2)}',
                  style: VelassoTheme.tabularMetricStyle.copyWith(
                    fontSize: 12,
                    color: c.mutedInk,
                  ),
                ),
                Text(
                  'Заездов: ${showcase.rides.length} · ${formatDistance(showcase.totalDistanceM)}',
                  style: VelassoTheme.tabularMetricStyle.copyWith(
                    fontSize: 12,
                    color: c.ink,
                  ),
                ),
              ],
            ),
            if (showcase.rides.isNotEmpty) ...<Widget>[
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  ChoiceChip(
                    label: Text('Все (${showcase.rides.length})'),
                    selected: !_onlyClosed && widget.selectedRideId == null,
                    visualDensity: VisualDensity.compact,
                    onSelected: (_) {
                      setState(() => _onlyClosed = false);
                      widget.onSelectRide(null);
                    },
                  ),
                  ChoiceChip(
                    label: const Text('С захватом'),
                    selected: _onlyClosed,
                    visualDensity: VisualDensity.compact,
                    onSelected: (_) => setState(() => _onlyClosed = !_onlyClosed),
                  ),
                  if (showcase.rides.length > 3)
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      ),
                      onPressed: () => _openAllRidesPicker(context, visibleRides),
                      icon: const Icon(Icons.list_alt_rounded, size: 15),
                      label: Text(
                        'Список (${visibleRides.length})',
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              SizedBox(
                height: 68,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: visibleRides.length,
                  separatorBuilder: (_, _) => const SizedBox(width: 8),
                  itemBuilder: (_, idx) {
                    final ride = visibleRides[idx];
                    final selected = widget.selectedRideId == ride.id;
                    return InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () => widget.onSelectRide(ride.id),
                      child: Container(
                        width: 196,
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: selected
                              ? c.emerald.withValues(alpha: 0.12)
                              : c.canvas,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: selected ? c.emerald : c.border,
                            width: selected ? 1.5 : 1.0,
                          ),
                        ),
                        child: Row(
                          children: <Widget>[
                            RouteMiniMapPreview(
                              points: ride.routePoints,
                              polygons: ride.polygons,
                              width: 48,
                              height: 48,
                              borderRadius: 8,
                              lineColor: c.cyan,
                              fillColor: ride.capturedAreaM2 > 0
                                  ? c.emerald
                                  : c.mutedInk,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Column(
                                mainAxisAlignment: MainAxisAlignment.center,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  Text(
                                    ride.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                      color: c.ink,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    '${_shortDate(ride.startedAt)} · ${formatDistance(ride.distanceM)}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: VelassoTheme.tabularMetricStyle
                                        .copyWith(fontSize: 11, color: c.mutedInk),
                                  ),
                                  Text(
                                    ride.capturedAreaM2 > 0
                                        ? '+${formatArea(ride.capturedAreaM2)}'
                                        : 'не замкнут',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 10,
                                      fontWeight: FontWeight.w600,
                                      color: ride.capturedAreaM2 > 0
                                          ? c.emerald
                                          : c.mutedInk,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ClubsSidebarCard extends StatelessWidget {
  const _ClubsSidebarCard({
    required this.clubs,
    required this.selectedClubId,
    required this.onSelectClub,
    required this.onClose,
  });

  final List<ClubMapOverview> clubs;
  final String? selectedClubId;
  final ValueChanged<ClubMapOverview> onSelectClub;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final c = context.velasso;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(Icons.shield_outlined, size: 17, color: c.emerald),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'Кланы (${clubs.length})',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w800,
                      color: c.ink,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Свернуть список кланов',
                  visualDensity: VisualDensity.compact,
                  onPressed: onClose,
                  icon: const Icon(Icons.chevron_left, size: 20),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Flexible(
              child: clubs.isEmpty
                  ? Text(
                      'Пока нет велоклубов. Создайте клан на вкладке «Профиль».',
                      style: TextStyle(fontSize: 12, color: c.mutedInk),
                    )
                  : ListView.separated(
                      shrinkWrap: true,
                      itemCount: clubs.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 6),
                      itemBuilder: (_, idx) => _ClubTile(
                        rank: idx + 1,
                        club: clubs[idx],
                        isSelected: clubs[idx].id == selectedClubId,
                        onTap: () => onSelectClub(clubs[idx]),
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ClubsListSheetBody extends StatelessWidget {
  const _ClubsListSheetBody({
    required this.clubs,
    required this.selectedClubId,
    required this.scrollController,
    required this.onSelectClub,
  });

  final List<ClubMapOverview> clubs;
  final String? selectedClubId;
  final ScrollController scrollController;
  final ValueChanged<ClubMapOverview> onSelectClub;

  @override
  Widget build(BuildContext context) {
    final c = context.velasso;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text(
            'Сообщества и кланы (${clubs.length})',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: c.ink),
          ),
          const SizedBox(height: 10),
          Expanded(
            child: clubs.isEmpty
                ? Center(
                    child: Text(
                      'Пока нет велоклубов.',
                      style: TextStyle(color: c.mutedInk),
                    ),
                  )
                : ListView.separated(
                    controller: scrollController,
                    itemCount: clubs.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                    itemBuilder: (_, idx) => _ClubTile(
                      rank: idx + 1,
                      club: clubs[idx],
                      isSelected: clubs[idx].id == selectedClubId,
                      onTap: () => onSelectClub(clubs[idx]),
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

class _ClubTile extends StatelessWidget {
  const _ClubTile({
    required this.rank,
    required this.club,
    required this.isSelected,
    required this.onTap,
  });

  final int rank;
  final ClubMapOverview club;
  final bool isSelected;
  final VoidCallback onTap;

  Color _parseColor(String hex, Color fallback) {
    final clean = hex.replaceFirst('#', '');
    final parsed = clean.length == 6 ? int.tryParse(clean, radix: 16) : null;
    if (parsed == null) return fallback;
    return Color(0xFF000000 | parsed);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.velasso;
    final color = _parseColor(club.colorHex, c.emerald);
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: isSelected ? c.emerald.withValues(alpha: 0.12) : c.canvas,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: isSelected ? c.emerald : c.border),
        ),
        child: Row(
          children: <Widget>[
            Text(
              '#$rank',
              style: VelassoTheme.tabularMetricStyle.copyWith(
                fontSize: 12,
                color: c.mutedInk,
              ),
            ),
            const SizedBox(width: 8),
            Container(
              width: 10,
              height: 10,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    club.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: c.ink,
                    ),
                  ),
                  Text(
                    'Участников: ${club.membersCount} · ${club.seasonPoints} очк.',
                    style: VelassoTheme.tabularMetricStyle.copyWith(
                      fontSize: 11,
                      color: c.mutedInk,
                    ),
                  ),
                ],
              ),
            ),
            Text(
              formatArea(club.areaM2),
              style: VelassoTheme.tabularMetricStyle.copyWith(
                fontSize: 12,
                color: c.emerald,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SelectedClubCard extends StatelessWidget {
  const _SelectedClubCard({
    required this.club,
    required this.onFocus,
    required this.onInspectMember,
    required this.onClose,
  });

  final ClubMapOverview club;
  final VoidCallback onFocus;
  final ValueChanged<ClubMapMember> onInspectMember;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final c = context.velasso;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(Icons.shield_rounded, color: c.emerald, size: 18),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        club.name,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                          color: c.ink,
                        ),
                      ),
                      Text(
                        '${formatArea(club.areaM2)} · ${club.seasonPoints} очк. · участников: ${club.membersCount}',
                        style: VelassoTheme.tabularMetricStyle.copyWith(
                          fontSize: 12,
                          color: c.mutedInk,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Показать клан целиком',
                  visualDensity: VisualDensity.compact,
                  onPressed: onFocus,
                  icon: Icon(Icons.center_focus_strong, color: c.cyan, size: 20),
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  onPressed: onClose,
                  icon: const Icon(Icons.close, size: 18),
                ),
              ],
            ),
            if (club.members.isNotEmpty) ...<Widget>[
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: club.members
                    .map(
                      (m) => ActionChip(
                        avatar: Icon(
                          m.isPublicProfile
                              ? Icons.person_outline
                              : Icons.lock_outline,
                          size: 14,
                        ),
                        label: Text(
                          '${m.displayName} · ${formatArea(m.totalAreaM2)}',
                          style: VelassoTheme.tabularMetricStyle
                              .copyWith(fontSize: 11),
                        ),
                        visualDensity: VisualDensity.compact,
                        onPressed: m.isPublicProfile
                            ? () => onInspectMember(m)
                            : null,
                      ),
                    )
                    .toList(growable: false),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _KingOfAreaPill extends StatelessWidget {
  const _KingOfAreaPill({
    required this.king,
    required this.isClubMode,
    required this.isCompact,
    required this.onTap,
  });

  final AreaKingSummary king;
  final bool isClubMode;
  final bool isCompact;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.velasso;
    return Material(
      color: c.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: c.border),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: isCompact ? 196 : 256),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: isCompact ? 9 : 11,
              vertical: isCompact ? 7 : 9,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(
                  Icons.emoji_events_outlined,
                  size: isCompact ? 15 : 16,
                  color: const Color(0xFFD97706),
                ),
                const SizedBox(width: 5),
                Flexible(
                  child: Text(
                    '${isClubMode ? "Клан" : "Лидер"}: ${king.title} · ${formatArea(king.areaM2)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: VelassoTheme.tabularMetricStyle.copyWith(
                      fontSize: isCompact ? 11.5 : 12.5,
                      fontWeight: FontWeight.w600,
                      color: c.ink,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ReclaimTogglePill extends StatelessWidget {
  const _ReclaimTogglePill({
    required this.count,
    required this.isActive,
    required this.isCompact,
    required this.onTap,
  });

  final int count;
  final bool isActive;
  final bool isCompact;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.velasso;
    final bg = isActive ? c.rivalOrange : c.surface;
    final fg = isActive ? Colors.white : c.rivalOrange;
    return Material(
      color: bg,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: isActive ? c.rivalOrange : c.border),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: isCompact ? 9 : 11,
            vertical: isCompact ? 7 : 9,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(Icons.bolt, size: isCompact ? 15 : 16, color: fg),
              const SizedBox(width: 4),
              Text(
                'Отбить ($count)',
                style: VelassoTheme.tabularMetricStyle.copyWith(
                  fontSize: isCompact ? 11.5 : 12.5,
                  fontWeight: FontWeight.w700,
                  color: isActive ? Colors.white : c.ink,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ReclaimTargetCard extends StatelessWidget {
  const _ReclaimTargetCard({
    required this.target,
    required this.totalTargets,
    required this.totalLostAreaM2,
    required this.onFocus,
    required this.onNext,
    required this.onClose,
  });

  final ReclaimTarget target;
  final int totalTargets;
  final double totalLostAreaM2;
  final VoidCallback onFocus;
  final VoidCallback onNext;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final c = context.velasso;
    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(
          children: <Widget>[
            Icon(Icons.bolt, color: c.rivalOrange, size: 22),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    'Отбить у ${target.rivalDisplayName}'
                    '${target.rivalUsername.isNotEmpty ? " (@${target.rivalUsername})" : ""}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: c.ink,
                    ),
                  ),
                  Text(
                    'Участок ${formatArea(target.lostAreaM2)}'
                    '${totalTargets > 1 ? " · всего потеряно ${formatArea(totalLostAreaM2)}" : " · замкните петлю вокруг квартала"}',
                    style: VelassoTheme.tabularMetricStyle.copyWith(
                      fontSize: 12,
                      color: c.rivalOrange,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
            if (totalTargets > 1)
              IconButton(
                tooltip: 'Следующий потерянный участок',
                visualDensity: VisualDensity.compact,
                onPressed: onNext,
                icon: Icon(Icons.skip_next, color: c.ink, size: 20),
              ),
            IconButton(
              tooltip: 'Приблизить участок',
              visualDensity: VisualDensity.compact,
              onPressed: onFocus,
              icon: Icon(Icons.center_focus_strong, color: c.cyan, size: 19),
            ),
            IconButton(
              visualDensity: VisualDensity.compact,
              onPressed: onClose,
              icon: const Icon(Icons.close, size: 18),
            ),
          ],
        ),
      ),
    );
  }
}

class _SubmissionBanner extends StatelessWidget {
  const _SubmissionBanner({
    required this.result,
    required this.onOpenRides,
    required this.onDismiss,
  });

  final RideSubmissionResult result;
  final VoidCallback onOpenRides;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final c = context.velasso;
    final isReview = result is RideClaimed &&
        (result as RideClaimed).moderationStatus == 'manual_review';
    final isRejected = result is RideClaimed &&
        (result as RideClaimed).moderationStatus == 'rejected';
    final bannerIcon = isRejected
        ? Icons.gpp_bad_outlined
        : (isReview ? Icons.hourglass_top_rounded : Icons.check_circle);
    final bannerColor = isRejected
        ? c.heartCoral
        : (isReview ? const Color(0xFFD97706) : c.emerald);

    final message = switch (result) {
      RideDuplicate() => 'Этот файл уже загружен ранее (дубликат отклонён).',
      RideClaimed(
        :final archiveOnly,
        :final moderationStatus,
        :final pendingAreaM2,
        :final blockedByNewer,
        :final sharedWithCount,
        :final effectiveGainM2,
        :final capturedAreaM2,
        :final stolenAreaM2,
      ) =>
        archiveOnly
            ? 'Архивный заезд сохранён в историю (без захвата территории).'
            : moderationStatus == 'rejected'
                ? 'Заезд сохранён в историю без захвата территории (античит).'
                : moderationStatus == 'manual_review'
                    ? 'Заезд сохранён! Захват ${pendingAreaM2 > 0 ? formatArea(pendingAreaM2) : "территории"} отправлен на проверку модератору.'
                    : blockedByNewer
                        ? 'Заезд сохранён в историю, но эта зона уже занята более свежим заездом соперника.'
                        : sharedWithCount > 0
                            ? 'Общий день на маршруте: пересечение поделено полосками (ваш вклад +${formatArea(effectiveGainM2 > 0 ? effectiveGainM2 : capturedAreaM2)})!'
                            : (capturedAreaM2 > 0
                                ? 'Захвачено ${formatArea(capturedAreaM2)}'
                                    '${stolenAreaM2 > 0 ? ", отбито у соперников ${formatArea(stolenAreaM2)}" : ""}!'
                                : 'Заезд сохранён в историю.'),
    };
    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(
          children: <Widget>[
            Icon(bannerIcon, color: bannerColor),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                message,
                style: TextStyle(
                  fontWeight: FontWeight.w600,
                  color: c.ink,
                  fontSize: 13,
                ),
              ),
            ),
            TextButton(
              onPressed: onOpenRides,
              child: const Text('В Заезды'),
            ),
            IconButton(
              onPressed: onDismiss,
              icon: const Icon(Icons.close, size: 18),
            ),
          ],
        ),
      ),
    );
  }
}
