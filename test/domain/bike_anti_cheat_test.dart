import 'package:flutter_test/flutter_test.dart';
import 'package:velasso/domain/models/parsed_ride.dart';
import 'package:velasso/domain/models/track_point.dart';
import 'package:velasso/domain/use_cases/bike_anti_cheat.dart';

void main() {
  group('BikeAntiCheatAnalyzer', () {
    test('approves honest urban cycling ride with normal telemetry', () {
      final t0 = DateTime.utc(2026, 12, 8, 9, 0, 0);
      final pts = List<TrackPoint>.generate(
        60,
        (i) => TrackPoint(
          lat: 56.8300 + i * 0.00025, // ~27.8 m per 4s => ~25 km/h
          lng: 60.5900 + (i.isEven ? 0.00002 : -0.00002),
          timestamp: t0.add(Duration(seconds: i * 4)),
          elevationM: 240.0 + (i * 0.2),
          speedMs: 6.9 + (i % 5) * 0.25,
          heartRateBpm: 142 + (i % 7),
          cadenceRpm: 82 + (i % 6),
          powerW: 185 + (i % 9) * 5,
        ),
      );

      final ride = ParsedRide(
        title: 'Утренний круг',
        source: RideSource.fit,
        fileHash: 'clean-hash',
        startedAt: t0,
        durationSec: 236,
        distanceM: 1640,
        avgSpeedKmh: 25.0,
        maxSpeedKmh: 31.2,
        elevationGainM: 12.0,
        avgHr: 145,
        maxHr: 152,
        avgPowerW: 205,
        avgCadence: 85,
        points: pts,
        telemetrySamples: const <TelemetrySample>[],
      );

      final verdict = evaluateBikeAntiCheat(ride);
      expect(verdict.status, RideModerationStatus.approved);
      expect(verdict.flags, isEmpty);
      expect(verdict.score, equals(0));
    });

    test('hard-rejects ride with mocked GPS points', () {
      final t0 = DateTime.utc(2026, 12, 8, 9, 0, 0);
      final pts = <TrackPoint>[
        TrackPoint(lat: 56.8300, lng: 60.5900, timestamp: t0, isMocked: true),
        TrackPoint(
          lat: 56.8350,
          lng: 60.5900,
          timestamp: t0.add(const Duration(seconds: 90)),
          isMocked: true,
        ),
      ];

      final ride = ParsedRide(
        title: 'Fake GPS ride',
        source: RideSource.phoneGps,
        fileHash: 'mock-hash',
        startedAt: t0,
        durationSec: 90,
        distanceM: 556,
        avgSpeedKmh: 22.2,
        mockedRatio: 1.0,
        points: pts,
        telemetrySamples: const <TelemetrySample>[],
      );

      final verdict = evaluateBikeAntiCheat(ride);
      expect(verdict.status, RideModerationStatus.rejected);
      expect(verdict.flags, contains('mocked_gps'));
    });

    test('flags e-bike / car climbing steep hill >30 km/h with zero cadence for manual review or rejection', () {
      final t0 = DateTime.utc(2026, 12, 8, 9, 0, 0);
      // 40 points climbing ~8% grade (400m horizontal, +32m vertical) in 40s (~36 km/h, VAM ~2880 m/h) with 0 cadence
      final pts = List<TrackPoint>.generate(
        40,
        (i) => TrackPoint(
          lat: 56.8300 + i * 0.00010, // ~11.1m per step -> ~433m total
          lng: 60.5900,
          timestamp: t0.add(Duration(seconds: i)),
          elevationM: 200.0 + i * 0.9, // +35.1m (~8.1% grade)
          speedMs: 11.1, // ~40 km/h uphill!
          cadenceRpm: i < 5 ? 75 : 0, // sensor present, then 0 cadence throttle cruise
        ),
      );

      final ride = ParsedRide(
        title: 'Электробайк в гору',
        source: RideSource.fit,
        fileHash: 'ebike-hash',
        startedAt: t0,
        durationSec: 39,
        distanceM: 433,
        avgSpeedKmh: 40.0,
        maxSpeedKmh: 41.0,
        elevationGainM: 35.1,
        points: pts,
        telemetrySamples: const <TelemetrySample>[],
      );

      final verdict = evaluateBikeAntiCheat(ride);
      expect(verdict.flags, contains('f8_speed_grade'));
      expect(verdict.flags, contains('f4_zero_cadence'));
      expect(
        verdict.status,
        isIn(<RideModerationStatus>[
          RideModerationStatus.manualReview,
          RideModerationStatus.rejected,
        ]),
      );
    });

    test('distinguishes VAM > 2000 m/h (manual_review) vs VAM > 3500 m/h (rejected)', () {
      final t0 = DateTime.utc(2026, 12, 8, 9, 0, 0);
      // 4-minute climb gaining 150 m => VAM = 2250 m/h (review)
      final proClimbPts = List<TrackPoint>.generate(
        49,
        (i) => TrackPoint(
          lat: 56.8300 + i * 0.0002,
          lng: 60.5900,
          timestamp: t0.add(Duration(seconds: i * 5)),
          elevationM: 200.0 + (150.0 * i / 48.0),
        ),
      );

      final proRide = ParsedRide(
        title: 'Штурм перевала',
        source: RideSource.gpx,
        fileHash: 'vam-review',
        startedAt: t0,
        durationSec: 240,
        distanceM: 1068,
        avgSpeedKmh: 16.0,
        elevationGainM: 150.0,
        points: proClimbPts,
        telemetrySamples: const <TelemetrySample>[],
      );

      final proVerdict = evaluateBikeAntiCheat(proRide);
      expect(proVerdict.flags, contains('vam_review_2000'));
      expect(proVerdict.status, RideModerationStatus.manualReview);

      // 4-minute climb gaining 260 m => VAM = 3900 m/h (hard reject)
      final motorClimbPts = List<TrackPoint>.generate(
        49,
        (i) => TrackPoint(
          lat: 56.8300 + i * 0.00025,
          lng: 60.5900,
          timestamp: t0.add(Duration(seconds: i * 5)),
          elevationM: 200.0 + (260.0 * i / 48.0),
        ),
      );

      final motorRide = ParsedRide(
        title: 'Подъёмник',
        source: RideSource.gpx,
        fileHash: 'vam-hard',
        startedAt: t0,
        durationSec: 240,
        distanceM: 1335,
        avgSpeedKmh: 20.0,
        elevationGainM: 260.0,
        points: motorClimbPts,
        telemetrySamples: const <TelemetrySample>[],
      );

      final motorVerdict = evaluateBikeAntiCheat(motorRide);
      expect(motorVerdict.flags, contains('vam_hard_3500'));
      expect(motorVerdict.status, RideModerationStatus.rejected);
    });

    test('detects urban car stop-and-go traffic signature', () {
      final t0 = DateTime.utc(2026, 12, 8, 9, 0, 0);
      final pts = <TrackPoint>[];
      var lat = 56.8300;
      var sec = 0;
      // 3 traffic light sprints: 0 -> 54 km/h (15 m/s) in 8 seconds, cruise, stop
      for (var cycle = 0; cycle < 3; cycle++) {
        pts.add(TrackPoint(lat: lat, lng: 60.5900, timestamp: t0.add(Duration(seconds: sec)), speedMs: 0.2));
        sec += 4;
        lat += 0.00018; // 20m (5 m/s)
        pts.add(TrackPoint(lat: lat, lng: 60.5900, timestamp: t0.add(Duration(seconds: sec)), speedMs: 8.5));
        sec += 4;
        lat += 0.00054; // 60m (15 m/s = 54 km/h)
        pts.add(TrackPoint(lat: lat, lng: 60.5900, timestamp: t0.add(Duration(seconds: sec)), speedMs: 15.2));
        sec += 10;
        lat += 0.00135; // 150m (15 m/s = 54 km/h)
        pts.add(TrackPoint(lat: lat, lng: 60.5900, timestamp: t0.add(Duration(seconds: sec)), speedMs: 15.0));
        sec += 8;
        lat += 0.00010;
        pts.add(TrackPoint(lat: lat, lng: 60.5900, timestamp: t0.add(Duration(seconds: sec)), speedMs: 0.0));
        sec += 15;
      }

      final carRide = ParsedRide(
        title: 'По городу в авто',
        source: RideSource.phoneGps,
        fileHash: 'car-hash',
        startedAt: t0,
        durationSec: sec,
        distanceM: 690,
        avgSpeedKmh: 21.0,
        maxSpeedKmh: 54.7,
        points: pts,
        telemetrySamples: const <TelemetrySample>[],
      );

      final verdict = evaluateBikeAntiCheat(carRide);
      expect(verdict.flags, contains('f9_stop_signature'));
      expect(verdict.status, isNot(RideModerationStatus.approved));
    });
  });
}
