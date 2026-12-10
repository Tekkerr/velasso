import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:velasso/domain/models/parsed_ride.dart';
import 'package:velasso/domain/models/track_point.dart';
import 'package:velasso/domain/use_cases/loop_detector.dart';

enum RideModerationStatus {
  approved('approved'),
  manualReview('manual_review'),
  rejected('rejected');

  const RideModerationStatus(this.dbValue);
  final String dbValue;

  static RideModerationStatus fromDb(String? raw) {
    return switch (raw) {
      'manual_review' => RideModerationStatus.manualReview,
      'rejected' => RideModerationStatus.rejected,
      _ => RideModerationStatus.approved,
    };
  }
}

/// Complete 22-signal cycling anti-cheat dictionary inspired by INTVL's
/// `BIKE_RULE_LABELS`, adapted for Velasso's telemetry and PostGIS moderation.
const Map<String, String> kBikeAntiCheatRuleLabels = <String, String>{
  'mocked_gps': 'Подмена GPS (Mock Location)',
  'whole_ride_avg_60': 'Средняя скорость > 60 км/ч (автобан)',
  'whole_ride_avg_42': 'Средняя скорость > 42 км/ч за поездку',
  'sustained_short_50': 'Удержание > 50 км/ч без спуска',
  'sustained_long_60': 'Удержание > 60 км/ч на длинном участке',
  'flat_peak_105': 'Пиковая скорость > 105 км/ч на равнине',
  'vam_review_2000': 'Набор VAM > 2 000 м/ч (уровень Мирового тура)',
  'vam_hard_3500': 'Набор VAM > 3 500 м/ч (физически невозможно)',
  'f8_speed_grade': 'Скорость > 30 км/ч в крутой подъём ≥ 6.5% (мотор/авто)',
  'f2_power_decoupling': 'Высокая скорость при низкой мощности (< 85 Вт)',
  'f4_zero_cadence': 'Езда > 28 км/ч при нулевом каденсе (курок газа/авто)',
  'f4_over_gear': 'Скорость выше предела передачи 54×10 по каденсу',
  'cadence_decouple': 'Искусственно плоский каденс без связи со скоростью',
  'f5_hr_windows': 'Покой ЧСС (≤ 92 уд/мин) при высокой скорости/подъёме',
  'hr_decouple': 'Замороженный пульс без реакции на нагрузку',
  'f9_stop_signature': 'Автомобильный профиль разгона со светофоров (0→45+ км/ч)',
  'f3_fit_event': 'Скачок координат > 1 км через паузу/склейку трека',
  'gps_teleport_excess': 'Массовые GPS-телепорты (> 12% отброшенных точек)',
  'degenerate_distance': 'Вырожденная геометрия («по линейке» малым числом точек)',
  'overlap': 'Накрутка кругов по одному коридору (> 75% повторов)',
  'synthetic_uniform_pace': 'Синтетический GPX с идеально постоянным шагом скорости',
  'duration_distance_mismatch': 'Расхождение дистанции и длительности трека',
};

String describeBikeAntiCheatFlag(String code) =>
    kBikeAntiCheatRuleLabels[code] ?? code;

@immutable
class BikeAntiCheatVerdict {
  const BikeAntiCheatVerdict({
    required this.status,
    required this.score,
    required this.flags,
  });

  final RideModerationStatus status;
  final int score;
  final List<String> flags;
}

/// Evaluates all 22 cycling anti-cheat signals on a parsed ride.
BikeAntiCheatVerdict evaluateBikeAntiCheat(ParsedRide ride) {
  final flags = <String>[];
  var score = 0;
  var hardReject = false;

  void addFlag(String code, int weight, {bool reject = false}) {
    if (!flags.contains(code)) {
      flags.add(code);
      score += weight;
    }
    if (reject) {
      hardReject = true;
    }
  }

  final pts = ride.points;

  // 1. Mocked GPS hardware flag
  if (ride.mockedRatio > 0 || pts.any((p) => p.isMocked)) {
    addFlag('mocked_gps', 120, reject: true);
  }

  if (!ride.hasTrackTimestamps) {
    return BikeAntiCheatVerdict(
      status: hardReject
          ? RideModerationStatus.rejected
          : RideModerationStatus.approved,
      score: score,
      flags: List<String>.unmodifiable(flags),
    );
  }

  // 2 & 3. Whole-ride average speed checks
  final avgKmh = ride.avgSpeedKmh ?? 0.0;
  if (avgKmh > 60.0 && ride.distanceM >= 500) {
    addFlag('whole_ride_avg_60', 120, reject: true);
  } else if (avgKmh > 42.0 && ride.distanceM >= 3000) {
    addFlag('whole_ride_avg_42', 50);
  }

  // 18. Excessive GPS teleport rejection ratio
  final rawCount = ride.rawPointCount ?? pts.length;
  if (ride.rejectedJumpCount >= 8 &&
      rawCount > 0 &&
      (ride.rejectedJumpCount / rawCount) > 0.12) {
    addFlag('gps_teleport_excess', 45);
  }

  // 19. Degenerate straight-line synthetic geometry
  if (ride.distanceM >= 6000 && pts.length <= 6) {
    addFlag('degenerate_distance', 55);
  }

  // 22. Duration vs polyline distance mismatch
  if (pts.length >= 2 && ride.durationSec >= 60) {
    var polyLenM = 0.0;
    for (var i = 1; i < pts.length; i++) {
      if (!pts[i].isPauseBoundary) {
        polyLenM += haversineDistanceMeters(pts[i - 1].point, pts[i].point);
      }
    }
    final polySpeedKmh = (polyLenM / ride.durationSec) * 3.6;
    if (polySpeedKmh > 62.0 && polyLenM >= 1000) {
      addFlag('duration_distance_mismatch', 70);
    } else if (avgKmh > 0 &&
        polyLenM >= 2000 &&
        (polySpeedKmh - avgKmh).abs() > 22.0) {
      addFlag('duration_distance_mismatch', 50);
    }
  }

  if (pts.length >= 2) {
    _evaluateSegmentAndSensorSignals(pts, ride, addFlag);
  }

  final RideModerationStatus status;
  if (hardReject || score >= 100) {
    status = RideModerationStatus.rejected;
  } else if (score >= 45) {
    status = RideModerationStatus.manualReview;
  } else {
    status = RideModerationStatus.approved;
  }

  return BikeAntiCheatVerdict(
    status: status,
    score: score,
    flags: List<String>.unmodifiable(flags),
  );
}

void _evaluateSegmentAndSensorSignals(
  List<TrackPoint> pts,
  ParsedRide ride,
  void Function(String code, int weight, {bool reject}) addFlag,
) {
  var short50Sec = 0.0;
  var long60Sec = 0.0;
  var maxShort50Sec = 0.0;
  var maxLong60Sec = 0.0;

  // Rolling climb / grade / stop-and-go trackers
  final segSpeedsKmh = <double>[];
  final cadValues = <double>[];
  final hrValues = <double>[];
  final powerValues = <double>[];

  var fastPointsWithCadSensor = 0;
  var zeroCadWhileFast = 0;
  var overGearWhileFast = 0;
  var hasAnyPositiveCadence = false;

  var steepFastDistM = 0.0;
  var maxSteepFastDistM = 0.0;

  // Automotive stop-and-go state: last time speed was < 5 km/h
  DateTime? lastStoppedAt;
  var carStopGoCount = 0;
  var armedForStopGo = false;
  if (pts.isNotEmpty &&
      pts.first.timestamp != null &&
      pts.first.speedMs != null &&
      pts.first.speedMs! * 3.6 <= 5.0) {
    lastStoppedAt = pts.first.timestamp;
    armedForStopGo = true;
  }

  // Pause splice jumps (f3_fit_event)
  for (var i = 1; i < pts.length; i++) {
    final prev = pts[i - 1];
    final curr = pts[i];
    final segDistM = haversineDistanceMeters(prev.point, curr.point);

    if (curr.isPauseBoundary) {
      if (segDistM > 1000.0) {
        addFlag('f3_fit_event', 45);
      }
      short50Sec = 0;
      long60Sec = 0;
      steepFastDistM = 0;
      armedForStopGo = false;
      continue;
    }

    double? dtSec;
    if (prev.timestamp != null && curr.timestamp != null) {
      final ms = curr.timestamp!.difference(prev.timestamp!).inMilliseconds;
      if (ms > 0) dtSec = ms / 1000.0;
    }

    final double? spdMs = curr.speedMs ??
        ((dtSec != null && dtSec >= 0.5) ? (segDistM / dtSec) : null);
    final spdKmh = spdMs != null ? spdMs * 3.6 : null;

    final double grade =
        (prev.elevationM != null && curr.elevationM != null && segDistM >= 5.0)
            ? ((curr.elevationM! - prev.elevationM!) / segDistM)
            : 0.0;

    if (spdKmh != null && spdKmh.isFinite) {
      if (spdKmh > 3.0) {
        segSpeedsKmh.add(spdKmh);
      }

      // 8. Flat peak > 105 km/h
      if (spdKmh > 105.0 && grade > -0.02) {
        addFlag('flat_peak_105', 80);
      }

      // 6 & 7. Sustained > 50 km/h (non-descent) & > 60 km/h
      final stepSec = dtSec ?? 1.0;
      if (stepSec <= 30.0) {
        if (spdKmh > 50.0 && grade >= -0.01) {
          short50Sec += stepSec;
          if (short50Sec > maxShort50Sec) maxShort50Sec = short50Sec;
        } else {
          short50Sec = 0;
        }

        if (spdKmh > 60.0) {
          long60Sec += stepSec;
          if (long60Sec > maxLong60Sec) maxLong60Sec = long60Sec;
        } else {
          long60Sec = 0;
        }
      }

      // 9. Speed vs steep uphill grade (f8_speed_grade): > 30 km/h on >= 6.5% grade
      if (spdKmh > 30.0 && grade >= 0.065) {
        steepFastDistM += segDistM;
        if (steepFastDistM > maxSteepFastDistM) {
          maxSteepFastDistM = steepFastDistM;
        }
      } else if (grade < 0.03 || spdKmh < 24.0) {
        steepFastDistM = 0;
      }

      // 16. Automotive traffic-light stop-and-go signature (0..5 km/h -> 46+ km/h in <= 12s)
      if (spdKmh <= 5.0 && curr.timestamp != null) {
        lastStoppedAt = curr.timestamp;
        armedForStopGo = true;
      } else if (armedForStopGo &&
          spdKmh >= 46.0 &&
          lastStoppedAt != null &&
          curr.timestamp != null) {
        final launchSec =
            curr.timestamp!.difference(lastStoppedAt).inMilliseconds / 1000.0;
        if (launchSec > 0 && launchSec <= 12.0 && grade >= -0.015) {
          carStopGoCount++;
          armedForStopGo = false;
        } else if (launchSec > 15.0) {
          armedForStopGo = false;
        }
      }
    }

    // Sensor collection
    if (curr.cadenceRpm != null) {
      if (curr.cadenceRpm! > 0) {
        hasAnyPositiveCadence = true;
        cadValues.add(curr.cadenceRpm!.toDouble());
      }
      if (spdKmh != null && spdKmh > 28.0 && grade >= -0.005) {
        fastPointsWithCadSensor++;
        final rpm = curr.cadenceRpm!;
        if (rpm == 0) {
          zeroCadWhileFast++;
        } else if (rpm >= 40 && spdKmh > rpm * 0.72) {
          // Exceeds 54x10 road gear (~11.5m development => 0.69 km/h per RPM)
          overGearWhileFast++;
        }
      }
    }
    if (curr.heartRateBpm != null && curr.heartRateBpm! > 0) {
      hrValues.add(curr.heartRateBpm!.toDouble());
    }
    if (curr.powerW != null && curr.powerW! >= 0) {
      powerValues.add(curr.powerW!.toDouble());
    }
  }

  if (maxShort50Sec >= 60.0) {
    addFlag('sustained_short_50', 45);
  }
  if (maxLong60Sec >= 180.0) {
    addFlag('sustained_long_60', 75);
  }
  if (maxSteepFastDistM >= 250.0) {
    addFlag('f8_speed_grade', 65);
  }
  if (carStopGoCount >= 3) {
    addFlag('f9_stop_signature', 50);
  }

  // 4 & 5. Sliding-window VAM check (>= 150 s climb window, >= 100 m gain)
  _evaluateSlidingVam(pts, addFlag);

  // 10. Power decoupling
  if (powerValues.length >= 20 && (ride.avgSpeedKmh ?? 0) > 36.0) {
    final avgPwr = powerValues.reduce((a, b) => a + b) / powerValues.length;
    if (avgPwr < 85.0 && (ride.elevationLossM ?? 0) <= (ride.elevationGainM ?? 0) + 30) {
      addFlag('f2_power_decoupling', 50);
    }
  }

  // 11 & 12. Zero cadence & over-gear
  if (hasAnyPositiveCadence && fastPointsWithCadSensor >= 15) {
    if ((zeroCadWhileFast / fastPointsWithCadSensor) > 0.45) {
      addFlag('f4_zero_cadence', 55);
    }
    if ((overGearWhileFast / fastPointsWithCadSensor) > 0.35) {
      addFlag('f4_over_gear', 45);
    }
  }

  // 13. Cadence decoupling (synthetic constant RPM while speed swings widely)
  if (cadValues.length >= 30 && segSpeedsKmh.length >= 30) {
    final cadStats = _meanAndStd(cadValues);
    final spdRange =
        segSpeedsKmh.reduce(math.max) - segSpeedsKmh.reduce(math.min);
    if (cadStats.std < 0.8 && spdRange > 15.0) {
      addFlag('cadence_decouple', 35);
    }
  }

  // 14 & 15. Heart rate anomalies
  if (hrValues.length >= 20) {
    final maxHr = hrValues.reduce(math.max);
    final hrStats = _meanAndStd(hrValues);
    if (maxHr <= 92.0 && (ride.avgSpeedKmh ?? 0) > 34.0) {
      addFlag('f5_hr_windows', 45);
    }
    if (hrValues.length >= 30 &&
        hrStats.std < 0.8 &&
        (ride.avgSpeedKmh ?? 0) > 28.0) {
      addFlag('hr_decouple', 35);
    }
  }

  // 20. Excessive route overlap (circuit grinding on tiny segment)
  if (ride.distanceM >= 5000 && pts.length >= 80) {
    final visitedCells = <String>{};
    var totalGridSteps = 0;
    String? prevCell;
    for (final p in pts) {
      // ~28m x 28m spatial cells
      final cell = '${(p.lat * 4000).floor()}:${(p.lng * 2500).floor()}';
      if (cell != prevCell) {
        totalGridSteps++;
        visitedCells.add(cell);
        prevCell = cell;
      }
    }
    if (totalGridSteps >= 60 && (visitedCells.length / totalGridSteps) < 0.25) {
      addFlag('overlap', 35);
    }
  }

  // 21. Synthetic uniform pace GPX generator check
  if (segSpeedsKmh.length >= 30) {
    final spdStats = _meanAndStd(segSpeedsKmh);
    if (spdStats.mean > 26.0 && (spdStats.std / spdStats.mean) < 0.008) {
      addFlag('synthetic_uniform_pace', 55);
    }
  }
}

void _evaluateSlidingVam(
  List<TrackPoint> pts,
  void Function(String code, int weight, {bool reject}) addFlag,
) {
  var maxVam = 0.0;
  var left = 0;

  for (var right = 1; right < pts.length; right++) {
    if (pts[right].isPauseBoundary) {
      left = right;
      continue;
    }
    final tRight = pts[right].timestamp;
    final eRight = pts[right].elevationM;
    if (tRight == null || eRight == null) continue;

    while (left < right) {
      final tLeft = pts[left].timestamp;
      if (tLeft == null) {
        left++;
        continue;
      }
      final spanSec = tRight.difference(tLeft).inSeconds;
      if (spanSec > 300 && right - left > 2) {
        left++;
      } else {
        break;
      }
    }

    for (var k = left; k < right; k++) {
      final tStart = pts[k].timestamp;
      final eStart = pts[k].elevationM;
      if (tStart == null || eStart == null) continue;
      final dtSec = tRight.difference(tStart).inSeconds;
      if (dtSec < 150) break;
      final dEle = eRight - eStart;
      if (dEle >= 100.0) {
        final vam = (dEle / dtSec) * 3600.0;
        if (vam > maxVam) {
          maxVam = vam;
        }
      }
    }
  }

  if (maxVam > 3500.0) {
    addFlag('vam_hard_3500', 120, reject: true);
  } else if (maxVam > 2000.0) {
    addFlag('vam_review_2000', 55);
  }
}

({double mean, double std}) _meanAndStd(List<double> values) {
  if (values.isEmpty) return (mean: 0.0, std: 0.0);
  final mean = values.reduce((a, b) => a + b) / values.length;
  var sq = 0.0;
  for (final v in values) {
    final d = v - mean;
    sq += d * d;
  }
  return (mean: mean, std: math.sqrt(sq / values.length));
}
