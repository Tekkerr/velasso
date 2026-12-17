import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:velasso/core/utils/formatters.dart';
import 'package:velasso/data/repositories/velasso_repository.dart';
import 'package:velasso/data/services/supabase_service.dart';
import 'package:velasso/domain/models/dodofo_models.dart';
import 'package:velasso/domain/models/onelap_models.dart';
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

  OnelapConnectionStatus _onelapStatus = const OnelapConnectionStatus();
  OnelapConnectionStatus get onelapStatus => _onelapStatus;

  bool _isOnelapBusy = false;
  bool get isOnelapBusy => _isOnelapBusy;

  int _onelapSyncDone = 0;
  int get onelapSyncDone => _onelapSyncDone;

  int _onelapSyncTotal = 0;
  int get onelapSyncTotal => _onelapSyncTotal;

  final List<String> _syncBanners = <String>[];
  String? _autoSyncAttemptedForUserId;
  DateTime? _lastAutoSyncAt;

  DodofoConnectionStatus _dodofoStatus = const DodofoConnectionStatus();
  DodofoConnectionStatus get dodofoStatus => _dodofoStatus;

  bool _isDodofoBusy = false;
  bool get isDodofoBusy => _isDodofoBusy;

  int _dodofoSyncDone = 0;
  int get dodofoSyncDone => _dodofoSyncDone;

  int _dodofoSyncTotal = 0;
  int get dodofoSyncTotal => _dodofoSyncTotal;

  String? _dodofoCaptchaToken;
  String? _dodofoCaptchaQuestion;
  String? get dodofoCaptchaQuestion => _dodofoCaptchaQuestion;

  String? _dodofoAutoSyncAttemptedForUserId;
  DateTime? _lastDodofoAutoSyncAt;

  String? consumeOnelapBanner() {
    if (_syncBanners.isEmpty) return null;
    final msg = _syncBanners.join('\n');
    _syncBanners.clear();
    return msg;
  }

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
      if (_repo.isAuthenticated) {
        try {
          _onelapStatus = await _repo.fetchOnelapStatus();
        } catch (_) {}
        try {
          _dodofoStatus = await _repo.fetchDodofoStatus();
        } catch (_) {}
      } else {
        _onelapStatus = const OnelapConnectionStatus();
        _autoSyncAttemptedForUserId = null;
        _lastAutoSyncAt = null;
        _dodofoStatus = const DodofoConnectionStatus();
        _dodofoCaptchaToken = null;
        _dodofoCaptchaQuestion = null;
        _dodofoAutoSyncAttemptedForUserId = null;
        _lastDodofoAutoSyncAt = null;
      }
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

    if (_repo.isAuthenticated &&
        ((_onelapStatus.connected &&
                _onelapStatus.autoSyncEnabled &&
                !_onelapStatus.needsReauth) ||
            (_dodofoStatus.connected &&
                _dodofoStatus.autoSyncEnabled &&
                !_dodofoStatus.needsReauth))) {
      unawaited(triggerAutoSyncIfEligible());
    }
  }

  Future<void> initializeAutoSync() async {
    if (!_repo.isCloudConfigured || !_repo.isAuthenticated) return;
    try {
      _onelapStatus = await _repo.fetchOnelapStatus();
    } catch (_) {}
    try {
      _dodofoStatus = await _repo.fetchDodofoStatus();
    } catch (_) {}
    notifyListeners();
    await triggerAutoSyncIfEligible();
  }

  Future<void> triggerAutoSyncIfEligible() async {
    final uid = _repo.currentUserId;
    if (uid == null || !_repo.isAuthenticated) return;

    final now = DateTime.now();

    if (_onelapStatus.connected &&
        _onelapStatus.autoSyncEnabled &&
        !_onelapStatus.needsReauth &&
        !_isOnelapBusy) {
      final onCooldown = _autoSyncAttemptedForUserId == uid &&
          _lastAutoSyncAt != null &&
          now.difference(_lastAutoSyncAt!) < const Duration(minutes: 10);
      if (!onCooldown) {
        _autoSyncAttemptedForUserId = uid;
        _lastAutoSyncAt = now;
        await syncOnelapNow(silent: true);
      }
    }

    if (_dodofoStatus.connected &&
        _dodofoStatus.autoSyncEnabled &&
        !_dodofoStatus.needsReauth &&
        !_isDodofoBusy) {
      final onCooldown = _dodofoAutoSyncAttemptedForUserId == uid &&
          _lastDodofoAutoSyncAt != null &&
          now.difference(_lastDodofoAutoSyncAt!) < const Duration(minutes: 10);
      if (!onCooldown) {
        _dodofoAutoSyncAttemptedForUserId = uid;
        _lastDodofoAutoSyncAt = now;
        await syncDodofoNow(silent: true);
      }
    }
  }

  Future<bool> connectOnelap({
    required String account,
    required String password,
  }) async {
    final trimmed = account.trim();
    if (trimmed.isEmpty || password.isEmpty || _isOnelapBusy) return false;
    _isOnelapBusy = true;
    _errorMessage = null;
    _infoMessage = null;
    notifyListeners();

    try {
      _onelapStatus = await _repo.connectOnelap(
        account: trimmed,
        password: password,
        autoSyncEnabled: true,
      );
      _autoSyncAttemptedForUserId = _repo.currentUserId;
      _lastAutoSyncAt = DateTime.now();
      _infoMessage =
          'OnelapFit подключён (${_onelapStatus.accountLabel ?? trimmed}). Загружаем заезды за 14 дней...';
      _isOnelapBusy = false;
      notifyListeners();
      await syncOnelapNow(silent: false);
      return true;
    } catch (e) {
      _errorMessage = '$e'.replaceFirst('Bad state: ', '');
      _isOnelapBusy = false;
      notifyListeners();
      return false;
    }
  }

  Future<void> syncOnelapNow({bool silent = false}) async {
    if (!_repo.isAuthenticated || _isOnelapBusy) return;
    _isOnelapBusy = true;
    _onelapSyncDone = 0;
    _onelapSyncTotal = 0;
    if (!silent) {
      _errorMessage = null;
      _infoMessage = null;
    }
    notifyListeners();

    try {
      final summary = await _repo.syncOnelapRides(
        days: 14,
        onProgress: (done, total) {
          _onelapSyncDone = done;
          _onelapSyncTotal = total;
          notifyListeners();
        },
      );

      if (summary.updatedStatus != null) {
        _onelapStatus = summary.updatedStatus!;
      } else if (summary.needsReauth) {
        _onelapStatus = _onelapStatus.copyWith(
          lastSyncStatus: 'token_expired',
          lastSyncError: summary.errorMessage,
        );
      }

      if (summary.needsReauth) {
        if (!silent) {
          _errorMessage =
              summary.errorMessage ?? 'Сессия OnelapFit истекла. Введите пароль повторно.';
        }
      } else if (summary.importedCount > 0) {
        final areaStr = summary.claimedAreaM2 > 0
            ? ' (+${formatArea(summary.claimedAreaM2)})'
            : '';
        final rateNote = summary.rateLimitedRemaining > 0
            ? ' Осталось ${summary.rateLimitedRemaining} треков на следующий день (лимит 30/24 ч).'
            : '';
        final msg =
            'OnelapFit: загружено ${summary.importedCount} заезд(ов)$areaStr.$rateNote';
        if (silent) {
          _syncBanners.add(msg);
        } else {
          _infoMessage = msg;
        }
        await loadAll();
        onDataMutated?.call();
      } else if (summary.rateLimitedRemaining > 0) {
        if (!silent) {
          _infoMessage = summary.errorMessage ??
              'Достигнут суточный лимит Velasso (30 новых заездов за 24 ч).';
        }
      } else if (summary.failedCount > 0) {
        if (!silent) {
          _errorMessage =
              'OnelapFit: не удалось загрузить ${summary.failedCount} трек(ов). ${summary.errorMessage ?? ''}'
                  .trim();
        }
      } else if (!silent) {
        if (summary.duplicateCount > 0 || summary.skippedNoGpsCount > 0) {
          _infoMessage =
              'OnelapFit синхронизирован: новых треков нет (дублей: ${summary.duplicateCount}, без GPS: ${summary.skippedNoGpsCount}).';
        } else {
          _infoMessage = 'OnelapFit: все треки за 14 дней уже синхронизированы.';
        }
      }
    } catch (e) {
      if (!silent) {
        _errorMessage = 'Ошибка синхронизации OnelapFit: $e';
      }
    } finally {
      _isOnelapBusy = false;
      _onelapSyncDone = 0;
      _onelapSyncTotal = 0;
      notifyListeners();
    }
  }

  Future<void> setOnelapAutoSync(bool enabled) async {
    if (!_repo.isAuthenticated || _isOnelapBusy) return;
    _isOnelapBusy = true;
    _errorMessage = null;
    notifyListeners();
    try {
      _onelapStatus = await _repo.updateOnelapSettings(autoSyncEnabled: enabled);
      _infoMessage = enabled
          ? 'Автосинхронизация OnelapFit при открытии включена.'
          : 'Автосинхронизация OnelapFit отключена (можно запускать вручную).';
    } catch (e) {
      _errorMessage = 'Не удалось обновить настройку OnelapFit: $e';
    } finally {
      _isOnelapBusy = false;
      notifyListeners();
    }
  }

  Future<void> disconnectOnelap() async {
    if (!_repo.isAuthenticated || _isOnelapBusy) return;
    _isOnelapBusy = true;
    _errorMessage = null;
    _infoMessage = null;
    notifyListeners();
    try {
      _onelapStatus = await _repo.disconnectOnelap();
      _autoSyncAttemptedForUserId = null;
      _lastAutoSyncAt = null;
      _infoMessage = 'Аккаунт OnelapFit отключён от Velasso.';
    } catch (e) {
      _errorMessage = 'Не удалось отключить OnelapFit: $e';
    } finally {
      _isOnelapBusy = false;
      notifyListeners();
    }
  }

  Future<bool> connectDodofo({
    required String email,
    required String password,
    String? captchaAnswer,
  }) async {
    final trimmed = email.trim();
    if (trimmed.isEmpty || password.isEmpty || _isDodofoBusy) return false;
    _isDodofoBusy = true;
    _errorMessage = null;
    _infoMessage = null;
    notifyListeners();

    try {
      _dodofoStatus = await _repo.connectDodofo(
        email: trimmed,
        password: password,
        captchaToken: _dodofoCaptchaToken,
        captchaAnswer: captchaAnswer,
        autoSyncEnabled: true,
      );
      _dodofoCaptchaToken = null;
      _dodofoCaptchaQuestion = null;
      _dodofoAutoSyncAttemptedForUserId = _repo.currentUserId;
      _lastDodofoAutoSyncAt = DateTime.now();
      _infoMessage =
          'Dodofo подключён (${_dodofoStatus.accountLabel ?? trimmed}). Загружаем велозаезды за 14 дней...';
      _isDodofoBusy = false;
      notifyListeners();
      await syncDodofoNow(silent: false);
      return true;
    } on DodofoCaptchaRequiredException catch (e) {
      _dodofoCaptchaToken = e.captchaToken;
      _dodofoCaptchaQuestion = e.captchaQuestion;
      _errorMessage = '${e.message} Введите ответ на проверочный вопрос.';
      _isDodofoBusy = false;
      notifyListeners();
      return false;
    } catch (e) {
      _errorMessage = '$e'.replaceFirst('Bad state: ', '');
      _isDodofoBusy = false;
      notifyListeners();
      return false;
    }
  }

  Future<void> syncDodofoNow({bool silent = false}) async {
    if (!_repo.isAuthenticated || _isDodofoBusy) return;
    _isDodofoBusy = true;
    _dodofoSyncDone = 0;
    _dodofoSyncTotal = 0;
    if (!silent) {
      _errorMessage = null;
      _infoMessage = null;
    }
    notifyListeners();

    try {
      final summary = await _repo.syncDodofoRides(
        days: 14,
        onProgress: (done, total) {
          _dodofoSyncDone = done;
          _dodofoSyncTotal = total;
          notifyListeners();
        },
      );

      if (summary.updatedStatus != null) {
        _dodofoStatus = summary.updatedStatus!;
      } else if (summary.needsReauth) {
        _dodofoStatus = _dodofoStatus.copyWith(
          lastSyncStatus: 'token_expired',
          lastSyncError: summary.errorMessage,
        );
      }

      if (summary.needsReauth) {
        if (!silent) {
          _errorMessage =
              summary.errorMessage ?? 'Сессия Dodofo истекла. Введите пароль повторно.';
        }
      } else if (summary.importedCount > 0) {
        final areaStr = summary.claimedAreaM2 > 0
            ? ' (+${formatArea(summary.claimedAreaM2)})'
            : '';
        final rateNote = summary.rateLimitedRemaining > 0
            ? ' Осталось ${summary.rateLimitedRemaining} треков на следующий день (лимит 30/24 ч).'
            : '';
        final msg =
            'Dodofo: загружено ${summary.importedCount} заезд(ов)$areaStr.$rateNote';
        if (silent) {
          _syncBanners.add(msg);
        } else {
          _infoMessage = msg;
        }
        await loadAll();
        onDataMutated?.call();
      } else if (summary.rateLimitedRemaining > 0) {
        if (!silent) {
          _infoMessage = summary.errorMessage ??
              'Достигнут суточный лимит Velasso (30 новых заездов за 24 ч).';
        }
      } else if (summary.failedCount > 0) {
        if (!silent) {
          _errorMessage =
              'Dodofo: не удалось загрузить ${summary.failedCount} трек(ов). ${summary.errorMessage ?? ''}'
                  .trim();
        }
      } else if (!silent) {
        if (summary.duplicateCount > 0 || summary.skippedNoGpsCount > 0) {
          _infoMessage =
              'Dodofo синхронизирован: новых треков нет (дублей: ${summary.duplicateCount}, без GPS: ${summary.skippedNoGpsCount}).';
        } else {
          _infoMessage = 'Dodofo: все велозаезды за 14 дней уже синхронизированы.';
        }
      }
    } catch (e) {
      if (!silent) {
        _errorMessage = 'Ошибка синхронизации Dodofo: $e';
      }
    } finally {
      _isDodofoBusy = false;
      _dodofoSyncDone = 0;
      _dodofoSyncTotal = 0;
      notifyListeners();
    }
  }

  Future<void> setDodofoAutoSync(bool enabled) async {
    if (!_repo.isAuthenticated || _isDodofoBusy) return;
    _isDodofoBusy = true;
    _errorMessage = null;
    notifyListeners();
    try {
      _dodofoStatus = await _repo.updateDodofoSettings(autoSyncEnabled: enabled);
      _infoMessage = enabled
          ? 'Автосинхронизация Dodofo при открытии включена.'
          : 'Автосинхронизация Dodofo отключена (можно запускать вручную).';
    } catch (e) {
      _errorMessage = 'Не удалось обновить настройку Dodofo: $e';
    } finally {
      _isDodofoBusy = false;
      notifyListeners();
    }
  }

  Future<void> disconnectDodofo() async {
    if (!_repo.isAuthenticated || _isDodofoBusy) return;
    _isDodofoBusy = true;
    _errorMessage = null;
    _infoMessage = null;
    notifyListeners();
    try {
      _dodofoStatus = await _repo.disconnectDodofo();
      _dodofoCaptchaToken = null;
      _dodofoCaptchaQuestion = null;
      _dodofoAutoSyncAttemptedForUserId = null;
      _lastDodofoAutoSyncAt = null;
      _infoMessage = 'Аккаунт Dodofo отключён от Velasso.';
    } catch (e) {
      _errorMessage = 'Не удалось отключить Dodofo: $e';
    } finally {
      _isDodofoBusy = false;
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
    _onelapStatus = const OnelapConnectionStatus();
    _autoSyncAttemptedForUserId = null;
    _lastAutoSyncAt = null;
    _dodofoStatus = const DodofoConnectionStatus();
    _dodofoCaptchaToken = null;
    _dodofoCaptchaQuestion = null;
    _dodofoAutoSyncAttemptedForUserId = null;
    _lastDodofoAutoSyncAt = null;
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
