import 'package:flutter/foundation.dart';
import 'package:velasso/domain/models/parsed_ride.dart';
import 'package:velasso/domain/models/track_point.dart';

enum MapLayerMode {
  players('players'),
  clubs('clubs');

  const MapLayerMode(this.rpcValue);
  final String rpcValue;
}

@immutable
class RiderProfile {
  const RiderProfile({
    required this.id,
    required this.username,
    required this.displayName,
    required this.colorHex,
    this.clubId,
    this.clubName,
    this.totalAreaM2 = 0,
    this.totalDistanceM = 0,
    this.isAdmin = false,
    this.isPublicProfile = false,
    this.isQa = false,
    this.seasonPoints = 0,
    this.totalPoints = 0,
    this.maxRadiusKm = 0,
  });

  final String id;
  final String username;
  final String displayName;
  final String colorHex;
  final String? clubId;
  final String? clubName;
  final double totalAreaM2;
  final double totalDistanceM;
  final bool isAdmin;
  final bool isPublicProfile;
  final bool isQa;
  final int seasonPoints;
  final int totalPoints;
  final double maxRadiusKm;

  factory RiderProfile.fromJson(Map<String, dynamic> json) {
    final clubs = json['clubs'];
    return RiderProfile(
      id: json['id'] as String,
      username: json['username'] as String? ?? 'rider',
      displayName: json['display_name'] as String? ?? 'Велосипедист',
      colorHex: json['color_hex'] as String? ?? '#10B981',
      clubId: json['club_id'] as String?,
      clubName: clubs is Map<String, dynamic> ? clubs['name'] as String? : null,
      totalAreaM2: (json['total_area_m2'] as num?)?.toDouble() ?? 0,
      totalDistanceM: (json['total_distance_m'] as num?)?.toDouble() ?? 0,
      isAdmin: json['is_admin'] == true,
      isPublicProfile: json['is_public_profile'] == true,
      isQa: json['is_qa'] == true,
      seasonPoints: (json['season_points'] as num?)?.toInt() ?? 0,
      totalPoints: (json['total_points'] as num?)?.toInt() ?? 0,
      maxRadiusKm: (json['max_radius_km'] as num?)?.toDouble() ?? 0,
    );
  }
}

@immutable
class ClubSummary {
  const ClubSummary({
    required this.id,
    required this.name,
    required this.slug,
    required this.colorHex,
    required this.ownerId,
    required this.inviteCode,
    this.totalAreaM2 = 0,
    this.membersCount = 1,
  });

  final String id;
  final String name;
  final String slug;
  final String colorHex;
  final String ownerId;
  final String inviteCode;
  final double totalAreaM2;
  final int membersCount;

  factory ClubSummary.fromJson(Map<String, dynamic> json) {
    return ClubSummary(
      id: json['id'] as String,
      name: json['name'] as String,
      slug: json['slug'] as String? ?? '',
      colorHex: json['color_hex'] as String? ?? '#059669',
      ownerId: json['owner_id'] as String? ?? '',
      inviteCode: json['invite_code'] as String? ?? '',
      totalAreaM2: (json['total_area_m2'] as num?)?.toDouble() ?? 0,
      membersCount: (json['members_count'] as num?)?.toInt() ?? 1,
    );
  }
}

enum TerritoryFreshness { fresh, fading, stale }

({String colorHex, double opacity}) computeTerritoryVisualStyle({
  required String baseColorHex,
  required double ageDays,
}) {
  if (ageDays <= 14) {
    return (colorHex: baseColorHex, opacity: 0.36);
  }
  if (ageDays > 30) {
    return (colorHex: '#94A3B8', opacity: 0.16);
  }
  final clean = baseColorHex.replaceFirst('#', '');
  final rgb = clean.length == 6 ? int.tryParse(clean, radix: 16) : null;
  if (rgb == null) {
    return (colorHex: '#94A3B8', opacity: 0.24);
  }
  final r = (rgb >> 16) & 0xFF;
  final g = (rgb >> 8) & 0xFF;
  final b = rgb & 0xFF;
  final nr = (r * 0.45 + 148 * 0.55).round().clamp(0, 255);
  final ng = (g * 0.45 + 163 * 0.55).round().clamp(0, 255);
  final nb = (b * 0.45 + 184 * 0.55).round().clamp(0, 255);
  final hex =
      '#${nr.toRadixString(16).padLeft(2, '0')}${ng.toRadixString(16).padLeft(2, '0')}${nb.toRadixString(16).padLeft(2, '0')}'
          .toUpperCase();
  return (colorHex: hex, opacity: 0.24);
}

@immutable
class TerritoryFeature {
  const TerritoryFeature({
    required this.id,
    required this.title,
    required this.colorHex,
    required this.areaM2,
    required this.polygons,
    this.subtitle,
    this.ageDays = 0,
    this.isPublicProfile = false,
  });

  final String id;
  final String title;
  final String colorHex;
  final double areaM2;
  /// Polygons rendered for this territory: each polygon is `[outerRing, ...holes]`.
  final List<List<List<LatLngPoint>>> polygons;
  final String? subtitle;
  final double ageDays;
  final bool isPublicProfile;

  TerritoryFreshness get freshness {
    if (ageDays <= 14) return TerritoryFreshness.fresh;
    if (ageDays <= 30) return TerritoryFreshness.fading;
    return TerritoryFreshness.stale;
  }
}

@immutable
class BattleEvent {
  const BattleEvent({
    required this.id,
    required this.attackerName,
    required this.attackerColorHex,
    required this.victimName,
    required this.rideTitle,
    required this.stolenAreaM2,
    required this.createdAt,
  });

  final String id;
  final String attackerName;
  final String attackerColorHex;
  final String victimName;
  final String rideTitle;
  final double stolenAreaM2;
  final DateTime createdAt;

  factory BattleEvent.fromJson(Map<String, dynamic> json) {
    return BattleEvent(
      id: json['id'] as String? ?? '',
      attackerName: json['attacker_name'] as String? ?? 'Райдер',
      attackerColorHex: json['attacker_color'] as String? ?? '#10B981',
      victimName: json['victim_name'] as String? ?? 'Соперник',
      rideTitle: json['ride_title'] as String? ?? 'Заезд',
      stolenAreaM2: (json['stolen_area_m2'] as num?)?.toDouble() ?? 0,
      createdAt:
          DateTime.tryParse(json['created_at'] as String? ?? '') ?? DateTime.now(),
    );
  }
}

@immutable
class RideRecord {
  const RideRecord({
    required this.id,
    required this.userId,
    required this.title,
    required this.source,
    required this.startedAt,
    required this.durationSec,
    required this.distanceM,
    required this.capturedAreaM2,
    required this.stolenAreaM2,
    required this.telemetrySamples,
    this.moderationStatus = 'approved',
    this.antiCheatScore = 0,
    this.antiCheatFlags = const <String>[],
    this.avgSpeedKmh,
    this.maxSpeedKmh,
    this.elevationGainM,
    this.avgHr,
    this.maxHr,
    this.avgPowerW,
    this.avgCadence,
    this.startFinishGapM = 0,
    this.routePoints = const <LatLngPoint>[],
    this.polygons = const <List<List<LatLngPoint>>>[],
  });

  final String id;
  final String userId;
  final String title;
  final String source;
  final DateTime startedAt;
  final int durationSec;
  final double distanceM;
  final double capturedAreaM2;
  final double stolenAreaM2;
  final String moderationStatus;
  final int antiCheatScore;
  final List<String> antiCheatFlags;
  final double? avgSpeedKmh;
  final double? maxSpeedKmh;
  final double? elevationGainM;
  final int? avgHr;
  final int? maxHr;
  final int? avgPowerW;
  final int? avgCadence;
  final double startFinishGapM;
  final List<LatLngPoint> routePoints;
  final List<List<List<LatLngPoint>>> polygons;
  final List<TelemetrySample> telemetrySamples;

  factory RideRecord.fromJson(
    Map<String, dynamic> json, {
    List<LatLngPoint> routePoints = const <LatLngPoint>[],
    List<List<List<LatLngPoint>>> polygons = const <List<List<LatLngPoint>>>[],
  }) {
    final rawSamples = json['telemetry_samples'];
    final samples = <TelemetrySample>[];
    if (rawSamples is List) {
      for (final item in rawSamples) {
        if (item is Map<String, dynamic>) {
          samples.add(TelemetrySample.fromJson(item));
        } else if (item is Map) {
          samples.add(TelemetrySample.fromJson(Map<String, dynamic>.from(item)));
        }
      }
    }
    final rawFlags = json['anti_cheat_flags'];
    final flags = rawFlags is List
        ? rawFlags.map((e) => '$e').toList(growable: false)
        : const <String>[];

    return RideRecord(
      id: json['id'] as String,
      userId: json['user_id'] as String,
      title: json['title'] as String? ?? 'Заезд',
      source: json['source'] as String? ?? 'gpx',
      startedAt: DateTime.tryParse(json['started_at'] as String? ?? '') ?? DateTime.now(),
      durationSec: (json['duration_sec'] as num?)?.toInt() ?? 0,
      distanceM: (json['distance_m'] as num?)?.toDouble() ?? 0,
      capturedAreaM2: (json['captured_area_m2'] as num?)?.toDouble() ?? 0,
      stolenAreaM2: (json['stolen_area_m2'] as num?)?.toDouble() ?? 0,
      moderationStatus: json['moderation_status'] as String? ?? 'approved',
      antiCheatScore: (json['anti_cheat_score'] as num?)?.toInt() ?? 0,
      antiCheatFlags: flags,
      avgSpeedKmh: (json['avg_speed_kmh'] as num?)?.toDouble(),
      maxSpeedKmh: (json['max_speed_kmh'] as num?)?.toDouble(),
      elevationGainM: (json['elevation_gain_m'] as num?)?.toDouble(),
      avgHr: (json['avg_hr'] as num?)?.toInt(),
      maxHr: (json['max_hr'] as num?)?.toInt(),
      avgPowerW: (json['avg_power_w'] as num?)?.toInt(),
      avgCadence: (json['avg_cadence'] as num?)?.toInt(),
      startFinishGapM: (json['start_finish_gap_m'] as num?)?.toDouble() ?? 0,
      routePoints: routePoints,
      polygons: polygons,
      telemetrySamples: samples,
    );
  }
}

@immutable
sealed class RideSubmissionResult {
  const RideSubmissionResult({
    required this.rideId,
    required this.capturedAreaM2,
    required this.stolenAreaM2,
  });

  final String rideId;
  final double capturedAreaM2;
  final double stolenAreaM2;
}

final class RideClaimed extends RideSubmissionResult {
  const RideClaimed({
    required super.rideId,
    required super.capturedAreaM2,
    required super.stolenAreaM2,
    required this.totalAreaM2,
    this.pendingAreaM2 = 0,
    this.effectiveGainM2 = 0,
    this.sharedWithCount = 0,
    this.blockedByNewer = false,
    this.archiveOnly = false,
    this.moderationStatus = 'approved',
    this.antiCheatFlags = const <String>[],
  });

  final double totalAreaM2;
  final double pendingAreaM2;
  final double effectiveGainM2;
  final int sharedWithCount;
  final bool blockedByNewer;
  final bool archiveOnly;
  final String moderationStatus;
  final List<String> antiCheatFlags;
}

@immutable
class RiderShowcaseRide {
  const RiderShowcaseRide({
    required this.id,
    required this.title,
    required this.startedAt,
    required this.durationSec,
    required this.distanceM,
    required this.capturedAreaM2,
    required this.routePoints,
    required this.polygons,
    this.startFinishGapM = 0,
  });

  final String id;
  final String title;
  final DateTime startedAt;
  final int durationSec;
  final double distanceM;
  final double capturedAreaM2;
  final double startFinishGapM;
  final List<LatLngPoint> routePoints;
  final List<List<List<LatLngPoint>>> polygons;
}

@immutable
class TournamentSeason {
  const TournamentSeason({
    required this.id,
    required this.slug,
    required this.title,
    required this.startsAt,
    required this.endsAt,
    required this.daysLeft,
  });

  final String id;
  final String slug;
  final String title;
  final DateTime startsAt;
  final DateTime endsAt;
  final int daysLeft;

  factory TournamentSeason.fromJson(Map<String, dynamic> json) {
    return TournamentSeason(
      id: json['id'] as String? ?? '',
      slug: json['slug'] as String? ?? '',
      title: json['title'] as String? ?? 'Текущий сезон',
      startsAt:
          DateTime.tryParse(json['starts_at'] as String? ?? '') ?? DateTime.now(),
      endsAt:
          DateTime.tryParse(json['ends_at'] as String? ?? '') ?? DateTime.now(),
      daysLeft: (json['days_left'] as num?)?.toInt() ?? 0,
    );
  }
}

@immutable
class TournamentEntry {
  const TournamentEntry({
    required this.rank,
    required this.id,
    required this.username,
    required this.displayName,
    required this.colorHex,
    required this.seasonPoints,
    required this.totalPoints,
    required this.dailyPoints,
    required this.maxRadiusKm,
    required this.totalAreaM2,
    required this.totalDistanceM,
    required this.closedRidesCount,
    this.clubName,
    this.isPublicProfile = false,
  });

  final int rank;
  final String id;
  final String username;
  final String displayName;
  final String colorHex;
  final String? clubName;
  final bool isPublicProfile;
  final int seasonPoints;
  final int totalPoints;
  final int dailyPoints;
  final double maxRadiusKm;
  final double totalAreaM2;
  final double totalDistanceM;
  final int closedRidesCount;

  factory TournamentEntry.fromJson(Map<String, dynamic> json) {
    return TournamentEntry(
      rank: (json['rank'] as num?)?.toInt() ?? 0,
      id: json['id'] as String? ?? '',
      username: json['username'] as String? ?? '',
      displayName: json['display_name'] as String? ?? 'Райдер',
      colorHex: json['color_hex'] as String? ?? '#10B981',
      clubName: json['club_name'] as String?,
      isPublicProfile: json['is_public_profile'] == true,
      seasonPoints: (json['season_points'] as num?)?.toInt() ?? 0,
      totalPoints: (json['total_points'] as num?)?.toInt() ?? 0,
      dailyPoints: (json['daily_points'] as num?)?.toInt() ?? 0,
      maxRadiusKm: (json['max_radius_km'] as num?)?.toDouble() ?? 0,
      totalAreaM2: (json['total_area_m2'] as num?)?.toDouble() ?? 0,
      totalDistanceM: (json['total_distance_m'] as num?)?.toDouble() ?? 0,
      closedRidesCount: (json['closed_rides_count'] as num?)?.toInt() ?? 0,
    );
  }
}

@immutable
class ClubMapMember {
  const ClubMapMember({
    required this.id,
    required this.displayName,
    required this.username,
    required this.isPublicProfile,
    required this.colorHex,
    required this.totalAreaM2,
    required this.seasonPoints,
  });

  final String id;
  final String displayName;
  final String username;
  final bool isPublicProfile;
  final String colorHex;
  final double totalAreaM2;
  final int seasonPoints;

  factory ClubMapMember.fromJson(Map<String, dynamic> json) {
    return ClubMapMember(
      id: json['id'] as String? ?? '',
      displayName: json['display_name'] as String? ?? 'Райдер',
      username: json['username'] as String? ?? '',
      isPublicProfile: json['is_public_profile'] == true,
      colorHex: json['color_hex'] as String? ?? '#10B981',
      totalAreaM2: (json['total_area_m2'] as num?)?.toDouble() ?? 0,
      seasonPoints: (json['season_points'] as num?)?.toInt() ?? 0,
    );
  }
}

@immutable
class ClubMapOverview {
  const ClubMapOverview({
    required this.id,
    required this.name,
    required this.slug,
    required this.colorHex,
    required this.membersCount,
    required this.activeRidersCount,
    required this.areaM2,
    required this.seasonPoints,
    required this.totalDistanceM,
    required this.members,
    this.bbox,
  });

  final String id;
  final String name;
  final String slug;
  final String colorHex;
  final int membersCount;
  final int activeRidersCount;
  final double areaM2;
  final int seasonPoints;
  final double totalDistanceM;
  final List<double>? bbox;
  final List<ClubMapMember> members;

  factory ClubMapOverview.fromJson(Map<String, dynamic> json) {
    final rawBbox = json['bbox'];
    List<double>? parsedBbox;
    if (rawBbox is List && rawBbox.length == 4) {
      parsedBbox = rawBbox
          .map((e) => (e as num?)?.toDouble() ?? 0)
          .toList(growable: false);
    }
    final rawMembers = json['members'];
    final members = <ClubMapMember>[];
    if (rawMembers is List) {
      for (final item in rawMembers) {
        if (item is Map) {
          members.add(ClubMapMember.fromJson(Map<String, dynamic>.from(item)));
        }
      }
    }
    return ClubMapOverview(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? 'Велоклуб',
      slug: json['slug'] as String? ?? '',
      colorHex: json['color_hex'] as String? ?? '#059669',
      membersCount: (json['members_count'] as num?)?.toInt() ?? 0,
      activeRidersCount: (json['active_riders_count'] as num?)?.toInt() ?? 0,
      areaM2: (json['club_area_m2'] as num?)?.toDouble() ?? 0,
      seasonPoints: (json['season_points'] as num?)?.toInt() ?? 0,
      totalDistanceM: (json['total_distance_m'] as num?)?.toDouble() ?? 0,
      bbox: parsedBbox,
      members: members,
    );
  }
}

@immutable
class TournamentStandings {
  const TournamentStandings({
    required this.entries,
    this.season,
  });

  final TournamentSeason? season;
  final List<TournamentEntry> entries;
}

@immutable
class AdminRideItem {
  const AdminRideItem({
    required this.id,
    required this.userId,
    required this.username,
    required this.displayName,
    required this.colorHex,
    required this.title,
    required this.source,
    required this.startedAt,
    required this.durationSec,
    required this.distanceM,
    required this.capturedAreaM2,
    required this.stolenAreaM2,
    required this.startFinishGapM,
    required this.isArchived,
    this.isQa = false,
    this.avgSpeedKmh,
    this.maxSpeedKmh,
    this.elevationGainM,
    this.moderationStatus = 'approved',
    this.antiCheatScore = 0,
    this.antiCheatFlags = const <String>[],
    this.isMocked = false,
    this.creatorDevice,
  });

  final String id;
  final String userId;
  final String username;
  final String displayName;
  final String colorHex;
  final String title;
  final String source;
  final DateTime startedAt;
  final int durationSec;
  final double distanceM;
  final double? avgSpeedKmh;
  final double? maxSpeedKmh;
  final double? elevationGainM;
  final double capturedAreaM2;
  final double stolenAreaM2;
  final double startFinishGapM;
  final bool isArchived;
  final bool isQa;
  final String moderationStatus;
  final int antiCheatScore;
  final List<String> antiCheatFlags;
  final bool isMocked;
  final String? creatorDevice;

  factory AdminRideItem.fromJson(Map<String, dynamic> json) {
    final rawFlags = json['anti_cheat_flags'];
    final flags = rawFlags is List
        ? rawFlags.map((e) => '$e').toList(growable: false)
        : const <String>[];
    return AdminRideItem(
      id: json['id'] as String? ?? '',
      userId: json['user_id'] as String? ?? '',
      username: json['username'] as String? ?? 'rider',
      displayName: json['display_name'] as String? ?? 'Райдер',
      colorHex: json['color_hex'] as String? ?? '#10B981',
      title: json['title'] as String? ?? 'Заезд',
      source: json['source'] as String? ?? 'gpx',
      startedAt:
          DateTime.tryParse(json['started_at'] as String? ?? '') ?? DateTime.now(),
      durationSec: (json['duration_sec'] as num?)?.toInt() ?? 0,
      distanceM: (json['distance_m'] as num?)?.toDouble() ?? 0,
      avgSpeedKmh: (json['avg_speed_kmh'] as num?)?.toDouble(),
      maxSpeedKmh: (json['max_speed_kmh'] as num?)?.toDouble(),
      elevationGainM: (json['elevation_gain_m'] as num?)?.toDouble(),
      capturedAreaM2: (json['captured_area_m2'] as num?)?.toDouble() ?? 0,
      stolenAreaM2: (json['stolen_area_m2'] as num?)?.toDouble() ?? 0,
      startFinishGapM: (json['start_finish_gap_m'] as num?)?.toDouble() ?? 0,
      isArchived: json['is_archived'] == true,
      isQa: json['is_qa'] == true,
      moderationStatus: json['moderation_status'] as String? ?? 'approved',
      antiCheatScore: (json['anti_cheat_score'] as num?)?.toInt() ?? 0,
      antiCheatFlags: flags,
      isMocked: json['is_mocked'] == true,
      creatorDevice: json['creator_device'] as String?,
    );
  }
}

@immutable
class AdminDashboardData {
  const AdminDashboardData({
    required this.totalUsers,
    required this.totalRides,
    required this.closedRides,
    required this.openRides,
    required this.archivedRides,
    required this.activeTerritories,
    required this.rides,
    this.pendingReviewRides = 0,
    this.qaActiveRides = 0,
  });

  final int totalUsers;
  final int totalRides;
  final int closedRides;
  final int openRides;
  final int pendingReviewRides;
  final int archivedRides;
  final int activeTerritories;
  final int qaActiveRides;
  final List<AdminRideItem> rides;

  factory AdminDashboardData.fromJson(Map<String, dynamic> json) {
    final stats = json['stats'] is Map
        ? Map<String, dynamic>.from(json['stats'] as Map)
        : const <String, dynamic>{};
    final rawRides = json['rides'];
    final rides = <AdminRideItem>[];
    if (rawRides is List) {
      for (final item in rawRides) {
        if (item is Map) {
          rides.add(AdminRideItem.fromJson(Map<String, dynamic>.from(item)));
        }
      }
    }
    return AdminDashboardData(
      totalUsers: (stats['total_users'] as num?)?.toInt() ?? 0,
      totalRides: (stats['total_rides'] as num?)?.toInt() ?? 0,
      closedRides: (stats['closed_rides'] as num?)?.toInt() ?? 0,
      openRides: (stats['open_rides'] as num?)?.toInt() ?? 0,
      pendingReviewRides: (stats['pending_review_rides'] as num?)?.toInt() ?? 0,
      archivedRides: (stats['archived_rides'] as num?)?.toInt() ?? 0,
      activeTerritories: (stats['active_territories'] as num?)?.toInt() ?? 0,
      qaActiveRides: (stats['qa_active_rides'] as num?)?.toInt() ?? 0,
      rides: rides,
    );
  }
}

@immutable
class ReclaimTarget {
  const ReclaimTarget({
    required this.rivalUserId,
    required this.rivalDisplayName,
    required this.rivalUsername,
    required this.rivalColorHex,
    required this.lostAreaM2,
    required this.centerLat,
    required this.centerLng,
    required this.polygons,
  });

  final String rivalUserId;
  final String rivalDisplayName;
  final String rivalUsername;
  final String rivalColorHex;
  final double lostAreaM2;
  final double centerLat;
  final double centerLng;
  final List<List<List<LatLngPoint>>> polygons;
}

@immutable
class AreaKingSummary {
  const AreaKingSummary({
    required this.id,
    required this.title,
    required this.colorHex,
    required this.areaM2,
    required this.sharePercent,
  });

  final String id;
  final String title;
  final String colorHex;
  final double areaM2;
  final int sharePercent;
}

@immutable
class RiderShowcase {
  const RiderShowcase({
    required this.userId,
    required this.username,
    required this.displayName,
    required this.colorHex,
    required this.activeAreaM2,
    required this.fullUnclippedAreaM2,
    required this.totalDistanceM,
    required this.activePolygons,
    required this.fullPolygons,
    required this.rides,
    this.clubName,
    this.isPublicProfile = false,
  });

  final String userId;
  final String username;
  final String displayName;
  final String colorHex;
  final String? clubName;
  final bool isPublicProfile;
  final double activeAreaM2;
  final double fullUnclippedAreaM2;
  final double totalDistanceM;
  final List<List<List<LatLngPoint>>> activePolygons;
  final List<List<List<LatLngPoint>>> fullPolygons;
  final List<RiderShowcaseRide> rides;
}

final class RideDuplicate extends RideSubmissionResult {
  const RideDuplicate({
    required super.rideId,
    required super.capturedAreaM2,
    required super.stolenAreaM2,
  });
}
