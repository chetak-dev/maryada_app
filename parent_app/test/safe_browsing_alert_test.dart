import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guardnest_parent/services/safe_browsing_alert.dart';
import 'package:guardnest_parent/services/safe_browsing_watch.dart';
import 'package:guardnest_parent/widgets/safe_browsing_banner.dart';

class _Store implements SafeBrowsingAlertStore {
  final records = <String, SafeBrowsingAlertState>{};

  @override
  Future<SafeBrowsingAlertState> load(String uid) async =>
      records[uid] ?? const SafeBrowsingAlertState();

  @override
  Future<void> save(String uid, SafeBrowsingAlertState state) async {
    records[uid] = SafeBrowsingAlertState.fromMap(state.toMap());
  }
}

class _Notifications implements SafeBrowsingAlertNotifications {
  final visible = <String>{};
  final shown = <({String uid, bool remind})>[];
  final cancelled = <String>[];
  bool permitted = true;
  bool fail = false;
  VoidCallback? afterShow;

  @override
  Future<bool> isVisible(String uid) async => visible.contains(uid);

  @override
  Future<bool> show(String uid, {required bool remind}) async {
    if (fail) throw StateError('Notifications unavailable');
    if (!permitted) return false;
    shown.add((uid: uid, remind: remind));
    visible.add(uid);
    afterShow?.call();
    return true;
  }

  @override
  Future<void> cancel(String uid) async {
    visible.remove(uid);
    cancelled.add(uid);
  }
}

void main() {
  final start = DateTime.utc(2026, 9, 21, 10);

  group('persistent Safe Browsing state', () {
    test('only a confirmed boolean ON clears an OFF warning', () {
      const off = SafeBrowsingAlertState(enabled: false);
      for (final value in <Object?>[null, 'true', 'false', 0, 1]) {
        expect(off.observe(value, confirmed: true).enabled, isFalse);
      }
      expect(off.observe(true, confirmed: false).enabled, isFalse);
      expect(off.observe(true, confirmed: true).enabled, isTrue);
    });

    test('cache can seed OFF but cannot replace a known server decision', () {
      const unknown = SafeBrowsingAlertState();
      expect(unknown.observe(false, confirmed: false).enabled, isFalse);
      expect(unknown.observe(true, confirmed: false).enabled, isNull);
      const on = SafeBrowsingAlertState(enabled: true);
      expect(on.observe(false, confirmed: false).enabled, isTrue);
      expect(on.observe(false, confirmed: true).enabled, isFalse);
    });

    test('an older background response cannot undo a newer policy', () {
      const on = SafeBrowsingAlertState(enabled: true, policyRevision: 20);
      expect(on.observe(false, confirmed: true, revision: 10).enabled, isTrue);
      final off = on.observe(false, confirmed: true, revision: 30);
      expect(off.enabled, isFalse);
      expect(off.observe(true, confirmed: true, revision: 20).enabled, isFalse);
      expect(off.observe(true, confirmed: true, revision: 40).enabled, isTrue);
    });

    test('unrelated policy edits do not reset the reminder cadence', () {
      final off = SafeBrowsingAlertState(enabled: false, policyRevision: 10).reminded(start);
      final updated = off.observe(false, confirmed: true, revision: 20);
      expect(updated.lastReminderMs, off.lastReminderMs);
      expect(updated.policyRevision, 20);
      expect(SafeBrowsingAlertState.fromMap(updated.toMap()).policyRevision, 20);
    });

    test('an unresolved warning does not expire', () {
      final off = SafeBrowsingAlertState(enabled: false).reminded(start);
      expect(off.action(start.add(const Duration(days: 30)), visible: true),
          SafeBrowsingAlertAction.remind);
      expect(off.enabled, isFalse);
    });

    test('reminders repeat at fifteen minutes without a flood', () {
      final off = SafeBrowsingAlertState(enabled: false).reminded(start);
      expect(off.action(start.add(const Duration(minutes: 14)), visible: true),
          SafeBrowsingAlertAction.none);
      expect(off.action(start.add(const Duration(minutes: 15)), visible: true),
          SafeBrowsingAlertAction.remind);
    });

    test('an early dismissal is restored silently without resetting cadence', () {
      final off = SafeBrowsingAlertState(enabled: false).reminded(start);
      expect(off.action(start.add(const Duration(minutes: 1)), visible: false),
          SafeBrowsingAlertAction.restoreSilently);
      expect(off.lastReminderMs, start.millisecondsSinceEpoch);
    });

    test('clock rollback cannot silence reminders indefinitely', () {
      final off = SafeBrowsingAlertState(enabled: false).reminded(start);
      expect(off.action(start.subtract(const Duration(hours: 1)), visible: true),
          SafeBrowsingAlertAction.remind);
    });

    test('a new OFF episode notifies immediately', () {
      final state = SafeBrowsingAlertState(enabled: false).reminded(start)
          .observe(true, confirmed: true).observe(false, confirmed: true);
      expect(state.lastReminderMs, isNull);
      expect(state.action(start, visible: false), SafeBrowsingAlertAction.remind);
    });

    test('persistence preserves warning and reminder time across restarts', () {
      final before = SafeBrowsingAlertState(enabled: false).reminded(start);
      final after = SafeBrowsingAlertState.fromMap(before.toMap());
      expect(after.enabled, isFalse);
      expect(after.lastReminderMs, before.lastReminderMs);
      expect(after.action(start, visible: true), SafeBrowsingAlertAction.none);
      expect(SafeBrowsingAlertState.fromMap({'enabled': 'false'}).enabled, isNull);
    });
  });

  group('notification delivery', () {
    late _Store store;
    late _Notifications notifications;
    late SafeBrowsingAlertController controller;
    late DateTime now;
    String? active;

    setUp(() {
      store = _Store();
      notifications = _Notifications();
      now = start;
      active = 'parent';
      controller = SafeBrowsingAlertController(
        store: store,
        notifications: notifications,
        isCurrent: (uid) async => active == uid,
        now: () => now,
      );
    });

    test('OFF posts once; opening or refreshing never cancels it', () async {
      await controller.sync('parent', enabled: false, confirmed: true);
      for (var i = 0; i < 5; i++) {
        await controller.sync('parent');
      }
      expect(notifications.shown, [(uid: 'parent', remind: true)]);
      expect(notifications.cancelled, isEmpty);
      expect(notifications.visible, {'parent'});
    });

    test('reminder replaces the existing warning rather than stacking', () async {
      await controller.sync('parent', enabled: false, confirmed: true);
      now = now.add(const Duration(minutes: 15));
      await controller.sync('parent');
      expect(notifications.shown, hasLength(2));
      expect(notifications.shown.every((entry) => entry.remind), isTrue);
      expect(notifications.visible, {'parent'});
    });

    test('dismissal restores the warning silently until next reminder', () async {
      await controller.sync('parent', enabled: false, confirmed: true);
      notifications.visible.clear();
      now = now.add(const Duration(minutes: 1));
      await controller.sync('parent');
      expect(notifications.shown.last, (uid: 'parent', remind: false));
      expect(store.records['parent']?.lastReminderMs, start.millisecondsSinceEpoch);
      now = start.add(const Duration(minutes: 15));
      await controller.sync('parent');
      expect(notifications.shown.last.remind, isTrue);
    });

    test('unknown and cached ON do not erase a pending warning', () async {
      await controller.sync('parent', enabled: false, confirmed: true);
      await controller.sync('parent');
      await controller.sync('parent', enabled: true, confirmed: false);
      expect(notifications.visible, {'parent'});
      expect(notifications.cancelled, isEmpty);
      expect(store.records['parent']?.enabled, isFalse);
    });

    test('confirmed ON cancels and stops future reminders', () async {
      await controller.sync('parent', enabled: false, confirmed: true);
      await controller.sync('parent', enabled: true, confirmed: true);
      now = now.add(const Duration(days: 1));
      await controller.sync('parent');
      expect(notifications.visible, isEmpty);
      expect(notifications.shown, hasLength(1));
      expect(store.records['parent']?.enabled, isTrue);
    });

    test('notification denial keeps the in-app warning and can recover', () async {
      notifications.permitted = false;
      final state = await controller.sync('parent', enabled: false, confirmed: true);
      expect(state?.enabled, isFalse);
      expect(store.records['parent']?.lastReminderMs, isNull);
      notifications.permitted = true;
      await controller.sync('parent');
      expect(notifications.shown.single.remind, isTrue);
    });

    test('plugin failure never clears the saved OFF state', () async {
      notifications.fail = true;
      final state = await controller.sync('parent', enabled: false, confirmed: true);
      expect(state?.enabled, isFalse);
      expect(store.records['parent']?.enabled, isFalse);
      expect(store.records['parent']?.lastReminderMs, isNull);
    });

    test('signed-out and other-account work cannot post alerts', () async {
      active = null;
      expect(await controller.sync('parent', enabled: false, confirmed: true), isNull);
      active = 'other';
      expect(await controller.sync('parent', enabled: false, confirmed: true), isNull);
      expect(notifications.shown, isEmpty);
      expect(store.records, isEmpty);
    });

    test('switching accounts during delivery cancels only the old tag', () async {
      notifications.visible.add('other');
      notifications.afterShow = () => active = 'other';
      await controller.sync('parent', enabled: false, confirmed: true);
      expect(notifications.cancelled, ['parent']);
      expect(notifications.visible, {'other'});
      expect(store.records['parent']?.lastReminderMs, isNull);
    });

    test('another parent never inherits the previous warning or cadence', () async {
      await controller.sync('parent', enabled: false, confirmed: true);
      active = 'other';
      final state = await controller.sync('other');
      expect(state?.enabled, isNull);
      expect(notifications.shown, hasLength(1));
    });

    test('a concurrent confirmed ON cannot be overwritten by reminder bookkeeping', () async {
      notifications.afterShow = () {
        store.records['parent'] = const SafeBrowsingAlertState(enabled: true, policyRevision: 20);
      };
      final state = await controller.sync('parent', enabled: false, confirmed: true, policyRevision: 10);
      expect(state?.enabled, isTrue);
      expect(notifications.visible, isEmpty);
      expect(store.records['parent']?.policyRevision, 20);
    });
  });

  test('Android notification stays on tap and has no expiry or DND bypass', () {
    final details = SafeBrowsingNotifications.details('parent', remind: true);
    expect(details.ongoing, isTrue);
    expect(details.autoCancel, isFalse);
    expect(details.timeoutAfter, isNull);
    expect(details.channelBypassDnd, isFalse);
    expect(details.fullScreenIntent, isFalse);
    expect(details.onlyAlertOnce, isFalse);
    expect(details.silent, isFalse);
    final quiet = SafeBrowsingNotifications.details('parent', remind: false);
    expect(quiet.silent, isTrue);
    expect(quiet.onlyAlertOnce, isTrue);
    expect(quiet.channelId, details.channelId);
    expect(quiet.tag, details.tag);
    expect(SafeBrowsingNotifications.details('other', remind: true).tag,
        isNot(details.tag));
  });

  for (final brightness in Brightness.values) {
    testWidgets('OFF banner persists across routes and dialogs in ${brightness.name}', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 640);
      final warning = ValueNotifier<bool>(true);
      final navigation = GlobalKey<NavigatorState>();
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        warning.dispose();
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      await tester.pumpWidget(MaterialApp(
        navigatorKey: navigation,
        theme: ThemeData(brightness: brightness),
        builder: (context, child) => SafeBrowsingWarningHost(warning: warning, child: child!),
        home: const Scaffold(body: Text('Home')),
      ));
      expect(find.byType(SafeBrowsingOffBanner), findsOneWidget);
      navigation.currentState!.push(MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('Child details')),
      ));
      await tester.pumpAndSettle();
      expect(find.byType(SafeBrowsingOffBanner), findsOneWidget);
      showDialog<void>(context: tester.element(find.text('Child details')),
        builder: (_) => const AlertDialog(title: Text('Another dialog')));
      await tester.pumpAndSettle();
      expect(find.byType(SafeBrowsingOffBanner), findsOneWidget);
      expect(tester.getRect(find.byType(SafeBrowsingOffBanner)).bottom,
          lessThanOrEqualTo(tester.getRect(find.byType(Navigator)).top));
      navigation.currentState!.pop();
      await tester.pumpAndSettle();
      warning.value = false;
      await tester.pump();
      expect(find.byType(SafeBrowsingOffBanner), findsNothing);
      expect(find.text('Child details'), findsOneWidget);
      warning.value = true;
      await tester.pump();
      expect(find.byType(SafeBrowsingOffBanner), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}