/// All times shown and entered in the client use the computer's local time.
DateTime autoStartAt(DateTime opening) =>
    opening.subtract(const Duration(minutes: 1));

String formatScheduleTime(DateTime dateTime) {
  String two(int n) => n.toString().padLeft(2, '0');
  return '${dateTime.year.toString().padLeft(4, '0')}-${two(dateTime.month)}-${two(dateTime.day)} '
      '${two(dateTime.hour)}:${two(dateTime.minute)}:${two(dateTime.second)}';
}
