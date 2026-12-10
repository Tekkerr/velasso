import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:velasso/data/repositories/velasso_repository.dart';
import 'package:velasso/data/services/supabase_service.dart';
import 'package:velasso/domain/models/territory_models.dart';

class ProfileViewModel extends ChangeNotifier {
  ProfileViewModel({
    required VelassoRepository repository,
    this.onDataMutated,
  }) : _repo = repository {
    _authSub = _repo.authChanges.listen((_) {
      loadAll();
    });
  }

  final VelassoRepository _repo;
  final VoidCallback? onDataMutated;
  StreamSubscription<dynamic>? _authSub;
  Timer? _tgPollTimer;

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

  TournamentStandings _tournament =
      const TournamentStandings(entries: <TournamentEntry>[]);
  TournamentStandings get tournament => _tournament;

  AdminDashboardData? _adminDashboard;
  AdminDashboardData? get adminDashboard => _adminDashboard;

  bool _isModerating = false;
  bool get isModerating => _isModerating;

  List<ClubSummary> _clubs = const <ClubSummary>[];
  List<ClubSummary> get clubs => _clubs;

  List<BattleEvent> _battles = const <BattleEvent>[];
  List<BattleEvent> get battles => _battles;

  SocialAuthStatus _socialStatus = const SocialAuthStatus();
  SocialAuthStatus get socialStatus => _socialStatus;

  String? _pendingTelegramState;
  String? _pendingTelegramBotUrl;
  String? get pendingTelegramBotUrl => _pendingTelegramBotUrl;
  bool get isWaitingTelegram => _pendingTelegramState != null;

  bool _isLoading = false;
  bool get isLoading => _isLoading;

  String? _errorMessage;
  String? get errorMessage => _errorMessage;

  String? _infoMessage;
  String? get infoMessage => _infoMessage;

  bool get isCloudConfigured => _repo.isCloudConfigured;
  bool get isAuthenticated => _repo.isAuthenticated;
  String? get currentUserEmail => _repo.currentUserEmail;

  @override
  void dispose() {
    _tgPollTimer?.cancel();
    _authSub?.cancel();
    super.dispose();
  }

  Future<void> loadAll() async {
    _isLoading = true;
    _errorMessage = null;
    notifyListeners();

    try {
      _profile = await _repo.fetchCurrentProfile();
      _tournament = await _repo.fetchTournamentStandings();
      _leaderboard = await _repo.fetchLeaderboard();
      _clubs = await _repo.fetchClubs();
      _battles = await _repo.fetchRecentBattles();
      _socialStatus = await _repo.fetchSocialAuthStatus();
      if (_profile?.isAdmin == true) {
        _adminDashboard = await _repo.fetchAdminDashboard();
      } else {
        _adminDashboard = null;
      }
    } catch (e) {
      _errorMessage = 'Ошибка загрузки данных профиля: $e';
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<void> moderateRide({
    String? rideId,
    required String action,
  }) async {
    if (_profile?.isAdmin != true || _isModerating) return;
    _isModerating = true;
    _errorMessage = null;
    _infoMessage = null;
    notifyListeners();

    try {
      await _repo.adminModerateRide(rideId: rideId, action: action);
      _infoMessage = switch (action) {
        'approve_ride' => 'Захват территории одобрен, карта и очки пересчитаны.',
        'strip_territory' => 'Захват территории с заезда снят, карта и очки пересчитаны.',
        'archive' => 'Заезд отправлен в архив, карта и очки пересчитаны.',
        _ => 'Карта территорий и ежедневные очки за радиус пересчитаны.',
      };
      await loadAll();
      onDataMutated?.call();
    } catch (e) {
      _errorMessage = 'Ошибка модерации: $e';
    } finally {
      _isModerating = false;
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
    cancelTelegramLogin();
    await _repo.signOut();
    _profile = null;
    notifyListeners();
  }

  Future<void> startTelegramLogin() async {
    if (!isCloudConfigured) return;
    _isLoading = true;
    _errorMessage = null;
    _infoMessage = null;
    notifyListeners();

    try {
      final init = await _repo.startTelegramAuth();
      _pendingTelegramState = init.state;
      _pendingTelegramBotUrl = init.botUrl;
      _infoMessage = 'Откройте бота в Telegram и нажмите «Start» для подтверждения входа.';
      _isLoading = false;
      notifyListeners();

      await _launchExternalNewTab(Uri.parse(init.botUrl));
      _startTelegramPolling(init.state);
    } catch (e) {
      _errorMessage = '$e'.replaceFirst('Bad state: ', '');
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<void> reopenTelegramBot() async {
    final url = _pendingTelegramBotUrl;
    if (url == null) return;
    await _launchExternalNewTab(Uri.parse(url));
  }

  void cancelTelegramLogin() {
    _tgPollTimer?.cancel();
    _tgPollTimer = null;
    _pendingTelegramState = null;
    _pendingTelegramBotUrl = null;
    notifyListeners();
  }

  void _startTelegramPolling(String state) {
    _tgPollTimer?.cancel();
    var ticks = 0;
    _tgPollTimer = Timer.periodic(const Duration(seconds: 2), (timer) async {
      ticks++;
      if (_pendingTelegramState != state || ticks > 150) {
        timer.cancel();
        if (_pendingTelegramState == state) {
          cancelTelegramLogin();
          _errorMessage = 'Время ожидания входа в Telegram истекло. Попробуйте ещё раз.';
          notifyListeners();
        }
        return;
      }

      try {
        final status = await _repo.pollTelegramAuth(state);
        if (status == 'completed') {
          timer.cancel();
          _pendingTelegramState = null;
          _pendingTelegramBotUrl = null;
          _infoMessage = 'Вход через Telegram выполнен!';
          await loadAll();
        } else if (status == 'expired') {
          timer.cancel();
          cancelTelegramLogin();
          _errorMessage = 'Ссылка входа в Telegram устарела. Нажмите кнопку ещё раз.';
          notifyListeners();
        }
      } catch (_) {}
    });
  }

  Future<void> signInWithYandex() async {
    if (!isCloudConfigured) return;
    _errorMessage = null;
    _infoMessage = null;
    notifyListeners();

    try {
      final uri = _repo.buildYandexAuthUri();
      final ok = await _launchUri(uri);
      if (!ok) {
        _errorMessage = 'Не удалось открыть страницу Яндекс ID.';
        notifyListeners();
      }
    } catch (e) {
      _errorMessage = 'Ошибка входа через Яндекс ID: $e';
      notifyListeners();
    }
  }

  Future<void> signInWithGoogle() async {
    if (!isCloudConfigured) return;
    _isLoading = true;
    _errorMessage = null;
    _infoMessage = null;
    notifyListeners();

    try {
      final started = await _repo.signInWithGoogle();
      if (!started) {
        _errorMessage = 'Не удалось открыть окно авторизации Google.';
      }
    } catch (e) {
      _errorMessage = 'Ошибка входа через Google: $e';
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<bool> _launchUri(Uri uri) {
    return launchUrl(
      uri,
      mode: LaunchMode.externalApplication,
      webOnlyWindowName: '_self',
    );
  }

  Future<bool> _launchExternalNewTab(Uri uri) {
    return launchUrl(
      uri,
      mode: LaunchMode.externalApplication,
      webOnlyWindowName: '_blank',
    );
  }

  Future<void> updateColor(String colorHex) async {
    final p = _profile;
    if (p == null) return;
    await _repo.updateProfile(displayName: p.displayName, colorHex: colorHex);
    await loadAll();
  }

  Future<void> updatePrivacy(bool isPublic) async {
    final p = _profile;
    if (p == null || p.isPublicProfile == isPublic) return;
    _isLoading = true;
    _errorMessage = null;
    notifyListeners();
    try {
      await _repo.updateProfile(
        displayName: p.displayName,
        colorHex: p.colorHex,
        isPublicProfile: isPublic,
      );
      _infoMessage = isPublic
          ? 'Профиль открыт (другие игроки увидят маршруты без 200 м у дома).'
          : 'Профиль закрыт (другие видят только имя и зону).';
      await loadAll();
    } catch (e) {
      _errorMessage = 'Не удалось обновить приватность: $e';
      _isLoading = false;
      notifyListeners();
    }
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
