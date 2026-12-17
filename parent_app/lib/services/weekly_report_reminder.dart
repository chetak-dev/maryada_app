import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';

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
    await _plugin.show(
      id: 710610,
      title: 'Your weekly report is ready',
      body: 'See each child\u2019s score, screen-time trend and unsafe attempts this week.',
      notificationDetails: const NotificationDetails(
        android: AndroidNotificationDetails(
          'maryada_weekly_report',
          'Weekly report',
          channelDescription: 'A Sunday summary of the family\u2019s week.',
          importance: Importance.defaultImportance,
        ),
      ),
    );
    await _prefs.setString(key, usageDate(weekOf(now).start));
  }
}
