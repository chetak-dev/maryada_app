import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/weekly_report_repository.dart';
import '../models/app_usage.dart';
import '../models/weekly_report.dart';

/// One notification each Sunday evening that the week's report is ready.
class WeeklyReportReminder {
  WeeklyReportReminder._();

  static final _prefs = SharedPreferencesAsync();
  static final _plugin = FlutterLocalNotificationsPlugin();

  /// True on Sunday from 6 pm, once per week ([lastWeekKey] is the week already told).
  static bool due(DateTime now, String? lastWeekKey) =>
      now.weekday == DateTime.sunday && now.hour >= 18 && lastWeekKey != usageDate(weekOf(now).start);

  static const _maxChildNotices = 6;

  /// One child's line in the Sunday notice.
  static String childBody(ChildWeek w) => [
        '${formatUsage(w.dailyAverageSeconds)} a day',
        if (w.trend != null) '${w.trend! >= 0 ? '\u25B2' : '\u25BC'} ${(w.trend!.abs() * 100).round()}%',
        if (w.urgentBlocks > 0) '${w.urgentBlocks} unsafe ${w.urgentBlocks == 1 ? 'site' : 'sites'}',
        if (w.lateNightSeconds >= 600) '${formatUsage(w.lateNightSeconds)} late night',
      ].join(' \u00b7 ');

  static Future<void> check() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    final key = 'weeklyReportNotified.$uid';
    final now = DateTime.now();
    if (!due(now, await _prefs.getString(key))) return;
    await _plugin.initialize(
      settings: const InitializationSettings(android: AndroidInitializationSettings('@mipmap/ic_launcher')),
    );
    const details = NotificationDetails(
      android: AndroidNotificationDetails(
        'maryada_weekly_report',
        'Weekly report',
        channelDescription: 'A Sunday summary of the family\u2019s week.',
        importance: Importance.defaultImportance,
        groupKey: 'maryada_weekly_report',
      ),
    );
    var perChild = 0;
    try {
      final rows = await WeeklyReportRepository.instance.loadFamily(uid, weekOf(now).start);
      // Worst score first; a large family gets the summary below instead of a flood.
      if (rows.length <= _maxChildNotices) {
        for (final r in rows) {
          await _plugin.show(
            id: 710611 + perChild++,
            title: '${r.week.name}: ${r.week.score}/100 \u00b7 ${r.week.grade}',
            body: childBody(r.week),
            notificationDetails: details,
          );
        }
      }
    } catch (_) {
      // Fall back to the plain notice below.
    }
    if (perChild == 0) {
      await _plugin.show(
        id: 710610,
        title: 'Your weekly report is ready',
        body: 'See each child\u2019s score, screen-time trend and unsafe attempts this week.',
        notificationDetails: details,
      );
    }
    await _prefs.setString(key, usageDate(weekOf(now).start));
  }
}
