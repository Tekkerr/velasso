String formatArea(double areaM2) {
  if (areaM2 <= 0) return '0 км²';
  final km2 = areaM2 / 1000000.0;
  if (km2 >= 0.01) {
    return '${km2.toStringAsFixed(2)} км²';
  }
  return '${km2.toStringAsFixed(3)} км²';
}

String formatDistance(double distanceM) {
  if (distanceM >= 1000) {
    return '${(distanceM / 1000.0).toStringAsFixed(2)} км';
  }
  return '${distanceM.round()} м';
}

String formatDuration(int totalSeconds) {
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds % 3600) ~/ 60;
  final seconds = totalSeconds % 60;
  if (hours > 0) {
    return '${hours.toString()}:${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
  }
  return '${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
}
