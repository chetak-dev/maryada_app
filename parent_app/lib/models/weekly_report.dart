import 'app_usage.dart';

/// Monday-to-Sunday week containing [day] (local time).
({DateTime start, DateTime end}) weekOf(DateTime day) {
  final d = DateTime(day.year, day.month, day.day);
  final start = d.subtract(Duration(days: d.weekday - DateTime.monday));
  return (start: start, end: start.add(const Duration(days: 7)));
}

List<String> weekDates(DateTime start) =>
    [for (var i = 0; i < 7; i++) usageDate(start.add(Duration(days: i)))];

/// One child's week, compared with the week before.
class ChildWeek {
  final String childId;
  final String name;

  /// Seconds per day, Monday first.
  final List<int> perDay;
  final int lastWeekSeconds;
  final List<UsageApp> topApps;

  /// Adult and gambling sites stopped.
  final int urgentBlocks;
  final int otherBlocks;

  /// Use between 10 pm and 6 am.
  final int lateNightSeconds;

  /// Days of the week that have happened so far (7 for a past week).
  final int daysElapsed;

  const ChildWeek({
    required this.childId,
    required this.name,
    required this.perDay,
    required this.lastWeekSeconds,
    required this.topApps,
    required this.urgentBlocks,
    required this.otherBlocks,
    required this.lateNightSeconds,
    required this.daysElapsed,
  });

  int get totalSeconds => perDay.fold(0, (a, b) => a + b);

  int get dailyAverageSeconds => daysElapsed == 0 ? 0 : totalSeconds ~/ daysElapsed;

  /// Change against the same span of last week, or null with nothing to compare.
  double? get trend {
    final last = lastWeekSeconds * daysElapsed / 7;
    if (last < 60) return null;
    return (totalSeconds - last) / last;
  }

  /// 0–100: starts at 100 and loses points for long daily use, late nights and
  /// attempts to reach adult, gambling or blocked sites.
  int get score {
    var s = 100.0;
    final overMinutes = (dailyAverageSeconds - 2 * 3600) / 60;
    if (overMinutes > 0) s -= (overMinutes / 6).clamp(0, 40);
    final lateMinutesPerDay = daysElapsed == 0 ? 0 : lateNightSeconds / 60 / daysElapsed;
    if (lateMinutesPerDay > 10) s -= (lateMinutesPerDay / 3).clamp(0, 20);
    s -= (urgentBlocks * 5).clamp(0, 40);
    s -= otherBlocks.clamp(0, 10);
    return s.round().clamp(0, 100);
  }

  String get grade => switch (score) {
        >= 85 => 'Great week',
        >= 70 => 'Good week',
        >= 50 => 'Needs attention',
        _ => 'Concerning',
      };
}

/// Builds a child's week from its usage days and blocked-site alerts.
ChildWeek buildChildWeek({
  required String childId,
  required String name,
  required DateTime weekStart,
  required DateTime now,
  required List<UsageDay> days,
  required List<({String category, DateTime at})> blocks,
}) {
  final dates = weekDates(weekStart);
  final lastDates = weekDates(weekStart.subtract(const Duration(days: 7))).toSet();
  final thisWeek = days.where((d) => dates.contains(d.date)).toList();
  final summary = UsageSummary(thisWeek);
  final lateHours = {22, 23, 0, 1, 2, 3, 4, 5};
  final hourly = summary.hourlySeconds;
  final end = weekStart.add(const Duration(days: 7));
  final inWeek = blocks.where((b) => !b.at.isBefore(weekStart) && b.at.isBefore(end));
  final elapsed = now.isAfter(end) ? 7 : now.difference(weekStart).inDays + 1;
  return ChildWeek(
    childId: childId,
    name: name,
    perDay: summary.perDate(dates),
    lastWeekSeconds: days.where((d) => lastDates.contains(d.date)).fold(0, (a, d) => a + d.totalSeconds),
    topApps: summary.apps.take(3).toList(),
    urgentBlocks: inWeek.where((b) => b.category == 'adult' || b.category == 'gambling').length,
    otherBlocks: inWeek.where((b) => b.category != 'adult' && b.category != 'gambling').length,
    lateNightSeconds: [for (final h in lateHours) hourly[h]].fold(0, (a, b) => a + b),
    daysElapsed: elapsed.clamp(1, 7),
  );
}
