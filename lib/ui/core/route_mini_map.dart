import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:velasso/domain/models/track_point.dart';
import 'package:velasso/ui/core/velasso_theme.dart';

/// Strava-style vector route & polygon mini-map painted cleanly with `CustomPaint`.
class RouteMiniMapPreview extends StatelessWidget {
  const RouteMiniMapPreview({
    super.key,
    required this.points,
    this.polygons = const <List<List<LatLngPoint>>>[],
    this.width = 72,
    this.height = 72,
    this.lineColor,
    this.fillColor,
    this.backgroundColor,
    this.borderRadius = 12,
    this.showEndpoints = false,
  });

  final List<LatLngPoint> points;
  final List<List<List<LatLngPoint>>> polygons;
  final double? width;
  final double? height;
  final Color? lineColor;
  final Color? fillColor;
  final Color? backgroundColor;
  final double borderRadius;
  final bool showEndpoints;

  @override
  Widget build(BuildContext context) {
    final c = context.velasso;
    final effectiveLine = lineColor ?? c.cyan;
    final effectiveFill = fillColor ?? c.emerald;
    final effectiveBg = backgroundColor ?? c.canvas;

    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: effectiveBg,
        borderRadius: BorderRadius.circular(borderRadius),
        border: Border.all(color: c.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: CustomPaint(
        painter: _RouteMiniMapPainter(
          points: points,
          polygons: polygons,
          lineColor: effectiveLine,
          fillColor: effectiveFill,
          gridColor: c.border.withValues(alpha: 0.45),
          mutedColor: c.mutedInk,
          showEndpoints: showEndpoints,
        ),
        child: points.length < 2 && polygons.isEmpty
            ? Center(
                child: Icon(
                  Icons.route_outlined,
                  size: 20,
                  color: c.mutedInk.withValues(alpha: 0.6),
                ),
              )
            : null,
      ),
    );
  }
}

class _RouteMiniMapPainter extends CustomPainter {
  const _RouteMiniMapPainter({
    required this.points,
    required this.polygons,
    required this.lineColor,
    required this.fillColor,
    required this.gridColor,
    required this.mutedColor,
    required this.showEndpoints,
  });

  final List<LatLngPoint> points;
  final List<List<List<LatLngPoint>>> polygons;
  final Color lineColor;
  final Color fillColor;
  final Color gridColor;
  final Color mutedColor;
  final bool showEndpoints;

  @override
  void paint(Canvas canvas, Size size) {
    final bgGrid = Paint()
      ..color = gridColor
      ..strokeWidth = 0.8;

    const gridSteps = 4;
    for (var i = 1; i < gridSteps; i++) {
      final dx = size.width * (i / gridSteps);
      final dy = size.height * (i / gridSteps);
      canvas.drawLine(Offset(dx, 0), Offset(dx, size.height), bgGrid);
      canvas.drawLine(Offset(0, dy), Offset(size.width, dy), bgGrid);
    }

    final allPts = <LatLngPoint>[
      ...points,
      for (final poly in polygons)
        for (final ring in poly) ...ring,
    ];
    if (allPts.isEmpty) return;

    var minLat = allPts.first.lat;
    var maxLat = minLat;
    var minLng = allPts.first.lng;
    var maxLng = minLng;
    for (final p in allPts.skip(1)) {
      if (p.lat < minLat) minLat = p.lat;
      if (p.lat > maxLat) maxLat = p.lat;
      if (p.lng < minLng) minLng = p.lng;
      if (p.lng > maxLng) maxLng = p.lng;
    }

    final midLat = (minLat + maxLat) / 2.0;
    final cosLat = math.cos(midLat * math.pi / 180.0).clamp(0.15, 1.0);
    final rawW = math.max((maxLng - minLng) * cosLat, 1e-5);
    final rawH = math.max(maxLat - minLat, 1e-5);

    final pad = math.min(size.width, size.height) * 0.14;
    final availW = math.max(8.0, size.width - pad * 2);
    final availH = math.max(8.0, size.height - pad * 2);
    final scale = math.min(availW / rawW, availH / rawH);

    final drawnW = rawW * scale;
    final drawnH = rawH * scale;
    final offsetX = (size.width - drawnW) / 2.0;
    final offsetY = (size.height - drawnH) / 2.0;

    Offset project(LatLngPoint p) {
      final x = offsetX + (p.lng - minLng) * cosLat * scale;
      final y = offsetY + (maxLat - p.lat) * scale;
      return Offset(x, y);
    }

    if (polygons.isNotEmpty) {
      final polyFill = Paint()
        ..color = fillColor.withValues(alpha: 0.28)
        ..style = PaintingStyle.fill;
      final polyStroke = Paint()
        ..color = fillColor.withValues(alpha: 0.85)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4;

      for (final poly in polygons) {
        if (poly.isEmpty || poly.first.length < 3) continue;
        final path = Path()..fillType = PathFillType.evenOdd;
        for (final ring in poly) {
          if (ring.length < 3) continue;
          final firstPt = project(ring.first);
          path.moveTo(firstPt.dx, firstPt.dy);
          for (final p in ring.skip(1)) {
            final pt = project(p);
            path.lineTo(pt.dx, pt.dy);
          }
          path.close();
        }
        canvas.drawPath(path, polyFill);
        canvas.drawPath(path, polyStroke);
      }
    }

    if (points.length >= 2) {
      final routePaint = Paint()
        ..color = lineColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = size.height >= 120 ? 2.8 : 2.1
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;

      final linePath = Path();
      final start = project(points.first);
      linePath.moveTo(start.dx, start.dy);
      for (final p in points.skip(1)) {
        final pt = project(p);
        linePath.lineTo(pt.dx, pt.dy);
      }
      canvas.drawPath(linePath, routePaint);

      if (showEndpoints) {
        final end = project(points.last);
        final startPaint = Paint()..color = fillColor;
        final endPaint = Paint()..color = const Color(0xFFEA580C);
        final ringPaint = Paint()..color = Colors.white;

        canvas.drawCircle(start, 5.2, ringPaint);
        canvas.drawCircle(start, 3.6, startPaint);
        canvas.drawCircle(end, 5.2, ringPaint);
        canvas.drawCircle(end, 3.6, endPaint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _RouteMiniMapPainter oldDelegate) {
    return oldDelegate.points != points ||
        oldDelegate.polygons != polygons ||
        oldDelegate.lineColor != lineColor ||
        oldDelegate.fillColor != fillColor ||
        oldDelegate.showEndpoints != showEndpoints;
  }
}
