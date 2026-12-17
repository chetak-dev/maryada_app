import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/app_user.dart';

/// Categories worth interrupting a parent for; everything else waits in the feed.
const urgentCategories = {'adult', 'gambling'};

bool isUrgentAlert(Map<String, dynamic> m) =>
    m['type'] == 'blockedWebsite' &&
    urgentCategories.contains('${m['category'] ?? ''}'.toLowerCase());

/// One notification per child: who, what kind of site, which sites.
typedef UrgentGroup = ({String childId, String name, String category, List<String> sites, DateTime latest});

/// Groups new urgent alerts per child and category, newest first.
List<UrgentGroup> groupUrgent(
  Iterable<Map<String, dynamic>> alerts,
  Map<String, String> names,
) {
  final groups = <String, UrgentGroup>{};
  for (final m in alerts) {
    if (!isUrgentAlert(m)) continue;
    final childId = '${m['childId'] ?? ''}';
    final name = names[childId];
    if (name == null) continue;
    final at = (m['at'] as Timestamp?)?.toDate() ?? DateTime.now();
    final category = '${m['category']}'.toLowerCase();
    final site = '${m['detail'] ?? ''}'.replaceFirst(RegExp(r'^Blocked\s+', caseSensitive: false), '').trim();
    final key = '$childId|$category';
    final g = groups[key];
    final sites = [...?g?.sites];
    if (site.isNotEmpty && !sites.contains(site)) sites.add(site);
    groups[key] = (
      childId: childId,
      name: name,
      category: category,
      sites: sites,
      latest: g == null || at.isAfter(g.latest) ? at : g.latest,
    );
  }
  return groups.values.toList()..sort((a, b) => b.latest.compareTo(a.latest));
}

String urgentTitle(UrgentGroup g) =>
    '${g.name} tried to open ${g.category == 'gambling' ? 'a gambling' : 'an adult'} site';

String urgentBody(UrgentGroup g) {
  if (g.sites.isEmpty) return 'Maryada blocked it.';
  final shown = g.sites.take(3).join(', ');
  final more = g.sites.length > 3 ? ' and ${g.sites.length - 3} more' : '';
  return 'Blocked: $shown$more';
}

/// Adult/gambling-site and uninstall alerts as notifications. Android shows a
/// system notification (instantly while open, within ~15 min in background);
/// the web app shows an in-app banner while open. Both badge the Alerts tab.
class UrgentAlerts {
  UrgentAlerts._();
  static final instance = UrgentAlerts._();

  static final messengerKey = GlobalKey<ScaffoldMessengerState>();
  static const _channelId = 'maryada_urgent_sites';
  static final _prefs = SharedPreferencesAsync();
  static final _plugin = FlutterLocalNotificationsPlugin();
  static bool _pluginReady = false;

  /// Unread urgent alerts, shown as a badge on the Alerts tab.
  final unread = ValueNotifier<int>(0);

  /// Bumped when a banner's "View" asks the shell to open Alerts.
  final openAlerts = ValueNotifier<int>(0);

  final _subs = <StreamSubscription<Object?>>[];
  String? _uid;

  static bool get _android => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static String _notifiedKey(String uid) => 'urgentNotifiedAt.$uid';
  static String _unreadKey(String uid) => 'urgentUnread.$uid';

  /// Listens while the app is open. Safe to call again for the same account.
  Future<void> start(String uid) async {
    if (_uid == uid) return;
    stop();
    _uid = uid;
    unread.value = await _prefs.getInt(_unreadKey(uid)) ?? 0;
    try {
      final scope = await _scope(uid);
      if (scope == null || _uid != uid) return;
      final since = await _since(uid);
      for (final family in scope.families) {
        final names = <String, String>{};
        _subs.add(family.children.snapshots().listen((snap) {
          names
            ..clear()
            ..addAll({for (final d in snap.docs) d.id: '${d.data()['name'] ?? 'Your child'}'});
        }, onError: (_) {}));
        _subs.add(family.ref
            .collection('alerts')
            .where('at', isGreaterThan: Timestamp.fromDate(since))
            .orderBy('at', descending: true)
            .limit(50)
            .snapshots()
            .listen((snap) async {
          final added = [
            for (final c in snap.docChanges)
              if (c.type == DocumentChangeType.added) c.doc.data() ?? const <String, dynamic>{},
          ];
          if (names.isEmpty) {
            // The roster listener usually lands first; read it once if not.
            final kids = await family.children.get();
            names.addAll({for (final d in kids.docs) d.id: '${d.data()['name'] ?? 'Your child'}'});
          }
          await _deliver(uid, added, names);
        }, onError: (_) {}));
      }
    } catch (_) {
      // Notifications are best-effort; the feed still shows everything.
    }
  }

  void stop() {
    for (final s in _subs) {
      s.cancel();
    }
    _subs.clear();
    _uid = null;
  }

  /// The parent opened Alerts.
  Future<void> markViewed() async {
    unread.value = 0;
    final uid = _uid ?? FirebaseAuth.instance.currentUser?.uid;
    if (uid != null) await _prefs.setInt(_unreadKey(uid), 0);
    messengerKey.currentState?.hideCurrentMaterialBanner();
  }

  /// An uninstall alert found by the removal check (web shows it in-app).
  Future<void> showRemoval(String title, String body) async {
    await _bumpUnread(1);
    _banner(title, body, danger: true);
  }

  Future<void> _deliver(String uid, List<Map<String, dynamic>> alerts, Map<String, String> names) async {
    final notifiedMs = await _prefs.getInt(_notifiedKey(uid)) ?? 0;
    final fresh = alerts.where((m) {
      final at = (m['at'] as Timestamp?)?.toDate();
      return at != null && at.millisecondsSinceEpoch > notifiedMs;
    }).toList();
    final groups = groupUrgent(fresh, names);
    if (groups.isEmpty) return;
    final newest = groups.map((g) => g.latest.millisecondsSinceEpoch).reduce((a, b) => a > b ? a : b);
    await _prefs.setInt(_notifiedKey(uid), newest);
    await _bumpUnread(groups.length);
    for (final g in groups) {
      if (_android) {
        await _notify(g);
      } else {
        _banner(urgentTitle(g), urgentBody(g));
      }
    }
  }

  Future<void> _bumpUnread(int by) async {
    final uid = _uid ?? FirebaseAuth.instance.currentUser?.uid;
    // The background isolate starts at 0, so build on what was persisted.
    final stored = uid == null ? 0 : await _prefs.getInt(_unreadKey(uid)) ?? 0;
    unread.value = (unread.value > stored ? unread.value : stored) + by;
    if (uid != null) await _prefs.setInt(_unreadKey(uid), unread.value);
  }

  void _banner(String title, String body, {bool danger = false}) {
    final messenger = messengerKey.currentState;
    if (messenger == null) return;
    messenger
      ..hideCurrentMaterialBanner()
      ..showMaterialBanner(MaterialBanner(
        leading: Icon(danger ? Icons.gpp_bad_rounded : Icons.public_off_rounded, color: Colors.red),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
            Text(body),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => messenger.hideCurrentMaterialBanner(),
            child: const Text('Dismiss'),
          ),
          TextButton(
            onPressed: () {
              messenger.hideCurrentMaterialBanner();
              openAlerts.value++;
            },
            child: const Text('View'),
          ),
        ],
      ));
  }

  static Future<void> _ensurePlugin() async {
    if (_pluginReady) return;
    await _plugin.initialize(
      settings: const InitializationSettings(
        android: AndroidInitializationSettings('@mipmap/ic_launcher'),
      ),
    );
    _pluginReady = true;
  }

  static Future<void> _notify(UrgentGroup g) async {
    await _ensurePlugin();
    await _plugin.show(
      id: '${g.childId}|${g.category}'.hashCode & 0x7fffffff,
      title: urgentTitle(g),
      body: urgentBody(g),
      notificationDetails: const NotificationDetails(
        android: AndroidNotificationDetails(
          _channelId,
          'Adult & gambling sites',
          channelDescription: 'When a child tries to open an adult or gambling site.',
          importance: Importance.high,
          priority: Priority.high,
          styleInformation: BigTextStyleInformation(''),
        ),
      ),
    );
  }

  /// First run starts from now (no backlog); later runs look back at most a day.
  static Future<DateTime> _since(String uid) async {
    final floor = DateTime.now().subtract(const Duration(days: 1));
    final ms = await _prefs.getInt(_notifiedKey(uid));
    if (ms == null) {
      await _prefs.setInt(_notifiedKey(uid), DateTime.now().millisecondsSinceEpoch);
      return DateTime.now();
    }
    final last = DateTime.fromMillisecondsSinceEpoch(ms);
    return last.isAfter(floor) ? last : floor;
  }

  /// The families this account guards and, for a scoped parent, only their section's children.
  static Future<({List<({DocumentReference<Map<String, dynamic>> ref, Query<Map<String, dynamic>> children})> families})?>
      _scope(String uid) async {
    final db = FirebaseFirestore.instance;
    final me = (await db.collection('users').doc(uid).get()).data();
    if (me == null) return null;
    final user = AppUser.fromMap(uid, me);
    if (!user.hasAccess || user.suspended) return null;
    final families = await db.collection('families').where('parentUids', arrayContains: uid).get();
    return (
      families: [
        for (final f in families.docs)
          (
            ref: f.reference,
            children: user.tagId.isEmpty
                ? f.reference.collection('children')
                : f.reference.collection('children').where('tagIds', arrayContains: user.tagId),
          ),
      ],
    );
  }

  /// Background (Android WorkManager): one read of what arrived since the last run.
  static Future<void> checkInBackground() async {
    if (!_android) return;
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;
    final scope = await _scope(uid);
    if (scope == null) return;
    final since = await _since(uid);
    for (final family in scope.families) {
      final alerts = await family.ref
          .collection('alerts')
          .where('at', isGreaterThan: Timestamp.fromDate(since))
          .orderBy('at', descending: true)
          .limit(50)
          .get();
      final urgent = [for (final d in alerts.docs) if (isUrgentAlert(d.data())) d.data()];
      if (urgent.isEmpty) continue;
      final kids = await family.children.get();
      final names = {for (final d in kids.docs) d.id: '${d.data()['name'] ?? 'Your child'}'};
      await instance._deliver(uid, urgent, names);
    }
  }
}
