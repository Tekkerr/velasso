String formatArea(double areaM2) {
  if (areaM2 >= 100000) {
    return '${(areaM2 / 1000000.0).toStringAsFixed(2)} км²';
  }
  if (areaM2 >= 10000) {
    return '${(areaM2 / 10000.0).toStringAsFixed(1)} га';
  }
  return '${areaM2.round()} м²';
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
