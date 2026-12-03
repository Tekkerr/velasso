import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:velasso/data/repositories/velasso_repository.dart';
import 'package:velasso/domain/models/territory_models.dart';

class RidesViewModel extends ChangeNotifier {
  RidesViewModel({
    required VelassoRepository repository,
    this.onRideDeleted,
  }) : _repo = repository {
    _authSub = _repo.authChanges.listen((_) {
      loadRides();
    });
  }

  final VelassoRepository _repo;
  final VoidCallback? onRideDeleted;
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

  bool get isAuthenticated => _repo.isAuthenticated;

  Future<void> loadRides() async {
    _isLoading = true;
    _errorMessage = null;
    notifyListeners();

    try {
      if (_repo.isAuthenticated) {
        _rides = await _repo.fetchMyRides();
      } else {
        _rides = const <RideRecord>[];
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

  Future<bool> deleteRide(RideRecord ride) async {
    _isLoading = true;
    _errorMessage = null;
    notifyListeners();

    try {
      await _repo.deleteRide(ride.id);
      _rides = _rides.where((r) => r.id != ride.id).toList(growable: false);
      if (_selected?.id == ride.id) {
        _selected = _rides.isNotEmpty ? _rides.first : null;
      }
      onRideDeleted?.call();
      return true;
    } catch (e) {
      _errorMessage = 'Не удалось удалить заезд: $e';
      return false;
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }
}
