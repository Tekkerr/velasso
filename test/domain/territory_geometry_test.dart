import 'package:flutter_test/flutter_test.dart';
import 'package:velasso/data/services/supabase_service.dart';

void main() {
  group('parseGeoJsonPolygonsWithHoles', () {
    test('preserves outer ring and interior hole rings for Polygon', () {
      final geom = <String, dynamic>{
        'type': 'Polygon',
        'coordinates': <List<List<double>>>[
          <List<double>>[
            <double>[60.590, 56.830],
            <double>[60.610, 56.830],
            <double>[60.610, 56.850],
            <double>[60.590, 56.850],
            <double>[60.590, 56.830],
          ],
          <List<double>>[
            <double>[60.595, 56.835],
            <double>[60.595, 56.845],
            <double>[60.605, 56.845],
            <double>[60.605, 56.835],
            <double>[60.595, 56.835],
          ],
        ],
      };

      final parsed = parseGeoJsonPolygonsWithHoles(geom);
      expect(parsed, hasLength(1));
      expect(parsed.first, hasLength(2));
      expect(parsed.first[0], hasLength(5));
      expect(parsed.first[1], hasLength(5));
      expect(parsed.first[1].first.lat, closeTo(56.835, 1e-6));
      expect(parsed.first[1].first.lng, closeTo(60.595, 1e-6));
    });

    test('preserves multiple polygons with holes for MultiPolygon', () {
      final geom = <String, dynamic>{
        'type': 'MultiPolygon',
        'coordinates': <List<List<List<double>>>>[
          <List<List<double>>>[
            <List<double>>[
              <double>[60.590, 56.830],
              <double>[60.600, 56.830],
              <double>[60.600, 56.840],
              <double>[60.590, 56.830],
            ],
            <List<double>>[
              <double>[60.592, 56.832],
              <double>[60.595, 56.832],
              <double>[60.595, 56.835],
              <double>[60.592, 56.832],
            ],
          ],
          <List<List<double>>>[
            <List<double>>[
              <double>[60.620, 56.830],
              <double>[60.630, 56.830],
              <double>[60.630, 56.840],
              <double>[60.620, 56.830],
            ],
          ],
        ],
      };

      final parsed = parseGeoJsonPolygonsWithHoles(geom);
      expect(parsed, hasLength(2));
      expect(parsed[0], hasLength(2));
      expect(parsed[1], hasLength(1));
    });
  });
}
