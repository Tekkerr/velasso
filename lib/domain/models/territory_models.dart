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
  });

  final String id;
  final String username;
  final String displayName;
  final String colorHex;
  final String? clubId;
  final String? clubName;
  final double totalAreaM2;
  final double totalDistanceM;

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

@immutable
class TerritoryFeature {
  const TerritoryFeature({
    required this.id,
    required this.title,
    required this.colorHex,
    required this.areaM2,
    required this.polygons,
    this.subtitle,
  });

  final String id;
  final String title;
  final String colorHex;
  final double areaM2;
  /// Polygons rendered for this territory: each polygon is `[outerRing, ...holes]`.
  final List<List<List<LatLngPoint>>> polygons;
  final String? subtitle;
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
    this.avgSpeedKmh,
    this.maxSpeedKmh,
    this.elevationGainM,
    this.avgHr,
    this.maxHr,
    this.avgPowerW,
    this.avgCadence,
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
  final double? avgSpeedKmh;
  final double? maxSpeedKmh;
  final double? elevationGainM;
  final int? avgHr;
  final int? maxHr;
  final int? avgPowerW;
  final int? avgCadence;
  final List<TelemetrySample> telemetrySamples;

  factory RideRecord.fromJson(Map<String, dynamic> json) {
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
      avgSpeedKmh: (json['avg_speed_kmh'] as num?)?.toDouble(),
      maxSpeedKmh: (json['max_speed_kmh'] as num?)?.toDouble(),
      elevationGainM: (json['elevation_gain_m'] as num?)?.toDouble(),
      avgHr: (json['avg_hr'] as num?)?.toInt(),
      maxHr: (json['max_hr'] as num?)?.toInt(),
      avgPowerW: (json['avg_power_w'] as num?)?.toInt(),
      avgCadence: (json['avg_cadence'] as num?)?.toInt(),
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
    this.archiveOnly = false,
  });

  final double totalAreaM2;
  final bool archiveOnly;
}

final class RideDuplicate extends RideSubmissionResult {
  const RideDuplicate({
    required super.rideId,
    required super.capturedAreaM2,
    required super.stolenAreaM2,
  });
}
