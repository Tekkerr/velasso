import 'dart:math' as math;

import 'package:velasso/domain/models/loop_capture_result.dart';
import 'package:velasso/domain/models/track_point.dart';

const double defaultMaxClosureGapMeters = 250.0;
const double minLoopAreaM2 = 500.0;
const double maxLoopAreaM2 = 10000000000.0; // 10,000 km^2 technical anti-GPS-glitch cap
const double minLoopAverageWidthMeters = 12.0;
const double _earthRadiusM = 6371000.0;
const double _vertexSnapMeters = 1.0;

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

/// Detects closed street loops from a cycling GPS polyline using planar graph
/// face extraction so every returned polygon ring is strictly simple (non-self-intersecting).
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
  final closedByProximity = gap <= maxClosureGapMeters;

  if (closedByProximity) {
    final faces = _extractSimplePlanarFaces(
      simplified,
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

  final lassoFaces = _extractSimplePlanarFaces(
    simplified,
    closeStartFinish: false,
  );
  final lassoAreaM2 = _sumRingAreas(lassoFaces);

  final chordFaces = _extractSimplePlanarFaces(
    simplified,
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

double _sumRingAreas(List<List<LatLngPoint>> faces) {
  var total = 0.0;
  for (final ring in faces) {
    total += sphericalPolygonAreaM2(ring);
  }
  return total;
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

  LatLngPoint toLatLng(double x, double y) => LatLngPoint(
        originLat + y / metersPerDegLat,
        originLng + x / metersPerDegLng,
      );
}

class _GraphVertex {
  _GraphVertex({
    required this.x,
    required this.y,
    required this.point,
    required this.minOrigIndex,
  });

  final double x;
  final double y;
  LatLngPoint point;
  int minOrigIndex;
}

class _PlanarSegment {
  const _PlanarSegment({
    required this.start,
    required this.end,
    required this.startOrigIndex,
    required this.endOrigIndex,
    required this.startPoint,
    required this.endPoint,
    required this.minX,
    required this.maxX,
    required this.minY,
    required this.maxY,
  });

  final _Xy start;
  final _Xy end;
  final int startOrigIndex;
  final int endOrigIndex;
  final LatLngPoint startPoint;
  final LatLngPoint endPoint;
  final double minX;
  final double maxX;
  final double minY;
  final double maxY;
}

List<List<LatLngPoint>> _extractSimplePlanarFaces(
  List<LatLngPoint> points, {
  required bool closeStartFinish,
}) {
  final n = points.length;
  final proj = _PlanarProjection(points);
  final xyPts = points.map(proj.toXy).toList(growable: false);

  final segments = <_PlanarSegment>[];
  for (var i = 0; i < n - 1; i++) {
    final s = xyPts[i];
    final e = xyPts[i + 1];
    segments.add(
      _PlanarSegment(
        start: s,
        end: e,
        startOrigIndex: i,
        endOrigIndex: i + 1,
        startPoint: points[i],
        endPoint: points[i + 1],
        minX: math.min(s.x, e.x),
        maxX: math.max(s.x, e.x),
        minY: math.min(s.y, e.y),
        maxY: math.max(s.y, e.y),
      ),
    );
  }
  if (closeStartFinish && haversineDistanceMeters(points.first, points.last) > 0.5) {
    final s = xyPts.last;
    final e = xyPts.first;
    segments.add(
      _PlanarSegment(
        start: s,
        end: e,
        startOrigIndex: n - 1,
        endOrigIndex: 0,
        startPoint: points.last,
        endPoint: points.first,
        minX: math.min(s.x, e.x),
        maxX: math.max(s.x, e.x),
        minY: math.min(s.y, e.y),
        maxY: math.max(s.y, e.y),
      ),
    );
  }

  final segCount = segments.length;
  if (segCount < 3) return const <List<LatLngPoint>>[];

  final splits = List<List<double>>.generate(segCount, (_) => <double>[0.0, 1.0]);

  for (var i = 0; i < segCount; i++) {
    final si = segments[i];
    for (var j = i + 1; j < segCount; j++) {
      final adjacent = (j == i + 1) || (closeStartFinish && i == 0 && j == segCount - 1);
      if (adjacent) continue;

      final sj = segments[j];
      if (si.maxX + _vertexSnapMeters < sj.minX ||
          sj.maxX + _vertexSnapMeters < si.minX ||
          si.maxY + _vertexSnapMeters < sj.minY ||
          sj.maxY + _vertexSnapMeters < si.minY) {
        continue;
      }

      final dx1 = si.end.x - si.start.x;
      final dy1 = si.end.y - si.start.y;
      final dx2 = sj.end.x - sj.start.x;
      final dy2 = sj.end.y - sj.start.y;
      final denom = dx1 * dy2 - dy1 * dx2;

      if (denom.abs() > 1e-9) {
        final t = ((sj.start.x - si.start.x) * dy2 - (sj.start.y - si.start.y) * dx2) / denom;
        final u = ((sj.start.x - si.start.x) * dy1 - (sj.start.y - si.start.y) * dx1) / denom;
        if (t >= 0.0 && t <= 1.0 && u >= 0.0 && u <= 1.0) {
          splits[i].add(t);
          splits[j].add(u);
          continue;
        }
      }

      // Handle T-junctions and collinear overlaps (such as figure-eight tracks).
      _addPointProjectionSplit(sj.start, si, splits[i]);
      _addPointProjectionSplit(sj.end, si, splits[i]);
      _addPointProjectionSplit(si.start, sj, splits[j]);
      _addPointProjectionSplit(si.end, sj, splits[j]);
    }
  }

  final vertices = <_GraphVertex>[];
  int snapVertex(double x, double y, {LatLngPoint? origPoint, int? origIndex}) {
    var bestIdx = -1;
    var bestDistSq = _vertexSnapMeters * _vertexSnapMeters;
    for (var k = 0; k < vertices.length; k++) {
      final v = vertices[k];
      final dx = v.x - x;
      final dy = v.y - y;
      final dSq = dx * dx + dy * dy;
      if (dSq <= bestDistSq) {
        bestDistSq = dSq;
        bestIdx = k;
      }
    }
    if (bestIdx >= 0) {
      final existing = vertices[bestIdx];
      if (origIndex != null && origIndex < existing.minOrigIndex) {
        existing.minOrigIndex = origIndex;
        if (origPoint != null) {
          existing.point = origPoint;
        }
      }
      return bestIdx;
    }

    final idx = vertices.length;
    vertices.add(
      _GraphVertex(
        x: x,
        y: y,
        point: origPoint ?? proj.toLatLng(x, y),
        minOrigIndex: origIndex ?? 0x3fffffff,
      ),
    );
    return idx;
  }

  final adj = <int, Set<int>>{};
  for (var i = 0; i < segCount; i++) {
    final seg = segments[i];
    final ts = splits[i]..sort();
    final uniqueTs = <double>[ts.first];
    for (var k = 1; k < ts.length; k++) {
      if ((ts[k] - uniqueTs.last).abs() > 1e-7) {
        uniqueTs.add(ts[k]);
      }
    }

    final dx = seg.end.x - seg.start.x;
    final dy = seg.end.y - seg.start.y;
    final subVerts = <int>[];
    for (final t in uniqueTs) {
      if (t <= 1e-7) {
        subVerts.add(
          snapVertex(
            seg.start.x,
            seg.start.y,
            origPoint: seg.startPoint,
            origIndex: seg.startOrigIndex,
          ),
        );
      } else if (t >= 1.0 - 1e-7) {
        subVerts.add(
          snapVertex(
            seg.end.x,
            seg.end.y,
            origPoint: seg.endPoint,
            origIndex: seg.endOrigIndex,
          ),
        );
      } else {
        subVerts.add(snapVertex(seg.start.x + t * dx, seg.start.y + t * dy));
      }
    }

    for (var k = 0; k < subVerts.length - 1; k++) {
      final u = subVerts[k];
      final v = subVerts[k + 1];
      if (u == v) continue;
      (adj[u] ??= <int>{}).add(v);
      (adj[v] ??= <int>{}).add(u);
    }
  }

  // Iteratively prune dangling degree-1 tails (approach & return segments).
  final queue = <int>[];
  for (final entry in adj.entries) {
    if (entry.value.length <= 1) queue.add(entry.key);
  }
  while (queue.isNotEmpty) {
    final u = queue.removeLast();
    final neighbors = adj.remove(u);
    if (neighbors == null) continue;
    for (final v in neighbors) {
      final vNeighbors = adj[v];
      if (vNeighbors == null) continue;
      vNeighbors.remove(u);
      if (vNeighbors.length <= 1) {
        queue.add(v);
      }
    }
  }

  if (adj.length < 3) return const <List<LatLngPoint>>[];

  // Precompute neighbor ordering sorted CCW by angle around each vertex.
  final sortedAdj = <int, List<int>>{};
  for (final entry in adj.entries) {
    final u = entry.key;
    final vu = vertices[u];
    final nbrs = entry.value.toList(growable: false);
    nbrs.sort((a, b) {
      final va = vertices[a];
      final vb = vertices[b];
      final angA = math.atan2(va.y - vu.y, va.x - vu.x);
      final angB = math.atan2(vb.y - vu.y, vb.x - vu.x);
      return angA.compareTo(angB);
    });
    sortedAdj[u] = nbrs;
  }

  // Half-edge minimal face traversal: next clockwise neighbor from reverse edge
  // traces counter-clockwise interior faces with positive signed area.
  final visitedHalfEdges = <(int, int)>{};
  final resultFaces = <List<LatLngPoint>>[];

  for (final u0 in sortedAdj.keys) {
    for (final v0 in sortedAdj[u0]!) {
      if (!visitedHalfEdges.add((u0, v0))) continue;

      final cycle = <int>[u0];
      var prev = u0;
      var curr = v0;
      var closed = false;

      while (true) {
        if (curr == u0 && prev != v0) {
          closed = true;
          break;
        }
        cycle.add(curr);
        final nbrs = sortedAdj[curr];
        if (nbrs == null || nbrs.isEmpty) break;
        final backIdx = nbrs.indexOf(prev);
        if (backIdx < 0) break;

        final next = nbrs[(backIdx - 1 + nbrs.length) % nbrs.length];
        if (curr == u0 && next == v0) {
          closed = true;
          break;
        }
        if (!visitedHalfEdges.add((curr, next))) {
          break;
        }
        prev = curr;
        curr = next;
        if (cycle.length > adj.length * 4) break;
      }

      if (!closed || cycle.length < 3) continue;

      for (final simpleCycle in _splitPinchedCycle(cycle)) {
        if (simpleCycle.length < 3) continue;
        final metrics = _xyCycleMetrics(simpleCycle, vertices);
        // Discard negative/zero signed area (unbounded outer face) and tiny/narrow slivers.
        if (metrics.signedArea <= 0) continue;
        final area = metrics.signedArea;
        if (area < minLoopAreaM2) continue;
        final avgWidth = metrics.perimeter > 0 ? (2.0 * area / metrics.perimeter) : 0.0;
        if (avgWidth < minLoopAverageWidthMeters) continue;

        final rotated = _rotateToLowestOrigIndex(simpleCycle, vertices);
        final ring = rotated
            .map((id) => vertices[id].point)
            .toList(growable: true);
        ring.add(ring.first);
        if (!hasSelfIntersections(ring)) {
          resultFaces.add(ring);
        }
      }
    }
  }

  return resultFaces;
}

void _addPointProjectionSplit(_Xy p, _PlanarSegment seg, List<double> segSplits) {
  final dx = seg.end.x - seg.start.x;
  final dy = seg.end.y - seg.start.y;
  final lenSq = dx * dx + dy * dy;
  if (lenSq < 1e-6) return;

  final t = ((p.x - seg.start.x) * dx + (p.y - seg.start.y) * dy) / lenSq;
  if (t <= 1e-4 || t >= 1.0 - 1e-4) return;

  final projX = seg.start.x + t * dx;
  final projY = seg.start.y + t * dy;
  final distSq = (p.x - projX) * (p.x - projX) + (p.y - projY) * (p.y - projY);
  if (distSq <= _vertexSnapMeters * _vertexSnapMeters) {
    segSplits.add(t);
  }
}

List<List<int>> _splitPinchedCycle(List<int> cycle) {
  final stack = <int>[];
  final pos = <int, int>{};
  final simpleCycles = <List<int>>[];

  for (final v in cycle) {
    final prevPos = pos[v];
    if (prevPos != null) {
      final sub = stack.sublist(prevPos);
      if (sub.length >= 3) {
        simpleCycles.add(sub);
      }
      while (stack.length > prevPos + 1) {
        final popped = stack.removeLast();
        pos.remove(popped);
      }
    } else {
      pos[v] = stack.length;
      stack.add(v);
    }
  }
  if (stack.length >= 3) {
    simpleCycles.add(stack);
  }
  return simpleCycles;
}

({double signedArea, double perimeter}) _xyCycleMetrics(
  List<int> cycle,
  List<_GraphVertex> vertices,
) {
  var area2 = 0.0;
  var perim = 0.0;
  final m = cycle.length;
  for (var i = 0; i < m; i++) {
    final a = vertices[cycle[i]];
    final b = vertices[cycle[(i + 1) % m]];
    area2 += a.x * b.y - b.x * a.y;
    final dx = b.x - a.x;
    final dy = b.y - a.y;
    perim += math.sqrt(dx * dx + dy * dy);
  }
  return (signedArea: area2 / 2.0, perimeter: perim);
}

List<int> _rotateToLowestOrigIndex(List<int> cycle, List<_GraphVertex> vertices) {
  var bestPos = 0;
  var bestOrig = vertices[cycle.first].minOrigIndex;
  for (var i = 1; i < cycle.length; i++) {
    final orig = vertices[cycle[i]].minOrigIndex;
    if (orig < bestOrig) {
      bestOrig = orig;
      bestPos = i;
    }
  }
  if (bestPos == 0) return cycle;
  return <int>[...cycle.sublist(bestPos), ...cycle.sublist(0, bestPos)];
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

  // Collinear overlap check
  final cross = (b1.x - a1.x) * dy1 - (b1.y - a1.y) * dx1;
  final segLen = math.sqrt(dx1 * dx1 + dy1 * dy1);
  if (segLen > 0 && cross.abs() / segLen <= eps) {
    return true;
  }
  return false;
}
