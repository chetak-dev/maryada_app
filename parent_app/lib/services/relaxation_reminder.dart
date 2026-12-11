import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/app_rules_repository.dart';
import '../data/site_policy_repository.dart';
import '../models/app_user.dart';

/// A daily nudge about risky settings left on with no end time, so an admin who
/// forgot one hears about it without opening the app. Runs from the existing
/// 15-minute background task; timed settings end by themselves and are skipped.
class RelaxationReminder {
  RelaxationReminder._();

  static const _channelId = 'maryada_exceptions';
  static const _notificationId = 710602;
  static const remindEvery = Duration(hours: 24);
  // Keeps Firestore reads to a few per day per account.
  static const _checkEvery = Duration(hours: 6);
  static final _prefs = SharedPreferencesAsync();
  static final _plugin = FlutterLocalNotificationsPlugin();

  static Future<void> check() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    final now = DateTime.now();
    final lastCheck = await _time('relaxCheckedAt.$uid');
    if (lastCheck != null && now.difference(lastCheck) < _checkEvery) return;
    await _prefs.setInt('relaxCheckedAt.$uid', now.millisecondsSinceEpoch);

    final items = await _untimedExceptions(uid);
    final firstKey = 'relaxFirstSeen.$uid';
    final lastKey = 'relaxNotifiedAt.$uid';
    final action = reminderAction(
      now: now,
      hasItems: items.isNotEmpty,
      firstSeen: await _time(firstKey),
      lastNotified: await _time(lastKey),
    );
    switch (action) {
      case ReminderAction.clear:
        await _prefs.remove(firstKey);
        await _prefs.remove(lastKey);
      case ReminderAction.startClock:
        await _prefs.setInt(firstKey, now.millisecondsSinceEpoch);
      case ReminderAction.wait:
        break;
      case ReminderAction.notify:
        await _notify(items);
        await _prefs.setInt(lastKey, now.millisecondsSinceEpoch);
    }
  }

  static Future<DateTime?> _time(String key) async {
    final ms = await _prefs.getInt(key);
    return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
  }

  static Future<List<String>> _untimedExceptions(String uid) async {
    final db = FirebaseFirestore.instance;
    final me = (await db.collection('users').doc(uid).get()).data();
    if (me == null) return const [];
    final user = AppUser.fromMap(uid, me);
    if (!user.hasAccess || user.suspended) return const [];
    final items = <String>[];
    if (user.isSiteAdmin) {
      final policy = WebPolicy.fromMap(
          (await db.collection('appConfig').doc('webPolicy').get()).data());
      items.addAll([for (final r in policy.activeRelaxations()) if (r.until == null) r.label]);
    }
    final families = await db
        .collection('families')
        .where('parentUids', arrayContains: uid)
        .get();
    for (final family in families.docs) {
      final base = family.reference.collection('children');
      final scoped = user.tagId.isEmpty ? base : base.where('tagIds', arrayContains: user.tagId);
      for (final kid in (await scoped.get()).docs) {
        final name = (kid.data()['name'] ?? 'a child').toString();
        final rules = await kid.reference
            .collection('appRules')
            .where('allowed', isEqualTo: true)
            .get();
        for (final rule in rules.docs) {
          final data = AppRuleData.fromMap(rule.data());
          if (!data.allowed || data.allowedUntil != null) continue;
          items.add('${rule.data()['appName'] ?? rule.id} allowed for $name');
        }
      }
    }
    return items;
  }

  static Future<void> _notify(List<String> items) async {
    const android = AndroidInitializationSettings('@mipmap/ic_launcher');
    await _plugin.initialize(settings: const InitializationSettings(android: android));
    final shown = items.take(5).map((i) => '\u2022 $i').join('\n');
    final more = items.length > 5 ? '\n\u2022 and ${items.length - 5} more' : '';
    final body = 'Still on with no end time:\n$shown$more\nOpen Maryada to turn them off.';
    await _plugin.show(
      id: _notificationId,
      title: '${items.length} exception${items.length == 1 ? '' : 's'} still on',
      body: body,
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          _channelId,
          'Exceptions left on',
          channelDescription: 'Daily reminder about risky settings left on with no end time.',
          importance: Importance.defaultImportance,
          priority: Priority.defaultPriority,
          styleInformation: BigTextStyleInformation(body),
        ),
      ),
    );
  }
}

enum ReminderAction { clear, startClock, wait, notify }

/// Nothing on clears the clock; a newly seen exception waits a full day before
/// the first reminder, then one reminder per day while anything stays on.
ReminderAction reminderAction({
  required DateTime now,
  required bool hasItems,
  DateTime? firstSeen,
  DateTime? lastNotified,
}) {
  if (!hasItems) return ReminderAction.clear;
  if (firstSeen == null) return ReminderAction.startClock;
  if (now.difference(firstSeen) < RelaxationReminder.remindEvery) return ReminderAction.wait;
  if (lastNotified != null && now.difference(lastNotified) < RelaxationReminder.remindEvery) {
    return ReminderAction.wait;
  }
  return ReminderAction.notify;
}
