import 'package:flutter_test/flutter_test.dart';
import 'package:velasso/domain/models/parsed_ride.dart';
import 'package:velasso/domain/models/track_point.dart';
import 'package:velasso/domain/use_cases/gps_track_pipeline.dart';

void main() {
  group('gps_track_pipeline', () {
    test('chooseAccuracyThreshold selects strictest rung keeping >= 90% of points', () {
      final t0 = DateTime.utc(2026, 12, 5, 8, 0, 0);
      // 19 clean fixes (accuracy <= 14m) + 1 bad 65m bounce => 19/20 = 95% >= 90% at 15m rung
      final openRoadPoints = List<TrackPoint>.generate(
        20,
        (i) => TrackPoint(
          lat: 56.8300 + i * 0.0001,
          lng: 60.5900,
          timestamp: t0.add(Duration(seconds: i * 2)),
          horizontalAccuracyM: i == 10 ? 65.0 : 12.0,
        ),
      );

      final openGate = chooseAccuracyThreshold(openRoadPoints);
      expect(openGate.thresholdMeters, equals(15.0));
      expect(openGate.keepRatio, greaterThanOrEqualTo(0.90));

      final openReport = preprocessCyclingTrack(
        openRoadPoints,
        source: RideSource.phoneGps,
      );
      expect(openReport.rejectedAccuracyCount, equals(1));
      expect(openReport.cleanedPoints, hasLength(19));

      // Urban canyon: 18 fixes at 28m, 2 fixes at 80m => escalates to 30m rung (90% kept)
      final urbanPoints = List<TrackPoint>.generate(
        20,
        (i) => TrackPoint(
          lat: 56.8300 + i * 0.0001,
          lng: 60.5900,
          timestamp: t0.add(Duration(seconds: i * 2)),
          horizontalAccuracyM: i < 2 ? 80.0 : 28.0,
        ),
      );

      final urbanGate = chooseAccuracyThreshold(urbanPoints);
      expect(urbanGate.thresholdMeters, equals(30.0));
      expect(urbanGate.keepRatio, closeTo(0.90, 1e-6));
    });

    test('strips single-point GPS speed teleport without losing subsequent real points', () {
      final t0 = DateTime.utc(2026, 12, 5, 8, 0, 0);
      final points = <TrackPoint>[
        TrackPoint(lat: 56.8300, lng: 60.5900, timestamp: t0),
        TrackPoint(lat: 56.8302, lng: 60.5900, timestamp: t0.add(const Duration(seconds: 3))),
        // Sudden 5 km teleport in 2 seconds (~2500 m/s >> 40 m/s)
        TrackPoint(lat: 56.8750, lng: 60.5900, timestamp: t0.add(const Duration(seconds: 5))),
        // Immediately back on real street
        TrackPoint(lat: 56.8305, lng: 60.5900, timestamp: t0.add(const Duration(seconds: 7))),
        TrackPoint(lat: 56.8308, lng: 60.5900, timestamp: t0.add(const Duration(seconds: 10))),
      ];

      final report = preprocessCyclingTrack(points, source: RideSource.gpx);
      expect(report.rejectedSpeedJumpCount, equals(1));
      expect(report.cleanedPoints, hasLength(4));
      expect(
        report.cleanedPoints.any((p) => p.lat > 56.85),
        isFalse,
      );
    });

    test('strips lateral building-wall hairpin bounce outlier', () {
      final t0 = DateTime.utc(2026, 12, 5, 8, 0, 0);
      final points = <TrackPoint>[
        TrackPoint(lat: 56.8300, lng: 60.5900, timestamp: t0),
        TrackPoint(lat: 56.8301, lng: 60.5900, timestamp: t0.add(const Duration(seconds: 2))),
        // 45m sideways bounce into a building and immediately back to the road
        TrackPoint(lat: 56.83015, lng: 60.59075, timestamp: t0.add(const Duration(seconds: 4))),
        TrackPoint(lat: 56.8302, lng: 60.5900, timestamp: t0.add(const Duration(seconds: 6))),
        TrackPoint(lat: 56.8303, lng: 60.5900, timestamp: t0.add(const Duration(seconds: 8))),
      ];

      final report = preprocessCyclingTrack(points, source: RideSource.phoneGps);
      expect(report.rejectedOutlierCount, greaterThanOrEqualTo(1));
      expect(
        report.cleanedPoints.any((p) => p.lng > 60.5905),
        isFalse,
      );
    });

    test('elevation hysteresis suppresses flat GPS altitude jitter while keeping real climb', () {
      final t0 = DateTime.utc(2026, 12, 5, 8, 0, 0);
      // 80 points every ~7.8m on flat road with +-2.0m alternating GPS altitude noise
      final flatNoisy = List<TrackPoint>.generate(
        80,
        (i) => TrackPoint(
          lat: 56.8300 + i * 0.00007,
          lng: 60.5900,
          timestamp: t0.add(Duration(seconds: i)),
          elevationM: 240.0 + (i.isEven ? 2.0 : -2.0),
        ),
      );

      final flatReport = preprocessCyclingTrack(flatNoisy, source: RideSource.phoneGps);
      expect(flatReport.elevationGainM, equals(0.0));

      // Real steady climb from 200m to 245m (+45m) over ~900m, then descent to 220m (-25m)
      final hillPoints = <TrackPoint>[];
      for (var i = 0; i <= 60; i++) {
        hillPoints.add(
          TrackPoint(
            lat: 56.8300 + i * 0.00013,
            lng: 60.5900,
            timestamp: t0.add(Duration(seconds: i * 3)),
            elevationM: 200.0 + (45.0 * i / 60.0),
          ),
        );
      }
      for (var j = 1; j <= 30; j++) {
        hillPoints.add(
          TrackPoint(
            lat: 56.8378 + j * 0.00013,
            lng: 60.5900,
            timestamp: t0.add(Duration(seconds: (60 + j) * 3)),
            elevationM: 245.0 - (25.0 * j / 30.0),
          ),
        );
      }

      final hillReport = preprocessCyclingTrack(hillPoints, source: RideSource.phoneGps);
      expect(hillReport.elevationGainM, closeTo(45.0, 2.5));
      expect(hillReport.elevationLossM, closeTo(25.0, 2.5));
    });

    test('computes mockedRatio and respects pause boundaries in movingDurationSec', () {
      final t0 = DateTime.utc(2026, 12, 5, 8, 0, 0);
      final points = <TrackPoint>[
        TrackPoint(lat: 56.8300, lng: 60.5900, timestamp: t0, isMocked: false),
        TrackPoint(
          lat: 56.8304,
          lng: 60.5900,
          timestamp: t0.add(const Duration(seconds: 10)),
          isMocked: true,
        ),
        // 15-minute coffee pause, resumed 500m away
        TrackPoint(
          lat: 56.8350,
          lng: 60.5900,
          timestamp: t0.add(const Duration(minutes: 15, seconds: 10)),
          isPauseBoundary: true,
          isMocked: false,
        ),
        TrackPoint(
          lat: 56.8355,
          lng: 60.5900,
          timestamp: t0.add(const Duration(minutes: 15, seconds: 22)),
          isMocked: false,
        ),
      ];

      final report = preprocessCyclingTrack(points, source: RideSource.phoneGps);
      expect(report.cleanedPoints, hasLength(4));
      expect(report.mockedPointCount, equals(1));
      expect(report.mockedRatio, closeTo(0.25, 1e-6));
      // Moving duration excludes the 15-minute pause gap (10s + 12s = 22s)
      expect(report.movingDurationSec, equals(22));
    });
  });
}
