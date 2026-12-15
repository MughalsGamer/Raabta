String formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  const units = ['KB', 'MB', 'GB', 'TB'];
  double v = bytes / 1024;
  var i = 0;
  while (v >= 1024 && i < units.length - 1) {
    v /= 1024;
    i++;
  }
  return '${v.toStringAsFixed(v >= 100 ? 0 : 1)} ${units[i]}';
}

String two(int n) => n.toString().padLeft(2, '0');

/// 12-hour clock: "9:05 PM".
String formatTime(int ms) => formatClock(DateTime.fromMillisecondsSinceEpoch(ms));

String formatClock(DateTime d) {
  final h = d.hour % 12 == 0 ? 12 : d.hour % 12;
  return '$h:${two(d.minute)} ${d.hour < 12 ? 'AM' : 'PM'}';
}

/// "15/12/2026, 9:05 PM"
String formatDateTime(int ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  return '${two(d.day)}/${two(d.month)}/${d.year}, ${formatClock(d)}';
}

/// "Today 9:05 PM", "Tomorrow 10:00 AM", "Mon 15 Dec, 9:05 PM"
String formatWhen(int ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  final now = DateTime.now();
  final days = DateTime(d.year, d.month, d.day).difference(DateTime(now.year, now.month, now.day)).inDays;
  if (days == 0) return 'Today ${formatClock(d)}';
  if (days == 1) return 'Tomorrow ${formatClock(d)}';
  if (days == -1) return 'Yesterday ${formatClock(d)}';
  const names = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  return '${names[d.weekday - 1]} ${d.day} ${months[d.month - 1]}, ${formatClock(d)}';
}

/// "24 hours", "7 days", "90 days"
String formatTimer(int secs) {
  if (secs <= 0) return 'Off';
  if (secs < 3600) return '${secs ~/ 60} minutes';
  if (secs < 86400) return '${secs ~/ 3600} hours';
  return '${secs ~/ 86400} days';
}

String formatChatListTime(int ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final day = DateTime(d.year, d.month, d.day);
  final diff = today.difference(day).inDays;
  if (diff == 0) return formatTime(ms);
  if (diff == 1) return 'Yesterday';
  if (diff < 7) {
    const names = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    return names[d.weekday - 1];
  }
  return '${two(d.day)}/${two(d.month)}/${d.year % 100}';
}

String formatDuration(Duration d) {
  final m = d.inMinutes;
  final s = d.inSeconds % 60;
  if (d.inHours > 0) return '${d.inHours}:${two(m % 60)}:${two(s)}';
  return '$m:${two(s)}';
}

String initials(String name) {
  final parts = name.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
  if (parts.isEmpty) return '?';
  if (parts.length == 1) return parts[0].substring(0, 1).toUpperCase();
  return (parts[0][0] + parts[1][0]).toUpperCase();
}

/// "last seen today at 9:05 PM"
String formatLastSeen(int ms) {
  final day = formatChatListTime(ms);
  final when = day.contains(':') ? 'today' : (day == 'Yesterday' ? 'yesterday' : day);
  return 'last seen $when at ${formatTime(ms)}';
}

/// Chat-list / call-log stamp: "9:05 PM", "Yesterday, 9:05 PM", "12/12/26, 9:05 PM".
String formatStamp(int ms) {
  final day = formatChatListTime(ms);
  return day.contains(':') ? day : '$day, ${formatTime(ms)}';
}
