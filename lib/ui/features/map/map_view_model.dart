import 'dart:async';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:velasso/core/config/app_config.dart';
import 'package:velasso/data/repositories/velasso_repository.dart';
import 'package:velasso/domain/models/loop_capture_result.dart';
import 'package:velasso/domain/models/parsed_ride.dart';
import 'package:velasso/domain/models/territory_models.dart';
import 'package:velasso/domain/use_cases/bike_anti_cheat.dart';
import 'package:velasso/domain/use_cases/loop_detector.dart';

class MapViewModel extends ChangeNotifier {
  MapViewModel({
    required VelassoRepository repository,
    this.onRideSubmitted,
  }) : _repo = repository {
    _authSub = _repo.authChanges.listen((_) {
      _refreshCurrentViewerRole();
      notifyListeners();
    });
    _refreshCurrentViewerRole();
  }

  final VelassoRepository _repo;
  final VoidCallback? onRideSubmitted;
  StreamSubscription<dynamic>? _authSub;

  double _lastMinLng = 25.0;
  double _lastMinLat = 41.0;
  double _lastMaxLng = 95.0;
  double _lastMaxLat = 68.0;
  bool _isCurrentUserAdmin = false;

  Future<void> _refreshCurrentViewerRole() async {
    if (!_repo.isAuthenticated) {
      _isCurrentUserAdmin = false;
      _reclaimTargets = const <ReclaimTarget>[];
      _showReclaimOverlay = false;
      _selectedReclaimIndex = 0;
      return;
    }
    try {
      final profile = await _repo.fetchCurrentProfile();
      _isCurrentUserAdmin = profile?.isAdmin == true;
      _reclaimTargets = await _repo.fetchMyReclaimTargets();
      if (_reclaimTargets.isEmpty) {
        _showReclaimOverlay = false;
        _selectedReclaimIndex = 0;
      }
      notifyListeners();
    } catch (_) {}
  }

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

  List<ClubMapOverview> _clubs = const <ClubMapOverview>[];
  List<ClubMapOverview> get clubs => _clubs;

  ClubMapOverview? _selectedClub;
  ClubMapOverview? get selectedClub => _selectedClub;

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

  List<ReclaimTarget> _reclaimTargets = const <ReclaimTarget>[];
  List<ReclaimTarget> get reclaimTargets => _reclaimTargets;

  bool _showReclaimOverlay = false;
  bool get showReclaimOverlay => _showReclaimOverlay;

  int _selectedReclaimIndex = 0;
  ReclaimTarget? get selectedReclaimTarget =>
      (_showReclaimOverlay &&
              _reclaimTargets.isNotEmpty &&
              _selectedReclaimIndex < _reclaimTargets.length)
          ? _reclaimTargets[_selectedReclaimIndex]
          : null;

  double get totalReclaimableAreaM2 => _reclaimTargets.fold<double>(
        0,
        (sum, item) => sum + item.lostAreaM2,
      );

  AreaKingSummary? get viewportAreaKing {
    final active = _territories
        .where((t) => t.areaM2 > 0 && t.freshness != TerritoryFreshness.stale)
        .toList(growable: false);
    if (active.isEmpty) return null;

    var leader = active.first;
    var totalActive = 0.0;
    for (final item in active) {
      totalActive += item.areaM2;
      if (item.areaM2 > leader.areaM2) {
        leader = item;
      }
    }
    final pct = totalActive > 0
        ? ((leader.areaM2 / totalActive) * 100).round().clamp(1, 100)
        : 100;
    return AreaKingSummary(
      id: leader.id,
      title: leader.title,
      colorHex: leader.colorHex,
      areaM2: leader.areaM2,
      sharePercent: pct,
    );
  }

  TerritoryFeature? findTerritoryById(String id) {
    return _territories.where((t) => t.id == id).firstOrNull;
  }

  void toggleReclaimOverlay() {
    if (_reclaimTargets.isEmpty) return;
    _showReclaimOverlay = !_showReclaimOverlay;
    if (_showReclaimOverlay) {
      _selectedTerritory = null;
      _selectedClub = null;
      _selectedReclaimIndex = 0;
    }
    notifyListeners();
  }

  void nextReclaimTarget() {
    if (_reclaimTargets.isEmpty) return;
    _showReclaimOverlay = true;
    _selectedReclaimIndex = (_selectedReclaimIndex + 1) % _reclaimTargets.length;
    notifyListeners();
  }

  void closeReclaimOverlay() {
    if (!_showReclaimOverlay) return;
    _showReclaimOverlay = false;
    notifyListeners();
  }

  bool _isLoading = false;
  bool get isLoading => _isLoading;

  bool _isSubmitting = false;
  bool get isSubmitting => _isSubmitting;

  String? _errorMessage;
  String? get errorMessage => _errorMessage;

  bool get isCloudConfigured => _repo.isCloudConfigured;
  bool get isAuthenticated => _repo.isAuthenticated;
  String? get currentUserId => _repo.currentUserId;
  bool get isCurrentUserAdmin => _isCurrentUserAdmin;

  bool canInspectFeatureRoutes(TerritoryFeature feature) {
    if (_layerMode != MapLayerMode.players || feature.id.isEmpty) {
      return false;
    }
    return feature.isPublicProfile ||
        feature.id == _repo.currentUserId ||
        _isCurrentUserAdmin;
  }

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
      if (_layerMode == MapLayerMode.clubs) {
        _clubs = await _repo.fetchClubsOverview();
        if (_selectedClub != null) {
          _selectedClub =
              _clubs.where((cl) => cl.id == _selectedClub!.id).firstOrNull;
        }
      }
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
    if (mode != MapLayerMode.clubs) {
      _selectedClub = null;
    }
    notifyListeners();
    await loadTerritories();
  }

  void selectTerritory(TerritoryFeature? feature) {
    _selectedTerritory = feature;
    if (_layerMode == MapLayerMode.clubs && feature != null) {
      _selectedClub = _clubs.where((cl) => cl.id == feature.id).firstOrNull;
    } else if (feature == null) {
      _selectedClub = null;
    }
    notifyListeners();
  }

  void selectClub(ClubMapOverview? club) {
    _selectedClub = club;
    if (club != null) {
      _selectedTerritory =
          _territories.where((t) => t.id == club.id).firstOrNull;
    } else {
      _selectedTerritory = null;
    }
    notifyListeners();
  }

  Future<void> inspectRider(String userId, {String? initialRideId}) async {
    _selectedTerritory = null;
    _pendingImport = null;
    _lastSubmission = null;
    _errorMessage = null;
    _selectedShowcaseRideId = initialRideId;
    _isLoadingShowcase = true;
    notifyListeners();

    try {
      final showcase = await _repo.fetchRiderShowcase(userId);
      if (showcase == null) {
        _errorMessage = 'Не удалось загрузить профиль участника.';
        _selectedShowcaseRideId = null;
      } else if (initialRideId != null &&
          !showcase.rides.any((r) => r.id == initialRideId)) {
        _selectedShowcaseRideId = null;
      }
      _inspectedRider = showcase;
    } catch (e) {
      _errorMessage = 'Не удалось загрузить маршруты участника: $e';
      _selectedShowcaseRideId = null;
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

      _pendingImport = await _repo.parseRideFileAsync(
        bytes: bytes,
        fileName: file.name,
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
    _pendingImport = prepared;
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

      if (_repo.isAuthenticated) {
        _reclaimTargets = await _repo.fetchMyReclaimTargets();
        if (_reclaimTargets.isEmpty) {
          _showReclaimOverlay = false;
        }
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
    if (prepared.ride.recommendedModerationStatus == 'rejected') {
      final reasons = prepared.ride.antiCheatFlags
          .take(2)
          .map(describeBikeAntiCheatFlag)
          .join(', ');
      return 'Античит отклонил захват карты${reasons.isNotEmpty ? " ($reasons)" : ""}: заезд сохранится только в личную историю.';
    }
    final loopText = describePendingLoop(prepared.loopResult);
    if (prepared.loopResult is LoopCaptured &&
        prepared.ride.recommendedModerationStatus == 'manual_review') {
      final reasons = prepared.ride.antiCheatFlags
          .take(2)
          .map(describeBikeAntiCheatFlag)
          .join(', ');
      return '$loopText · Отправится на проверку модератору${reasons.isNotEmpty ? " ($reasons)" : ""}.';
    }
    return loopText;
  }

  String describePendingLoop(LoopCaptureResult loop) {
    return switch (loop) {
      LoopCaptured(
        :final areaM2,
        :final reason,
        :final closingChord,
        :final trimmedStartMeters,
        :final trimmedEndMeters,
      ) =>
        switch (reason) {
          LoopClosureReason.startFinishProximity =>
            'Круг замкнут (старт–финиш ≤ 300 м): ${(areaM2 / 1000000).toStringAsFixed(2)} км²',
          LoopClosureReason.smartArcChord =>
            'Умная дуга замкнута по прямой'
                '${closingChord != null ? " (${(haversineDistanceMeters(closingChord.$1, closingChord.$2) / 1000).toStringAsFixed(1)} км ≤ 25%)" : ""}'
                ': ${(areaM2 / 1000000).toStringAsFixed(2)} км²',
          LoopClosureReason.tailTrimmedLoop =>
            'Петля выделена автоподрезкой хвостов'
                '${(trimmedStartMeters + trimmedEndMeters) >= 50 ? " (−${((trimmedStartMeters + trimmedEndMeters) / 1000).toStringAsFixed(1)} км подъезда)" : ""}'
                ': ${(areaM2 / 1000000).toStringAsFixed(2)} км²',
        },
      LoopNotClosed(:final gapMeters) =>
        'Контур не замкнут (разрыв ${gapMeters.isFinite ? "${gapMeters.round()} м" : "открытый"}, > 300 м и > 25% пути). Трек сохранится в «Заезды» без захвата карты.',
      LoopExceedsLimit(:final areaM2) =>
        'Площадь петли ${(areaM2 / 1000000).toStringAsFixed(1)} км² превышает технический лимит.',
    };
  }
}
