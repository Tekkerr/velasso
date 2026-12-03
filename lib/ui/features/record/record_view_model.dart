import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:velasso/data/repositories/velasso_repository.dart';
import 'package:velasso/domain/models/track_point.dart';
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

  StreamSubscription<Position>? _posSub;
  Timer? _timer;

  double? get distanceToStartM {
    if (_points.length < 2) return null;
    return haversineDistanceMeters(_points.first.point, _points.last.point);
  }

  bool get isWithinClosureRadius {
    final dist = distanceToStartM;
    return dist != null && _distanceM > 300 && dist <= defaultMaxClosureGapMeters;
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
    final next = TrackPoint(
      lat: pos.latitude,
      lng: pos.longitude,
      timestamp: DateTime.now().toUtc(),
      elevationM: pos.altitude,
      speedMs: pos.speed >= 0 ? pos.speed : null,
    );

    if (_points.isNotEmpty) {
      final seg = haversineDistanceMeters(_points.last.point, next.point);
      if (seg < 3.0) return;
      _distanceM += seg;
    }

    _points.add(next);
    _currentSpeedKmh = pos.speed >= 0 ? pos.speed * 3.6 : 0;
    notifyListeners();
  }

  void togglePause() {
    if (!_isRecording) return;
    _isPaused = !_isPaused;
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
