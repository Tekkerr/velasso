import 'package:flutter/foundation.dart';
import 'package:velasso/data/repositories/velasso_repository.dart';
import 'package:velasso/domain/models/territory_models.dart';

class ProfileViewModel extends ChangeNotifier {
  ProfileViewModel({required VelassoRepository repository}) : _repo = repository;

  final VelassoRepository _repo;

  static const List<String> availableColors = <String>[
    '#059669',
    '#10B981',
    '#0284C7',
    '#EA580C',
    '#9333EA',
    '#E11D48',
  ];

  RiderProfile? _profile;
  RiderProfile? get profile => _profile;

  List<RiderProfile> _leaderboard = const <RiderProfile>[];
  List<RiderProfile> get leaderboard => _leaderboard;

  List<ClubSummary> _clubs = const <ClubSummary>[];
  List<ClubSummary> get clubs => _clubs;

  bool _isLoading = false;
  bool get isLoading => _isLoading;

  String? _errorMessage;
  String? get errorMessage => _errorMessage;

  String? _infoMessage;
  String? get infoMessage => _infoMessage;

  bool get isCloudConfigured => _repo.isCloudConfigured;
  bool get isAuthenticated => _repo.isAuthenticated;
  String? get currentUserEmail => _repo.currentUserEmail;

  Future<void> loadAll() async {
    _isLoading = true;
    _errorMessage = null;
    notifyListeners();

    try {
      _profile = await _repo.fetchCurrentProfile();
      _leaderboard = await _repo.fetchLeaderboard();
      _clubs = await _repo.fetchClubs();
    } catch (e) {
      _errorMessage = 'Ошибка загрузки данных профиля: $e';
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<bool> signIn({required String email, required String password}) async {
    _isLoading = true;
    _errorMessage = null;
    _infoMessage = null;
    notifyListeners();

    try {
      await _repo.signIn(email: email, password: password);
      await loadAll();
      return true;
    } catch (e) {
      _errorMessage = 'Ошибка входа: $e';
      _isLoading = false;
      notifyListeners();
      return false;
    }
  }

  Future<bool> signUp({
    required String email,
    required String password,
    required String displayName,
  }) async {
    _isLoading = true;
    _errorMessage = null;
    _infoMessage = null;
    notifyListeners();

    try {
      await _repo.signUp(
        email: email,
        password: password,
        displayName: displayName,
      );
      _infoMessage = 'Аккаунт создан! Если включено подтверждение почты, проверьте письмо.';
      await loadAll();
      return true;
    } catch (e) {
      _errorMessage = 'Ошибка регистрации: $e';
      _isLoading = false;
      notifyListeners();
      return false;
    }
  }

  Future<void> signOut() async {
    await _repo.signOut();
    _profile = null;
    notifyListeners();
  }

  Future<void> updateColor(String colorHex) async {
    final p = _profile;
    if (p == null) return;
    await _repo.updateProfile(displayName: p.displayName, colorHex: colorHex);
    await loadAll();
  }

  Future<void> updateDisplayName(String displayName) async {
    final p = _profile;
    final trimmed = displayName.trim();
    if (p == null || trimmed.isEmpty) return;
    _isLoading = true;
    _errorMessage = null;
    notifyListeners();
    try {
      await _repo.updateProfile(displayName: trimmed, colorHex: p.colorHex);
      _infoMessage = 'Имя профиля обновлено.';
      await loadAll();
    } catch (e) {
      _errorMessage = 'Не удалось обновить имя: $e';
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<void> createClub(String name) async {
    if (name.trim().isEmpty) return;
    _isLoading = true;
    _errorMessage = null;
    notifyListeners();
    try {
      await _repo.createClub(
        name: name,
        colorHex: _profile?.colorHex ?? '#059669',
      );
      _infoMessage = 'Клуб «${name.trim()}» создан!';
      await loadAll();
    } catch (e) {
      _errorMessage = 'Не удалось создать клуб: $e';
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<void> joinClub(String inviteCode) async {
    if (inviteCode.trim().isEmpty) return;
    _isLoading = true;
    _errorMessage = null;
    notifyListeners();
    try {
      final ok = await _repo.joinClubByInviteCode(inviteCode);
      if (!ok) {
        _errorMessage = 'Клуб с таким кодом не найден.';
      } else {
        _infoMessage = 'Вы вступили в велоклуб!';
      }
      await loadAll();
    } catch (e) {
      _errorMessage = 'Ошибка вступления в клуб: $e';
      _isLoading = false;
      notifyListeners();
    }
  }
}
