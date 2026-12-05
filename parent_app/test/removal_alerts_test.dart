import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guardnest_parent/services/removal_watch.dart';

void main() {
  final now = DateTime.utc(2026, 12, 5, 12);
  Timestamp ago(Duration d) => Timestamp.fromDate(now.subtract(d));

  ({String path, Map<String, dynamic> data}) kid(
    String id,
    Map<String, dynamic> devices, {
    bool paired = true,
  }) =>
      (
        path: 'families/f/children/$id',
        data: {'paired': paired, 'name': 'Riya', 'devices': devices},
      );

  Map<String, dynamic> device({
    required bool admin,
    required Duration changed,
    Duration? seen,
    int build = 63,
  }) =>
      {
        'adminActive': admin,
        'adminChangedAt': ago(changed),
        if (seen != null) 'lastSeenAt': ago(seen),
        'appVersionCode': build,
        'deviceModel': 'Redmi',
      };

  test('protection switched off but still reporting is not an uninstall', () {
    final result = removalAlerts([
      kid('c1', {
        'phone': device(admin: false, changed: const Duration(hours: 2), seen: const Duration(minutes: 4)),
      }),
    ], {}, now: now);
    expect(result.alerts, isEmpty);
    expect(result.notified, isEmpty);
  });

  test('protection off and silent for 20 minutes alerts once', () {
    final kids = [
      kid('c1', {
        'phone': device(admin: false, changed: const Duration(minutes: 25), seen: const Duration(minutes: 25)),
      }),
    ];
    final first = removalAlerts(kids, {}, now: now);
    expect(first.alerts.single.name, 'Riya');
    expect(first.alerts.single.device, 'Redmi');
    expect(removalAlerts(kids, first.notified, now: now).alerts, isEmpty);
  });

  test('a recent switch-off waits for the silence window', () {
    final result = removalAlerts([
      kid('c1', {'phone': device(admin: false, changed: const Duration(minutes: 5))}),
    ], {}, now: now);
    expect(result.alerts, isEmpty);
  });

  test('older child builds need an hour of silence', () {
    Map<String, dynamic> old(Duration quiet) =>
        device(admin: false, changed: quiet, seen: quiet, build: 62);
    expect(removalAlerts([kid('c1', {'phone': old(const Duration(minutes: 40))})], {}, now: now).alerts,
        isEmpty);
    expect(removalAlerts([kid('c1', {'phone': old(const Duration(minutes: 70))})], {}, now: now).alerts,
        hasLength(1));
  });

  test('a silent phone with protection on never alerts', () {
    final result = removalAlerts([
      kid('c1', {'phone': device(admin: true, changed: const Duration(days: 1), seen: const Duration(days: 1))}),
    ], {}, now: now);
    expect(result.alerts, isEmpty);
  });

  test('each device of a child alerts separately', () {
    final quiet = device(admin: false, changed: const Duration(hours: 1), seen: const Duration(hours: 1));
    final result = removalAlerts([kid('c1', {'phone': quiet, 'tablet': quiet})], {}, now: now);
    expect(result.alerts, hasLength(2));
  });

  test('restoring protection allows a later uninstall to alert again', () {
    final off = kid('c1', {
      'phone': device(admin: false, changed: const Duration(hours: 1), seen: const Duration(hours: 1)),
    });
    final on = kid('c1', {
      'phone': device(admin: true, changed: Duration.zero, seen: Duration.zero),
    });
    final first = removalAlerts([off], {}, now: now);
    final restored = removalAlerts([on], first.notified, now: now);
    expect(restored.notified, isEmpty);
    expect(removalAlerts([off], restored.notified, now: now).alerts, hasLength(1));
  });

  test('old removals are marked seen without alerting', () {
    final result = removalAlerts([
      kid('c1', {'phone': device(admin: false, changed: const Duration(days: 30), seen: const Duration(days: 30))}),
    ], {}, now: now);
    expect(result.alerts, isEmpty);
    expect(result.notified, hasLength(1));
  });

  test('unpaired profiles never alert', () {
    final quiet = device(admin: false, changed: const Duration(hours: 2), seen: const Duration(hours: 2));
    expect(removalAlerts([kid('c1', {'phone': quiet}, paired: false)], {}, now: now).alerts, isEmpty);
  });

  test('older child builds without a device map use the profile fields', () {
    final result = removalAlerts([
      (
        path: 'families/f/children/c1',
        data: <String, dynamic>{
          'paired': true,
          'name': 'Arjun',
          'adminActive': false,
          'adminChangedAt': ago(const Duration(hours: 2)),
          'lastSeenAt': ago(const Duration(hours: 2)),
        },
      ),
    ], {}, now: now);
    expect(result.alerts.single.name, 'Arjun');
  });

  test('profiles in different families never share a key', () {
    final quiet = device(admin: false, changed: const Duration(hours: 1), seen: const Duration(hours: 1));
    final a = (path: 'families/a/children/c1', data: <String, dynamic>{'paired': true, 'devices': {'phone': quiet}});
    final b = (path: 'families/b/children/c1', data: <String, dynamic>{'paired': true, 'devices': {'phone': quiet}});
    expect(removalAlerts([a, b], {}, now: now).alerts, hasLength(2));
  });
}
