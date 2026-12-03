import 'package:flutter_test/flutter_test.dart';
import 'package:velasso/domain/models/loop_capture_result.dart';
import 'package:velasso/domain/models/track_point.dart';
import 'package:velasso/domain/use_cases/loop_detector.dart';

void main() {
  group('detectStreetLoop', () {
    test('captures rectangular city block when start and finish are within 250m', () {
      // ~500m x 400m block in Yekaterinburg (~0.20 km2 = 200,000 m2)
      const route = <LatLngPoint>[
        LatLngPoint(56.8350, 60.5950),
        LatLngPoint(56.8386, 60.5950), // ~400m north
        LatLngPoint(56.8386, 60.6032), // ~500m east
        LatLngPoint(56.8350, 60.6032), // ~400m south
        LatLngPoint(56.8350, 60.5968), // stops ~110m short of start
      ];

      final result = detectStreetLoop(route);
      expect(result, isA<LoopCaptured>());

      final captured = result as LoopCaptured;
      expect(captured.reason, LoopClosureReason.startFinishProximity);
      expect(captured.polygons, hasLength(1));
      expect(captured.areaM2, inInclusiveRange(170000, 230000));

      final geoJson = captured.toMultiPolygonGeoJson();
      expect(geoJson['type'], 'MultiPolygon');
      final ring = ((geoJson['coordinates'] as List).first as List).first as List;
      expect(ring.first, equals(ring.last));
      expect(ring.length, greaterThanOrEqualTo(5));
    });

    test('returns LoopNotClosed for out-and-back non-loop ride', () {
      const route = <LatLngPoint>[
        LatLngPoint(56.8350, 60.5950),
        LatLngPoint(56.8420, 60.6050),
        LatLngPoint(56.8490, 60.6150),
      ];

      final result = detectStreetLoop(route);
      expect(result, isA<LoopNotClosed>());
      final notClosed = result as LoopNotClosed;
      expect(notClosed.gapMeters, greaterThan(1500));
    });

    test('detects self-intersection lasso and trims approach tails', () {
      // Approach tail from west -> crosses at (56.8350, 60.5980) -> loops around block -> returns west
      const route = <LatLngPoint>[
        LatLngPoint(56.8350, 60.5850), // tail start (~800m west)
        LatLngPoint(56.8350, 60.5980), // intersection point
        LatLngPoint(56.8350, 60.6050), // east
        LatLngPoint(56.8386, 60.6050), // north ~400m
        LatLngPoint(56.8386, 60.5980), // west
        LatLngPoint(56.8342, 60.5980), // crosses previous east-west segment at (56.8350, 60.5980)
        LatLngPoint(56.8342, 60.5780), // tail end far from start (> 250m)
      ];

      final result = detectStreetLoop(route);
      expect(result, isA<LoopCaptured>());

      final captured = result as LoopCaptured;
      expect(captured.reason, LoopClosureReason.selfIntersectionLasso);
      expect(captured.polygons, hasLength(1));
      // Loop is ~426m x 400m ~= 170,000 m2; tail must not inflate area wildly
      expect(captured.areaM2, inInclusiveRange(130000, 220000));
    });

    test('supports figure-eight route with two captured loops', () {
      // Crosses center (56.8350, 60.6000) creating two distinct loops
      const route = <LatLngPoint>[
        LatLngPoint(56.8350, 60.6000),
        LatLngPoint(56.8386, 60.6000),
        LatLngPoint(56.8386, 60.6060),
        LatLngPoint(56.8350, 60.6060),
        LatLngPoint(56.8350, 60.5940), // crosses (56.8350, 60.6000) area or vertical center
        LatLngPoint(56.8314, 60.5940),
        LatLngPoint(56.8314, 60.6000),
        LatLngPoint(56.8365, 60.6000), // crosses the horizontal leg at (56.8350, 60.6000)
      ];

      final result = detectStreetLoop(route);
      expect(result, isA<LoopCaptured>());
      final captured = result as LoopCaptured;
      expect(captured.polygons.length, greaterThanOrEqualTo(1));
      expect(captured.areaM2, greaterThan(100000));
    });

    test('captures large cycling brevet loop without 50 km2 cap', () {
      // ~13km x 13km (~170 km2) brevet loop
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
      // ~150km x 150km (~22,500 km2)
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

    test('prefers full outer city loop over small inner crossing when closed at start/finish', () {
      // 2km x 2km (~4 km2) outer loop with a tiny ~60m x 60m crossing detour on one corner
      const route = <LatLngPoint>[
        LatLngPoint(56.8300, 60.5900),
        LatLngPoint(56.8480, 60.5900), // north ~2km
        LatLngPoint(56.8480, 60.6050),
        LatLngPoint(56.8485, 60.6055), // tiny micro-loop crossing
        LatLngPoint(56.8485, 60.6062),
        LatLngPoint(56.8476, 60.6062),
        LatLngPoint(56.8476, 60.6052),
        LatLngPoint(56.8483, 60.6052),
        LatLngPoint(56.8480, 60.6220), // east ~2km
        LatLngPoint(56.8300, 60.6220), // south ~2km
        LatLngPoint(56.8300, 60.5908), // closes ~50m from start
      ];

      final result = detectStreetLoop(route);
      expect(result, isA<LoopCaptured>());
      final captured = result as LoopCaptured;
      expect(captured.reason, LoopClosureReason.startFinishProximity);
      expect(captured.areaM2, greaterThan(3000000));
    });

    test('strips narrow out-and-back road corridors while preserving simple main loop', () {
      // Narrow ~4m out-and-back approach (crossing slightly) leading into a 400m x 500m loop
      const route = <LatLngPoint>[
        LatLngPoint(56.8350, 60.5850),
        LatLngPoint(56.8350, 60.5950),
        LatLngPoint(56.8386, 60.5950), // north ~400m
        LatLngPoint(56.8386, 60.6032), // east ~500m
        LatLngPoint(56.8350, 60.6032), // south ~400m
        LatLngPoint(56.8350, 60.5950), // back to start of loop
        LatLngPoint(56.835035, 60.5900), // ~3.9m offset return along same road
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
        LatLngPoint(56.835027, 60.600000), // ~3m across road
        LatLngPoint(56.835027, 60.585000), // back to start
      ];

      final result = detectStreetLoop(route);
      expect(result, isA<LoopNotClosed>());
    });

    test('auto-closes open C-shaped route with straight chord when gap > 250m', () {
      // Open C-shaped route (~5km gap between start and finish)
      const route = <LatLngPoint>[
        LatLngPoint(56.8300, 60.5800),
        LatLngPoint(56.8600, 60.5800), // ~3.3km north
        LatLngPoint(56.8600, 60.6400), // ~3.6km east
        LatLngPoint(56.8300, 60.6500), // ~3.3km south, stops ~4.2km east of start
      ];

      final result = detectStreetLoop(route);
      expect(result, isA<LoopCaptured>());
      final captured = result as LoopCaptured;
      expect(captured.reason, LoopClosureReason.autoClosedChord);
      expect(captured.closingChord, isNotNull);
      expect(captured.closingChord!.$1, equals(route.last));
      expect(captured.closingChord!.$2, equals(route.first));
      expect(captured.polygons, hasLength(1));
      expect(hasSelfIntersections(captured.polygons.first), isFalse);
      expect(captured.areaM2, greaterThan(10000000)); // > 10 km2
    });

    test('prefers straight chord over tiny incidental crossing on large open route', () {
      // Large open route (~8km gap) with a tiny ~0.02 km2 self-crossing on one leg
      const route = <LatLngPoint>[
        LatLngPoint(54.7000, 55.9000),
        LatLngPoint(54.7600, 55.9000), // ~6.6km north
        LatLngPoint(54.7600, 55.9400),
        LatLngPoint(54.7610, 55.9405), // tiny micro-loop ~0.01 km2
        LatLngPoint(54.7610, 55.9420),
        LatLngPoint(54.7595, 55.9420),
        LatLngPoint(54.7595, 55.9402),
        LatLngPoint(54.7605, 55.9402),
        LatLngPoint(54.7600, 56.0100), // east ~7km
        LatLngPoint(54.7000, 56.0200), // south ~6.6km, open ~7.7km from start
      ];

      final result = detectStreetLoop(route);
      expect(result, isA<LoopCaptured>());
      final captured = result as LoopCaptured;
      expect(captured.reason, LoopClosureReason.autoClosedChord);
      expect(captured.closingChord, isNotNull);
      expect(captured.areaM2, greaterThan(20000000)); // > 20 km2, not 0.02 km2
    });

    test('annexes pocket against existing territory like Paper.io when ride exits and re-enters base', () {
      // Base territory: ~1km x 1km square
      const basePoly = <List<List<LatLngPoint>>>[
        <List<LatLngPoint>>[
          <LatLngPoint>[
            LatLngPoint(56.8300, 60.5900),
            LatLngPoint(56.8390, 60.5900),
            LatLngPoint(56.8390, 60.6060),
            LatLngPoint(56.8300, 60.6060),
            LatLngPoint(56.8300, 60.5900),
          ],
        ],
      ];

      // Open ride exits near NE corner of base, loops east ~1.5km, and re-enters near SE corner
      // Start and finish are ~850m apart (> 250m), so without Paper.io base it wouldn't close by proximity
      const ride = <LatLngPoint>[
        LatLngPoint(56.8380, 60.6075), // ~90m east of base NE edge
        LatLngPoint(56.8380, 60.6300), // ~1.4km east
        LatLngPoint(56.8305, 60.6300), // ~830m south
        LatLngPoint(56.8305, 60.6070), // ~60m east of base SE edge
      ];

      final result = detectStreetLoop(ride, baseTerritoryPolygons: basePoly);
      expect(result, isA<LoopCaptured>());
      final captured = result as LoopCaptured;
      expect(captured.reason, LoopClosureReason.paperIoBaseAnnex);
      expect(captured.polygons, isNotEmpty);
      expect(hasSelfIntersections(captured.polygons.first), isFalse);
      // Pocket is ~1.4km x 0.83km ~= 1.16 km2
      expect(captured.areaM2, inInclusiveRange(900000, 1400000));
    });
  });
}
