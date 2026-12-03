import 'dart:math' as math;

import 'package:clipper2/clipper2.dart';
import 'package:velasso/domain/models/loop_capture_result.dart';
import 'package:velasso/domain/models/track_point.dart';

const double defaultMaxClosureGapMeters = 250.0;
const double minLoopAreaM2 = 500.0;
const double maxLoopAreaM2 = 10000000000.0; // 10,000 km^2 technical anti-GPS-glitch cap
const double minLoopAverageWidthMeters = 12.0;
const double _earthRadiusM = 6371000.0;
const double _clipperScale = 100.0; // 1 cm integer precision, safe for JS 53-bit ints
const double _corridorBufferMeters = 6.2; // 12.4m total width merges <12m out-and-back strips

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

  return sum.abs() / 2.0;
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

  final lenSq = bx * bx + by * by;
  if (lenSq == 0) {
    return math.sqrt(px * px + py * py);
  }
  final t = ((px * bx + py * by) / lenSq).clamp(0.0, 1.0);
  final rx = px - t * bx;
  final ry = py - t * by;
  return math.sqrt(rx * rx + ry * ry);
}

/// Detects closed street loops from a cycling GPS polyline using Clipper2
/// morphological buffering (`ClipperOffset` + `PolyTree64`) and Paper.io base annexing.
LoopCaptureResult detectStreetLoop(
  List<LatLngPoint> rawPoints, {
  double maxClosureGapMeters = defaultMaxClosureGapMeters,
  List<List<List<LatLngPoint>>> baseTerritoryPolygons =
      const <List<List<LatLngPoint>>>[],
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
  final proj = _PlanarProjection(simplified);

  if (gap <= maxClosureGapMeters) {
    final faces = _extractLoopsWithClipper(
      simplified,
      proj: proj,
      closeStartFinish: true,
    );
    if (faces.isEmpty) {
      return LoopNotClosed(gapMeters: gap);
    }
    final totalAreaM2 = _sumRingAreas(faces);
    if (totalAreaM2 > maxLoopAreaM2) {
      return LoopExceedsLimit(areaM2: totalAreaM2, maxAreaM2: maxLoopAreaM2);
    }
    return LoopCaptured(
      polygons: faces,
      areaM2: totalAreaM2,
      reason: LoopClosureReason.startFinishProximity,
    );
  }

  final lassoFaces = _extractLoopsWithClipper(
    simplified,
    proj: proj,
    closeStartFinish: false,
  );
  final lassoAreaM2 = _sumRingAreas(lassoFaces);

  if (baseTerritoryPolygons.isNotEmpty) {
    final paperIoFaces = _extractPaperIoBaseAnnex(
      simplified,
      proj: proj,
      basePolygons: baseTerritoryPolygons,
      maxGapMeters: maxClosureGapMeters,
    );
    final paperIoAreaM2 = _sumRingAreas(paperIoFaces);
    if (paperIoFaces.isNotEmpty && paperIoAreaM2 > lassoAreaM2 + minLoopAreaM2) {
      if (paperIoAreaM2 > maxLoopAreaM2) {
        return LoopExceedsLimit(areaM2: paperIoAreaM2, maxAreaM2: maxLoopAreaM2);
      }
      return LoopCaptured(
        polygons: paperIoFaces,
        areaM2: paperIoAreaM2,
        reason: LoopClosureReason.paperIoBaseAnnex,
      );
    }
  }

  final chordFaces = _extractLoopsWithClipper(
    simplified,
    proj: proj,
    closeStartFinish: true,
  );
  final chordAreaM2 = _sumRingAreas(chordFaces);

  final useChord = chordFaces.isNotEmpty &&
      (lassoFaces.isEmpty || chordAreaM2 > lassoAreaM2 * 3.0);

  if (useChord) {
    if (chordAreaM2 > maxLoopAreaM2) {
      return LoopExceedsLimit(areaM2: chordAreaM2, maxAreaM2: maxLoopAreaM2);
    }
    return LoopCaptured(
      polygons: chordFaces,
      areaM2: chordAreaM2,
      reason: LoopClosureReason.autoClosedChord,
      closingChord: (simplified.last, simplified.first),
    );
  }

  if (lassoFaces.isNotEmpty) {
    if (lassoAreaM2 > maxLoopAreaM2) {
      return LoopExceedsLimit(areaM2: lassoAreaM2, maxAreaM2: maxLoopAreaM2);
    }
    return LoopCaptured(
      polygons: lassoFaces,
      areaM2: lassoAreaM2,
      reason: LoopClosureReason.selfIntersectionLasso,
    );
  }

  return LoopNotClosed(gapMeters: gap);
}

/// Checks whether a polygon ring has any non-adjacent segment intersections or
/// touching points that would break WebGL/MapLibre earcut triangulation.
bool hasSelfIntersections(List<LatLngPoint> ring) {
  if (ring.length < 4) return false;
  final open = (ring.first.lat == ring.last.lat && ring.first.lng == ring.last.lng)
      ? ring.sublist(0, ring.length - 1)
      : ring;
  final n = open.length;
  if (n < 4) return false;

  final proj = _PlanarProjection(open);
  final xy = open.map(proj.toXy).toList(growable: false);

  for (var i = 0; i < n; i++) {
    final a1 = xy[i];
    final a2 = xy[(i + 1) % n];
    for (var j = i + 2; j < n; j++) {
      if (i == 0 && j == n - 1) continue;
      final b1 = xy[j];
      final b2 = xy[(j + 1) % n];
      if (_segmentsIntersectOrTouch(a1, a2, b1, b2)) {
        return true;
      }
    }
  }
  return false;
}

double _sumRingAreas(List<List<LatLngPoint>> faces) {
  var total = 0.0;
  for (final ring in faces) {
    total += sphericalPolygonAreaM2(ring);
  }
  return total;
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

List<List<LatLngPoint>> _extractLoopsWithClipper(
  List<LatLngPoint> points, {
  required _PlanarProjection proj,
  required bool closeStartFinish,
}) {
  final routePath = points.map(proj.toPoint64).toList(growable: false);
  final offset = ClipperOffset(miterLimit: 2.5, arcTolerance: 1.5 * _clipperScale);
  offset.addPath(
    routePath,
    joinType: JoinType.miter,
    endType: closeStartFinish ? EndType.joined : EndType.round,
  );
  final tree = offset.executeTree(delta: _corridorBufferMeters * _clipperScale);

  final holes = <Path64>[];
  _collectTreeHoles(tree, holes);
  if (holes.isEmpty) return const <List<LatLngPoint>>[];

  final result = <List<LatLngPoint>>[];
  for (final hole in holes) {
    final positiveHole = hole.isPositive ? hole : hole.reversedPath;
    final restoredPaths = Clipper.inflatePaths(
      paths: <Path64>[positiveHole],
      delta: _corridorBufferMeters * _clipperScale,
      joinType: JoinType.miter,
      endType: EndType.polygon,
      miterLimit: 2.5,
      arcTolerance: 1.5 * _clipperScale,
    );
    for (final path in restoredPaths) {
      final ring = _validatedPathToLatLngRing(path, proj);
      if (ring != null) {
        result.add(ring);
      }
    }
  }
  return result;
}

/// Implements Paper.io base-annex capture: if a ride starts/ends on or within
/// [maxGapMeters] of the rider's existing territory, the pocket enclosed
/// between the GPS trace and the base perimeter is annexed.
List<List<LatLngPoint>> _extractPaperIoBaseAnnex(
  List<LatLngPoint> points, {
  required _PlanarProjection proj,
  required List<List<List<LatLngPoint>>> basePolygons,
  required double maxGapMeters,
}) {
  final basePaths = <Path64>[];
  for (final poly in basePolygons) {
    for (var i = 0; i < poly.length; i++) {
      final ring = poly[i];
      if (ring.length < 3) continue;
      final path = ring.map(proj.toPoint64).toList(growable: false);
      // Outer rings must be positive, holes negative for FillRule.nonZero
      final isOuter = i == 0;
      if (isOuter) {
        basePaths.add(path.isPositive ? path : path.reversedPath);
      } else {
        basePaths.add(path.isPositive ? path.reversedPath : path);
      }
    }
  }
  if (basePaths.isEmpty) return const <List<LatLngPoint>>[];

  final bridgedPoints = List<LatLngPoint>.from(points);
  final firstPt = proj.toXy(bridgedPoints.first);
  final lastPt = proj.toXy(bridgedPoints.last);

  final startAnchor = _nearestPointOnBase(firstPt, basePaths, maxGapMeters);
  if (startAnchor != null && startAnchor.distMeters > 0.5) {
    bridgedPoints.insert(0, proj.toLatLng(startAnchor.x, startAnchor.y));
  }
  final endAnchor = _nearestPointOnBase(lastPt, basePaths, maxGapMeters);
  if (endAnchor != null && endAnchor.distMeters > 0.5) {
    bridgedPoints.add(proj.toLatLng(endAnchor.x, endAnchor.y));
  }

  final routePath = bridgedPoints.map(proj.toPoint64).toList(growable: false);
  final routeBuffer = Clipper.inflatePaths(
    paths: <Path64>[routePath],
    delta: _corridorBufferMeters * _clipperScale,
    joinType: JoinType.round,
    endType: EndType.round,
    arcTolerance: 1.5 * _clipperScale,
  );
  if (routeBuffer.isEmpty) return const <List<LatLngPoint>>[];

  final routeTouchMask = Clipper.inflatePaths(
    paths: routeBuffer,
    delta: 2.0 * _clipperScale,
    joinType: JoinType.round,
    endType: EndType.polygon,
    arcTolerance: 2.0 * _clipperScale,
  );

  final unionTree = Clipper.booleanOpPolyTree(
    clipType: ClipType.union,
    subject: basePaths,
    clip: routeBuffer,
    fillRule: FillRule.nonZero,
  );

  final holes = <Path64>[];
  _collectTreeHoles(unionTree, holes);
  if (holes.isEmpty) return const <List<LatLngPoint>>[];

  final erodedBase = Clipper.inflatePaths(
    paths: basePaths,
    delta: -0.5 * _clipperScale,
    joinType: JoinType.miter,
    endType: EndType.polygon,
  );

  final annexedRings = <List<LatLngPoint>>[];
  for (final hole in holes) {
    final positiveHole = hole.isPositive ? hole : hole.reversedPath;
    if (positiveHole.area.abs() / (_clipperScale * _clipperScale) < minLoopAreaM2) {
      continue;
    }

    final restored = Clipper.inflatePaths(
      paths: <Path64>[positiveHole],
      delta: (_corridorBufferMeters + 0.4) * _clipperScale,
      joinType: JoinType.round,
      endType: EndType.polygon,
      arcTolerance: 1.5 * _clipperScale,
    );
    if (restored.isEmpty) continue;

    final touchesNewRoute = Clipper.intersect(
      subject: restored,
      clip: routeTouchMask,
      fillRule: FillRule.nonZero,
    );
    if (touchesNewRoute.isEmpty) continue;

    final candidates = erodedBase.isNotEmpty
        ? Clipper.difference(
            subject: restored,
            clip: erodedBase,
            fillRule: FillRule.nonZero,
          )
        : restored;

    for (final candidate in candidates) {
      final ring = _validatedPathToLatLngRing(candidate, proj);
      if (ring != null) {
        annexedRings.add(ring);
      }
    }
  }

  return annexedRings;
}

void _collectTreeHoles(PolyPath64 node, List<Path64> out) {
  for (final child in node.children) {
    if (child.isHole && child.polygon != null && child.polygon!.length >= 3) {
      out.add(child.polygon!);
    }
    _collectTreeHoles(child, out);
  }
}

List<LatLngPoint>? _validatedPathToLatLngRing(
  Path64 path,
  _PlanarProjection proj,
) {
  if (path.length < 3) return null;
  final rawArea = path.area.abs() / (_clipperScale * _clipperScale);
  if (rawArea < minLoopAreaM2) return null;

  final rawPoints = path.map(proj.fromPoint64).toList(growable: false);
  for (final tol in const <double>[2.5, 0.8, 0.0]) {
    final candidate = tol > 0 && rawPoints.length > 16
        ? simplifyDouglasPeucker(rawPoints, toleranceMeters: tol)
        : List<LatLngPoint>.from(rawPoints);
    if (candidate.length < 3) continue;

    final ring = List<LatLngPoint>.from(candidate);
    if (ring.first != ring.last) {
      ring.add(ring.first);
    }
    if (ring.length < 4) continue;

    final area = sphericalPolygonAreaM2(ring);
    if (area < minLoopAreaM2) continue;

    final perim = _ringPerimeterMeters(ring);
    final avgWidth = perim > 0 ? (2.0 * area / perim) : 0.0;
    if (avgWidth < minLoopAverageWidthMeters) continue;

    if (!hasSelfIntersections(ring)) {
      return ring;
    }
  }
  return null;
}

double _ringPerimeterMeters(List<LatLngPoint> ring) {
  var total = 0.0;
  for (var i = 0; i < ring.length - 1; i++) {
    total += haversineDistanceMeters(ring[i], ring[i + 1]);
  }
  return total;
}

({double x, double y, double distMeters})? _nearestPointOnBase(
  _Xy pt,
  Paths64 basePaths,
  double maxDistMeters,
) {
  var bestDistSq = maxDistMeters * maxDistMeters;
  var found = false;
  var bestX = 0.0;
  var bestY = 0.0;

  for (final path in basePaths) {
    final n = path.length;
    if (n < 2) continue;
    for (var i = 0; i < n; i++) {
      final a = path[i];
      final b = path[(i + 1) % n];
      final ax = a.x / _clipperScale;
      final ay = a.y / _clipperScale;
      final bx = b.x / _clipperScale;
      final by = b.y / _clipperScale;

      final dx = bx - ax;
      final dy = by - ay;
      final lenSq = dx * dx + dy * dy;
      final t = lenSq > 0
          ? (((pt.x - ax) * dx + (pt.y - ay) * dy) / lenSq).clamp(0.0, 1.0)
          : 0.0;
      final px = ax + t * dx;
      final py = ay + t * dy;
      final dSq = (pt.x - px) * (pt.x - px) + (pt.y - py) * (pt.y - py);
      if (dSq <= bestDistSq) {
        bestDistSq = dSq;
        bestX = px;
        bestY = py;
        found = true;
      }
    }
  }

  if (!found) return null;
  return (x: bestX, y: bestY, distMeters: math.sqrt(bestDistSq));
}

class _Xy {
  const _Xy(this.x, this.y);
  final double x;
  final double y;
}

class _PlanarProjection {
  factory _PlanarProjection(List<LatLngPoint> points) {
    var sumLat = 0.0;
    for (final p in points) {
      sumLat += p.lat;
    }
    final meanLat = sumLat / points.length;
    final perLat = _degToRad(1.0) * _earthRadiusM;
    final perLng = perLat * math.cos(_degToRad(meanLat));
    return _PlanarProjection._(
      originLat: points.first.lat,
      originLng: points.first.lng,
      metersPerDegLat: perLat,
      metersPerDegLng: perLng,
    );
  }

  const _PlanarProjection._({
    required this.originLat,
    required this.originLng,
    required this.metersPerDegLat,
    required this.metersPerDegLng,
  });

  final double originLat;
  final double originLng;
  final double metersPerDegLat;
  final double metersPerDegLng;

  _Xy toXy(LatLngPoint p) => _Xy(
        (p.lng - originLng) * metersPerDegLng,
        (p.lat - originLat) * metersPerDegLat,
      );

  Point64 toPoint64(LatLngPoint p) => Point64(
        ((p.lng - originLng) * metersPerDegLng * _clipperScale).round(),
        ((p.lat - originLat) * metersPerDegLat * _clipperScale).round(),
      );

  LatLngPoint fromPoint64(Point64 pt) => toLatLng(
        pt.x / _clipperScale,
        pt.y / _clipperScale,
      );

  LatLngPoint toLatLng(double x, double y) => LatLngPoint(
        originLat + y / metersPerDegLat,
        originLng + x / metersPerDegLng,
      );
}

bool _segmentsIntersectOrTouch(_Xy a1, _Xy a2, _Xy b1, _Xy b2) {
  const eps = 1e-6;
  if (math.max(a1.x, a2.x) + eps < math.min(b1.x, b2.x) ||
      math.max(b1.x, b2.x) + eps < math.min(a1.x, a2.x) ||
      math.max(a1.y, a2.y) + eps < math.min(b1.y, b2.y) ||
      math.max(b1.y, b2.y) + eps < math.min(a1.y, a2.y)) {
    return false;
  }

  final dx1 = a2.x - a1.x;
  final dy1 = a2.y - a1.y;
  final dx2 = b2.x - b1.x;
  final dy2 = b2.y - b1.y;
  final denom = dx1 * dy2 - dy1 * dx2;
  if (denom.abs() > 1e-9) {
    final t = ((b1.x - a1.x) * dy2 - (b1.y - a1.y) * dx2) / denom;
    final u = ((b1.x - a1.x) * dy1 - (b1.y - a1.y) * dx1) / denom;
    return t >= -1e-6 && t <= 1.0 + 1e-6 && u >= -1e-6 && u <= 1.0 + 1e-6;
  }

  final cross = (b1.x - a1.x) * dy1 - (b1.y - a1.y) * dx1;
  final segLen = math.sqrt(dx1 * dx1 + dy1 * dy1);
  if (segLen > 0 && cross.abs() / segLen <= eps) {
    return true;
  }
  return false;
}
