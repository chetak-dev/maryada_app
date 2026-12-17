import 'dart:async';
import 'dart:ui';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:workmanager/workmanager.dart';

import '../firebase_options.dart';
import '../models/app_user.dart';
import 'relaxation_reminder.dart';
import 'safe_browsing_watch.dart';
import 'urgent_alerts.dart';
import 'weekly_report_reminder.dart';

/// Notifies site admins, and the parents of that child's family, when Maryada
/// appears to have been uninstalled from a child device: its device admin was
/// switched off (required before uninstalling) and the device then went quiet.
///
/// This runs as a periodic background task rather than a push message: sending
/// FCM needs a server (Cloud Functions), which the project's billing plan
/// doesn't include. The trade-off is latency — Android decides when to run the
/// task, and never more often than every 15 minutes.
class RemovalWatch {
  RemovalWatch._();

  static const _task = 'maryada-removal-watch';
  static const _channelId = 'maryada_removal';
  static const _seenKey = 'removalNotifiedV2';
  static final _prefs = SharedPreferencesAsync();

  static final _plugin = FlutterLocalNotificationsPlugin();
  static DateTime? _lastForegroundCheck;

  /// Also checks on start, on resume and every 5 minutes while the app is open.
  static void watchForeground() {
    WidgetsBinding.instance.addObserver(_ResumeCheck());
    Timer.periodic(const Duration(minutes: 5), (_) {
      if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        unawaited(_checkFromForeground());
      }
    });
    unawaited(_checkFromForeground());
  }

  static Future<void> _checkFromForeground() async {
    final now = DateTime.now();
    final last = _lastForegroundCheck;
    if (last != null && now.difference(last) < const Duration(minutes: 1)) return;
    _lastForegroundCheck = now;
    try {
      await check();
    } catch (_) {
      // The background task retries.
    }
  }

  /// Registers the periodic check. Safe to call on every launch.
  static Future<void> start() async {
    try {
      await Workmanager().initialize(_callback);
      await Workmanager().registerPeriodicTask(
        _task,
        _task,
        frequency: const Duration(minutes: 15),
        constraints: Constraints(networkType: NetworkType.connected),
        existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
      );
    } catch (_) {
      // Background work is best-effort; never block startup over it.
    }
  }

  static Future<void> _ensurePlugin() async {
    const android = AndroidInitializationSettings('@mipmap/ic_launcher');
    await _plugin.initialize(
      settings: const InitializationSettings(android: android),
    );
  }

  /// Site admins see every family; other admins only their own family's
  /// profiles within their group. Returns true when the check ran.
  static Future<bool> check() async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return true;
    final db = FirebaseFirestore.instance;

    final me = (await db.collection('users').doc(uid).get()).data();
    if (me == null) return true;
    final user = AppUser.fromMap(uid, me);
    if (!user.hasAccess || user.suspended) return true;

    final kids = <QueryDocumentSnapshot<Map<String, dynamic>>>[];
    if (user.isSiteAdmin) {
      kids.addAll((await db.collectionGroup('children').get()).docs);
    } else {
      final families = await db
          .collection('families')
          .where('parentUids', arrayContains: uid)
          .get();
      for (final family in families.docs) {
        // Scoped: don't alert a parent about a profile their grant excluded.
        final base = family.reference.collection('children');
        final scoped = user.tagId.isEmpty
            ? base
            : base.where('tagIds', arrayContains: user.tagId);
        kids.addAll((await scoped.get()).docs);
      }
    }

    final notified = (await _prefs.getStringList(_seenKey))?.toSet() ?? <String>{};
    final result = removalAlerts(
      [for (final kid in kids) (path: kid.reference.path, data: kid.data())],
      notified,
      now: DateTime.now(),
    );
    if (result.alerts.isNotEmpty) {
      if (!kIsWeb) await _ensurePlugin();
      for (final alert in result.alerts) {
        if (kIsWeb) {
          await UrgentAlerts.instance.showRemoval(_title, _body(alert));
        } else {
          await _notify(alert);
        }
      }
    }
    await _prefs.setStringList(_seenKey, result.notified.toList());
    return true;
  }

  static String _when(DateTime? at) {
    if (at == null) return '';
    const months = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
    ];
    final local = at.toLocal();
    final h = local.hour % 12 == 0 ? 12 : local.hour % 12;
    final m = local.minute.toString().padLeft(2, '0');
    final ampm = local.hour < 12 ? 'am' : 'pm';
    return '${local.day} ${months[local.month - 1]} ${local.year}, $h:$m $ampm';
  }

  static const _title = '⚠ Maryada uninstalled';

  static String _body(RemovalAlert alert) {
    final when = _when(alert.at);
    final device = alert.device.isEmpty
        ? '${alert.name}’s device'
        : '${alert.name}’s ${alert.device}';
    return 'Maryada appears to have been uninstalled from $device. '
        '${when.isEmpty ? 'Its protection was switched off' : 'Its protection was switched off on $when'} '
        'and the phone has stopped reporting. Check the phone now.';
  }

  static Future<void> _notify(RemovalAlert alert) async {
    const details = NotificationDetails(
      android: AndroidNotificationDetails(
        _channelId,
        'Protection removed',
        channelDescription:
            'Warns you when Maryada is uninstalled from a child device.',
        importance: Importance.max,
        priority: Priority.high,
        category: AndroidNotificationCategory.alarm,
        styleInformation: BigTextStyleInformation(''),
      ),
    );
    await _plugin.show(
      id: alert.key.hashCode & 0x7fffffff,
      title: _title,
      body: _body(alert),
      notificationDetails: details,
    );
  }
}

typedef RemovalAlert = ({String key, String name, String device, DateTime? at});

/// Older removals are only marked seen, so an update can't replay them.
const removalAlertWindow = Duration(days: 3);

/// Child builds from here report every 5 minutes once removable.
const fastRemovalHeartbeatBuild = 63;

/// Devices that appear uninstalled and haven't been notified, plus the updated
/// notified set. An uninstalled app can't report itself, so "uninstalled" is
/// its admin switched off followed by silence. Keys are per device.
({List<RemovalAlert> alerts, Set<String> notified}) removalAlerts(
  Iterable<({String path, Map<String, dynamic> data})> kids,
  Set<String> notified, {
  required DateTime now,
}) {
  final seen = {...notified};
  final alerts = <RemovalAlert>[];
  for (final kid in kids) {
    final data = kid.data;
    if (data['paired'] != true) continue;
    final name = (data['name'] ?? 'A child').toString();
    final states = <String, ({bool active, DateTime? at, DateTime? seenAt, int build, String device})>{};
    final devices = data['devices'];
    if (devices is Map) {
      for (final entry in devices.entries) {
        final d = entry.value;
        if (d is! Map || d['adminActive'] is! bool) continue;
        states['${kid.path}#${entry.key}'] = (
          active: d['adminActive'] as bool,
          at: (d['adminChangedAt'] as Timestamp?)?.toDate(),
          seenAt: (d['lastSeenAt'] as Timestamp?)?.toDate(),
          build: (d['appVersionCode'] as num?)?.toInt() ?? 0,
          device: (d['displayName'] ?? d['deviceModel'] ?? '').toString(),
        );
      }
    }
    if (states.isEmpty && data['adminActive'] is bool) {
      states[kid.path] = (
        active: data['adminActive'] as bool,
        at: (data['adminChangedAt'] as Timestamp?)?.toDate(),
        seenAt: (data['lastSeenAt'] as Timestamp?)?.toDate(),
        build: (data['appVersionCode'] as num?)?.toInt() ?? 0,
        device: '',
      );
    }
    for (final entry in states.entries) {
      final key = entry.key;
      final state = entry.value;
      if (state.active) {
        seen.remove(key);
        continue;
      }
      if (seen.contains(key)) continue;
      final at = state.at;
      if (at != null && now.difference(at) > removalAlertWindow) {
        seen.add(key);
        continue;
      }
      final quiet = state.build >= fastRemovalHeartbeatBuild
          ? const Duration(minutes: 20)
          : const Duration(hours: 1);
      final last = [state.seenAt, at].whereType<DateTime>().fold<DateTime?>(
          null, (a, b) => a == null || b.isAfter(a) ? b : a);
      if (last != null && now.difference(last) < quiet) continue;
      seen.add(key);
      alerts.add((key: key, name: name, device: state.device, at: at));
    }
  }
  return (alerts: alerts, notified: seen);
}

class _ResumeCheck with WidgetsBindingObserver {
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(RemovalWatch._checkFromForeground());
    }
  }
}

/// Background entry point. Must be a top-level function.
@pragma('vm:entry-point')
void _callback() {
  Workmanager().executeTask((task, input) async {
    try {
      DartPluginRegistrant.ensureInitialized();
      if (Firebase.apps.isEmpty) {
        await Firebase.initializeApp(
          options: DefaultFirebaseOptions.currentPlatform,
        );
      }
      try {
        await SafeBrowsingWatch.checkInBackground();
      } catch (_) {
        // One failed check must not suppress the existing removal alerts.
      }
      try {
        await RelaxationReminder.check();
      } catch (_) {
        // Same: a failed reminder must not block removal alerts.
      }
      try {
        await UrgentAlerts.checkInBackground();
      } catch (_) {
        // Same.
      }
      try {
        await WeeklyReportReminder.check();
      } catch (_) {
        // Same.
      }
      return await RemovalWatch.check();
    } catch (_) {
      // A failed run must not disable the schedule.
      return true;
    }
  });
}
