import 'dart:async';
import 'dart:convert';

import 'package:app_links/app_links.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:velasso/core/config/app_config.dart';
import 'package:velasso/domain/models/dodofo_models.dart';
import 'package:velasso/domain/models/loop_capture_result.dart';
import 'package:velasso/domain/models/onelap_models.dart';
import 'package:velasso/domain/models/parsed_ride.dart';
import 'package:velasso/domain/models/territory_models.dart';
import 'package:velasso/domain/models/track_point.dart';

@immutable
class SocialAuthStatus {
  const SocialAuthStatus({
    this.telegramConfigured = false,
    this.telegramBotUsername,
    this.yandexConfigured = false,
  });

  final bool telegramConfigured;
  final String? telegramBotUsername;
  final bool yandexConfigured;
}

@immutable
class TelegramAuthInit {
  const TelegramAuthInit({
    required this.state,
    required this.botUrl,
    required this.deepLink,
  });

  final String state;
  final String botUrl;
  final String deepLink;
}

class SupabaseService {
  bool _initialized = false;
  StreamSubscription<Uri>? _deepLinkSub;

  bool get isReady => _initialized;

  Future<void> initializeIfConfigured() async {
    if (_initialized || !AppConfig.isConfigured) return;
    await Supabase.initialize(
      url: AppConfig.supabaseUrl,
      publishableKey: AppConfig.supabasePublishableKey,
    );
    _initialized = true;
  }

  SupabaseClient get _client {
    if (!_initialized) {
      throw StateError(
        'Supabase не настроен. Запустите приложение с SUPABASE_URL и SUPABASE_PUBLISHABLE_KEY.',
      );
    }
    return Supabase.instance.client;
  }

  User? get currentUser => _initialized ? _client.auth.currentUser : null;

  Stream<AuthState> get authStateChanges => _initialized
      ? _client.auth.onAuthStateChange
      : const Stream<AuthState>.empty();

  Future<AuthResponse> signInWithPassword({
    required String email,
    required String password,
  }) async {
    return _client.auth.signInWithPassword(
      email: email.trim(),
      password: password,
    );
  }

  Future<AuthResponse> signUp({
    required String email,
    required String password,
    required String displayName,
  }) async {
    return _client.auth.signUp(
      email: email.trim(),
      password: password,
      data: <String, dynamic>{'display_name': displayName.trim()},
    );
  }

  Future<void> signOut() async {
    if (!_initialized) return;
    await _client.auth.signOut();
  }

  Future<bool> signInWithGoogle() async {
    return _client.auth.signInWithOAuth(
      OAuthProvider.google,
      redirectTo: AppConfig.currentAuthRedirectUri(isWeb: kIsWeb),
    );
  }

  Future<bool> completePendingRedirectAuthIfAny() async {
    if (!_initialized) return false;
    return handleIncomingAuthUri(Uri.base);
  }

  void startAuthDeepLinkListener() {
    if (kIsWeb || !_initialized || _deepLinkSub != null) return;
    final appLinks = AppLinks();
    _deepLinkSub = appLinks.uriLinkStream.listen((uri) async {
      try {
        await handleIncomingAuthUri(uri);
      } catch (e) {
        debugPrint('Auth deep-link error: $e');
      }
    });
  }

  Future<bool> handleIncomingAuthUri(Uri uri) async {
    if (!_initialized) return false;
    final tokenHash = uri.queryParameters['velasso_token_hash']?.trim();
    if (tokenHash != null && tokenHash.isNotEmpty) {
      await _client.auth.verifyOTP(
        type: OtpType.magiclink,
        tokenHash: tokenHash,
      );
      return true;
    }

    final tgState = uri.queryParameters['tg_state']?.trim();
    if (tgState != null && tgState.isNotEmpty) {
      final status = await pollTelegramAuth(tgState);
      return status == 'completed';
    }
    return false;
  }

  Future<SocialAuthStatus> fetchSocialAuthStatus() async {
    if (!_initialized) return const SocialAuthStatus();

    var tgOk = false;
    String? tgBot;

    try {
      final tgResp = await http
          .get(
            Uri.parse('${AppConfig.supabaseUrl}/functions/v1/telegram-auth?action=status'),
            headers: <String, String>{'apikey': AppConfig.supabasePublishableKey},
          )
          .timeout(const Duration(seconds: 6));
      if (tgResp.statusCode == 200) {
        final data = jsonDecode(tgResp.body) as Map<String, dynamic>;
        tgOk = data['configured'] == true;
        tgBot = data['bot_username'] as String?;
      }
    } catch (_) {}

    return SocialAuthStatus(
      telegramConfigured: tgOk,
      telegramBotUsername: tgBot,
      yandexConfigured: false,
    );
  }

  Future<TelegramAuthInit> startTelegramAuth() async {
    if (!_initialized) {
      throw StateError('Supabase не настроен.');
    }

    final resp = await http
        .post(
          Uri.parse('${AppConfig.supabaseUrl}/functions/v1/telegram-auth?action=init'),
          headers: <String, String>{
            'apikey': AppConfig.supabasePublishableKey,
            'Content-Type': 'application/json',
          },
          body: '{}',
        )
        .timeout(const Duration(seconds: 12));

    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    if (resp.statusCode != 200) {
      throw StateError(
        data['message'] as String? ?? 'Не удалось запустить вход через Telegram.',
      );
    }

    return TelegramAuthInit(
      state: data['state'] as String,
      botUrl: data['bot_url'] as String,
      deepLink: data['deep_link'] as String? ?? data['bot_url'] as String,
    );
  }

  Future<String> pollTelegramAuth(String state) async {
    if (!_initialized) return 'expired';

    final resp = await http
        .post(
          Uri.parse('${AppConfig.supabaseUrl}/functions/v1/telegram-auth?action=poll'),
          headers: <String, String>{
            'apikey': AppConfig.supabasePublishableKey,
            'Content-Type': 'application/json',
          },
          body: jsonEncode(<String, dynamic>{'state': state}),
        )
        .timeout(const Duration(seconds: 8));

    if (resp.statusCode != 200) return 'pending';
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    final status = data['status'] as String? ?? 'expired';

    if (status == 'completed') {
      final tokenHash = data['token_hash'] as String?;
      if (tokenHash != null && tokenHash.isNotEmpty) {
        await _client.auth.verifyOTP(
          type: OtpType.magiclink,
          tokenHash: tokenHash,
        );
        return 'completed';
      }
      return 'expired';
    }
    return status;
  }

  Uri buildYandexAuthUri() {
    final redirect = AppConfig.currentAuthRedirectUri(isWeb: kIsWeb);
    return Uri.parse('${AppConfig.supabaseUrl}/functions/v1/yandex-auth').replace(
      queryParameters: <String, String>{
        'action': 'start',
        'redirect_to': redirect,
      },
    );
  }

  Future<List<TerritoryFeature>> fetchMapTerritories({
    required double minLng,
    required double minLat,
    required double maxLng,
    required double maxLat,
    required MapLayerMode mode,
  }) async {
    if (!_initialized) return const <TerritoryFeature>[];

    final raw = await _client.rpc<dynamic>(
      'get_map_territories',
      params: <String, dynamic>{
        'min_lng': minLng,
        'min_lat': minLat,
        'max_lng': maxLng,
        'max_lat': maxLat,
        'layer_mode': mode.rpcValue,
      },
    );

    if (raw is! Map<String, dynamic>) return const <TerritoryFeature>[];
    final features = raw['features'];
    if (features is! List) return const <TerritoryFeature>[];

    final result = <TerritoryFeature>[];
    for (final item in features) {
      if (item is! Map) continue;
      final featureMap = Map<String, dynamic>.from(item);
      final props = featureMap['properties'] is Map
          ? Map<String, dynamic>.from(featureMap['properties'] as Map)
          : const <String, dynamic>{};
      final geom = featureMap['geometry'] is Map
          ? Map<String, dynamic>.from(featureMap['geometry'] as Map)
          : null;
      if (geom == null) continue;

      final polygons = _parseGeometryToPolygons(geom);
      if (polygons.isEmpty) continue;

      final isClubs = mode == MapLayerMode.clubs;
      final id = isClubs
          ? (props['club_id'] as String? ?? '')
          : (props['user_id'] as String? ?? '');
      final rawUsername = (props['username'] as String? ?? '').trim();
      final title = isClubs
          ? (props['name'] as String? ?? 'Велоклуб')
          : (props['display_name'] as String? ??
              (rawUsername.isNotEmpty ? rawUsername : 'Райдер'));
      final subtitle = isClubs
          ? 'Участников с территорией: ${props['members_count'] ?? 1}'
          : (rawUsername.isNotEmpty ? '@$rawUsername' : 'Закрытый профиль');

      result.add(
        TerritoryFeature(
          id: id,
          title: title,
          subtitle: subtitle,
          colorHex: props['color_hex'] as String? ?? '#10B981',
          areaM2: (props['area_m2'] as num?)?.toDouble() ?? 0,
          polygons: polygons,
          ageDays: (props['age_days'] as num?)?.toDouble() ?? 0,
          isPublicProfile: isClubs || props['is_public_profile'] == true,
        ),
      );
    }
    return result;
  }

  Future<List<BattleEvent>> fetchRecentBattles({int limit = 15}) async {
    if (!_initialized) return const <BattleEvent>[];
    final raw = await _client.rpc<dynamic>(
      'get_recent_battles',
      params: <String, dynamic>{'p_limit': limit},
    );
    if (raw is! List) return const <BattleEvent>[];
    return raw
        .whereType<Map<dynamic, dynamic>>()
        .map((row) => BattleEvent.fromJson(Map<String, dynamic>.from(row)))
        .toList(growable: false);
  }

  Future<String?> uploadRawRideFile({
    required Uint8List bytes,
    required String fileHash,
    required String extension,
  }) async {
    final user = currentUser;
    if (user == null) return null;

    final path = '${user.id}/$fileHash.$extension';
    await _client.storage.from('ride-files').uploadBinary(
          path,
          bytes,
          fileOptions: const FileOptions(upsert: true),
        );
    return path;
  }

  Future<RideSubmissionResult> submitRideAndClaimTerritory({
    required ParsedRide ride,
    required LoopCaptureResult loopResult,
    String? storagePath,
  }) async {
    final Map<String, dynamic>? polygonGeoJson =
        (ride.hasTrackTimestamps && loopResult is LoopCaptured)
            ? loopResult.toMultiPolygonGeoJson()
            : null;
    final Map<String, dynamic>? closingChordGeoJson =
        (ride.hasTrackTimestamps &&
                loopResult is LoopCaptured &&
                loopResult.closingChord != null)
            ? <String, dynamic>{
                'type': 'LineString',
                'coordinates': <List<double>>[
                  loopResult.closingChord!.$1.toGeoJsonCoordinate(),
                  loopResult.closingChord!.$2.toGeoJsonCoordinate(),
                ],
              }
            : null;

    final raw = await _client.rpc<dynamic>(
      'submit_ride_and_claim_territory_v2',
      params: <String, dynamic>{
        'p_title': ride.title,
        'p_source': ride.source.dbValue,
        'p_file_hash': ride.fileHash,
        'p_started_at': ride.startedAt.toUtc().toIso8601String(),
        'p_duration_sec': ride.durationSec,
        'p_distance_m': ride.distanceM,
        'p_route_geojson': ride.toRouteGeoJson(),
        'p_polygon_geojson': polygonGeoJson,
        'p_closing_chord_geojson': closingChordGeoJson,
        'p_storage_path': storagePath,
        'p_avg_speed_kmh': ride.avgSpeedKmh,
        'p_max_speed_kmh': ride.maxSpeedKmh,
        'p_elevation_gain_m': ride.elevationGainM,
        'p_avg_hr': ride.avgHr,
        'p_max_hr': ride.maxHr,
        'p_avg_power_w': ride.avgPowerW,
        'p_avg_cadence': ride.avgCadence,
        'p_telemetry_samples':
            ride.telemetrySamples.map((s) => s.toJson()).toList(growable: false),
        'p_anti_cheat_score': ride.antiCheatScore,
        'p_anti_cheat_flags': ride.antiCheatFlags,
        'p_moderation_status': ride.recommendedModerationStatus,
        'p_is_mocked': ride.mockedRatio > 0,
        'p_creator_device': ride.creatorDevice,
      },
    );

    final map = Map<String, dynamic>.from(raw as Map);
    final status = map['status'] as String? ?? 'claimed';
    final rideId = map['ride_id'] as String? ?? '';
    final capturedAreaM2 = (map['captured_area_m2'] as num?)?.toDouble() ?? 0;
    final pendingAreaM2 = (map['pending_area_m2'] as num?)?.toDouble() ?? 0;
    final stolenAreaM2 = (map['stolen_area_m2'] as num?)?.toDouble() ?? 0;
    final modStatus = map['moderation_status'] as String? ?? 'approved';
    final rawFlags = map['anti_cheat_flags'];
    final flags = rawFlags is List
        ? rawFlags.map((e) => '$e').toList(growable: false)
        : const <String>[];

    if (status == 'duplicate') {
      return RideDuplicate(
        rideId: rideId,
        capturedAreaM2: capturedAreaM2,
        stolenAreaM2: stolenAreaM2,
      );
    }

    return RideClaimed(
      rideId: rideId,
      capturedAreaM2: capturedAreaM2,
      pendingAreaM2: pendingAreaM2,
      stolenAreaM2: stolenAreaM2,
      totalAreaM2: (map['total_area_m2'] as num?)?.toDouble() ?? 0,
      effectiveGainM2: (map['effective_gain_m2'] as num?)?.toDouble() ?? 0,
      sharedWithCount: (map['shared_with_count'] as num?)?.toInt() ?? 0,
      blockedByNewer: map['blocked_by_newer'] == true,
      archiveOnly: map['archive_only'] == true || !ride.hasTrackTimestamps,
      moderationStatus: modStatus,
      antiCheatFlags: flags,
    );
  }

  Future<List<ReclaimTarget>> fetchMyReclaimTargets() async {
    if (!_initialized || currentUser == null) return const <ReclaimTarget>[];
    final raw = await _client.rpc<dynamic>(
      'get_my_reclaim_targets',
      params: <String, dynamic>{'p_limit': 15},
    );
    if (raw is! List) return const <ReclaimTarget>[];

    final targets = <ReclaimTarget>[];
    for (final item in raw) {
      if (item is! Map) continue;
      final row = Map<String, dynamic>.from(item);
      final polyGeom = row['polygon_geojson'] is Map
          ? Map<String, dynamic>.from(row['polygon_geojson'] as Map)
          : null;
      final polygons = polyGeom != null
          ? parseGeoJsonPolygonsWithHoles(polyGeom)
          : const <List<List<LatLngPoint>>>[];
      if (polygons.isEmpty) continue;

      targets.add(
        ReclaimTarget(
          rivalUserId: row['rival_user_id'] as String? ?? '',
          rivalDisplayName: row['rival_display_name'] as String? ?? 'Соперник',
          rivalUsername: row['rival_username'] as String? ?? '',
          rivalColorHex: row['rival_color_hex'] as String? ?? '#EA580C',
          lostAreaM2: (row['lost_area_m2'] as num?)?.toDouble() ?? 0,
          centerLat: (row['center_lat'] as num?)?.toDouble() ?? 0,
          centerLng: (row['center_lng'] as num?)?.toDouble() ?? 0,
          polygons: polygons,
        ),
      );
    }
    return targets;
  }

  Future<RiderShowcase?> fetchRiderShowcase(String userId) async {
    if (!_initialized) return null;

    final raw = await _client.rpc<dynamic>(
      'get_rider_map_showcase',
      params: <String, dynamic>{'p_user_id': userId},
    );
    if (raw is! Map) return null;
    final map = Map<String, dynamic>.from(raw);

    final activeGeom = map['active_territory_geojson'] is Map
        ? Map<String, dynamic>.from(map['active_territory_geojson'] as Map)
        : null;
    final fullGeom = map['full_territory_geojson'] is Map
        ? Map<String, dynamic>.from(map['full_territory_geojson'] as Map)
        : null;

    final rawRides = map['rides'];
    final rides = <RiderShowcaseRide>[];
    if (rawRides is List) {
      for (final item in rawRides) {
        if (item is! Map) continue;
        final rm = Map<String, dynamic>.from(item);
        final routeGeom = rm['route_geojson'] is Map
            ? Map<String, dynamic>.from(rm['route_geojson'] as Map)
            : null;
        final polyGeom = rm['polygon_geojson'] is Map
            ? Map<String, dynamic>.from(rm['polygon_geojson'] as Map)
            : null;

        rides.add(
          RiderShowcaseRide(
            id: rm['id'] as String? ?? '',
            title: rm['title'] as String? ?? 'Заезд',
            startedAt:
                DateTime.tryParse(rm['started_at'] as String? ?? '') ?? DateTime.now(),
            durationSec: (rm['duration_sec'] as num?)?.toInt() ?? 0,
            distanceM: (rm['distance_m'] as num?)?.toDouble() ?? 0,
            capturedAreaM2: (rm['captured_area_m2'] as num?)?.toDouble() ?? 0,
            startFinishGapM: (rm['start_finish_gap_m'] as num?)?.toDouble() ?? 0,
            routePoints:
                routeGeom != null ? parseGeoJsonLineString(routeGeom) : const <LatLngPoint>[],
            polygons: polyGeom != null
                ? parseGeoJsonPolygonsWithHoles(polyGeom)
                : const <List<List<LatLngPoint>>>[],
          ),
        );
      }
    }

    return RiderShowcase(
      userId: map['user_id'] as String? ?? userId,
      username: map['username'] as String? ?? '',
      displayName: map['display_name'] as String? ?? 'Райдер',
      colorHex: map['color_hex'] as String? ?? '#10B981',
      clubName: map['club_name'] as String?,
      isPublicProfile: map['is_public_profile'] == true,
      activeAreaM2: (map['active_area_m2'] as num?)?.toDouble() ?? 0,
      fullUnclippedAreaM2: (map['full_unclipped_area_m2'] as num?)?.toDouble() ?? 0,
      totalDistanceM: (map['total_distance_m'] as num?)?.toDouble() ?? 0,
      activePolygons: activeGeom != null
          ? parseGeoJsonPolygonsWithHoles(activeGeom)
          : const <List<List<LatLngPoint>>>[],
      fullPolygons: fullGeom != null
          ? parseGeoJsonPolygonsWithHoles(fullGeom)
          : const <List<List<LatLngPoint>>>[],
      rides: rides,
    );
  }

  Future<List<ClubMapOverview>> fetchClubsOverview() async {
    if (!_initialized) return const <ClubMapOverview>[];
    final raw = await _client.rpc<dynamic>('get_clubs_leaderboard_and_members');
    if (raw is! List) return const <ClubMapOverview>[];
    return raw
        .whereType<Map<dynamic, dynamic>>()
        .map((row) => ClubMapOverview.fromJson(Map<String, dynamic>.from(row)))
        .toList(growable: false);
  }

  Future<TournamentStandings> fetchTournamentStandings() async {
    if (!_initialized) {
      return const TournamentStandings(entries: <TournamentEntry>[]);
    }
    final raw = await _client.rpc<dynamic>('get_tournament_leaderboard');
    if (raw is! Map) {
      return const TournamentStandings(entries: <TournamentEntry>[]);
    }
    final map = Map<String, dynamic>.from(raw);
    final rawSeason = map['season'];
    final season = rawSeason is Map
        ? TournamentSeason.fromJson(Map<String, dynamic>.from(rawSeason))
        : null;
    final rawEntries = map['entries'];
    final entries = <TournamentEntry>[];
    if (rawEntries is List) {
      for (final item in rawEntries) {
        if (item is Map) {
          entries.add(TournamentEntry.fromJson(Map<String, dynamic>.from(item)));
        }
      }
    }
    return TournamentStandings(season: season, entries: entries);
  }

  Future<AdminDashboardData?> fetchAdminDashboard() async {
    if (!_initialized || currentUser == null) return null;
    final raw = await _client.rpc<dynamic>('admin_get_dashboard');
    if (raw is! Map) return null;
    return AdminDashboardData.fromJson(Map<String, dynamic>.from(raw));
  }

  Future<void> adminModerateRide({
    String? rideId,
    required String action,
  }) async {
    if (!_initialized || currentUser == null) {
      throw StateError('Требуется вход в аккаунт администратора.');
    }
    await _client.rpc<dynamic>(
      'admin_moderate_ride',
      params: <String, dynamic>{
        'p_ride_id': rideId,
        'p_action': action,
      },
    );
  }

  Future<List<RideRecord>> fetchMyRides() async {
    final user = currentUser;
    if (!_initialized || user == null) return const <RideRecord>[];

    final raw = await _client.rpc<dynamic>(
      'get_my_rides',
      params: <String, dynamic>{'p_limit': 60},
    );
    if (raw is! List) return const <RideRecord>[];

    return raw.whereType<Map<dynamic, dynamic>>().map((item) {
      final row = Map<String, dynamic>.from(item);
      final routeGeom = row['route_geojson'] is Map
          ? Map<String, dynamic>.from(row['route_geojson'] as Map)
          : null;
      final polyGeom = row['polygon_geojson'] is Map
          ? Map<String, dynamic>.from(row['polygon_geojson'] as Map)
          : null;
      return RideRecord.fromJson(
        row,
        routePoints:
            routeGeom != null ? parseGeoJsonLineString(routeGeom) : const <LatLngPoint>[],
        polygons: polyGeom != null
            ? parseGeoJsonPolygonsWithHoles(polyGeom)
            : const <List<List<LatLngPoint>>>[],
      );
    }).toList(growable: false);
  }

  Future<void> deleteRide(String rideId) async {
    final user = currentUser;
    if (!_initialized || user == null) {
      throw StateError('Войдите в аккаунт, чтобы удалить заезд.');
    }

    final raw = await _client.rpc<dynamic>(
      'remove_my_ride',
      params: <String, dynamic>{'p_ride_id': rideId},
    );
    if (raw is Map) {
      final storagePath = raw['storage_path'] as String?;
      if (storagePath != null && storagePath.isNotEmpty) {
        try {
          await _client.storage.from('ride-files').remove(<String>[storagePath]);
        } catch (_) {}
      }
    }
  }

  Future<RiderProfile?> fetchCurrentProfile() async {
    final user = currentUser;
    if (!_initialized || user == null) return null;

    final row = await _client
        .from('profiles')
        .select('*, clubs!profiles_club_id_fkey(name)')
        .eq('id', user.id)
        .maybeSingle();
    if (row == null) return null;
    return RiderProfile.fromJson(Map<String, dynamic>.from(row));
  }

  Future<void> updateProfile({
    required String displayName,
    required String colorHex,
    bool? isPublicProfile,
  }) async {
    final user = currentUser;
    if (user == null) return;

    final payload = <String, dynamic>{
      'display_name': displayName.trim(),
      'color_hex': colorHex,
    };
    if (isPublicProfile != null) {
      payload['is_public_profile'] = isPublicProfile;
    }

    await _client.from('profiles').update(payload).eq('id', user.id);
  }

  Future<List<RiderProfile>> fetchLeaderboard() async {
    if (!_initialized) return const <RiderProfile>[];
    final standings = await fetchTournamentStandings();
    return standings.entries
        .map(
          (e) => RiderProfile(
            id: e.id,
            username: e.username,
            displayName: e.displayName,
            colorHex: e.colorHex,
            clubName: e.clubName,
            totalAreaM2: e.totalAreaM2,
            totalDistanceM: e.totalDistanceM,
            isPublicProfile: e.isPublicProfile,
            seasonPoints: e.seasonPoints,
            totalPoints: e.totalPoints,
            maxRadiusKm: e.maxRadiusKm,
          ),
        )
        .toList(growable: false);
  }

  Future<List<ClubSummary>> fetchClubs() async {
    if (!_initialized) return const <ClubSummary>[];
    final rows = await _client
        .from('clubs')
        .select()
        .order('created_at', ascending: false)
        .limit(30);

    return rows
        .map((row) => ClubSummary.fromJson(Map<String, dynamic>.from(row)))
        .toList(growable: false);
  }

  Future<void> createClub({
    required String name,
    required String colorHex,
  }) async {
    final user = currentUser;
    if (user == null) return;

    final cleanName = name.trim();
    final slug =
        '${cleanName.toLowerCase().replaceAll(RegExp(r'[^a-z0-9а-яё]+'), '-')}-${DateTime.now().millisecondsSinceEpoch % 10000}';

    final club = await _client
        .from('clubs')
        .insert(<String, dynamic>{
          'name': cleanName,
          'slug': slug,
          'color_hex': colorHex,
          'owner_id': user.id,
        })
        .select()
        .single();

    await _client.from('profiles').update(<String, dynamic>{
      'club_id': club['id'],
    }).eq('id', user.id);
  }

  Future<bool> joinClubByInviteCode(String inviteCode) async {
    final user = currentUser;
    if (user == null) return false;

    final club = await _client
        .from('clubs')
        .select('id')
        .eq('invite_code', inviteCode.trim())
        .maybeSingle();

    if (club == null) return false;

    await _client.from('profiles').update(<String, dynamic>{
      'club_id': club['id'],
    }).eq('id', user.id);
    return true;
  }

  Map<String, String> _authorizedEdgeHeaders() {
    final token = _client.auth.currentSession?.accessToken;
    if (token == null || token.isEmpty) {
      throw StateError('Войдите в аккаунт, чтобы управлять синхронизацией OnelapFit.');
    }
    return <String, String>{
      'apikey': AppConfig.supabasePublishableKey,
      'Authorization': 'Bearer $token',
      'Content-Type': 'application/json',
    };
  }

  Uri _onelapEdgeUri(String action) =>
      Uri.parse('${AppConfig.supabaseUrl}/functions/v1/onelap-sync?action=$action');

  Map<String, dynamic> _decodeEdgeJson(http.Response resp) {
    final decoded = jsonDecode(utf8.decode(resp.bodyBytes));
    if (decoded is! Map) {
      throw StateError('Некорректный ответ сервера OnelapFit.');
    }
    final map = Map<String, dynamic>.from(decoded);
    if (resp.statusCode == 401 && map['needs_reauth'] == true) {
      throw OnelapTokenExpiredException(
        map['message'] as String? ?? 'Сессия OnelapFit истекла.',
      );
    }
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw StateError(
        map['message'] as String? ??
            map['error'] as String? ??
            'Ошибка OnelapFit (${resp.statusCode}).',
      );
    }
    return map;
  }

  Future<OnelapConnectionStatus> fetchOnelapStatus() async {
    if (!_initialized || currentUser == null) {
      return const OnelapConnectionStatus();
    }
    final resp = await http
        .get(_onelapEdgeUri('status'), headers: _authorizedEdgeHeaders())
        .timeout(const Duration(seconds: 12));
    return OnelapConnectionStatus.fromJson(_decodeEdgeJson(resp));
  }

  Future<OnelapConnectionStatus> connectOnelap({
    required String account,
    required String password,
    bool autoSyncEnabled = true,
  }) async {
    if (!_initialized) {
      throw StateError('Supabase не настроен.');
    }
    final resp = await http
        .post(
          _onelapEdgeUri('connect'),
          headers: _authorizedEdgeHeaders(),
          body: jsonEncode(<String, dynamic>{
            'account': account.trim(),
            'password': password,
            'auto_sync_enabled': autoSyncEnabled,
          }),
        )
        .timeout(const Duration(seconds: 20));
    return OnelapConnectionStatus.fromJson(_decodeEdgeJson(resp));
  }

  Future<OnelapConnectionStatus> disconnectOnelap() async {
    if (!_initialized) return const OnelapConnectionStatus();
    final resp = await http
        .post(
          _onelapEdgeUri('disconnect'),
          headers: _authorizedEdgeHeaders(),
          body: '{}',
        )
        .timeout(const Duration(seconds: 12));
    return OnelapConnectionStatus.fromJson(_decodeEdgeJson(resp));
  }

  Future<OnelapConnectionStatus> updateOnelapSettings({
    required bool autoSyncEnabled,
  }) async {
    if (!_initialized) return const OnelapConnectionStatus();
    final resp = await http
        .post(
          _onelapEdgeUri('settings'),
          headers: _authorizedEdgeHeaders(),
          body: jsonEncode(<String, dynamic>{
            'auto_sync_enabled': autoSyncEnabled,
          }),
        )
        .timeout(const Duration(seconds: 12));
    return OnelapConnectionStatus.fromJson(_decodeEdgeJson(resp));
  }

  Future<OnelapPendingResult> fetchOnelapPendingActivities({
    int days = 14,
    bool includeSynced = false,
  }) async {
    if (!_initialized) {
      throw StateError('Supabase не настроен.');
    }
    final resp = await http
        .post(
          _onelapEdgeUri('pending'),
          headers: _authorizedEdgeHeaders(),
          body: jsonEncode(<String, dynamic>{
            'days': days,
            'include_synced': includeSynced,
          }),
        )
        .timeout(const Duration(seconds: 25));
    final map = _decodeEdgeJson(resp);
    final rawList = map['pending'];
    final pending = rawList is List
        ? rawList
            .whereType<Map<dynamic, dynamic>>()
            .map(
              (item) => OnelapPendingActivity.fromJson(
                Map<String, dynamic>.from(item),
              ),
            )
            .toList(growable: false)
        : const <OnelapPendingActivity>[];
    return OnelapPendingResult(
      totalInWindow: (map['total_in_window'] as num?)?.toInt() ?? pending.length,
      pending: pending,
      syncedCount: (map['synced_count'] as num?)?.toInt() ?? 0,
    );
  }

  Future<Uint8List> downloadOnelapFitBytes({
    required String fileKey,
    int days = 14,
  }) async {
    if (!_initialized) {
      throw StateError('Supabase не настроен.');
    }
    final resp = await http
        .post(
          _onelapEdgeUri('download'),
          headers: _authorizedEdgeHeaders(),
          body: jsonEncode(<String, dynamic>{
            'file_key': fileKey,
            'days': days,
          }),
        )
        .timeout(const Duration(seconds: 40));

    if (resp.statusCode == 200) {
      return resp.bodyBytes;
    }
    _decodeEdgeJson(resp);
    throw StateError('Не удалось скачать .FIT-файл ($fileKey).');
  }

  Future<OnelapConnectionStatus> markOnelapSynced({
    required List<String> fileKeys,
    required int importedCount,
    String status = 'ok',
    String? errorMessage,
  }) async {
    if (!_initialized) return const OnelapConnectionStatus();
    final resp = await http
        .post(
          _onelapEdgeUri('mark_synced'),
          headers: _authorizedEdgeHeaders(),
          body: jsonEncode(<String, dynamic>{
            'file_keys': fileKeys,
            'imported_count': importedCount,
            'status': status,
            'error_message': errorMessage,
          }),
        )
        .timeout(const Duration(seconds: 15));
    return OnelapConnectionStatus.fromJson(_decodeEdgeJson(resp));
  }

  Uri _dodofoEdgeUri(String action) =>
      Uri.parse('${AppConfig.supabaseUrl}/functions/v1/dodofo-sync?action=$action');

  Map<String, dynamic> _decodeDodofoEdgeJson(http.Response resp) {
    final decoded = jsonDecode(utf8.decode(resp.bodyBytes));
    if (decoded is! Map) {
      throw StateError('Некорректный ответ сервера Dodofo.');
    }
    final map = Map<String, dynamic>.from(decoded);
    if (resp.statusCode == 428 && map['captcha_required'] == true) {
      throw DodofoCaptchaRequiredException(
        captchaToken: map['captcha_token'] as String? ?? '',
        captchaQuestion: map['captcha_question'] as String? ?? '',
        message: map['message'] as String? ?? 'Подтвердите проверку Dodofo.',
      );
    }
    if (resp.statusCode == 401 && map['needs_reauth'] == true) {
      throw DodofoTokenExpiredException(
        map['message'] as String? ?? 'Сессия Dodofo истекла.',
      );
    }
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      throw StateError(
        map['message'] as String? ??
            map['error'] as String? ??
            'Ошибка Dodofo (${resp.statusCode}).',
      );
    }
    return map;
  }

  Future<DodofoConnectionStatus> fetchDodofoStatus() async {
    if (!_initialized || currentUser == null) {
      return const DodofoConnectionStatus();
    }
    final resp = await http
        .get(_dodofoEdgeUri('status'), headers: _authorizedEdgeHeaders())
        .timeout(const Duration(seconds: 12));
    return DodofoConnectionStatus.fromJson(_decodeDodofoEdgeJson(resp));
  }

  Future<DodofoConnectionStatus> connectDodofo({
    required String email,
    required String password,
    String? captchaToken,
    String? captchaAnswer,
    bool autoSyncEnabled = true,
  }) async {
    if (!_initialized) {
      throw StateError('Supabase не настроен.');
    }
    final body = <String, dynamic>{
      'email': email.trim(),
      'password': password,
      'auto_sync_enabled': autoSyncEnabled,
    };
    if (captchaToken != null &&
        captchaToken.isNotEmpty &&
        captchaAnswer != null &&
        captchaAnswer.trim().isNotEmpty) {
      body['captcha_token'] = captchaToken;
      body['captcha_answer'] = captchaAnswer.trim();
    }
    final resp = await http
        .post(
          _dodofoEdgeUri('connect'),
          headers: _authorizedEdgeHeaders(),
          body: jsonEncode(body),
        )
        .timeout(const Duration(seconds: 25));
    return DodofoConnectionStatus.fromJson(_decodeDodofoEdgeJson(resp));
  }

  Future<DodofoConnectionStatus> disconnectDodofo() async {
    if (!_initialized) return const DodofoConnectionStatus();
    final resp = await http
        .post(
          _dodofoEdgeUri('disconnect'),
          headers: _authorizedEdgeHeaders(),
          body: '{}',
        )
        .timeout(const Duration(seconds: 12));
    return DodofoConnectionStatus.fromJson(_decodeDodofoEdgeJson(resp));
  }

  Future<DodofoConnectionStatus> updateDodofoSettings({
    required bool autoSyncEnabled,
  }) async {
    if (!_initialized) return const DodofoConnectionStatus();
    final resp = await http
        .post(
          _dodofoEdgeUri('settings'),
          headers: _authorizedEdgeHeaders(),
          body: jsonEncode(<String, dynamic>{
            'auto_sync_enabled': autoSyncEnabled,
          }),
        )
        .timeout(const Duration(seconds: 12));
    return DodofoConnectionStatus.fromJson(_decodeDodofoEdgeJson(resp));
  }

  Future<DodofoPendingResult> fetchDodofoPendingActivities({
    int days = 14,
    bool includeSynced = false,
  }) async {
    if (!_initialized) {
      throw StateError('Supabase не настроен.');
    }
    final resp = await http
        .post(
          _dodofoEdgeUri('pending'),
          headers: _authorizedEdgeHeaders(),
          body: jsonEncode(<String, dynamic>{
            'days': days,
            'include_synced': includeSynced,
          }),
        )
        .timeout(const Duration(seconds: 25));
    final map = _decodeDodofoEdgeJson(resp);
    final rawList = map['pending'];
    final pending = rawList is List
        ? rawList
            .whereType<Map<dynamic, dynamic>>()
            .map(
              (item) => DodofoPendingActivity.fromJson(
                Map<String, dynamic>.from(item),
              ),
            )
            .toList(growable: false)
        : const <DodofoPendingActivity>[];
    return DodofoPendingResult(
      totalInWindow: (map['total_in_window'] as num?)?.toInt() ?? pending.length,
      pending: pending,
      syncedCount: (map['synced_count'] as num?)?.toInt() ?? 0,
    );
  }

  Future<DodofoDownloadedTrack> downloadDodofoTrack({
    required String activityId,
    String? fallbackFileName,
  }) async {
    if (!_initialized) {
      throw StateError('Supabase не настроен.');
    }
    final resp = await http
        .post(
          _dodofoEdgeUri('download'),
          headers: _authorizedEdgeHeaders(),
          body: jsonEncode(<String, dynamic>{'activity_id': activityId}),
        )
        .timeout(const Duration(seconds: 40));

    if (resp.statusCode == 200) {
      final headerName = resp.headers['x-dodofo-file-name']?.trim();
      final headerExt = resp.headers['x-dodofo-file-ext']?.trim();
      final resolvedName = (headerName != null && headerName.isNotEmpty)
          ? headerName
          : (fallbackFileName ??
              'dodofo_$activityId.${(headerExt == 'fit') ? 'fit' : 'gpx'}');
      return DodofoDownloadedTrack(
        bytes: resp.bodyBytes,
        fileName: resolvedName,
      );
    }
    _decodeDodofoEdgeJson(resp);
    throw StateError('Не удалось скачать трек Dodofo (#$activityId).');
  }

  Future<DodofoConnectionStatus> markDodofoSynced({
    required List<String> activityIds,
    required int importedCount,
    String status = 'ok',
    String? errorMessage,
  }) async {
    if (!_initialized) return const DodofoConnectionStatus();
    final resp = await http
        .post(
          _dodofoEdgeUri('mark_synced'),
          headers: _authorizedEdgeHeaders(),
          body: jsonEncode(<String, dynamic>{
            'activity_ids': activityIds,
            'imported_count': importedCount,
            'status': status,
            'error_message': errorMessage,
          }),
        )
        .timeout(const Duration(seconds: 15));
    return DodofoConnectionStatus.fromJson(_decodeDodofoEdgeJson(resp));
  }

  List<List<List<LatLngPoint>>> _parseGeometryToPolygons(Map<String, dynamic> geom) =>
      parseGeoJsonPolygonsWithHoles(geom);
}

/// Parses GeoJSON `Polygon` and `MultiPolygon` geometries while preserving all
/// interior hole rings (so carved rival territories render as clean cutouts).
List<List<List<LatLngPoint>>> parseGeoJsonPolygonsWithHoles(Map<String, dynamic> geom) {
  final type = geom['type'] as String?;
  final coords = geom['coordinates'];
  if (coords is! List) return const <List<List<LatLngPoint>>>[];

  final polygons = <List<List<LatLngPoint>>>[];
  if (type == 'Polygon') {
    final rings = _parsePolygonRings(coords);
    if (rings.isNotEmpty) polygons.add(rings);
  } else if (type == 'MultiPolygon') {
    for (final poly in coords) {
      if (poly is List) {
        final rings = _parsePolygonRings(poly);
        if (rings.isNotEmpty) polygons.add(rings);
      }
    }
  }
  return polygons;
}

List<List<LatLngPoint>> _parsePolygonRings(List<dynamic> rawPolygon) {
  if (rawPolygon.isEmpty) return const <List<LatLngPoint>>[];
  final rings = <List<LatLngPoint>>[];
  for (final rawRing in rawPolygon) {
    final ring = _parseLinearRing(rawRing);
    if (ring.length >= 3) {
      rings.add(ring);
    }
  }
  return rings;
}

List<LatLngPoint> parseGeoJsonLineString(Map<String, dynamic> geom) {
  final type = geom['type'] as String?;
  final coords = geom['coordinates'];
  if (type != 'LineString' || coords is! List) return const <LatLngPoint>[];
  return _parseLinearRing(coords);
}

List<LatLngPoint> _parseLinearRing(dynamic rawRing) {
  if (rawRing is! List) return const <LatLngPoint>[];
  final points = <LatLngPoint>[];
  for (final coord in rawRing) {
    if (coord is List && coord.length >= 2) {
      final lng = (coord[0] as num).toDouble();
      final lat = (coord[1] as num).toDouble();
      if (lat.abs() <= 90 && lng.abs() <= 180) {
        points.add(LatLngPoint(lat, lng));
      }
    }
  }
  return points;
}
