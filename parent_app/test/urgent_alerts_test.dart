import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guardnest_parent/models/device.dart';
import 'package:guardnest_parent/services/urgent_alerts.dart';

void main() {
  Map<String, dynamic> alert(String type, String category, String child, String detail, DateTime at) => {
        'type': type,
        'category': category,
        'childId': child,
        'detail': detail,
        'at': Timestamp.fromDate(at),
      };

  test('only adult and gambling website blocks are urgent', () {
    final at = DateTime(2026, 12, 15, 10);
    expect(isUrgentAlert(alert('blockedWebsite', 'adult', 'c', '', at)), isTrue);
    expect(isUrgentAlert(alert('blockedWebsite', 'Gambling', 'c', '', at)), isTrue);
    expect(isUrgentAlert(alert('blockedWebsite', 'social', 'c', '', at)), isFalse);
    expect(isUrgentAlert(alert('unsafeMessage', 'adult', 'c', '', at)), isFalse);
  });

  test('groups per child and category, drops unknown children', () {
    final t = DateTime(2026, 12, 15, 10);
    final groups = groupUrgent([
      alert('blockedWebsite', 'adult', 'a', 'Blocked x.com', t),
      alert('blockedWebsite', 'adult', 'a', 'Blocked y.com', t.add(const Duration(minutes: 1))),
      alert('blockedWebsite', 'adult', 'a', 'Blocked x.com', t),
      alert('blockedWebsite', 'gambling', 'b', 'Blocked bet.com', t),
      alert('blockedWebsite', 'adult', 'ghost', 'Blocked z.com', t),
    ], {'a': 'Asha', 'b': 'Ravi'});
    expect(groups, hasLength(2));
    expect(groups.first.name, 'Asha');
    expect(groups.first.sites, ['x.com', 'y.com']);
    expect(urgentTitle(groups.last), 'Ravi tried to open a gambling site');
    expect(urgentBody(groups.first), 'Blocked: x.com, y.com');
  });

  test('light protection does not count App blocking as missing', () {
    final device = Device.fromDoc('d', {
      'activeProtectionMode': 'light',
      'familyDns': true,
      'protections': {'accessibility': false, 'monitoring': false, 'usageAccess': true},
      'lastSeenAt': Timestamp.now(),
    });
    expect(device.allProtectionsOk, isTrue);
    expect(device.statusLabel, 'Light protection');
  });

  test('light protection without Safe DNS needs attention', () {
    final device = Device.fromDoc('d', {
      'activeProtectionMode': 'light',
      'familyDns': false,
      'protections': {'usageAccess': true},
      'lastSeenAt': Timestamp.now(),
    });
    expect(device.allProtectionsOk, isFalse);
    expect(device.missingProtectionLabels, contains('Safe DNS (Private DNS)'));
  });
}
