import 'package:flutter/foundation.dart';
import 'package:velasso/data/services/supabase_service.dart';
import 'package:velasso/domain/models/dodofo_models.dart';
import 'package:velasso/domain/models/loop_capture_result.dart';
import 'package:velasso/domain/models/onelap_models.dart';
import 'package:velasso/domain/models/parsed_ride.dart';
import 'package:velasso/domain/models/territory_models.dart';
import 'package:velasso/domain/models/track_point.dart';
import 'package:velasso/domain/use_cases/loop_detector.dart';
import 'package:velasso/domain/use_cases/ride_file_parser.dart';

class ParsedRideWithLoop {
  const ParsedRideWithLoop({
    required this.ride,
    required this.loopResult,
    required this.rawBytes,
    required this.fileExtension,
  });

  final ParsedRide ride;
  final LoopCaptureResult loopResult;
  final Uint8List? rawBytes;
  final String? fileExtension;
}

class VelassoRepository {
  VelassoRepository({required SupabaseService supabaseService})
      : _supabase = supabaseService;

  final SupabaseService _supabase;

  bool get isCloudConfigured => _supabase.isReady;
  bool get isAuthenticated => _supabase.currentUser != null;
  String? get currentUserId => _supabase.currentUser?.id;
  String? get currentUserEmail => _supabase.currentUser?.email;

  Stream<dynamic> get authChanges => _supabase.authStateChanges;

  ParsedRideWithLoop parseRideFile({
    required Uint8List bytes,
    required String fileName,
  }) {
    return _parseRideFileOnWorker(
      _ParseArgs(
        bytes: bytes,
        fileName: fileName,
      ),
    );
  }

  /// Offloads heavy FIT/GPX decoding and loop detection to a background Isolate
  /// on mobile/desktop so the UI stays at 60-120 FPS.
  Future<ParsedRideWithLoop> parseRideFileAsync({
    required Uint8List bytes,
    required String fileName,
  }) {
    final args = _ParseArgs(
      bytes: bytes,
      fileName: fileName,
    );
    if (kIsWeb) {
      return Future<ParsedRideWithLoop>.microtask(() => _parseRideFileOnWorker(args));
    }
    return compute(_parseRideFileOnWorker, args);
  }

  ParsedRideWithLoop prepareRecordedRide({
    required List<TrackPoint> points,
    required String title,
  }) {
    final ride = buildRideFromRecordedPoints(points, title: title);
    final loop = detectStreetLoop(
      ride.points.map((p) => p.point).toList(growable: false),
    );

    return ParsedRideWithLoop(
      ride: ride,
      loopResult: loop,
      rawBytes: null,
      fileExtension: null,
    );
  }

  Future<RideSubmissionResult> submitParsedRide(ParsedRideWithLoop prepared) async {
    if (!isAuthenticated) {
      throw StateError('Войдите в аккаунт на вкладке «Профиль», чтобы захватить кварталы.');
    }

    String? storagePath;
    if (prepared.rawBytes != null && prepared.fileExtension != null) {
      storagePath = await _supabase.uploadRawRideFile(
        bytes: prepared.rawBytes!,
        fileHash: prepared.ride.fileHash,
        extension: prepared.fileExtension!,
      );
    }

    return _supabase.submitRideAndClaimTerritory(
      ride: prepared.ride,
      loopResult: prepared.loopResult,
      storagePath: storagePath,
    );
  }

  Future<List<TerritoryFeature>> fetchMapTerritories({
    required double minLng,
    required double minLat,
    required double maxLng,
    required double maxLat,
    required MapLayerMode mode,
  }) {
    return _supabase.fetchMapTerritories(
      minLng: minLng,
      minLat: minLat,
      maxLng: maxLng,
      maxLat: maxLat,
      mode: mode,
    );
  }

  Future<List<RideRecord>> fetchMyRides() => _supabase.fetchMyRides();
  Future<List<ReclaimTarget>> fetchMyReclaimTargets() =>
      _supabase.fetchMyReclaimTargets();
  Future<void> deleteRide(String rideId) => _supabase.deleteRide(rideId);
  Future<RiderShowcase?> fetchRiderShowcase(String userId) =>
      _supabase.fetchRiderShowcase(userId);
  Future<List<ClubMapOverview>> fetchClubsOverview() =>
      _supabase.fetchClubsOverview();
  Future<TournamentStandings> fetchTournamentStandings() =>
      _supabase.fetchTournamentStandings();
  Future<AdminDashboardData?> fetchAdminDashboard() =>
      _supabase.fetchAdminDashboard();
  Future<void> adminModerateRide({String? rideId, required String action}) =>
      _supabase.adminModerateRide(rideId: rideId, action: action);
  Future<List<BattleEvent>> fetchRecentBattles() =>
      _supabase.fetchRecentBattles();
  Future<RiderProfile?> fetchCurrentProfile() => _supabase.fetchCurrentProfile();
  Future<List<RiderProfile>> fetchLeaderboard() => _supabase.fetchLeaderboard();
  Future<List<ClubSummary>> fetchClubs() => _supabase.fetchClubs();

  Future<void> signIn({required String email, required String password}) =>
      _supabase.signInWithPassword(email: email, password: password);

  Future<void> signUp({
    required String email,
    required String password,
    required String displayName,
  }) =>
      _supabase.signUp(
        email: email,
        password: password,
        displayName: displayName,
      );

  Future<void> signOut() => _supabase.signOut();

  Future<SocialAuthStatus> fetchSocialAuthStatus() =>
      _supabase.fetchSocialAuthStatus();

  Future<TelegramAuthInit> startTelegramAuth() => _supabase.startTelegramAuth();

  Future<String> pollTelegramAuth(String state) =>
      _supabase.pollTelegramAuth(state);

  Uri buildYandexAuthUri() => _supabase.buildYandexAuthUri();

  Future<bool> signInWithGoogle() => _supabase.signInWithGoogle();

  Future<void> updateProfile({
    required String displayName,
    required String colorHex,
    bool? isPublicProfile,
  }) =>
      _supabase.updateProfile(
        displayName: displayName,
        colorHex: colorHex,
        isPublicProfile: isPublicProfile,
      );

  Future<void> createClub({required String name, required String colorHex}) =>
      _supabase.createClub(name: name, colorHex: colorHex);

  Future<bool> joinClubByInviteCode(String inviteCode) =>
      _supabase.joinClubByInviteCode(inviteCode);

  Future<OnelapConnectionStatus> fetchOnelapStatus() =>
      _supabase.fetchOnelapStatus();

  Future<OnelapConnectionStatus> connectOnelap({
    required String account,
    required String password,
    bool autoSyncEnabled = true,
  }) =>
      _supabase.connectOnelap(
        account: account,
        password: password,
        autoSyncEnabled: autoSyncEnabled,
      );

  Future<OnelapConnectionStatus> disconnectOnelap() =>
      _supabase.disconnectOnelap();

  Future<OnelapConnectionStatus> updateOnelapSettings({
    required bool autoSyncEnabled,
  }) =>
      _supabase.updateOnelapSettings(autoSyncEnabled: autoSyncEnabled);

  Future<OnelapSyncSummary> syncOnelapRides({
    int days = 14,
    bool includeSynced = false,
    void Function(int processed, int total)? onProgress,
  }) async {
    if (!isAuthenticated) {
      throw StateError('Войдите в аккаунт для синхронизации OnelapFit.');
    }

    final OnelapPendingResult pendingResult;
    try {
      pendingResult = await _supabase.fetchOnelapPendingActivities(
        days: days,
        includeSynced: includeSynced,
      );
    } on OnelapTokenExpiredException catch (e) {
      return OnelapSyncSummary(
        totalFound: 0,
        importedCount: 0,
        duplicateCount: 0,
        skippedNoGpsCount: 0,
        failedCount: 0,
        rateLimitedRemaining: 0,
        claimedAreaM2: 0,
        needsReauth: true,
        errorMessage: e.message,
      );
    }

    final pending = pendingResult.pending;
    if (pending.isEmpty) {
      final updated = await _supabase.markOnelapSynced(
        fileKeys: const <String>[],
        importedCount: 0,
        status: 'ok',
      );
      return OnelapSyncSummary(
        totalFound: 0,
        importedCount: 0,
        duplicateCount: 0,
        skippedNoGpsCount: 0,
        failedCount: 0,
        rateLimitedRemaining: 0,
        claimedAreaM2: 0,
        updatedStatus: updated,
      );
    }

    final completedKeys = <String>[];
    var importedCount = 0;
    var duplicateCount = 0;
    var skippedNoGpsCount = 0;
    var failedCount = 0;
    var rateLimitedRemaining = 0;
    var claimedAreaM2 = 0.0;
    String? firstError;

    for (var i = 0; i < pending.length; i++) {
      final item = pending[i];
      onProgress?.call(i, pending.length);

      try {
        final bytes = await _supabase.downloadOnelapFitBytes(
          fileKey: item.fileKey,
          days: days,
        );
        final ParsedRideWithLoop prepared;
        try {
          prepared = await parseRideFileAsync(
            bytes: bytes,
            fileName: item.fileName,
          );
        } on RideParseException {
          skippedNoGpsCount++;
          completedKeys.add(item.fileKey);
          continue;
        }

        final result = await submitParsedRide(prepared);
        switch (result) {
          case RideClaimed():
            importedCount++;
            claimedAreaM2 += result.effectiveGainM2;
            completedKeys.add(item.fileKey);
          case RideDuplicate():
            duplicateCount++;
            completedKeys.add(item.fileKey);
        }
      } on OnelapTokenExpiredException catch (e) {
        final updated = await _supabase.markOnelapSynced(
          fileKeys: completedKeys,
          importedCount: importedCount,
          status: 'token_expired',
          errorMessage: e.message,
        );
        return OnelapSyncSummary(
          totalFound: pending.length,
          importedCount: importedCount,
          duplicateCount: duplicateCount,
          skippedNoGpsCount: skippedNoGpsCount,
          failedCount: failedCount,
          rateLimitedRemaining: 0,
          claimedAreaM2: claimedAreaM2,
          needsReauth: true,
          errorMessage: e.message,
          updatedStatus: updated,
        );
      } catch (e) {
        final msg = e.toString();
        if (msg.contains('Daily ride upload limit reached')) {
          rateLimitedRemaining = pending.length - i;
          firstError ??=
              'Достигнут суточный лимит Velasso (30 новых заездов за 24 ч). Остальные ($rateLimitedRemaining) догрузятся позже.';
          break;
        }
        failedCount++;
        firstError ??= msg;
      }
    }

    onProgress?.call(pending.length, pending.length);

    final status = (failedCount > 0 && importedCount == 0 && duplicateCount == 0)
        ? 'error'
        : 'ok';
    final updatedStatus = await _supabase.markOnelapSynced(
      fileKeys: completedKeys,
      importedCount: importedCount,
      status: status,
      errorMessage: firstError,
    );

    return OnelapSyncSummary(
      totalFound: pending.length,
      importedCount: importedCount,
      duplicateCount: duplicateCount,
      skippedNoGpsCount: skippedNoGpsCount,
      failedCount: failedCount,
      rateLimitedRemaining: rateLimitedRemaining,
      claimedAreaM2: claimedAreaM2,
      errorMessage: firstError,
      updatedStatus: updatedStatus,
    );
  }

  Future<DodofoConnectionStatus> fetchDodofoStatus() =>
      _supabase.fetchDodofoStatus();

  Future<DodofoConnectionStatus> connectDodofo({
    required String email,
    required String password,
    String? captchaToken,
    String? captchaAnswer,
    bool autoSyncEnabled = true,
  }) =>
      _supabase.connectDodofo(
        email: email,
        password: password,
        captchaToken: captchaToken,
        captchaAnswer: captchaAnswer,
        autoSyncEnabled: autoSyncEnabled,
      );

  Future<DodofoConnectionStatus> disconnectDodofo() =>
      _supabase.disconnectDodofo();

  Future<DodofoConnectionStatus> updateDodofoSettings({
    required bool autoSyncEnabled,
  }) =>
      _supabase.updateDodofoSettings(autoSyncEnabled: autoSyncEnabled);

  Future<DodofoSyncSummary> syncDodofoRides({
    int days = 14,
    bool includeSynced = false,
    void Function(int processed, int total)? onProgress,
  }) async {
    if (!isAuthenticated) {
      throw StateError('Войдите в аккаунт для синхронизации Dodofo.');
    }

    final DodofoPendingResult pendingResult;
    try {
      pendingResult = await _supabase.fetchDodofoPendingActivities(
        days: days,
        includeSynced: includeSynced,
      );
    } on DodofoTokenExpiredException catch (e) {
      return DodofoSyncSummary(
        totalFound: 0,
        importedCount: 0,
        duplicateCount: 0,
        skippedNoGpsCount: 0,
        failedCount: 0,
        rateLimitedRemaining: 0,
        claimedAreaM2: 0,
        needsReauth: true,
        errorMessage: e.message,
      );
    }

    final pending = pendingResult.pending;
    if (pending.isEmpty) {
      final updated = await _supabase.markDodofoSynced(
        activityIds: const <String>[],
        importedCount: 0,
        status: 'ok',
      );
      return DodofoSyncSummary(
        totalFound: 0,
        importedCount: 0,
        duplicateCount: 0,
        skippedNoGpsCount: 0,
        failedCount: 0,
        rateLimitedRemaining: 0,
        claimedAreaM2: 0,
        updatedStatus: updated,
      );
    }

    final completedIds = <String>[];
    var importedCount = 0;
    var duplicateCount = 0;
    var skippedNoGpsCount = 0;
    var failedCount = 0;
    var rateLimitedRemaining = 0;
    var claimedAreaM2 = 0.0;
    String? firstError;

    for (var i = 0; i < pending.length; i++) {
      final item = pending[i];
      onProgress?.call(i, pending.length);

      try {
        final track = await _supabase.downloadDodofoTrack(
          activityId: item.activityId,
          fallbackFileName: item.fileName,
        );
        final ParsedRideWithLoop prepared;
        try {
          prepared = await parseRideFileAsync(
            bytes: track.bytes,
            fileName: track.fileName,
          );
        } on RideParseException {
          skippedNoGpsCount++;
          completedIds.add(item.activityId);
          continue;
        }

        final result = await submitParsedRide(prepared);
        switch (result) {
          case RideClaimed():
            importedCount++;
            claimedAreaM2 += result.effectiveGainM2;
            completedIds.add(item.activityId);
          case RideDuplicate():
            duplicateCount++;
            completedIds.add(item.activityId);
        }
      } on DodofoTokenExpiredException catch (e) {
        final updated = await _supabase.markDodofoSynced(
          activityIds: completedIds,
          importedCount: importedCount,
          status: 'token_expired',
          errorMessage: e.message,
        );
        return DodofoSyncSummary(
          totalFound: pending.length,
          importedCount: importedCount,
          duplicateCount: duplicateCount,
          skippedNoGpsCount: skippedNoGpsCount,
          failedCount: failedCount,
          rateLimitedRemaining: 0,
          claimedAreaM2: claimedAreaM2,
          needsReauth: true,
          errorMessage: e.message,
          updatedStatus: updated,
        );
      } catch (e) {
        final msg = e.toString();
        if (msg.contains('Daily ride upload limit reached')) {
          rateLimitedRemaining = pending.length - i;
          firstError ??=
              'Достигнут суточный лимит Velasso (30 новых заездов за 24 ч). Остальные ($rateLimitedRemaining) догрузятся позже.';
          break;
        }
        failedCount++;
        firstError ??= msg;
      }
    }

    onProgress?.call(pending.length, pending.length);

    final status = (failedCount > 0 && importedCount == 0 && duplicateCount == 0)
        ? 'error'
        : 'ok';
    final updatedStatus = await _supabase.markDodofoSynced(
      activityIds: completedIds,
      importedCount: importedCount,
      status: status,
      errorMessage: firstError,
    );

    return DodofoSyncSummary(
      totalFound: pending.length,
      importedCount: importedCount,
      duplicateCount: duplicateCount,
      skippedNoGpsCount: skippedNoGpsCount,
      failedCount: failedCount,
      rateLimitedRemaining: rateLimitedRemaining,
      claimedAreaM2: claimedAreaM2,
      errorMessage: firstError,
      updatedStatus: updatedStatus,
    );
  }
}

class _ParseArgs {
  const _ParseArgs({
    required this.bytes,
    required this.fileName,
  });
  final Uint8List bytes;
  final String fileName;
}

ParsedRideWithLoop _parseRideFileOnWorker(_ParseArgs args) {
  final lower = args.fileName.toLowerCase();
  final fallbackTitle =
      args.fileName.replaceAll(RegExp(r'\.(fit|gpx)$', caseSensitive: false), '');
  final ParsedRide ride;
  final String ext;

  if (lower.endsWith('.fit')) {
    ride = parseFitBytes(args.bytes, fallbackTitle: fallbackTitle);
    ext = 'fit';
  } else if (lower.endsWith('.gpx')) {
    ride = parseGpxBytes(args.bytes, fallbackTitle: fallbackTitle);
    ext = 'gpx';
  } else {
    throw const RideParseException('Поддерживаются только файлы .FIT и .GPX.');
  }

  final loop = detectStreetLoop(
    ride.points.map((p) => p.point).toList(growable: false),
  );

  return ParsedRideWithLoop(
    ride: ride,
    loopResult: loop,
    rawBytes: args.bytes,
    fileExtension: ext,
  );
}
