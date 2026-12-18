import 'activity.dart';
import 'app_usage.dart';

/// Monday-to-Sunday week containing [day] (local time).
({DateTime start, DateTime end}) weekOf(DateTime day) {
  final d = DateTime(day.year, day.month, day.day);
  final start = d.subtract(Duration(days: d.weekday - DateTime.monday));
  return (start: start, end: start.add(const Duration(days: 7)));
}

List<String> weekDates(DateTime start) =>
    [for (var i = 0; i < 7; i++) usageDate(start.add(Duration(days: i)))];

/// Weeks shown in a single child's trend, the reported week included.
const trendWeeks = 4;

/// An alert from the family feed, as the weekly report reads it.
class WeekAlert {
  const WeekAlert({
    required this.type,
    required this.childId,
    required this.at,
    this.category = '',
    this.detail = '',
    this.deviceName = '',
  });

  final AlertType type;
  final String childId;
  final DateTime at;
  final String category;
  final String detail;
  final String deviceName;

  // Devices write "Blocked <host> (<reason>)".
  static final _blockedHost = RegExp(r'^Blocked\s+(\S+)');

  /// The website a blocked-site alert names, or the whole detail.
  String get site {
    final d = detail.trim();
    return _blockedHost.firstMatch(d)?.group(1) ?? d;
  }
}

/// A ranked group from [rankBy].
typedef Ranked = ({String label, int count, int seconds});

/// Groups [items] case-insensitively by [label], most time (then most often) first.
List<Ranked> rankBy<T>(
  Iterable<T> items,
  String Function(T) label, {
  int Function(T)? seconds,
  int? limit,
}) {
  final groups = <String, Ranked>{};
  for (final item in items) {
    final name = label(item).trim();
    if (name.isEmpty) continue;
    final key = name.toLowerCase();
    final prev = groups[key];
    final s = seconds?.call(item) ?? 0;
    groups[key] = prev == null
        ? (label: name, count: 1, seconds: s)
        : (label: prev.label, count: prev.count + 1, seconds: prev.seconds + s);
  }
  final out = groups.values.toList()
    ..sort((a, b) => b.seconds != a.seconds ? b.seconds.compareTo(a.seconds) : b.count.compareTo(a.count));
  return limit == null || out.length <= limit ? out : out.sublist(0, limit);
}

/// Seconds per app category this week against last week, largest first.
List<({String category, int seconds, int lastSeconds})> categoryShift(
  List<UsageDay> thisWeek,
  List<UsageDay> lastWeek,
) {
  final now = Map.fromEntries(UsageSummary(thisWeek).categories);
  final before = Map.fromEntries(UsageSummary(lastWeek).categories);
  return [
    for (final c in {...now.keys, ...before.keys})
      (category: c, seconds: now[c] ?? 0, lastSeconds: before[c] ?? 0),
  ]..sort((a, b) => b.seconds.compareTo(a.seconds));
}

/// Use inside the bedtime window per date, counted by whole hours (usage is
/// reported per hour). [startMinute]/[endMinute] are minutes from midnight; the
/// window may cross midnight.
List<({String date, int seconds})> bedtimeUse(
  List<UsageDay> days,
  List<String> dates,
  int startMinute,
  int endMinute,
) {
  bool inside(int m) => startMinute <= endMinute
      ? m >= startMinute && m < endMinute
      : m >= startMinute || m < endMinute;
  final hours = [for (var h = 0; h < 24; h++) if (inside(h * 60) && inside(h * 60 + 59)) h];
  return [
    for (final date in dates)
      (
        date: date,
        seconds: days
            .where((d) => d.date == date)
            .fold(0, (a, d) => a + hours.fold(0, (s, h) => s + d.hourlySeconds[h])),
      ),
  ];
}

/// Days so far this week with no usage reported by any device.
List<String> silentDates(List<UsageDay> days, List<String> dates, int daysElapsed) {
  final reported = {for (final d in days) d.date};
  return [for (final date in dates.take(daysElapsed)) if (!reported.contains(date)) date];
}

/// Days so far this week at or under a daily goal of [goalMinutes].
int goalDaysMet(List<int> perDay, int daysElapsed, int goalMinutes) =>
    perDay.take(daysElapsed).where((s) => s <= goalMinutes * 60).length;

/// One child's week, compared with the week before.
class ChildWeek {
  final String childId;
  final String name;

  /// Monday 00:00 of the week.
  final DateTime weekStart;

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
    required this.weekStart,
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

  /// Points taken off the starting 100, by reason.
  List<({String reason, double points})> get deductions {
    final out = <({String reason, double points})>[];
    final overMinutes = (dailyAverageSeconds - 2 * 3600) / 60;
    if (overMinutes > 0) {
      out.add((reason: 'More than 2 h a day', points: (overMinutes / 6).clamp(0, 40).toDouble()));
    }
    final lateMinutesPerDay = daysElapsed == 0 ? 0 : lateNightSeconds / 60 / daysElapsed;
    if (lateMinutesPerDay > 10) {
      out.add((reason: 'Use after 10 pm', points: (lateMinutesPerDay / 3).clamp(0, 20).toDouble()));
    }
    if (urgentBlocks > 0) {
      out.add((reason: 'Adult or gambling sites', points: (urgentBlocks * 5).clamp(0, 40).toDouble()));
    }
    if (otherBlocks > 0) {
      out.add((reason: 'Other blocked sites', points: otherBlocks.clamp(0, 10).toDouble()));
    }
    return out;
  }

  /// 0–100: starts at 100 and loses points for long daily use, late nights and
  /// attempts to reach adult, gambling or blocked sites.
  int get score => (100 - deductions.fold<double>(0, (a, d) => a + d.points)).round().clamp(0, 100);

  String get grade => switch (score) {
        >= 85 => 'Great week',
        >= 70 => 'Good week',
        >= 50 => 'Needs attention',
        _ => 'Concerning',
      };
}

/// Adult and gambling blocks count as unsafe; everything else is "other".
bool isUrgentBlock(String category) => category == 'adult' || category == 'gambling';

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
    weekStart: weekStart,
    perDay: summary.perDate(dates),
    lastWeekSeconds: days.where((d) => lastDates.contains(d.date)).fold(0, (a, d) => a + d.totalSeconds),
    topApps: summary.apps.take(3).toList(),
    urgentBlocks: inWeek.where((b) => isUrgentBlock(b.category)).length,
    otherBlocks: inWeek.where((b) => !isUrgentBlock(b.category)).length,
    lateNightSeconds: [for (final h in lateHours) hourly[h]].fold(0, (a, b) => a + b),
    daysElapsed: elapsed.clamp(1, 7),
  );
}
