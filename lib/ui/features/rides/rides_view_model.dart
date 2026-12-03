import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:velasso/data/repositories/velasso_repository.dart';
import 'package:velasso/domain/models/parsed_ride.dart';
import 'package:velasso/domain/models/territory_models.dart';

class RidesViewModel extends ChangeNotifier {
  RidesViewModel({required VelassoRepository repository}) : _repo = repository {
    _authSub = _repo.authChanges.listen((_) {
      loadRides();
    });
  }

  final VelassoRepository _repo;
  StreamSubscription<dynamic>? _authSub;

  @override
  void dispose() {
    _authSub?.cancel();
    super.dispose();
  }

  List<RideRecord> _rides = const <RideRecord>[];
  List<RideRecord> get rides => _rides;

  RideRecord? _selected;
  RideRecord? get selected => _selected;

  bool _isLoading = false;
  bool get isLoading => _isLoading;

  String? _errorMessage;
  String? get errorMessage => _errorMessage;

  bool get isShowingDemoRide => !_repo.isAuthenticated && _rides.isNotEmpty;

  Future<void> loadRides() async {
    _isLoading = true;
    _errorMessage = null;
    notifyListeners();

    try {
      if (_repo.isAuthenticated) {
        _rides = await _repo.fetchMyRides();
      } else {
        _rides = <RideRecord>[_demoRide()];
      }
      if (_rides.isNotEmpty) {
        if (_selected == null || !_rides.any((r) => r.id == _selected!.id)) {
          _selected = _rides.first;
        }
      } else {
        _selected = null;
      }
    } catch (e) {
      _errorMessage = 'Не удалось загрузить историю заездов: $e';
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  void selectRide(RideRecord ride) {
    _selected = ride;
    notifyListeners();
  }

  RideRecord _demoRide() {
    return RideRecord(
      id: 'demo-ride',
      userId: 'demo',
      title: 'Демо: Утреннее кольцо по набережной',
      source: 'fit',
      startedAt: DateTime(2026, 12, 3, 7, 30),
      durationSec: 4320,
      distanceM: 41200,
      capturedAreaM2: 3420000,
      stolenAreaM2: 860000,
      avgSpeedKmh: 34.3,
      maxSpeedKmh: 48.7,
      elevationGainM: 420,
      avgHr: 164,
      maxHr: 186,
      avgPowerW: 248,
      avgCadence: 89,
      telemetrySamples: const <TelemetrySample>[
        TelemetrySample(elapsedSec: 0, speedKmh: 26.4, hrBpm: 128, elevationM: 242, powerW: 195),
        TelemetrySample(elapsedSec: 600, speedKmh: 32.1, hrBpm: 146, elevationM: 258, powerW: 225),
        TelemetrySample(elapsedSec: 1200, speedKmh: 36.8, hrBpm: 161, elevationM: 274, powerW: 260),
        TelemetrySample(elapsedSec: 1800, speedKmh: 31.5, hrBpm: 174, elevationM: 310, powerW: 295),
        TelemetrySample(elapsedSec: 2400, speedKmh: 41.2, hrBpm: 168, elevationM: 280, powerW: 255),
        TelemetrySample(elapsedSec: 3000, speedKmh: 35.4, hrBpm: 166, elevationM: 265, powerW: 245),
        TelemetrySample(elapsedSec: 3600, speedKmh: 38.0, hrBpm: 178, elevationM: 252, powerW: 275),
        TelemetrySample(elapsedSec: 4320, speedKmh: 29.8, hrBpm: 152, elevationM: 243, powerW: 205),
      ],
    );
  }
}
