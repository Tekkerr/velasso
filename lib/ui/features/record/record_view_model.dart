import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:velasso/data/repositories/velasso_repository.dart';
import 'package:velasso/domain/models/track_point.dart';
import 'package:velasso/domain/use_cases/gps_track_pipeline.dart';
import 'package:velasso/domain/use_cases/loop_detector.dart';

class RecordViewModel extends ChangeNotifier {
  RecordViewModel({required VelassoRepository repository}) : _repo = repository;

  final VelassoRepository _repo;

  final List<TrackPoint> _points = <TrackPoint>[];
  List<TrackPoint> get points => List<TrackPoint>.unmodifiable(_points);

  bool _isRecording = false;
  bool get isRecording => _isRecording;

  bool _isPaused = false;
  bool get isPaused => _isPaused;

  double _currentSpeedKmh = 0;
  double get currentSpeedKmh => _currentSpeedKmh;

  double _distanceM = 0;
  double get distanceM => _distanceM;

  int _elapsedSec = 0;
  int get elapsedSec => _elapsedSec;

  String? _statusError;
  String? get statusError => _statusError;

  double? _currentAccuracyM;
  double? get currentAccuracyM => _currentAccuracyM;

  bool _hasMockedFix = false;
  bool get hasMockedFix => _hasMockedFix;

  bool _resumeBoundaryPending = false;

  StreamSubscription<Position>? _posSub;
  Timer? _timer;

  double? get distanceToStartM {
    if (_points.length < 2) return null;
    return haversineDistanceMeters(_points.first.point, _points.last.point);
  }

  bool get isWithinClosureRadius {
    final dist = distanceToStartM;
    if (dist == null || _distanceM <= 300) return false;
    if (dist <= defaultMaxClosureGapMeters) return true;
    return _distanceM >= minSmartArcRouteMeters &&
        dist <= _distanceM * maxSmartArcGapRatio;
  }

  Future<void> startRecording() async {
    _statusError = null;
    try {
      final enabled = await Geolocator.isLocationServiceEnabled();
      if (!enabled) {
        _statusError = 'Включите геолокацию (GPS) на устройстве.';
        notifyListeners();
        return;
      }

      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        _statusError = 'Нет доступа к GPS. Разрешите геолокацию в настройках.';
        notifyListeners();
        return;
      }

      _points.clear();
      _distanceM = 0;
      _elapsedSec = 0;
      _currentSpeedKmh = 0;
      _currentAccuracyM = null;
      _hasMockedFix = false;
      _resumeBoundaryPending = false;
      _isRecording = true;
      _isPaused = false;
      notifyListeners();

      _timer?.cancel();
      _timer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (_isRecording && !_isPaused) {
          _elapsedSec++;
          notifyListeners();
        }
      });

      _posSub?.cancel();
      final LocationSettings settings =
          (!kIsWeb && defaultTargetPlatform == TargetPlatform.android)
              ? AndroidSettings(
                  accuracy: LocationAccuracy.high,
                  distanceFilter: 10,
                  intervalDuration: const Duration(seconds: 3),
                  forceLocationManager: false,
                  foregroundNotificationConfig: const ForegroundNotificationConfig(
                    notificationTitle: 'Velasso: запись велопетли',
                    notificationText: 'GPS работает в фоне для захвата кварталов',
                    enableWakeLock: false,
                    setOngoing: true,
                  ),
                )
              : const LocationSettings(
                  accuracy: LocationAccuracy.high,
                  distanceFilter: 10,
                );

      _posSub = Geolocator.getPositionStream(
        locationSettings: settings,
      ).listen(
        _onPosition,
        onError: (Object err) {
          _statusError = 'Ошибка GPS: $err';
          notifyListeners();
        },
      );
    } catch (e) {
      _statusError = 'Не удалось запустить трекер: $e';
      notifyListeners();
    }
  }

  void _onPosition(Position pos) {
    if (!_isRecording || _isPaused) return;
    final acc = pos.accuracy >= 0 ? pos.accuracy : null;
    _currentAccuracyM = acc;
    if (pos.isMocked) {
      _hasMockedFix = true;
    }
    if (_points.length >= 2 && acc != null && acc > 85.0) {
      notifyListeners();
      return;
    }

    final fixTime = pos.timestamp.toUtc();
    final isBoundary = _resumeBoundaryPending;
    final next = TrackPoint(
      lat: pos.latitude,
      lng: pos.longitude,
      timestamp: fixTime,
      elevationM: pos.altitude,
      speedMs: pos.speed >= 0 ? pos.speed : null,
      horizontalAccuracyM: acc,
      verticalAccuracyM: pos.altitudeAccuracy >= 0 ? pos.altitudeAccuracy : null,
      speedAccuracyMs: pos.speedAccuracy >= 0 ? pos.speedAccuracy : null,
      headingDeg: pos.heading >= 0 ? pos.heading : null,
      isMocked: pos.isMocked,
      isPauseBoundary: isBoundary,
    );

    if (_points.isNotEmpty && !isBoundary) {
      final seg = haversineDistanceMeters(_points.last.point, next.point);
      if (seg < 3.0) return;
      final prevTs = _points.last.timestamp;
      if (prevTs != null) {
        final dtSec = fixTime.difference(prevTs).inMilliseconds / 1000.0;
        if (dtSec > 0 && (seg / dtSec) > kMaxCyclingSpeedMs) {
          return;
        }
      }
      _distanceM += seg;
    }

    _resumeBoundaryPending = false;
    _points.add(next);
    _currentSpeedKmh = pos.speed >= 0 ? pos.speed * 3.6 : 0;
    notifyListeners();
  }

  void togglePause() {
    if (!_isRecording) return;
    _isPaused = !_isPaused;
    if (!_isPaused && _points.isNotEmpty) {
      _resumeBoundaryPending = true;
    }
    notifyListeners();
  }

  ParsedRideWithLoop? finishAndPrepare({String title = 'Велозаезд с телефона'}) {
    _posSub?.cancel();
    _timer?.cancel();
    _isRecording = false;
    _isPaused = false;

    if (_points.length < 2) {
      _statusError = 'Записано слишком мало точек для сохранения маршрута.';
      notifyListeners();
      return null;
    }

    final prepared = _repo.prepareRecordedRide(
      points: List<TrackPoint>.from(_points),
      title: title,
    );
    notifyListeners();
    return prepared;
  }

  @override
  void dispose() {
    _posSub?.cancel();
    _timer?.cancel();
    super.dispose();
  }
}
