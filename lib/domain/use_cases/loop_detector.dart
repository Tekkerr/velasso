import 'dart:math' as math;

import 'package:velasso/domain/models/loop_capture_result.dart';
import 'package:velasso/domain/models/track_point.dart';

const double defaultMaxClosureGapMeters = 250.0;
const double minLoopAreaM2 = 500.0;
const double maxLoopAreaM2 = 50000000.0; // 50 km^2 per ride
const double _earthRadiusM = 6371000.0;

double _degToRad(double deg) => deg * math.pi / 180.0;

/// Great-circle distance in meters using the Haversine formula.
double haversineDistanceMeters(LatLngPoint a, LatLngPoint b) {
  final dLat = _degToRad(b.lat - a.lat);
  final dLng = _degToRad(b.lng - a.lng);
  final lat1 = _degToRad(a.lat);
  final lat2 = _degToRad(b.lat);

  final h = math.sin(dLat / 2) * math.sin(dLat / 2) +
      math.cos(lat1) * math.cos(lat2) * math.sin(dLng / 2) * math.sin(dLng / 2);
  final c = 2 * math.atan2(math.sqrt(h), math.sqrt(1 - h));
  return _earthRadiusM * c;
}

/// Computes polygon area in square meters using local equirectangular projection
/// around the ring's mean latitude and the Shoelace formula.
double sphericalPolygonAreaM2(List<LatLngPoint> ring) {
  if (ring.length < 3) return 0;

  var meanLat = 0.0;
  for (final pt in ring) {
    meanLat += pt.lat;
  }
  meanLat /= ring.length;

  final cosLat = math.cos(_degToRad(meanLat));
  final metersPerDegLat = _degToRad(1.0) * _earthRadiusM;
  final metersPerDegLng = metersPerDegLat * cosLat;

  final origin = ring.first;
  var sum = 0.0;
  for (var i = 0; i < ring.length; i++) {
    final curr = ring[i];
    final next = ring[(i + 1) % ring.length];

    final x1 = (curr.lng - origin.lng) * metersPerDegLng;
    final y1 = (curr.lat - origin.lat) * metersPerDegLat;
    final x2 = (next.lng - origin.lng) * metersPerDegLng;
    final y2 = (next.lat - origin.lat) * metersPerDegLat;

    sum += x1 * y2 - x2 * y1;
  }

  return (sum.abs()) / 2.0;
}

/// Simplifies a polyline while preserving key street corners.
List<LatLngPoint> simplifyDouglasPeucker(
  List<LatLngPoint> points, {
  double toleranceMeters = 6.0,
}) {
  if (points.length <= 2) return List<LatLngPoint>.from(points);

  var maxDist = 0.0;
  var splitIndex = 0;
  final first = points.first;
  final last = points.last;

  for (var i = 1; i < points.length - 1; i++) {
    final d = _perpendicularDistanceMeters(points[i], first, last);
    if (d > maxDist) {
      maxDist = d;
      splitIndex = i;
    }
  }

  if (maxDist > toleranceMeters) {
    final left = simplifyDouglasPeucker(
      points.sublist(0, splitIndex + 1),
      toleranceMeters: toleranceMeters,
    );
    final right = simplifyDouglasPeucker(
      points.sublist(splitIndex),
      toleranceMeters: toleranceMeters,
    );
    return <LatLngPoint>[...left.sublist(0, left.length - 1), ...right];
  }

  return <LatLngPoint>[first, last];
}

double _perpendicularDistanceMeters(
  LatLngPoint p,
  LatLngPoint a,
  LatLngPoint b,
) {
  final cosLat = math.cos(_degToRad((a.lat + b.lat) / 2.0));
  final metersPerDegLat = _degToRad(1.0) * _earthRadiusM;
  final metersPerDegLng = metersPerDegLat * cosLat;

  final bx = (b.lng - a.lng) * metersPerDegLng;
  final by = (b.lat - a.lat) * metersPerDegLat;
  final px = (p.lng - a.lng) * metersPerDegLng;
  final py = (p.lat - a.lat) * metersPerDegLat;

  final dx = bx;
  final dy = by;
  final lenSq = dx * dx + dy * dy;
  if (lenSq == 0) {
    return math.sqrt(px * px + py * py);
  }
  final t = ((px * dx + py * dy) / lenSq).clamp(0.0, 1.0);
  final projX = t * dx;
  final projY = t * dy;
  final rx = px - projX;
  final ry = py - projY;
  return math.sqrt(rx * rx + ry * ry);
}

/// Detects closed street loops from a cycling GPS polyline.
///
/// Simplifies noisy raw tracks (>20 points) via Douglas-Peucker before running
/// O(n^2) segment intersection checks, and prefers the full closed ride loop
/// when start and finish are within [maxClosureGapMeters].
LoopCaptureResult detectStreetLoop(
  List<LatLngPoint> rawPoints, {
  double maxClosureGapMeters = defaultMaxClosureGapMeters,
}) {
  final deduped = _deduplicateAdjacent(rawPoints);
  if (deduped.length < 3) {
    return const LoopNotClosed(gapMeters: double.infinity);
  }

  final simplified = deduped.length > 20
      ? simplifyDouglasPeucker(deduped, toleranceMeters: 6.0)
      : deduped;

  if (simplified.length < 3) {
    return const LoopNotClosed(gapMeters: double.infinity);
  }

  final gap = haversineDistanceMeters(simplified.first, simplified.last);
  final List<LatLngPoint>? fullRing = gap <= maxClosureGapMeters
      ? <LatLngPoint>[...simplified, simplified.first]
      : null;
  final fullArea = fullRing != null ? sphericalPolygonAreaM2(fullRing) : 0.0;

  final lassoPolygons = _extractSelfIntersectionLoops(simplified);
  final lassoArea = lassoPolygons.fold<double>(
    0.0,
    (acc, ring) => acc + sphericalPolygonAreaM2(ring),
  );

  // Prefer the full outer loop when start & finish are closed and it represents
  // at least 90% of any self-intersection candidate (avoids truncating big rides
  // at minor street crossings).
  if (fullRing != null &&
      fullArea >= minLoopAreaM2 &&
      (lassoPolygons.isEmpty || fullArea >= lassoArea * 0.9)) {
    if (fullArea > maxLoopAreaM2) {
      return LoopExceedsLimit(areaM2: fullArea, maxAreaM2: maxLoopAreaM2);
    }
    return LoopCaptured(
      polygons: <List<LatLngPoint>>[fullRing],
      areaM2: fullArea,
      reason: LoopClosureReason.startFinishProximity,
    );
  }

  if (lassoPolygons.isNotEmpty) {
    if (lassoArea > maxLoopAreaM2) {
      return LoopExceedsLimit(areaM2: lassoArea, maxAreaM2: maxLoopAreaM2);
    }
    return LoopCaptured(
      polygons: lassoPolygons,
      areaM2: lassoArea,
      reason: LoopClosureReason.selfIntersectionLasso,
    );
  }

  return LoopNotClosed(gapMeters: gap);
}

List<LatLngPoint> _deduplicateAdjacent(List<LatLngPoint> points) {
  if (points.isEmpty) return const <LatLngPoint>[];
  final out = <LatLngPoint>[points.first];
  for (var i = 1; i < points.length; i++) {
    if (haversineDistanceMeters(out.last, points[i]) > 0.5) {
      out.add(points[i]);
    }
  }
  return out;
}

List<List<LatLngPoint>> _extractSelfIntersectionLoops(List<LatLngPoint> points) {
  final loops = <List<LatLngPoint>>[];
  final n = points.length;
  var cursor = 0;

  while (cursor < n - 3) {
    var foundLoop = false;
    for (var i = cursor; i < n - 3; i++) {
      final a1 = points[i];
      final a2 = points[i + 1];
      for (var j = i + 2; j < n - 1; j++) {
        final b1 = points[j];
        final b2 = points[j + 1];
        final hit = _segmentIntersection(a1, a2, b1, b2);
        if (hit == null) continue;

        final ring = <LatLngPoint>[
          hit,
          ...points.sublist(i + 1, j + 1),
          hit,
        ];
        final area = sphericalPolygonAreaM2(ring);
        if (area >= minLoopAreaM2) {
          loops.add(ring);
          cursor = j;
          foundLoop = true;
          break;
        }
      }
      if (foundLoop) break;
    }
    if (!foundLoop) break;
  }

  return loops;
}

LatLngPoint? _segmentIntersection(
  LatLngPoint a1,
  LatLngPoint a2,
  LatLngPoint b1,
  LatLngPoint b2,
) {
  final dx1 = a2.lng - a1.lng;
  final dy1 = a2.lat - a1.lat;
  final dx2 = b2.lng - b1.lng;
  final dy2 = b2.lat - b1.lat;

  final denom = dx1 * dy2 - dy1 * dx2;
  if (denom.abs() < 1e-12) return null;

  final t = ((b1.lng - a1.lng) * dy2 - (b1.lat - a1.lat) * dx2) / denom;
  final u = ((b1.lng - a1.lng) * dy1 - (b1.lat - a1.lat) * dx1) / denom;

  if (t >= 0.0 && t <= 1.0 && u >= 0.0 && u <= 1.0) {
    return LatLngPoint(a1.lat + t * dy1, a1.lng + t * dx1);
  }
  return null;
}
