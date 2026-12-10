import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:velasso/domain/models/parsed_ride.dart';
import 'package:velasso/domain/models/track_point.dart';
import 'package:velasso/domain/use_cases/loop_detector.dart';

/// Adaptive horizontal GPS accuracy rungs (in meters), inspired by INTVL's
/// `ACCURACY_LADDER` (`keepRatio >= 0.90`), tuned for urban & park cycling.
const List<double> kAccuracyLadderMeters = <double>[
  15.0,
  22.0,
  30.0,
  40.0,
  50.0,
  75.0,
  100.0,
];

const double kAccuracyMinKeepRatio = 0.90;
const double kMaxCyclingSpeedMs = 40.0; // 144 km/h ceiling
const double kMaxCyclingAccelerationMs2 = 12.0;
const double kElevationWindowGpsRadiusM = 35.0; // 70 m triangular kernel
const double kElevationWindowFitRadiusM = 18.0; // 36 m triangular kernel for barometer
const double kElevationHysteresisGpsM = 3.5;
const double kElevationHysteresisFitM = 1.5;

@immutable
class AccuracyThresholdChoice {
  const AccuracyThresholdChoice({
    required this.thresholdMeters,
    required this.keepRatio,
  });

  final double? thresholdMeters;
  final double keepRatio;
}

@immutable
class GpsPipelineReport {
  const GpsPipelineReport({
    required this.cleanedPoints,
    required this.rawPointCount,
    required this.chosenAccuracyThresholdM,
    required this.rejectedAccuracyCount,
    required this.rejectedSpeedJumpCount,
    required this.rejectedAccelSpikeCount,
    required this.rejectedOutlierCount,
    required this.mockedPointCount,
    required this.mockedRatio,
    required this.elevationGainM,
    required this.elevationLossM,
    required this.movingDurationSec,
  });

  final List<TrackPoint> cleanedPoints;
  final int rawPointCount;
  final double? chosenAccuracyThresholdM;
  final int rejectedAccuracyCount;
  final int rejectedSpeedJumpCount;
  final int rejectedAccelSpikeCount;
  final int rejectedOutlierCount;
  final int mockedPointCount;
  final double mockedRatio;
  final double elevationGainM;
  final double elevationLossM;
  final int movingDurationSec;

  int get totalRejectedCount =>
      rejectedAccuracyCount +
      rejectedSpeedJumpCount +
      rejectedAccelSpikeCount +
      rejectedOutlierCount;
}

/// Picks the strictest horizontal accuracy rung that retains at least
/// [minKeepRatio] (90%) of accuracy-annotated GPS fixes.
AccuracyThresholdChoice chooseAccuracyThreshold(
  List<TrackPoint> points, {
  List<double> ladder = kAccuracyLadderMeters,
  double minKeepRatio = kAccuracyMinKeepRatio,
}) {
  final withAccuracy = points
      .where((p) => p.horizontalAccuracyM != null && p.horizontalAccuracyM! >= 0)
      .toList(growable: false);
  if (withAccuracy.isEmpty || ladder.isEmpty) {
    return const AccuracyThresholdChoice(thresholdMeters: null, keepRatio: 1.0);
  }

  for (final rung in ladder) {
    final kept =
        withAccuracy.where((p) => p.horizontalAccuracyM! <= rung).length;
    final ratio = kept / withAccuracy.length;
    if (ratio >= minKeepRatio) {
      return AccuracyThresholdChoice(thresholdMeters: rung, keepRatio: ratio);
    }
  }

  final fallback = ladder.last;
  final kept =
      withAccuracy.where((p) => p.horizontalAccuracyM! <= fallback).length;
  return AccuracyThresholdChoice(
    thresholdMeters: fallback,
    keepRatio: kept / withAccuracy.length,
  );
}

/// Executes the 5-stage cycling GPS cleanup and elevation hysteresis pipeline:
/// 1. Adaptive accuracy gate (`ACCURACY_LADDER`, >= 90% retention)
/// 2. Haversine segment speed gate (`<= 40 m/s`)
/// 3. 3-point acceleration spike gate (`<= 12 m/s^2`)
/// 4. Geometric building-wall hairpin bounce removal
/// 5. Distance-window elevation smoothing (`100 m` GPS / `40 m` FIT) + peak-valley hysteresis
GpsPipelineReport preprocessCyclingTrack(
  List<TrackPoint> rawPoints, {
  required RideSource source,
}) {
  if (rawPoints.isEmpty) {
    return const GpsPipelineReport(
      cleanedPoints: <TrackPoint>[],
      rawPointCount: 0,
      chosenAccuracyThresholdM: null,
      rejectedAccuracyCount: 0,
      rejectedSpeedJumpCount: 0,
      rejectedAccelSpikeCount: 0,
      rejectedOutlierCount: 0,
      mockedPointCount: 0,
      mockedRatio: 0.0,
      elevationGainM: 0.0,
      elevationLossM: 0.0,
      movingDurationSec: 0,
    );
  }

  final mockedCount = rawPoints.where((p) => p.isMocked).length;
  final mockedRatio = mockedCount / rawPoints.length;

  // Stage 1: Adaptive Accuracy Gate
  final accChoice = chooseAccuracyThreshold(rawPoints);
  var rejectedAccuracy = 0;
  var stage1 = <TrackPoint>[];
  if (accChoice.thresholdMeters == null) {
    stage1 = List<TrackPoint>.from(rawPoints);
  } else {
    final limit = accChoice.thresholdMeters!;
    var carryPause = false;
    for (final pt in rawPoints) {
      final acc = pt.horizontalAccuracyM;
      if (acc != null && acc > limit) {
        rejectedAccuracy++;
        if (pt.isPauseBoundary) {
          carryPause = true;
        }
        continue;
      }
      if (carryPause && !pt.isPauseBoundary) {
        stage1.add(pt.copyWith(isPauseBoundary: true));
      } else {
        stage1.add(pt);
      }
      carryPause = false;
    }
    if (stage1.length < 2 && rawPoints.length >= 2) {
      stage1 = List<TrackPoint>.from(rawPoints);
      rejectedAccuracy = 0;
    }
  }

  // Stage 2: Segment Speed Gate (against last accepted point)
  var rejectedSpeed = 0;
  final stage2 = <TrackPoint>[];
  if (stage1.isNotEmpty) {
    stage2.add(stage1.first);
    var consecutiveRejects = 0;
    var carryPause = false;

    for (var i = 1; i < stage1.length; i++) {
      final curr = carryPause && !stage1[i].isPauseBoundary
          ? stage1[i].copyWith(isPauseBoundary: true)
          : stage1[i];
      final prev = stage2.last;

      if (curr.isPauseBoundary || prev.timestamp == null || curr.timestamp == null) {
        stage2.add(curr);
        consecutiveRejects = 0;
        carryPause = false;
        continue;
      }

      final dtMs = curr.timestamp!.difference(prev.timestamp!).inMilliseconds;
      final segDist = haversineDistanceMeters(prev.point, curr.point);

      if (dtMs <= 0) {
        if (segDist > 20.0) {
          rejectedSpeed++;
        } else if (segDist > 0.5) {
          stage2.add(curr);
        }
        continue;
      }

      final dtSec = dtMs / 1000.0;
      final speedMs = segDist / dtSec;
      if (speedMs > kMaxCyclingSpeedMs) {
        if (consecutiveRejects >= 3 && dtSec > 30.0) {
          // Recover from a corrupt early anchor after a tunnel/signal loss
          stage2.add(curr.copyWith(isPauseBoundary: true));
          consecutiveRejects = 0;
          carryPause = false;
        } else {
          rejectedSpeed++;
          consecutiveRejects++;
          if (curr.isPauseBoundary) carryPause = true;
        }
      } else {
        stage2.add(curr);
        consecutiveRejects = 0;
        carryPause = false;
      }
    }
  }

  // Stage 3: 3-Point Acceleration Gate
  var rejectedAccel = 0;
  final stage3 = <TrackPoint>[];
  if (stage2.length < 3) {
    stage3.addAll(stage2);
  } else {
    stage3.add(stage2[0]);
    stage3.add(stage2[1]);
    var consecutiveRejects = 0;

    for (var i = 2; i < stage2.length; i++) {
      final curr = stage2[i];
      final p1 = stage3[stage3.length - 1];
      final p0 = stage3[stage3.length - 2];

      if (curr.isPauseBoundary ||
          p1.isPauseBoundary ||
          p0.timestamp == null ||
          p1.timestamp == null ||
          curr.timestamp == null) {
        stage3.add(curr);
        consecutiveRejects = 0;
        continue;
      }

      final dt1 = p1.timestamp!.difference(p0.timestamp!).inMilliseconds / 1000.0;
      final dt2 = curr.timestamp!.difference(p1.timestamp!).inMilliseconds / 1000.0;
      if (dt1 < 0.4 || dt2 < 0.4) {
        stage3.add(curr);
        continue;
      }

      final v1 = haversineDistanceMeters(p0.point, p1.point) / dt1;
      final v2 = haversineDistanceMeters(p1.point, curr.point) / dt2;
      final accel = (v2 - v1).abs() / dt2;

      if (accel > kMaxCyclingAccelerationMs2 &&
          haversineDistanceMeters(p1.point, curr.point) > 18.0 &&
          consecutiveRejects < 2) {
        rejectedAccel++;
        consecutiveRejects++;
      } else {
        stage3.add(curr);
        consecutiveRejects = 0;
      }
    }
  }

  // Stage 4: Geometric Building-Wall Hairpin Outlier Removal
  var rejectedOutliers = 0;
  var stage4 = stage3;
  for (var pass = 0; pass < 2 && stage4.length >= 3; pass++) {
    final nextPass = <TrackPoint>[stage4.first];
    var droppedInPass = 0;
    var i = 1;
    while (i < stage4.length - 1) {
      final a = nextPass.last;
      final b = stage4[i];
      final c = stage4[i + 1];

      if (!b.isPauseBoundary && !c.isPauseBoundary) {
        final dAb = haversineDistanceMeters(a.point, b.point);
        final dBc = haversineDistanceMeters(b.point, c.point);
        final dAc = haversineDistanceMeters(a.point, c.point);
        final dtAcSec = (a.timestamp != null && c.timestamp != null)
            ? c.timestamp!.difference(a.timestamp!).inMilliseconds / 1000.0
            : 0.0;

        final isHairpinSpike = dAb >= 12.0 &&
            dBc >= 12.0 &&
            dAc < 30.0 &&
            (dAb + dBc) > 3.0 * math.max(dAc, 1.0) &&
            (dtAcSec <= 0 || dtAcSec <= 30.0);

        if (isHairpinSpike) {
          rejectedOutliers++;
          droppedInPass++;
          i++;
          continue;
        }
      }

      nextPass.add(b);
      i++;
    }
    nextPass.add(stage4.last);
    stage4 = nextPass;
    if (droppedInPass == 0) break;
  }

  if (stage4.length < 2 && rawPoints.length >= 2) {
    stage4 = <TrackPoint>[rawPoints.first, rawPoints.last];
  }

  // Stage 5: Distance-Window Elevation Smoothing + Peak-Valley Hysteresis
  final windowRadiusM = source == RideSource.fit
      ? kElevationWindowFitRadiusM
      : kElevationWindowGpsRadiusM;
  final hysteresisM = source == RideSource.fit
      ? kElevationHysteresisFitM
      : kElevationHysteresisGpsM;

  final elevationResult = _smoothAndAccumulateElevation(
    stage4,
    windowRadiusM: windowRadiusM,
    hysteresisM: hysteresisM,
  );

  final movingSec = _computeMovingDurationSec(elevationResult.points);

  return GpsPipelineReport(
    cleanedPoints: elevationResult.points,
    rawPointCount: rawPoints.length,
    chosenAccuracyThresholdM: accChoice.thresholdMeters,
    rejectedAccuracyCount: rejectedAccuracy,
    rejectedSpeedJumpCount: rejectedSpeed,
    rejectedAccelSpikeCount: rejectedAccel,
    rejectedOutlierCount: rejectedOutliers,
    mockedPointCount: mockedCount,
    mockedRatio: mockedRatio,
    elevationGainM: elevationResult.gainM,
    elevationLossM: elevationResult.lossM,
    movingDurationSec: movingSec,
  );
}

class _ElevationSummary {
  const _ElevationSummary({
    required this.points,
    required this.gainM,
    required this.lossM,
  });

  final List<TrackPoint> points;
  final double gainM;
  final double lossM;
}

_ElevationSummary _smoothAndAccumulateElevation(
  List<TrackPoint> points, {
  required double windowRadiusM,
  required double hysteresisM,
}) {
  if (points.isEmpty) {
    return const _ElevationSummary(
      points: <TrackPoint>[],
      gainM: 0.0,
      lossM: 0.0,
    );
  }

  final n = points.length;
  final segIds = List<int>.filled(n, 0);
  final cumDist = List<double>.filled(n, 0.0);
  var currentSeg = 0;

  for (var i = 1; i < n; i++) {
    if (points[i].isPauseBoundary) {
      currentSeg++;
      segIds[i] = currentSeg;
      cumDist[i] = 0.0;
    } else {
      segIds[i] = currentSeg;
      cumDist[i] =
          cumDist[i - 1] + haversineDistanceMeters(points[i - 1].point, points[i].point);
    }
  }

  final smoothed = List<TrackPoint>.generate(n, (i) {
    final baseEle = points[i].elevationM;
    if (baseEle == null || !baseEle.isFinite) return points[i];

    final seg = segIds[i];
    final centerDist = cumDist[i];
    var weightedSum = baseEle;
    var weightTotal = 1.0;

    for (var l = i - 1; l >= 0 && segIds[l] == seg; l--) {
      final delta = centerDist - cumDist[l];
      if (delta >= windowRadiusM) break;
      final e = points[l].elevationM;
      if (e != null && e.isFinite) {
        final w = 1.0 - (delta / windowRadiusM);
        weightedSum += e * w;
        weightTotal += w;
      }
    }
    for (var r = i + 1; r < n && segIds[r] == seg; r++) {
      final delta = cumDist[r] - centerDist;
      if (delta >= windowRadiusM) break;
      final e = points[r].elevationM;
      if (e != null && e.isFinite) {
        final w = 1.0 - (delta / windowRadiusM);
        weightedSum += e * w;
        weightTotal += w;
      }
    }

    return points[i].copyWith(elevationM: weightedSum / weightTotal);
  }, growable: false);

  var gainM = 0.0;
  var lossM = 0.0;

  var activeSeg = -1;
  var trend = 0; // 0 = undecided, 1 = climbing, -1 = descending
  var minVal = 0.0;
  var maxVal = 0.0;
  var extreme = 0.0;

  for (var i = 0; i < n; i++) {
    final ele = smoothed[i].elevationM;
    if (ele == null || !ele.isFinite) continue;

    if (segIds[i] != activeSeg) {
      activeSeg = segIds[i];
      trend = 0;
      minVal = ele;
      maxVal = ele;
      extreme = ele;
      continue;
    }

    if (trend == 0) {
      if (ele < minVal) minVal = ele;
      if (ele > maxVal) maxVal = ele;
      if (ele - minVal >= hysteresisM) {
        gainM += ele - minVal;
        trend = 1;
        extreme = ele;
      } else if (maxVal - ele >= hysteresisM) {
        lossM += maxVal - ele;
        trend = -1;
        extreme = ele;
      }
    } else if (trend == 1) {
      if (ele >= extreme) {
        gainM += ele - extreme;
        extreme = ele;
      } else if (extreme - ele >= hysteresisM) {
        lossM += extreme - ele;
        trend = -1;
        extreme = ele;
      }
    } else {
      if (ele <= extreme) {
        lossM += extreme - ele;
        extreme = ele;
      } else if (ele - extreme >= hysteresisM) {
        gainM += ele - extreme;
        trend = 1;
        extreme = ele;
      }
    }
  }

  return _ElevationSummary(
    points: smoothed,
    gainM: gainM,
    lossM: lossM,
  );
}

int _computeMovingDurationSec(List<TrackPoint> points) {
  if (points.length < 2) return 0;
  var movingMs = 0;

  for (var i = 1; i < points.length; i++) {
    final prev = points[i - 1];
    final curr = points[i];
    if (curr.isPauseBoundary || prev.timestamp == null || curr.timestamp == null) {
      continue;
    }
    final dtMs = curr.timestamp!.difference(prev.timestamp!).inMilliseconds;
    if (dtMs <= 0) continue;

    final segDist = haversineDistanceMeters(prev.point, curr.point);
    final dtSec = dtMs / 1000.0;
    final impliedSpeedMs = segDist / dtSec;

    final isLongStoppedGap = dtSec > 20.0 && impliedSpeedMs < 0.45;
    final isStationaryFix =
        segDist < 1.5 && ((curr.speedMs != null && curr.speedMs! < 0.45) || impliedSpeedMs < 0.35);

    if (!isLongStoppedGap && !isStationaryFix) {
      movingMs += dtMs;
    }
  }

  return (movingMs / 1000.0).round();
}
