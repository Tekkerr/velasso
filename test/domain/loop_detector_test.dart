import 'package:flutter_test/flutter_test.dart';
import 'package:velasso/domain/models/loop_capture_result.dart';
import 'package:velasso/domain/models/track_point.dart';
import 'package:velasso/domain/use_cases/loop_detector.dart';

void main() {
  group('detectStreetLoop', () {
    test('captures rectangular city block when start and finish are within 300m', () {
      // ~500m x 400m block (~0.20 km2 = 200,000 m2), stops ~270m from start (<= 300m)
      const route = <LatLngPoint>[
        LatLngPoint(56.8350, 60.5950),
        LatLngPoint(56.8386, 60.5950), // ~400m north
        LatLngPoint(56.8386, 60.6032), // ~500m east
        LatLngPoint(56.8350, 60.6032), // ~400m south
        LatLngPoint(56.8350, 60.5994), // stops ~270m short of start (<= 300m)
      ];

      final result = detectStreetLoop(route);
      expect(result, isA<LoopCaptured>());

      final captured = result as LoopCaptured;
      expect(captured.reason, LoopClosureReason.startFinishProximity);
      expect(captured.closingChord, isNull);
      expect(captured.polygons, hasLength(1));
      expect(captured.areaM2, inInclusiveRange(170000, 230000));

      final geoJson = captured.toMultiPolygonGeoJson();
      expect(geoJson['type'], 'MultiPolygon');
      final ring = ((geoJson['coordinates'] as List).first as List).first as List;
      expect(ring.first, equals(ring.last));
      expect(ring.length, greaterThanOrEqualTo(5));
    });

    test('captures Smart Arc route when gap <= 25% of total route length', () {
      // Long ~36km U-shaped arc with ~5.5km start-finish gap (~15% <= 25% limit)
      const route = <LatLngPoint>[
        LatLngPoint(56.8000, 60.5000),
        LatLngPoint(56.9200, 60.5000), // ~13.3km north
        LatLngPoint(56.9200, 60.6500), // ~9.1km east
        LatLngPoint(56.8000, 60.5900), // ~13.7km SW, ~5.5km from start (~15% of ~36km)
      ];

      final result = detectStreetLoop(route);
      expect(result, isA<LoopCaptured>());
      final captured = result as LoopCaptured;
      expect(captured.reason, LoopClosureReason.smartArcChord);
      expect(captured.closingChord, isNotNull);
      expect(captured.areaM2, greaterThan(50000000)); // > 50 km2
    });

    test('returns LoopNotClosed for direct one-way route when gap > 25% of route distance', () {
      // ~16km route with ~8.5km gap (~53% > 25%)
      const route = <LatLngPoint>[
        LatLngPoint(56.8300, 60.5800),
        LatLngPoint(56.8600, 60.5800), // ~3.3km north
        LatLngPoint(56.8800, 60.6400), // ~4.3km NE
        LatLngPoint(56.8900, 60.6900), // ~3.2km ENE (~8.5km chord on ~10.8km path)
      ];

      final result = detectStreetLoop(route);
      expect(result, isA<LoopNotClosed>());
      expect((result as LoopNotClosed).gapMeters, greaterThan(300));
    });

    test('supports closed figure-eight route with start/finish <= 300m', () {
      const route = <LatLngPoint>[
        LatLngPoint(56.8350, 60.6000),
        LatLngPoint(56.8386, 60.6000),
        LatLngPoint(56.8386, 60.6060),
        LatLngPoint(56.8350, 60.6060),
        LatLngPoint(56.8350, 60.5940),
        LatLngPoint(56.8314, 60.5940),
        LatLngPoint(56.8314, 60.6000),
        LatLngPoint(56.8351, 60.6005), // closes within ~33m of start
      ];

      final result = detectStreetLoop(route);
      expect(result, isA<LoopCaptured>());
      final captured = result as LoopCaptured;
      expect(captured.polygons.length, greaterThanOrEqualTo(1));
      expect(captured.areaM2, greaterThan(100000));
    });

    test('captures large cycling brevet loop without 50 km2 cap', () {
      const brevetLoop = <LatLngPoint>[
        LatLngPoint(56.8000, 60.5000),
        LatLngPoint(56.9170, 60.5000),
        LatLngPoint(56.9170, 60.7130),
        LatLngPoint(56.8000, 60.7130),
        LatLngPoint(56.8000, 60.5005),
      ];

      final result = detectStreetLoop(brevetLoop);
      expect(result, isA<LoopCaptured>());
      expect((result as LoopCaptured).areaM2, greaterThan(100000000));
    });

    test('rejects impossible GPS-glitch loops larger than 10000 km2 limit', () {
      const glitchLoop = <LatLngPoint>[
        LatLngPoint(56.0000, 59.0000),
        LatLngPoint(57.3500, 59.0000),
        LatLngPoint(57.3500, 61.4500),
        LatLngPoint(56.0000, 61.4500),
        LatLngPoint(56.0000, 59.0010),
      ];

      final result = detectStreetLoop(glitchLoop);
      expect(result, isA<LoopExceedsLimit>());
    });

    test('prefers full outer city loop over small inner crossing when closed <= 300m', () {
      const route = <LatLngPoint>[
        LatLngPoint(56.8300, 60.5900),
        LatLngPoint(56.8480, 60.5900),
        LatLngPoint(56.8480, 60.6050),
        LatLngPoint(56.8485, 60.6055),
        LatLngPoint(56.8485, 60.6062),
        LatLngPoint(56.8476, 60.6062),
        LatLngPoint(56.8476, 60.6052),
        LatLngPoint(56.8483, 60.6052),
        LatLngPoint(56.8480, 60.6220),
        LatLngPoint(56.8300, 60.6220),
        LatLngPoint(56.8300, 60.5908),
      ];

      final result = detectStreetLoop(route);
      expect(result, isA<LoopCaptured>());
      final captured = result as LoopCaptured;
      expect(captured.reason, LoopClosureReason.startFinishProximity);
      expect(captured.areaM2, greaterThan(3000000));
    });

    test('strips narrow out-and-back road corridors while preserving simple main loop', () {
      const route = <LatLngPoint>[
        LatLngPoint(56.8350, 60.5850),
        LatLngPoint(56.8350, 60.5950),
        LatLngPoint(56.8386, 60.5950),
        LatLngPoint(56.8386, 60.6032),
        LatLngPoint(56.8350, 60.6032),
        LatLngPoint(56.8350, 60.5950),
        LatLngPoint(56.835035, 60.5900),
        LatLngPoint(56.835035, 60.5850),
      ];

      final result = detectStreetLoop(route);
      expect(result, isA<LoopCaptured>());
      final captured = result as LoopCaptured;
      expect(captured.polygons, hasLength(1));
      expect(hasSelfIntersections(captured.polygons.first), isFalse);
      expect(captured.areaM2, inInclusiveRange(170000, 230000));
    });

    test('returns LoopNotClosed for pure out-and-back ride with 3m GPS jitter', () {
      const route = <LatLngPoint>[
        LatLngPoint(56.835000, 60.585000),
        LatLngPoint(56.835000, 60.600000),
        LatLngPoint(56.835027, 60.600000),
        LatLngPoint(56.835027, 60.585000),
      ];

      final result = detectStreetLoop(route);
      expect(result, isA<LoopNotClosed>());
    });

    test('auto-trims approach and exit tails when rider completes a park loop mid-ride', () {
      // Home (2.2 km west) -> park entrance (56.8350, 60.5950) -> 400m x 500m loop ->
      // back through park entrance -> rides 2.4 km south-east to a cafe.
      // Start-to-finish gap is ~3.8 km (> 55% of total distance), so full route is open.
      const route = <LatLngPoint>[
        LatLngPoint(56.8350, 60.5580), // home ~2.25 km west
        LatLngPoint(56.8350, 60.5760),
        LatLngPoint(56.8350, 60.5950), // park loop start
        LatLngPoint(56.8386, 60.5950), // ~400m north
        LatLngPoint(56.8386, 60.6032), // ~500m east
        LatLngPoint(56.8350, 60.6032), // ~400m south
        LatLngPoint(56.8350, 60.5952), // closes park loop within ~12m
        LatLngPoint(56.8240, 60.6100), // rides away SE
        LatLngPoint(56.8150, 60.6220), // finishes ~2.8 km SE from park
      ];

      final result = detectStreetLoop(route);
      expect(result, isA<LoopCaptured>());
      final captured = result as LoopCaptured;
      expect(captured.reason, LoopClosureReason.tailTrimmedLoop);
      expect(captured.polygons, hasLength(1));
      expect(hasSelfIntersections(captured.polygons.first), isFalse);
      expect(captured.areaM2, inInclusiveRange(170000, 235000));
      expect(captured.trimmedStartMeters, greaterThan(1800));
      expect(captured.trimmedEndMeters, greaterThan(2000));
    });

    test('auto-trims P-shaped ride (long approach stem + closed loop without riding back)', () {
      const route = <LatLngPoint>[
        LatLngPoint(56.8100, 60.5950), // ~2.8 km south approach
        LatLngPoint(56.8220, 60.5950),
        LatLngPoint(56.8350, 60.5950), // enters loop
        LatLngPoint(56.8386, 60.5950),
        LatLngPoint(56.8386, 60.6032),
        LatLngPoint(56.8350, 60.6032),
        LatLngPoint(56.8350, 60.5965), // finishes ~90m from loop entrance
      ];

      final result = detectStreetLoop(route);
      expect(result, isA<LoopCaptured>());
      final captured = result as LoopCaptured;
      expect(captured.reason, LoopClosureReason.tailTrimmedLoop);
      expect(captured.areaM2, inInclusiveRange(170000, 235000));
      expect(captured.trimmedStartMeters, greaterThan(2200));
    });

    test('does not hallucinate trimmed loop on multi-turn L/Z one-way commute', () {
      const zigZagCommute = <LatLngPoint>[
        LatLngPoint(56.8200, 60.5600),
        LatLngPoint(56.8300, 60.5600),
        LatLngPoint(56.8300, 60.5800),
        LatLngPoint(56.8420, 60.5800),
        LatLngPoint(56.8420, 60.6050),
      ];

      final result = detectStreetLoop(zigZagCommute);
      expect(result, isA<LoopNotClosed>());
    });
  });
}
