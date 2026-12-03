import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:fit_dart_sdk/fit_dart_sdk.dart';
import 'package:gpx/gpx.dart';
import 'package:velasso/domain/models/parsed_ride.dart';
import 'package:velasso/domain/models/track_point.dart';
import 'package:velasso/domain/use_cases/loop_detector.dart';
import 'package:xml/xml.dart';

class RideParseException implements Exception {
  const RideParseException(this.message);
  final String message;

  @override
  String toString() => 'RideParseException: $message';
}

const double _semicircleToDeg = 180.0 / 2147483648.0;
const int _maxTelemetrySamples = 160;

/// Parses raw Garmin/Wahoo/iGPSPORT/Magene `.fit` bytes at the data boundary.
ParsedRide parseFitBytes(Uint8List bytes, {required String fallbackTitle}) {
  if (bytes.length < 14) {
    throw const RideParseException('FIT файл пуст или повреждён.');
  }

  final hash = sha256.convert(bytes).toString();
  final decoder = FitDecoder(bytes);
  if (!decoder.isFit()) {
    throw const RideParseException('Файл не соответствует формату FIT.');
  }

  final DecodeResult decoded;
  try {
    decoded = decoder.decode();
  } catch (e) {
    throw RideParseException('Не удалось прочитать FIT: $e');
  }

  final records = decoded.messages.recordMesgs;
  final points = <TrackPoint>[];
  for (final rec in records) {
    final rawLat = rec.positionLat;
    final rawLng = rec.positionLong;
    if (rawLat == null || rawLng == null) continue;

    final lat = rawLat * _semicircleToDeg;
    final lng = rawLng * _semicircleToDeg;
    if (lat.abs() > 90 || lng.abs() > 180 || (lat == 0 && lng == 0)) {
      continue;
    }

    points.add(
      TrackPoint(
        lat: lat,
        lng: lng,
        timestamp: rec.timestamp,
        elevationM: rec.enhancedAltitude ?? rec.altitude,
        speedMs: rec.enhancedSpeed ?? rec.speed,
        heartRateBpm: rec.heartRate,
        powerW: rec.power,
        cadenceRpm: rec.cadence,
      ),
    );
  }

  if (points.length < 2) {
    throw const RideParseException(
      'В FIT файле недостаточно GPS-точек для построения маршрута.',
    );
  }

  final session = decoded.messages.sessionMesgs.isNotEmpty
      ? decoded.messages.sessionMesgs.first
      : null;

  return _buildRideSummary(
    title: fallbackTitle,
    source: RideSource.fit,
    fileHash: hash,
    points: points,
    sessionDistanceM: session?.totalDistance,
    sessionDurationSec: session?.totalTimerTime?.round(),
    sessionAvgHr: session?.avgHeartRate,
    sessionMaxHr: session?.maxHeartRate,
    sessionAvgPower: session?.avgPower,
    sessionAvgCadence: session?.avgCadence,
  );
}

/// Parses `.gpx` bytes (including Garmin TPX extensions for HR/cadence/power).
ParsedRide parseGpxBytes(Uint8List bytes, {required String fallbackTitle}) {
  if (bytes.isEmpty) {
    throw const RideParseException('GPX файл пуст.');
  }

  final hash = sha256.convert(bytes).toString();
  final xmlText = utf8.decode(bytes, allowMalformed: true);

  final Gpx gpx;
  try {
    gpx = GpxReader().fromString(xmlText);
  } catch (e) {
    throw RideParseException('Не удалось прочитать GPX: $e');
  }

  final tpxList = _extractGpxTrackPointExtensions(xmlText);
  var tpxIndex = 0;

  String? trackName;
  final points = <TrackPoint>[];

  for (final trk in gpx.trks) {
    trackName ??= trk.name?.trim();
    for (final seg in trk.trksegs) {
      for (final wpt in seg.trkpts) {
        final ext = tpxIndex < tpxList.length ? tpxList[tpxIndex] : const _GpxExt();
        tpxIndex++;

        final lat = wpt.lat;
        final lng = wpt.lon;
        if (lat == null || lng == null || lat.abs() > 90 || lng.abs() > 180) {
          continue;
        }

        points.add(
          TrackPoint(
            lat: lat,
            lng: lng,
            timestamp: wpt.time,
            elevationM: wpt.ele,
            heartRateBpm: ext.hr,
            cadenceRpm: ext.cadence,
            powerW: ext.power,
          ),
        );
      }
    }
  }

  if (points.length < 2) {
    throw const RideParseException(
      'В GPX файле недостаточно GPS-точек для построения маршрута.',
    );
  }

  final title = (trackName != null && trackName.isNotEmpty)
      ? trackName
      : fallbackTitle;

  return _buildRideSummary(
    title: title,
    source: RideSource.gpx,
    fileHash: hash,
    points: points,
  );
}

/// Converts live smartphone GPS points into a [ParsedRide] with a deterministic hash.
ParsedRide buildRideFromRecordedPoints(
  List<TrackPoint> points, {
  required String title,
}) {
  if (points.length < 2) {
    throw const RideParseException('Нужно минимум 2 GPS-точки для сохранения заезда.');
  }

  final canonical = points
      .map(
        (p) =>
            '${p.lat.toStringAsFixed(6)},${p.lng.toStringAsFixed(6)},${p.timestamp?.millisecondsSinceEpoch ?? 0}',
      )
      .join('|');
  final hash = sha256.convert(utf8.encode(canonical)).toString();

  return _buildRideSummary(
    title: title,
    source: RideSource.phoneGps,
    fileHash: hash,
    points: points,
  );
}

ParsedRide _buildRideSummary({
  required String title,
  required RideSource source,
  required String fileHash,
  required List<TrackPoint> points,
  double? sessionDistanceM,
  int? sessionDurationSec,
  int? sessionAvgHr,
  int? sessionMaxHr,
  int? sessionAvgPower,
  int? sessionAvgCadence,
}) {
  var totalDistM = 0.0;
  var elevGainM = 0.0;
  var maxSpeedKmh = 0.0;

  var hrSum = 0;
  var hrCount = 0;
  var maxHr = 0;

  var powerSum = 0;
  var powerCount = 0;

  var cadenceSum = 0;
  var cadenceCount = 0;

  final startedAt = points.first.timestamp ?? DateTime.now().toUtc();
  final rawSamples = <TelemetrySample>[];

  for (var i = 0; i < points.length; i++) {
    final curr = points[i];
    double? pointSpeedKmh = curr.speedMs != null ? curr.speedMs! * 3.6 : null;

    if (i > 0) {
      final prev = points[i - 1];
      final segDist = haversineDistanceMeters(prev.point, curr.point);
      totalDistM += segDist;

      if (prev.elevationM != null && curr.elevationM != null) {
        final diffEle = curr.elevationM! - prev.elevationM!;
        if (diffEle > 0.4) {
          elevGainM += diffEle;
        }
      }

      if (pointSpeedKmh == null &&
          prev.timestamp != null &&
          curr.timestamp != null) {
        final dtSec = curr.timestamp!.difference(prev.timestamp!).inMilliseconds / 1000.0;
        if (dtSec > 0.2) {
          pointSpeedKmh = (segDist / dtSec) * 3.6;
        }
      }
    }

    if (pointSpeedKmh != null && pointSpeedKmh.isFinite && pointSpeedKmh < 120) {
      maxSpeedKmh = math.max(maxSpeedKmh, pointSpeedKmh);
    }

    if (curr.heartRateBpm != null && curr.heartRateBpm! > 0) {
      hrSum += curr.heartRateBpm!;
      hrCount++;
      maxHr = math.max(maxHr, curr.heartRateBpm!);
    }
    if (curr.powerW != null && curr.powerW! >= 0) {
      powerSum += curr.powerW!;
      powerCount++;
    }
    if (curr.cadenceRpm != null && curr.cadenceRpm! >= 0) {
      cadenceSum += curr.cadenceRpm!;
      cadenceCount++;
    }

    final elapsedSec = curr.timestamp != null
        ? math.max(0, curr.timestamp!.difference(startedAt).inSeconds)
        : i;

    rawSamples.add(
      TelemetrySample(
        elapsedSec: elapsedSec,
        speedKmh: pointSpeedKmh,
        hrBpm: curr.heartRateBpm,
        elevationM: curr.elevationM,
        powerW: curr.powerW,
        cadenceRpm: curr.cadenceRpm,
      ),
    );
  }

  final endedAt = points.last.timestamp;
  final computedDurationSec = endedAt != null
      ? math.max(1, endedAt.difference(startedAt).inSeconds)
      : points.length;

  final distanceM =
      (sessionDistanceM != null && sessionDistanceM > 0) ? sessionDistanceM : totalDistM;
  final durationSec =
      (sessionDurationSec != null && sessionDurationSec > 0)
          ? sessionDurationSec
          : computedDurationSec;

  final avgSpeedKmh = durationSec > 0 ? (distanceM / durationSec) * 3.6 : 0.0;

  return ParsedRide(
    title: title,
    source: source,
    fileHash: fileHash,
    startedAt: startedAt,
    durationSec: durationSec,
    distanceM: distanceM,
    avgSpeedKmh: double.parse(avgSpeedKmh.toStringAsFixed(1)),
    maxSpeedKmh: maxSpeedKmh > 0 ? double.parse(maxSpeedKmh.toStringAsFixed(1)) : null,
    elevationGainM: elevGainM > 0 ? double.parse(elevGainM.toStringAsFixed(1)) : null,
    avgHr: sessionAvgHr ?? (hrCount > 0 ? (hrSum / hrCount).round() : null),
    maxHr: sessionMaxHr ?? (maxHr > 0 ? maxHr : null),
    avgPowerW: sessionAvgPower ?? (powerCount > 0 ? (powerSum / powerCount).round() : null),
    avgCadence: sessionAvgCadence ?? (cadenceCount > 0 ? (cadenceSum / cadenceCount).round() : null),
    points: points,
    telemetrySamples: _downsample(rawSamples, _maxTelemetrySamples),
  );
}

List<TelemetrySample> _downsample(List<TelemetrySample> samples, int maxCount) {
  if (samples.length <= maxCount) return samples;
  final step = samples.length / maxCount;
  final out = <TelemetrySample>[];
  for (var i = 0; i < maxCount; i++) {
    final idx = math.min((i * step).floor(), samples.length - 1);
    out.add(samples[idx]);
  }
  return out;
}

class _GpxExt {
  const _GpxExt({this.hr, this.cadence, this.power});
  final int? hr;
  final int? cadence;
  final int? power;
}

List<_GpxExt> _extractGpxTrackPointExtensions(String xmlText) {
  try {
    final doc = XmlDocument.parse(xmlText);
    final result = <_GpxExt>[];
    for (final pt in doc.findAllElements('trkpt')) {
      int? hr;
      int? cad;
      int? pwr;
      for (final elem in pt.descendants.whereType<XmlElement>()) {
        final local = elem.name.local.toLowerCase();
        if (local == 'hr') {
          hr = int.tryParse(elem.innerText.trim());
        } else if (local == 'cad' || local == 'cadence') {
          cad = int.tryParse(elem.innerText.trim());
        } else if (local == 'power' || local == 'watts') {
          pwr = int.tryParse(elem.innerText.trim());
        }
      }
      result.add(_GpxExt(hr: hr, cadence: cad, power: pwr));
    }
    return result;
  } catch (_) {
    return const <_GpxExt>[];
  }
}
