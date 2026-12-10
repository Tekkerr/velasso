import 'package:flutter/foundation.dart';

/// Geographic WGS84 point.
@immutable
class LatLngPoint {
  const LatLngPoint(this.lat, this.lng)
      : assert(lat >= -90.0 && lat <= 90.0, 'Latitude must be in [-90, 90]'),
        assert(lng >= -180.0 && lng <= 180.0, 'Longitude must be in [-180, 180]');

  final double lat;
  final double lng;

  /// GeoJSON RFC 7946 coordinate order is [lng, lat].
  List<double> toGeoJsonCoordinate() => <double>[lng, lat];

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is LatLngPoint &&
          runtimeType == other.runtimeType &&
          lat == other.lat &&
          lng == other.lng;

  @override
  int get hashCode => Object.hash(lat, lng);

  @override
  String toString() => 'LatLngPoint(lat: $lat, lng: $lng)';
}

/// Recorded cycling telemetry point.
@immutable
class TrackPoint {
  const TrackPoint({
    required this.lat,
    required this.lng,
    this.timestamp,
    this.elevationM,
    this.speedMs,
    this.heartRateBpm,
    this.powerW,
    this.cadenceRpm,
    this.horizontalAccuracyM,
    this.verticalAccuracyM,
    this.speedAccuracyMs,
    this.headingDeg,
    this.isMocked = false,
    this.isPauseBoundary = false,
  });

  final double lat;
  final double lng;
  final DateTime? timestamp;
  final double? elevationM;
  final double? speedMs;
  final int? heartRateBpm;
  final int? powerW;
  final int? cadenceRpm;
  final double? horizontalAccuracyM;
  final double? verticalAccuracyM;
  final double? speedAccuracyMs;
  final double? headingDeg;
  final bool isMocked;
  final bool isPauseBoundary;

  LatLngPoint get point => LatLngPoint(lat, lng);

  TrackPoint copyWith({
    double? lat,
    double? lng,
    DateTime? timestamp,
    double? elevationM,
    double? speedMs,
    int? heartRateBpm,
    int? powerW,
    int? cadenceRpm,
    double? horizontalAccuracyM,
    double? verticalAccuracyM,
    double? speedAccuracyMs,
    double? headingDeg,
    bool? isMocked,
    bool? isPauseBoundary,
  }) {
    return TrackPoint(
      lat: lat ?? this.lat,
      lng: lng ?? this.lng,
      timestamp: timestamp ?? this.timestamp,
      elevationM: elevationM ?? this.elevationM,
      speedMs: speedMs ?? this.speedMs,
      heartRateBpm: heartRateBpm ?? this.heartRateBpm,
      powerW: powerW ?? this.powerW,
      cadenceRpm: cadenceRpm ?? this.cadenceRpm,
      horizontalAccuracyM: horizontalAccuracyM ?? this.horizontalAccuracyM,
      verticalAccuracyM: verticalAccuracyM ?? this.verticalAccuracyM,
      speedAccuracyMs: speedAccuracyMs ?? this.speedAccuracyMs,
      headingDeg: headingDeg ?? this.headingDeg,
      isMocked: isMocked ?? this.isMocked,
      isPauseBoundary: isPauseBoundary ?? this.isPauseBoundary,
    );
  }
}
