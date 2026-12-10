import 'package:flutter/foundation.dart';
import 'package:velasso/domain/models/track_point.dart';

enum LoopClosureReason {
  startFinishProximity,
  smartArcChord,
  tailTrimmedLoop,
}

@immutable
sealed class LoopCaptureResult {
  const LoopCaptureResult();
}

final class LoopCaptured extends LoopCaptureResult {
  const LoopCaptured({
    required this.polygons,
    required this.areaM2,
    required this.reason,
    this.closingChord,
    this.trimmedStartMeters = 0.0,
    this.trimmedEndMeters = 0.0,
  });

  final List<List<LatLngPoint>> polygons;
  final double areaM2;
  final LoopClosureReason reason;
  final (LatLngPoint, LatLngPoint)? closingChord;
  final double trimmedStartMeters;
  final double trimmedEndMeters;

  Map<String, dynamic> toMultiPolygonGeoJson() {
    final multiCoords = polygons.map((ring) {
      final closed = List<LatLngPoint>.from(ring);
      if (closed.isNotEmpty && closed.first != closed.last) {
        closed.add(closed.first);
      }
      return <List<List<double>>>[
        closed.map((p) => p.toGeoJsonCoordinate()).toList(growable: false),
      ];
    }).toList(growable: false);

    return <String, dynamic>{
      'type': 'MultiPolygon',
      'coordinates': multiCoords,
    };
  }
}

final class LoopNotClosed extends LoopCaptureResult {
  const LoopNotClosed({required this.gapMeters});

  final double gapMeters;
}

final class LoopExceedsLimit extends LoopCaptureResult {
  const LoopExceedsLimit({
    required this.areaM2,
    required this.maxAreaM2,
  });

  final double areaM2;
  final double maxAreaM2;
}
