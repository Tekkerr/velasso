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

    test('parses ZeppLife GPX with CDATA name, ns3:speed and decimal ns3:cad', () {
      const zeppGpx = '''<?xml version='1.0' encoding='UTF-8' standalone='yes' ?>
<gpx xmlns="http://www.topografix.com/GPX/1/1" xmlns:ns3="http://www.garmin.com/xmlschemas/TrackPointExtension/v1" creator="ZeppLife App">
  <trk>
    <name><![CDATA[20261124 На велосипеде]]></name>
    <trkseg>
      <trkpt lat="54.7107" lon="55.9926">
        <time>2026-11-24T07:39:41Z</time>
        <extensions><ns3:TrackPointExtension><ns3:speed>5.5</ns3:speed><ns3:cad>84.0</ns3:cad></ns3:TrackPointExtension></extensions>
      </trkpt>
      <trkpt lat="54.7145" lon="55.9926">
        <time>2026-11-24T07:41:01Z</time>
        <extensions><ns3:TrackPointExtension><ns3:speed>7.0</ns3:speed><ns3:cad>90.0</ns3:cad></ns3:TrackPointExtension></extensions>
      </trkpt>
    </trkseg>
  </trk>
</gpx>''';

      final ride = parseGpxBytes(
        Uint8List.fromList(utf8.encode(zeppGpx)),
        fallbackTitle: 'Fallback',
      );
      expect(ride.title, '20261124 На велосипеде');
      expect(ride.durationSec, 80);
      expect(ride.avgCadence, isNull);
      expect(ride.maxSpeedKmh, closeTo(25.2, 0.2));
      expect(ride.elevationGainM, isNull);
      expect(ride.avgHr, isNull);
    });

    test('filters out unrealistic low cadence noise below 35 RPM in GPX', () {
      const lowCadGpx = '''<?xml version="1.0" encoding="UTF-8"?>
<gpx version="1.1" creator="GenericTracker"
  xmlns="http://www.topografix.com/GPX/1/1"
  xmlns:gpxtpx="http://www.garmin.com/xmlschemas/TrackPointExtension/v1">
  <trk>
    <name>Шум датчика</name>
    <trkseg>
      <trkpt lat="54.7107" lon="55.9926">
        <time>2026-11-24T07:39:41Z</time>
        <extensions><gpxtpx:TrackPointExtension><gpxtpx:cad>17</gpxtpx:cad></gpxtpx:TrackPointExtension></extensions>
      </trkpt>
      <trkpt lat="54.7145" lon="55.9926">
        <time>2026-11-24T07:41:01Z</time>
        <extensions><gpxtpx:TrackPointExtension><gpxtpx:cad>18</gpxtpx:cad></gpxtpx:TrackPointExtension></extensions>
      </trkpt>
    </trkseg>
  </trk>
</gpx>''';

      final ride = parseGpxBytes(
        Uint8List.fromList(utf8.encode(lowCadGpx)),
        fallbackTitle: 'Fallback',
      );
      expect(ride.avgCadence, isNull);
    });
  });
}
