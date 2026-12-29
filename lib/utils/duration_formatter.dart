String formatDuration(
  Duration duration, {
  bool forceHours = false,
  bool padMinutesWhenUnderHour = true,
}) {
  final safeDuration = duration.isNegative ? Duration.zero : duration;
  String twoDigits(int n) => n.toString().padLeft(2, '0');

  final hours = safeDuration.inHours;
  final minutes = safeDuration.inMinutes.remainder(60);
  final seconds = twoDigits(safeDuration.inSeconds.remainder(60));

  if (hours > 0 || forceHours) {
    return '$hours:${twoDigits(minutes)}:$seconds';
  }

  final minuteText = padMinutesWhenUnderHour
      ? twoDigits(minutes)
      : minutes.toString();
  return '$minuteText:$seconds';
}
