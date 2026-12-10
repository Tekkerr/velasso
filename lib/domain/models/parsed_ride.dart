import 'package:flutter/foundation.dart';
import 'package:velasso/domain/models/track_point.dart';
import 'package:velasso/domain/use_cases/loop_detector.dart';

enum RideSource {
  fit('fit'),
  gpx('gpx'),
  phoneGps('phone_gps');

  const RideSource(this.dbValue);
  final String dbValue;
}

@immutable
class TelemetrySample {
  const TelemetrySample({
    required this.elapsedSec,
    this.speedKmh,
    this.hrBpm,
    this.elevationM,
    this.powerW,
    this.cadenceRpm,
  });

  final int elapsedSec;
  final double? speedKmh;
  final int? hrBpm;
  final double? elevationM;
  final int? powerW;
  final int? cadenceRpm;

  Map<String, dynamic> toJson() => <String, dynamic>{
        't': elapsedSec,
        if (speedKmh != null) 'spd': double.parse(speedKmh!.toStringAsFixed(1)),
        if (hrBpm != null) 'hr': hrBpm,
        if (elevationM != null) 'ele': double.parse(elevationM!.toStringAsFixed(1)),
        if (powerW != null) 'pwr': powerW,
        if (cadenceRpm != null) 'cad': cadenceRpm,
      };

  factory TelemetrySample.fromJson(Map<String, dynamic> json) {
    return TelemetrySample(
      elapsedSec: (json['t'] as num?)?.toInt() ?? 0,
      speedKmh: (json['spd'] as num?)?.toDouble(),
      hrBpm: (json['hr'] as num?)?.toInt(),
      elevationM: (json['ele'] as num?)?.toDouble(),
      powerW: (json['pwr'] as num?)?.toInt(),
      cadenceRpm: (json['cad'] as num?)?.toInt(),
    );
  }
}

@immutable
class ParsedRide {
  const ParsedRide({
    required this.title,
    required this.source,
    required this.fileHash,
    required this.startedAt,
    required this.durationSec,
    required this.distanceM,
    required this.points,
    required this.telemetrySamples,
    this.hasTrackTimestamps = true,
    this.movingDurationSec,
    this.avgSpeedKmh,
    this.maxSpeedKmh,
    this.elevationGainM,
    this.elevationLossM,
    this.avgHr,
    this.maxHr,
    this.avgPowerW,
    this.avgCadence,
    this.creatorDevice,
    this.rawPointCount,
    this.rejectedJumpCount = 0,
    this.mockedRatio = 0.0,
    this.chosenAccuracyThresholdM,
    this.antiCheatScore = 0,
    this.antiCheatFlags = const <String>[],
    this.recommendedModerationStatus = 'approved',
  });

  final String title;
  final RideSource source;
  final String fileHash;
  final DateTime startedAt;
  final int durationSec;
  final int? movingDurationSec;
  final double distanceM;
  final bool hasTrackTimestamps;
  final double? avgSpeedKmh;
  final double? maxSpeedKmh;
  final double? elevationGainM;
  final double? elevationLossM;
  final int? avgHr;
  final int? maxHr;
  final int? avgPowerW;
  final int? avgCadence;
  final String? creatorDevice;
  final int? rawPointCount;
  final int rejectedJumpCount;
  final double mockedRatio;
  final double? chosenAccuracyThresholdM;
  final int antiCheatScore;
  final List<String> antiCheatFlags;
  final String recommendedModerationStatus;
  final List<TrackPoint> points;
  final List<TelemetrySample> telemetrySamples;

  ParsedRide copyWithAntiCheat({
    required int antiCheatScore,
    required List<String> antiCheatFlags,
    required String recommendedModerationStatus,
  }) {
    return ParsedRide(
      title: title,
      source: source,
      fileHash: fileHash,
      startedAt: startedAt,
      durationSec: durationSec,
      movingDurationSec: movingDurationSec,
      distanceM: distanceM,
      points: points,
      telemetrySamples: telemetrySamples,
      hasTrackTimestamps: hasTrackTimestamps,
      avgSpeedKmh: avgSpeedKmh,
      maxSpeedKmh: maxSpeedKmh,
      elevationGainM: elevationGainM,
      elevationLossM: elevationLossM,
      avgHr: avgHr,
      maxHr: maxHr,
      avgPowerW: avgPowerW,
      avgCadence: avgCadence,
      creatorDevice: creatorDevice,
      rawPointCount: rawPointCount,
      rejectedJumpCount: rejectedJumpCount,
      mockedRatio: mockedRatio,
      chosenAccuracyThresholdM: chosenAccuracyThresholdM,
      antiCheatScore: antiCheatScore,
      antiCheatFlags: antiCheatFlags,
      recommendedModerationStatus: recommendedModerationStatus,
    );
  }

  Map<String, dynamic> toRouteGeoJson() {
    final raw = points.map((p) => p.point).toList(growable: false);
    final simplified = raw.length > 20
        ? simplifyDouglasPeucker(raw, toleranceMeters: 6.0)
        : raw;
    return <String, dynamic>{
      'type': 'LineString',
      'coordinates':
          simplified.map((p) => p.toGeoJsonCoordinate()).toList(growable: false),
    };
  }
}
