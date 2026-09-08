import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guardnest_parent/data/alert_policy_repository.dart';
import 'package:guardnest_parent/models/activity.dart';
import 'package:guardnest_parent/models/child.dart';

Child _child({
  String id = 'c1',
  bool paired = true,
  DateTime? lastSeenAt,
}) =>
    Child(
      id: id,
      name: 'Kid',
      deviceModel: 'RMX3286',
      avatarColor: Colors.blue,
      status: ChildStatus.online,
      paired: paired,
      lastSeenAt: lastSeenAt,
    );

void main() {
  final now = DateTime(2026, 9, 6, 12);

  group('integrity alert ids', () {
    // The child agent writes these strings from Kotlin; a typo on either side
    // would land the alert in the feed as an unnamed "Alert" and be filtered
    // out as unknown. Nothing else checks the two spellings agree.
    test('every id the child agent writes is understood', () {
      expect(alertTypeFromId('appInstalled'), AlertType.appInstalled);
      expect(alertTypeFromId('vpnActive'), AlertType.vpnActive);
      expect(alertTypeFromId('deviceSilent'), AlertType.deviceSilent);
    });

    test('integrity alerts are grouped apart from content alerts', () {
      expect(AlertType.appInstalled.isSecurity, isTrue);
      expect(AlertType.vpnActive.isSecurity, isTrue);
      expect(AlertType.deviceSilent.isSecurity, isTrue);
      expect(AlertType.tamper.isSecurity, isTrue);
      expect(AlertType.blockedWebsite.isSecurity, isFalse);
      expect(AlertType.unsafeMessage.isSecurity, isFalse);
    });

    test('nothing was blocked, so no integrity alert claims it was', () {
      expect(AlertType.appInstalled.wasBlocked, isFalse);
      expect(AlertType.vpnActive.wasBlocked, isFalse);
      expect(AlertType.deviceSilent.wasBlocked, isFalse);
    });
  });

  group('silent devices', () {
    test('a phone that reported recently is not called out', () {
      final kids = [_child(lastSeenAt: now.subtract(const Duration(hours: 2)))];
      expect(silentDeviceAlerts(kids, now: now), isEmpty);
    });

    test('a phone off overnight is not called out', () {
      final kids = [_child(lastSeenAt: now.subtract(const Duration(hours: 14)))];
      expect(silentDeviceAlerts(kids, now: now), isEmpty);
    });

    test('a phone silent for days raises one alert', () {
      final kids = [_child(lastSeenAt: now.subtract(const Duration(days: 3)))];
      final alerts = silentDeviceAlerts(kids, now: now);
      expect(alerts, hasLength(1));
      expect(alerts.single.type, AlertType.deviceSilent);
      expect(alerts.single.childId, 'c1');
    });

    test('a profile that never reported is called out too', () {
      final alerts = silentDeviceAlerts([_child()], now: now);
      expect(alerts, hasLength(1));
      expect(alerts.single.timeAgo, 'never');
    });

    // An unpaired profile has no device to be silent with; alerting on it would
    // put a permanent, unfixable warning on every profile awaiting setup.
    test('an unpaired profile is never called out', () {
      final kids = [_child(paired: false)];
      expect(silentDeviceAlerts(kids, now: now), isEmpty);
    });

    test('each silent profile gets its own alert', () {
      final stale = now.subtract(const Duration(days: 2));
      final kids = [
        _child(id: 'a', lastSeenAt: stale),
        _child(id: 'b', lastSeenAt: now),
        _child(id: 'c', lastSeenAt: stale),
      ];
      expect(
        silentDeviceAlerts(kids, now: now).map((a) => a.childId),
        ['a', 'c'],
      );
    });
  });
  group('alert policy', () {
    test('nothing is muted by default', () {
      const p = AlertPolicy();
      expect(p.allows(AlertType.unsafeMessage, 'social'), isTrue);
      expect(p.allows(AlertType.blockedWebsite, ''), isTrue);
    });

    // Stored as what is muted, not what is on, so a type added in a later
    // release is heard by default instead of silently suppressed.
    test('an unknown key in the stored policy mutes nothing else', () {
      final p = AlertPolicy.fromMap({
        'mutedTypes': ['somethingRemoved'],
      });
      expect(p.allows(AlertType.blockedWebsite, ''), isTrue);
      expect(p.allows(AlertType.unsafeMessage, ''), isTrue);
    });

    test('a muted type is silenced whatever its category', () {
      final p = AlertPolicy.fromMap({
        'mutedTypes': ['unsafeMessage'],
      });
      expect(p.allows(AlertType.unsafeMessage, ''), isFalse);
      expect(p.allows(AlertType.unsafeMessage, 'adult'), isFalse);
      expect(p.allows(AlertType.blockedWebsite, ''), isTrue);
    });

    // The case this was built for: a category worth blocking but not worth
    // reading about. Blocking is untouched; only the telling stops.
    test('a muted category is silenced whatever the type', () {
      final p = AlertPolicy.fromMap({
        'mutedCategories': ['social'],
      });
      expect(p.allows(AlertType.blockedWebsite, 'social'), isFalse);
      expect(p.allows(AlertType.unsafeSearch, 'social'), isFalse);
      expect(p.allows(AlertType.blockedWebsite, 'adult'), isTrue);
      expect(p.allows(AlertType.blockedWebsite, ''), isTrue);
    });

    test('category matching ignores case', () {
      final p = AlertPolicy.fromMap({
        'mutedCategories': ['Social'],
      });
      expect(p.allows(AlertType.blockedWebsite, 'SOCIAL'), isFalse);
    });

    test('the ids written back are the ones the agent reads', () {
      final p = AlertPolicy(mutedTypes: {AlertType.deviceSilent.id});
      expect(p.toMap()['mutedTypes'], ['deviceSilent']);
    });
  });
}
