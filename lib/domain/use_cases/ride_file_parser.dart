import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:fit_dart_sdk/fit_dart_sdk.dart';
import 'package:velasso/domain/models/parsed_ride.dart';
import 'package:velasso/domain/models/track_point.dart';
import 'package:velasso/domain/use_cases/bike_anti_cheat.dart';
import 'package:velasso/domain/use_cases/gps_track_pipeline.dart';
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
  final fileId = decoded.messages.fileIdMesgs.isNotEmpty
      ? decoded.messages.fileIdMesgs.first
      : null;
  final headerTime =
      session?.startTime ?? fileId?.timeCreated ?? session?.timestamp;
  final fitCreatorParts = <String>[
    if (fileId?.manufacturer != null) '${fileId!.manufacturer}',
    if (fileId?.productName != null && fileId!.productName!.trim().isNotEmpty)
      fileId.productName!.trim(),
  ];

  return _buildRideSummary(
    title: fallbackTitle,
    source: RideSource.fit,
    fileHash: hash,
    points: points,
    headerTime: headerTime,
    creatorDevice: fitCreatorParts.isEmpty ? null : fitCreatorParts.join(' '),
    sessionDistanceM: session?.totalDistance,
    sessionDurationSec: session?.totalTimerTime?.round(),
    sessionTotalAscentM: session?.totalAscent?.toDouble(),
    sessionAvgHr: session?.avgHeartRate,
    sessionMaxHr: session?.maxHeartRate,
    sessionAvgPower: session?.avgPower,
    sessionAvgCadence: session?.avgCadence,
  );
}

/// Parses `.gpx` bytes in a single XML pass, supporting Garmin TPX and Zepp Life
/// (`CDATA` track names, `<ns3:speed>` in m/s, decimal `<ns3:cad>`).
ParsedRide parseGpxBytes(Uint8List bytes, {required String fallbackTitle}) {
  if (bytes.isEmpty) {
    throw const RideParseException('GPX файл пуст.');
  }

  final hash = sha256.convert(bytes).toString();
  final xmlText = utf8.decode(bytes, allowMalformed: true);

  final XmlDocument doc;
  try {
    doc = XmlDocument.parse(xmlText);
  } catch (e) {
    throw RideParseException('Не удалось прочитать GPX: $e');
  }

  final rawCreator = doc.rootElement.getAttribute('creator')?.trim();
  final creator = (rawCreator ?? '').toLowerCase();
  final isWristPedometerGpx = creator.contains('zepp') ||
      creator.contains('amazfit') ||
      creator.contains('mifit') ||
      creator.contains('mi fitness');

  DateTime? headerTime;
  for (final meta in doc.findAllElements('metadata')) {
    for (final child in meta.childElements) {
      if (child.name.local.toLowerCase() == 'time') {
        headerTime = DateTime.tryParse(child.innerText.trim());
        if (headerTime != null) break;
      }
    }
    if (headerTime != null) break;
  }
  if (headerTime == null) {
    for (final child in doc.rootElement.childElements) {
      if (child.name.local.toLowerCase() == 'time') {
        headerTime = DateTime.tryParse(child.innerText.trim());
        if (headerTime != null) break;
      }
    }
  }

  String? trackName;
  for (final trk in doc.findAllElements('trk')) {
    for (final child in trk.childElements) {
      final tag = child.name.local.toLowerCase();
      if (tag == 'name' && trackName == null) {
        final candidate = child.innerText.trim();
        if (candidate.isNotEmpty) {
          trackName = candidate;
        }
      } else if (tag == 'time' && headerTime == null) {
        headerTime = DateTime.tryParse(child.innerText.trim());
      }
    }
    if (trackName != null && headerTime != null) break;
  }

  final points = <TrackPoint>[];
  final segments = doc.findAllElements('trkseg').toList(growable: false);
  final pointGroups = segments.isNotEmpty
      ? segments.map((seg) => seg.findElements('trkpt')).toList(growable: false)
      : <Iterable<XmlElement>>[doc.findAllElements('trkpt')];

  for (var segIdx = 0; segIdx < pointGroups.length; segIdx++) {
    var firstInNewSegment = segIdx > 0 && points.isNotEmpty;
    for (final pt in pointGroups[segIdx]) {
      final lat = double.tryParse(pt.getAttribute('lat') ?? '');
      final lng = double.tryParse(pt.getAttribute('lon') ?? '');
      if (lat == null || lng == null || lat.abs() > 90 || lng.abs() > 180) {
        continue;
      }

      double? ele;
      DateTime? time;
      double? speedMs;
      double? accuracyM;
      int? hr;
      int? cad;
      int? pwr;

      for (final child in pt.childElements) {
        final tag = child.name.local.toLowerCase();
        if (tag == 'ele') {
          ele = double.tryParse(child.innerText.trim());
        } else if (tag == 'time') {
          time = DateTime.tryParse(child.innerText.trim());
        } else if (tag == 'extensions') {
          for (final ext in child.descendants.whereType<XmlElement>()) {
            final extTag = ext.name.local.toLowerCase();
            final rawVal = ext.innerText.trim();
            if (extTag == 'hr') {
              hr = double.tryParse(rawVal)?.round();
            } else if (!isWristPedometerGpx &&
                (extTag == 'cad' || extTag == 'cadence')) {
              cad = double.tryParse(rawVal)?.round();
            } else if (extTag == 'power' || extTag == 'watts') {
              pwr = double.tryParse(rawVal)?.round();
            } else if (extTag == 'speed') {
              speedMs = double.tryParse(rawVal);
            } else if (extTag == 'accuracy' || extTag == 'hacc') {
              accuracyM = double.tryParse(rawVal);
            }
          }
        }
      }

      points.add(
        TrackPoint(
          lat: lat,
          lng: lng,
          timestamp: time,
          elevationM: ele,
          speedMs: speedMs,
          heartRateBpm: hr,
          cadenceRpm: cad,
          powerW: pwr,
          horizontalAccuracyM: accuracyM,
          isPauseBoundary: firstInNewSegment,
        ),
      );
      firstInNewSegment = false;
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
    headerTime: headerTime,
    creatorDevice: (rawCreator != null && rawCreator.isNotEmpty) ? rawCreator : null,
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
  DateTime? headerTime,
  String? creatorDevice,
  double? sessionDistanceM,
  int? sessionDurationSec,
  double? sessionTotalAscentM,
  int? sessionAvgHr,
  int? sessionMaxHr,
  int? sessionAvgPower,
  int? sessionAvgCadence,
}) {
  final gpsReport = preprocessCyclingTrack(points, source: source);
  final cleaned = gpsReport.cleanedPoints;

  var totalDistM = 0.0;
  var maxSpeedKmh = 0.0;

  var hrSum = 0;
  var hrCount = 0;
  var maxHr = 0;

  var powerSum = 0;
  var powerCount = 0;

  var cadenceSum = 0;
  var cadenceCount = 0;

  DateTime? firstPointTime;
  DateTime? lastPointTime;
  var hasPauseBoundaries = false;
  for (final pt in cleaned) {
    if (pt.isPauseBoundary) {
      hasPauseBoundaries = true;
    }
    if (pt.timestamp != null) {
      firstPointTime ??= pt.timestamp;
      lastPointTime = pt.timestamp;
    }
  }

  final hasTrackTimestamps = firstPointTime != null || headerTime != null;
  final startedAt = (firstPointTime ?? headerTime ?? DateTime.now().toUtc()).toUtc();
  final rawSamples = <TelemetrySample>[];

  for (var i = 0; i < cleaned.length; i++) {
    final curr = cleaned[i];
    double? pointSpeedKmh = curr.speedMs != null ? curr.speedMs! * 3.6 : null;

    if (i > 0 && !curr.isPauseBoundary) {
      final prev = cleaned[i - 1];
      final segDist = haversineDistanceMeters(prev.point, curr.point);

      // Ignore stationary GPS micro-drift when speed < 0.45 m/s and step < 1.8 m
      final isStationaryDrift =
          segDist < 1.8 && curr.speedMs != null && curr.speedMs! < 0.45;
      if (!isStationaryDrift) {
        totalDistM += segDist;
      }

      if (pointSpeedKmh == null &&
          prev.timestamp != null &&
          curr.timestamp != null) {
        final dtSec =
            curr.timestamp!.difference(prev.timestamp!).inMilliseconds / 1000.0;
        if (dtSec > 0.2) {
          pointSpeedKmh = (segDist / dtSec) * 3.6;
        }
      }
    }

    if (pointSpeedKmh != null && pointSpeedKmh.isFinite && pointSpeedKmh < 144) {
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
    if (curr.cadenceRpm != null && curr.cadenceRpm! > 0) {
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

  final computedElapsedSec =
      (firstPointTime != null && lastPointTime != null && lastPointTime.isAfter(firstPointTime))
          ? math.max(1, lastPointTime.difference(firstPointTime).inSeconds)
          : 0;

  final distanceM =
      (sessionDistanceM != null && sessionDistanceM > 0) ? sessionDistanceM : totalDistM;
  final durationSec = (sessionDurationSec != null && sessionDurationSec > 0)
      ? sessionDurationSec
      : (hasPauseBoundaries && gpsReport.movingDurationSec > 0
          ? gpsReport.movingDurationSec
          : computedElapsedSec);
  final movingSec = gpsReport.movingDurationSec > 0
      ? gpsReport.movingDurationSec
      : (durationSec > 0 ? durationSec : null);

  final elevGainM = gpsReport.elevationGainM > 0
      ? gpsReport.elevationGainM
      : (sessionTotalAscentM != null && sessionTotalAscentM > 0
          ? sessionTotalAscentM
          : 0.0);

  final double? avgSpeedKmh =
      durationSec > 0 ? double.parse(((distanceM / durationSec) * 3.6).toStringAsFixed(1)) : null;
  final rawAvgCadence = sessionAvgCadence ??
      (cadenceCount > 0 ? (cadenceSum / cadenceCount).round() : null);
  final validAvgCadence =
      (rawAvgCadence != null && rawAvgCadence >= 35 && rawAvgCadence <= 180)
          ? rawAvgCadence
          : null;

  final baseRide = ParsedRide(
    title: title,
    source: source,
    fileHash: fileHash,
    startedAt: startedAt,
    durationSec: durationSec,
    movingDurationSec: movingSec,
    distanceM: distanceM,
    hasTrackTimestamps: hasTrackTimestamps,
    avgSpeedKmh: avgSpeedKmh,
    maxSpeedKmh:
        maxSpeedKmh > 0 ? double.parse(maxSpeedKmh.toStringAsFixed(1)) : null,
    elevationGainM:
        elevGainM > 0 ? double.parse(elevGainM.toStringAsFixed(1)) : null,
    elevationLossM: gpsReport.elevationLossM > 0
        ? double.parse(gpsReport.elevationLossM.toStringAsFixed(1))
        : null,
    avgHr: sessionAvgHr ?? (hrCount > 0 ? (hrSum / hrCount).round() : null),
    maxHr: sessionMaxHr ?? (maxHr > 0 ? maxHr : null),
    avgPowerW:
        sessionAvgPower ?? (powerCount > 0 ? (powerSum / powerCount).round() : null),
    avgCadence: validAvgCadence,
    creatorDevice: creatorDevice,
    rawPointCount: gpsReport.rawPointCount,
    rejectedJumpCount: gpsReport.totalRejectedCount,
    mockedRatio: gpsReport.mockedRatio,
    chosenAccuracyThresholdM: gpsReport.chosenAccuracyThresholdM,
    points: cleaned,
    telemetrySamples: _downsample(rawSamples, _maxTelemetrySamples),
  );

  final verdict = evaluateBikeAntiCheat(baseRide);
  return baseRide.copyWithAntiCheat(
    antiCheatScore: verdict.score,
    antiCheatFlags: verdict.flags,
    recommendedModerationStatus: verdict.status.dbValue,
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
