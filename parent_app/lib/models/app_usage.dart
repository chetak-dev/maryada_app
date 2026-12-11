import 'package:cloud_firestore/cloud_firestore.dart';

/// One app's use within a day (or summed over several days).
class UsageApp {
  final String packageName;
  final String name;
  final int seconds;
  final int opens;
  final DateTime? lastUsedAt;
  final String category;

  const UsageApp({
    required this.packageName,
    required this.name,
    required this.seconds,
    this.opens = 0,
    this.lastUsedAt,
    this.category = 'other',
  });

  static UsageApp? fromMap(Object? m) {
    if (m is! Map) return null;
    final pkg = m['packageName'];
    if (pkg is! String || pkg.isEmpty) return null;
    final name = m['appName'];
    final last = m['lastUsedAt'];
    return UsageApp(
      packageName: pkg,
      name: name is String && name.trim().isNotEmpty ? name.trim() : pkg,
      seconds: (m['seconds'] as num?)?.toInt() ?? 0,
      opens: (m['opens'] as num?)?.toInt() ?? 0,
      lastUsedAt: last is num && last > 0 ? DateTime.fromMillisecondsSinceEpoch(last.toInt()) : null,
      category: (m['category'] as String?) ?? 'other',
    );
  }
}

/// One device's app usage for one local day: `usage/{deviceUid}_{yyyy-MM-dd}`.
class UsageDay {
  final String deviceId;
  final String date;
  final int totalSeconds;
  final List<int> hourlySeconds;
  final List<UsageApp> apps;
  final DateTime? updatedAt;

  const UsageDay({
    required this.deviceId,
    required this.date,
    required this.totalSeconds,
    required this.hourlySeconds,
    required this.apps,
    this.updatedAt,
  });

  static UsageDay? fromMap(Map<String, dynamic> m) {
    final date = m['date'];
    if (date is! String || date.length != 10) return null;
    final hourly = m['hourlySeconds'];
    final apps = m['apps'];
    return UsageDay(
      deviceId: (m['deviceUid'] ?? '').toString(),
      date: date,
      totalSeconds: (m['totalSeconds'] as num?)?.toInt() ?? 0,
      hourlySeconds: [
        for (var h = 0; h < 24; h++)
          hourly is List && h < hourly.length ? (hourly[h] as num?)?.toInt() ?? 0 : 0,
      ],
      apps: [if (apps is List) for (final a in apps) ?UsageApp.fromMap(a)],
      updatedAt: (m['updatedAt'] as Timestamp?)?.toDate(),
    );
  }
}

/// Usage over a range of days, summed across the selected devices.
class UsageSummary {
  final List<UsageDay> days;
  const UsageSummary(this.days);

  int get totalSeconds => days.fold(0, (acc, d) => acc + d.totalSeconds);

  List<int> get hourlySeconds => [
        for (var h = 0; h < 24; h++) days.fold(0, (acc, d) => acc + d.hourlySeconds[h]),
      ];

  /// Seconds per date for each of [dates].
  List<int> perDate(List<String> dates) => [
        for (final date in dates)
          days.where((d) => d.date == date).fold(0, (acc, d) => acc + d.totalSeconds),
      ];

  /// Apps summed by package, most used first.
  List<UsageApp> get apps {
    final byPkg = <String, UsageApp>{};
    for (final day in days) {
      for (final a in day.apps) {
        final prev = byPkg[a.packageName];
        if (prev == null) {
          byPkg[a.packageName] = a;
          continue;
        }
        final last = [prev.lastUsedAt, a.lastUsedAt].whereType<DateTime>().fold<DateTime?>(
            null, (x, y) => x == null || y.isAfter(x) ? y : x);
        byPkg[a.packageName] = UsageApp(
          packageName: a.packageName,
          name: prev.name,
          seconds: prev.seconds + a.seconds,
          opens: prev.opens + a.opens,
          lastUsedAt: last,
          category: prev.category == 'other' ? a.category : prev.category,
        );
      }
    }
    return byPkg.values.toList()..sort((a, b) => b.seconds.compareTo(a.seconds));
  }

  /// Seconds per category, largest first.
  List<MapEntry<String, int>> get categories {
    final out = <String, int>{};
    for (final a in apps) {
      out[a.category] = (out[a.category] ?? 0) + a.seconds;
    }
    return out.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
  }

  /// Seconds per date for one app.
  List<int> appPerDate(String packageName, List<String> dates) => [
        for (final date in dates)
          days.where((d) => d.date == date).fold(0, (acc, d) =>
              acc + d.apps.where((a) => a.packageName == packageName).fold(0, (s, a) => s + a.seconds)),
      ];

  DateTime? get updatedAt => days.map((d) => d.updatedAt).whereType<DateTime>().fold<DateTime?>(
      null, (x, y) => x == null || y.isAfter(x) ? y : x);
}

String usageDate(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

/// "3 h 20 m", "45 m", "Under 1 m".
String formatUsage(int seconds) {
  final minutes = seconds ~/ 60;
  if (minutes < 1) return seconds > 0 ? 'Under 1 m' : '0 m';
  final h = minutes ~/ 60;
  final m = minutes % 60;
  if (h == 0) return '$m m';
  return m == 0 ? '$h h' : '$h h $m m';
}

String usageCategoryLabel(String category) => switch (category) {
      'games' => 'Games',
      'audio' => 'Music & audio',
      'video' => 'Video',
      'photos' => 'Photos',
      'social' => 'Social',
      'news' => 'News',
      'maps' => 'Maps',
      'productivity' => 'Productivity',
      _ => 'Other',
    };
