/// yyyy-mm-dd for [d].
String dateKey(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

/// Today plus [offset] days, as yyyy-mm-dd in local time.
String day([int offset = 0]) {
  final n = DateTime.now();
  return dateKey(DateTime.utc(n.year, n.month, n.day + offset));
}

int nowMs() => DateTime.now().millisecondsSinceEpoch;

/// Minutes after midnight as hh:mm.
String timeText(int minutes) =>
    '${(minutes ~/ 60).toString().padLeft(2, '0')}:${(minutes % 60).toString().padLeft(2, '0')}';
