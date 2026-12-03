import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:velasso/domain/models/parsed_ride.dart';
import 'package:velasso/domain/use_cases/ride_file_parser.dart';

void main() {
  const sampleGpx = '''<?xml version="1.0" encoding="UTF-8"?>
<gpx version="1.1" creator="VelassoTest"
  xmlns="http://www.topografix.com/GPX/1/1"
  xmlns:gpxtpx="http://www.garmin.com/xmlschemas/TrackPointExtension/v1">
  <trk>
    <name>Утренняя набережная</name>
    <trkseg>
      <trkpt lat="56.8350" lon="60.5950">
        <ele>245.0</ele>
        <time>2026-12-03T07:00:00Z</time>
        <extensions>
          <gpxtpx:TrackPointExtension>
            <gpxtpx:hr>142</gpxtpx:hr>
            <gpxtpx:cad>84</gpxtpx:cad>
          </gpxtpx:TrackPointExtension>
        </extensions>
      </trkpt>
      <trkpt lat="56.8386" lon="60.5950">
        <ele>255.0</ele>
        <time>2026-12-03T07:01:00Z</time>
        <extensions>
          <gpxtpx:TrackPointExtension>
            <gpxtpx:hr>158</gpxtpx:hr>
            <gpxtpx:cad>88</gpxtpx:cad>
          </gpxtpx:TrackPointExtension>
        </extensions>
      </trkpt>
      <trkpt lat="56.8386" lon="60.6032">
        <ele>250.0</ele>
        <time>2026-12-03T07:02:15Z</time>
        <extensions>
          <gpxtpx:TrackPointExtension>
            <gpxtpx:hr>164</gpxtpx:hr>
            <gpxtpx:cad>90</gpxtpx:cad>
          </gpxtpx:TrackPointExtension>
        </extensions>
      </trkpt>
      <trkpt lat="56.8350" lon="60.5955">
        <ele>246.0</ele>
        <time>2026-12-03T07:03:45Z</time>
        <extensions>
          <gpxtpx:TrackPointExtension>
            <gpxtpx:hr>152</gpxtpx:hr>
            <gpxtpx:cad>86</gpxtpx:cad>
          </gpxtpx:TrackPointExtension>
        </extensions>
      </trkpt>
    </trkseg>
  </trk>
</gpx>''';

  group('ride_file_parser', () {
    test('parses GPX track with elevation, timestamps and Garmin HR/cadence', () {
      final bytes = Uint8List.fromList(utf8.encode(sampleGpx));
      final ride = parseGpxBytes(bytes, fallbackTitle: 'Fallback');

      expect(ride.title, 'Утренняя набережная');
      expect(ride.source, RideSource.gpx);
      expect(ride.points, hasLength(4));
      expect(ride.durationSec, 225);
      expect(ride.distanceM, greaterThan(1200));
      expect(ride.elevationGainM, closeTo(10.0, 0.5));
      expect(ride.avgHr, 154);
      expect(ride.maxHr, 164);
      expect(ride.avgCadence, 87);
      expect(ride.avgSpeedKmh, greaterThan(15));
      expect(ride.telemetrySamples, hasLength(4));
    });

    test('produces deterministic fileHash for idempotency', () {
      final bytes = Uint8List.fromList(utf8.encode(sampleGpx));
      final first = parseGpxBytes(bytes, fallbackTitle: 'Ride');
      final second = parseGpxBytes(bytes, fallbackTitle: 'Ride');

      expect(first.fileHash, isNotEmpty);
      expect(first.fileHash, equals(second.fileHash));
    });

    test('throws RideParseException on empty or invalid bytes', () {
      expect(
        () => parseGpxBytes(Uint8List(0), fallbackTitle: 'Empty'),
        throwsA(isA<RideParseException>()),
      );
      expect(
        () => parseFitBytes(Uint8List.fromList(<int>[1, 2, 3, 4]), fallbackTitle: 'BadFit'),
        throwsA(isA<RideParseException>()),
      );
    });
  });
}
