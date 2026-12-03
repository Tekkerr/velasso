import 'dart:async';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:velasso/core/config/app_config.dart';
import 'package:velasso/data/repositories/velasso_repository.dart';
import 'package:velasso/domain/models/loop_capture_result.dart';
import 'package:velasso/domain/models/parsed_ride.dart';
import 'package:velasso/domain/models/territory_models.dart';
import 'package:velasso/domain/models/track_point.dart';
import 'package:velasso/domain/use_cases/loop_detector.dart';

class MapViewModel extends ChangeNotifier {
  MapViewModel({
    required VelassoRepository repository,
    this.onRideSubmitted,
  }) : _repo = repository {
    _authSub = _repo.authChanges.listen((_) {
      notifyListeners();
    });
  }

  final VelassoRepository _repo;
  final VoidCallback? onRideSubmitted;
  StreamSubscription<dynamic>? _authSub;

  double _lastMinLng = 25.0;
  double _lastMinLat = 41.0;
  double _lastMaxLng = 95.0;
  double _lastMaxLat = 68.0;

  @override
  void dispose() {
    _authSub?.cancel();
    super.dispose();
  }

  MapLayerMode _layerMode = MapLayerMode.players;
  MapLayerMode get layerMode => _layerMode;

  VelassoMapStyle? _mapStyleOverride;
  VelassoMapStyle effectiveMapStyle({required bool isDarkTheme}) =>
      _mapStyleOverride ??
      (isDarkTheme ? VelassoMapStyle.dark : VelassoMapStyle.atlas);

  void setMapStyle(VelassoMapStyle style) {
    if (_mapStyleOverride == style) return;
    _mapStyleOverride = style;
    notifyListeners();
  }

  List<TerritoryFeature> _territories = const <TerritoryFeature>[];
  List<TerritoryFeature> get territories => _territories;

  TerritoryFeature? _selectedTerritory;
  TerritoryFeature? get selectedTerritory => _selectedTerritory;

  RiderShowcase? _inspectedRider;
  RiderShowcase? get inspectedRider => _inspectedRider;

  String? _selectedShowcaseRideId;
  String? get selectedShowcaseRideId => _selectedShowcaseRideId;

  bool _isLoadingShowcase = false;
  bool get isLoadingShowcase => _isLoadingShowcase;

  ParsedRideWithLoop? _pendingImport;
  ParsedRideWithLoop? get pendingImport => _pendingImport;

  RideSubmissionResult? _lastSubmission;
  RideSubmissionResult? get lastSubmission => _lastSubmission;

  bool _isLoading = false;
  bool get isLoading => _isLoading;

  bool _isSubmitting = false;
  bool get isSubmitting => _isSubmitting;

  String? _errorMessage;
  String? get errorMessage => _errorMessage;

  bool get isCloudConfigured => _repo.isCloudConfigured;
  bool get isAuthenticated => _repo.isAuthenticated;

  double get visibleAreaM2 => _territories.fold<double>(
        0,
        (sum, f) => sum + f.areaM2,
      );

  Future<void> loadTerritories({
    double? minLng,
    double? minLat,
    double? maxLng,
    double? maxLat,
  }) async {
    if (minLng != null && minLat != null && maxLng != null && maxLat != null) {
      _lastMinLng = minLng;
      _lastMinLat = minLat;
      _lastMaxLng = maxLng;
      _lastMaxLat = maxLat;
    }

    _isLoading = true;
    _errorMessage = null;
    notifyListeners();

    try {
      _territories = await _repo.fetchMapTerritories(
        minLng: _lastMinLng,
        minLat: _lastMinLat,
        maxLng: _lastMaxLng,
        maxLat: _lastMaxLat,
        mode: _layerMode,
      );
    } catch (e) {
      _errorMessage = 'Не удалось загрузить карту территорий: $e';
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<void> setLayerMode(MapLayerMode mode) async {
    if (_layerMode == mode) return;
    _layerMode = mode;
    _selectedTerritory = null;
    notifyListeners();
    await loadTerritories();
  }

  void selectTerritory(TerritoryFeature? feature) {
    _selectedTerritory = feature;
    notifyListeners();
  }

  Future<void> inspectRider(String userId) async {
    _selectedTerritory = null;
    _pendingImport = null;
    _lastSubmission = null;
    _errorMessage = null;
    _selectedShowcaseRideId = null;
    _isLoadingShowcase = true;
    notifyListeners();

    try {
      final showcase = await _repo.fetchRiderShowcase(userId);
      if (showcase == null) {
        _errorMessage = 'Не удалось загрузить профиль участника.';
      }
      _inspectedRider = showcase;
    } catch (e) {
      _errorMessage = 'Не удалось загрузить маршруты участника: $e';
    } finally {
      _isLoadingShowcase = false;
      notifyListeners();
    }
  }

  void selectShowcaseRide(String? rideId) {
    if (_selectedShowcaseRideId == rideId) return;
    _selectedShowcaseRideId = rideId;
    notifyListeners();
  }

  void clearInspectedRider() {
    _inspectedRider = null;
    _selectedShowcaseRideId = null;
    _isLoadingShowcase = false;
    notifyListeners();
  }

  Future<List<List<List<LatLngPoint>>>> _resolveMyBaseTerritoryPolygons() async {
    final uid = _repo.currentUserId;
    if (uid == null) return const <List<List<LatLngPoint>>>[];

    if (_layerMode == MapLayerMode.players) {
      final own = _territories.where((t) => t.id == uid).firstOrNull;
      if (own != null && own.polygons.isNotEmpty) {
        return own.polygons;
      }
    }
    try {
      return await _repo.fetchMyActiveTerritoryPolygons();
    } catch (_) {
      return const <List<List<LatLngPoint>>>[];
    }
  }

  Future<void> pickAndParseRideFile() async {
    _errorMessage = null;
    _lastSubmission = null;
    try {
      final file = await FilePicker.pickFile(
        type: FileType.custom,
        allowedExtensions: const <String>['fit', 'gpx'],
      );
      if (file == null) return;

      final bytes = await file.readAsBytes();
      if (bytes.isEmpty) {
        _errorMessage = 'Не удалось прочитать содержимое файла.';
        notifyListeners();
        return;
      }

      final basePolys = await _resolveMyBaseTerritoryPolygons();
      _pendingImport = await _repo.parseRideFileAsync(
        bytes: bytes,
        fileName: file.name,
        baseTerritoryPolygons: basePolys,
      );
      notifyListeners();
    } catch (e) {
      _errorMessage = e.toString();
      notifyListeners();
    }
  }

  void setPendingRide(ParsedRideWithLoop prepared) {
    _inspectedRider = null;
    _selectedShowcaseRideId = null;
    _lastSubmission = null;
    _errorMessage = null;

    var resolved = prepared;
    final uid = _repo.currentUserId;
    if (uid != null && _layerMode == MapLayerMode.players) {
      final own = _territories.where((t) => t.id == uid).firstOrNull;
      if (own != null && own.polygons.isNotEmpty) {
        final loop = detectStreetLoop(
          prepared.ride.points.map((p) => p.point).toList(growable: false),
          baseTerritoryPolygons: own.polygons,
        );
        resolved = ParsedRideWithLoop(
          ride: prepared.ride,
          loopResult: loop,
          rawBytes: prepared.rawBytes,
          fileExtension: prepared.fileExtension,
        );
      }
    }

    _pendingImport = resolved;
    notifyListeners();
  }

  void clearPendingImport() {
    _pendingImport = null;
    _lastSubmission = null;
    _errorMessage = null;
    notifyListeners();
  }

  Future<bool> submitPendingImport() async {
    final pending = _pendingImport;
    if (pending == null) return false;

    _isSubmitting = true;
    _errorMessage = null;
    notifyListeners();

    try {
      final result = await _repo.submitParsedRide(pending);
      _lastSubmission = result;
      _pendingImport = null;

      if (pending.ride.points.isNotEmpty) {
        var minLat = pending.ride.points.first.point.lat;
        var maxLat = minLat;
        var minLng = pending.ride.points.first.point.lng;
        var maxLng = minLng;
        for (final tp in pending.ride.points) {
          minLat = math.min(minLat, tp.point.lat);
          maxLat = math.max(maxLat, tp.point.lat);
          minLng = math.min(minLng, tp.point.lng);
          maxLng = math.max(maxLng, tp.point.lng);
        }
        await loadTerritories(
          minLng: minLng - 0.08,
          minLat: minLat - 0.06,
          maxLng: maxLng + 0.08,
          maxLat: maxLat + 0.06,
        );
      } else {
        await loadTerritories();
      }

      onRideSubmitted?.call();
      return true;
    } catch (e) {
      _errorMessage = e.toString();
      return false;
    } finally {
      _isSubmitting = false;
      notifyListeners();
    }
  }

  bool isRideArchival(DateTime startedAt) {
    return DateTime.now().toUtc().difference(startedAt.toUtc()).inDays >
        AppConfig.territoryFreshnessDays;
  }

  bool isRideWithoutTimestamps(ParsedRide ride) => !ride.hasTrackTimestamps;

  bool canRideClaimTerritory(ParsedRide ride) =>
      ride.hasTrackTimestamps && !isRideArchival(ride.startedAt);

  String describePendingImport(ParsedRideWithLoop prepared) {
    if (!prepared.ride.hasTrackTimestamps) {
      return 'В файле отсутствуют дата и время записи трека: он сохранится только в историю «Заезды» без захвата территории.';
    }
    if (isRideArchival(prepared.ride.startedAt)) {
      return 'Архивный заезд (старше ${AppConfig.territoryFreshnessDays} дней): сохранится в «Заезды» с телеметрией, но территорию захватывают только свежие заезды.';
    }
    return describePendingLoop(prepared.loopResult);
  }

  String describePendingLoop(LoopCaptureResult loop) {
    return switch (loop) {
      LoopCaptured(:final areaM2, :final reason, :final closingChord) =>
        switch (reason) {
          LoopClosureReason.selfIntersectionLasso =>
            'Петля-лассо замкнута (хвост отсечён): ${(areaM2 / 1000000).toStringAsFixed(2)} км²',
          LoopClosureReason.paperIoBaseAnnex =>
            'Прирезка к вашей территории (Paper.io): +${(areaM2 / 1000000).toStringAsFixed(2)} км²',
          LoopClosureReason.autoClosedChord =>
            'Незамкнутый трек автоматически замкнут по прямой'
                '${closingChord != null ? " (${(haversineDistanceMeters(closingChord.$1, closingChord.$2) / 1000).toStringAsFixed(1)} км)" : ""}'
                ': ${(areaM2 / 1000000).toStringAsFixed(2)} км²',
          LoopClosureReason.startFinishProximity =>
            'Контур замкнут по улицам: ${(areaM2 / 1000000).toStringAsFixed(2)} км²',
        },
      LoopNotClosed(:final gapMeters) =>
        'Контур не замкнут (разрыв ${gapMeters.round()} м). Заезд сохранится без захвата территории.',
      LoopExceedsLimit(:final areaM2) =>
        'Площадь петли ${(areaM2 / 1000000).toStringAsFixed(1)} км² превышает технический лимит.',
    };
  }
}
