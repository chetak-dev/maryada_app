import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guardnest_parent/data/site_policy_repository.dart';
import 'package:guardnest_parent/models/activity.dart';
import 'package:guardnest_parent/models/child.dart';
import 'package:guardnest_parent/models/device.dart';
import 'package:guardnest_parent/screens/dashboard/dashboard_screen.dart';
import 'package:guardnest_parent/theme/tokens.dart';
import 'package:guardnest_parent/widgets/device_update_card.dart';
import 'package:guardnest_parent/widgets/safe_browsing_banner.dart';

Child _child({
  String id = 'child',
  bool paired = true,
  List<Device> devices = const [],
}) => Child(
  id: id,
  name: 'Riya',
  deviceModel: 'Phone',
  avatarColor: Colors.indigo,
  status: ChildStatus.online,
  paired: paired,
  devices: devices,
);

Device _updateDevice({
  int installed = 60,
  int available = 61,
  String label = 'v1.0.0(61)',
  String state = 'actionRequired',
}) => Device(
  id: 'phone',
  deviceModel: 'Android phone',
  displayName: 'Riya\u2019s phone',
  permissionsOk: true,
  appVersionCode: installed,
  updateAvailableVersionCode: available,
  updateAvailableLabel: label,
  updateState: state,
);

Widget _host(Widget child, Brightness brightness) => MaterialApp(
  theme: ThemeData(brightness: brightness, useMaterial3: true),
  home: Scaffold(body: SingleChildScrollView(child: child)),
);

void _narrowView(WidgetTester tester) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(320, 640);
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

void main() {
  group('protection alert ids', () {
    for (final entry in {
      'safeBrowsingDisabled': AlertType.safeBrowsingDisabled,
      'updatePending': AlertType.updatePending,
    }.entries) {
      test('${entry.key} round-trips as a security alert', () {
        expect(entry.value.id, entry.key);
        expect(alertTypeFromId(entry.key), entry.value);
        expect(alertTypeFromId(entry.value.id), entry.value);
        expect(entry.value.isSecurity, isTrue);
        expect(entry.value.wasBlocked, isFalse);
      });
    }
  });

  group('current protection alerts', () {
    test('disabled policy gives each paired child a red current warning', () {
      final alerts = currentProtectionAlerts([
        _child(id: 'first'),
        _child(id: 'unpaired', paired: false),
        _child(id: 'second'),
      ], safeBrowsingEnabled: false);

      expect(alerts.map((a) => a.childId), ['first', 'second']);
      for (final alert in alerts) {
        expect(alert.type, AlertType.safeBrowsingDisabled);
        expect(alert.type.color, AppColors.danger);
        expect(alert.timeAgo, 'currently off');
        expect(alert.detail, contains('not protected by Safe Browsing'));
      }
    });

    test('enabled policy does not claim Safe Browsing is off', () {
      expect(
        currentProtectionAlerts([_child()], safeBrowsingEnabled: true),
        isEmpty,
      );
    });

    test('a device that has not applied the restored policy still needs attention', () {
      final alerts = currentProtectionAlerts([
        _child(devices: [const Device(id: 'phone', deviceModel: 'Phone', safeBrowsingEnabled: false)]),
      ], safeBrowsingEnabled: true);
      expect(alerts.single.type, AlertType.safeBrowsingDisabled);
      expect(alerts.single.detail, contains('has not yet confirmed'));
      expect(alerts.single.deviceName, 'Phone');
    });

    test('empty and unpaired rosters have no current alerts', () {
      expect(currentProtectionAlerts([], safeBrowsingEnabled: false), isEmpty);
      expect(
        currentProtectionAlerts([
          _child(paired: false, devices: [_updateDevice()]),
        ], safeBrowsingEnabled: false),
        isEmpty,
      );
    });

    for (final available in [0, 59, 60, 61]) {
      test('build $available is pending only when higher than installed 60', () {
        final device = _updateDevice(available: available, state: 'failed');
        final alerts = currentProtectionAlerts([
          _child(devices: [device]),
        ], safeBrowsingEnabled: true);

        expect(device.updatePending, available > 60);
        expect(alerts, hasLength(available > 60 ? 1 : 0));
        if (alerts.isNotEmpty) {
          expect(alerts.single.type, AlertType.updatePending);
          expect(alerts.single.type.color, AppColors.warning);
          expect(alerts.single.childId, 'child');
          expect(alerts.single.deviceName, device.label);
          expect(alerts.single.detail, contains('v1.0.0(61)'));
          expect(alerts.single.timeAgo, 'pending');
        }
      });
    }

    test('installing the target clears only the update warning', () {
      final alerts = currentProtectionAlerts([
        _child(devices: [_updateDevice(label: '')]),
      ], safeBrowsingEnabled: false);

      expect(alerts.map((a) => a.type), [
        AlertType.safeBrowsingDisabled,
        AlertType.updatePending,
      ]);
      expect(alerts.last.detail, contains('build 61'));

      final afterInstall = currentProtectionAlerts([
        _child(devices: [_updateDevice(installed: 61, state: 'failed')]),
      ], safeBrowsingEnabled: false);
      expect(afterInstall.map((a) => a.type), [AlertType.safeBrowsingDisabled]);
    });
  });

  group('device Safe Browsing status', () {
    for (final protections in <Map<String, bool>>[
      {},
      {'accessibility': true},
      {'accessibility': true, 'safeBrowsing': true},
    ]) {
      test(
        'false overrides granted permissions with protections $protections',
        () {
          final device = Device.fromDoc('phone', {
            'permissionsOk': true,
            'protections': protections,
            'safeBrowsingEnabled': false,
            'lastSeenAt': Timestamp.fromDate(DateTime.now()),
          });

          expect(device.safeBrowsingEnabled, isFalse);
          expect(device.allProtectionsOk, isFalse);
          expect(device.statusLabel, 'Safe Browsing off');
          expect(device.statusColor, AppColors.danger);
          expect(device.severity, 2);
          expect(device.missingProtectionLabels, ['Safe Browsing']);
          expect(_child(devices: [device]).effectiveStatus, ChildStatus.offline);
          expect(device.permissionsOk, isTrue);
          expect(device.protections, protections);
          expect(device.offProtections, isEmpty);
          expect(device.temporaryAccessActive, isFalse);
        },
      );
    }

    test('absent and non-boolean flags preserve the legacy null default', () {
      const legacy = Device(
        id: 'legacy',
        deviceModel: 'Phone',
        permissionsOk: true,
      );
      expect(legacy.safeBrowsingEnabled, isNull);
      expect(legacy.allProtectionsOk, isTrue);

      for (final fields in <Map<String, dynamic>>[
        {},
        {'safeBrowsingEnabled': null},
        {'safeBrowsingEnabled': 'false'},
        {'safeBrowsingEnabled': 0},
      ]) {
        final device = Device.fromDoc('legacy', {
          'permissionsOk': true,
          'lastSeenAt': Timestamp.fromDate(DateTime.now()),
          ...fields,
        });
        expect(device.safeBrowsingEnabled, isNull);
        expect(device.allProtectionsOk, isTrue);
        expect(device.statusLabel, 'Protected');
        expect(device.missingProtectionLabels, isEmpty);
      }
    });

    test('safeBrowsing is humanized without duplicating the reported flag', () {
      for (final flag in <bool?>[null, false]) {
        final device = Device.fromDoc('phone', {
          'protections': {'safeBrowsing': false, 'sms': false},
          'safeBrowsingEnabled': flag,
        });
        expect(device.missingProtectionLabels, ['Safe Browsing', 'Messages']);
        expect(device.allProtectionsOk, isFalse);
      }
    });

    test('enabled policy cannot mask permission loss or temporary access', () {
      final healthy = Device.fromDoc('phone', {
        'safeBrowsingEnabled': true,
        'protections': {'accessibility': true},
      });
      expect(healthy.safeBrowsingEnabled, isTrue);
      expect(healthy.allProtectionsOk, isTrue);

      for (final fields in <Map<String, dynamic>>[
        {'permissionsOk': false},
        {'permissionsOk': true, 'protections': {'accessibility': false}},
        {'permissionsOk': true, 'temporaryAccessActive': true},
      ]) {
        final device = Device.fromDoc('phone', {
          ...fields,
          'safeBrowsingEnabled': true,
        });
        expect(device.allProtectionsOk, isFalse);
      }
    });

    test('update metadata accepts epoch millis and Firestore timestamps', () {
      final since = DateTime.utc(2026, 9, 21, 10);
      for (final stamp in <Object>[
        since.millisecondsSinceEpoch,
        Timestamp.fromDate(since),
      ]) {
        final device = Device.fromDoc('phone', {
          'appVersionCode': 60,
          'updateAvailableVersionCode': 61,
          'updateAvailableLabel': 'v1.0.0(61)',
          'updateState': 'actionRequired',
          'updatePendingSince': stamp,
          'safeBrowsingEnabled': false,
        });
        expect(device.updatePending, isTrue);
        expect(device.updateAvailableVersionCode, 61);
        expect(device.updateAvailableLabel, 'v1.0.0(61)');
        expect(device.updateState, 'actionRequired');
        expect(device.updatePendingSince?.isAtSameMomentAs(since), isTrue);
      }
    });
  });

  test('global policy respects explicit false and keeps legacy defaults', () {
    expect(WebPolicy.fromMap(null).safeBrowsingEnabled, isTrue);
    expect(WebPolicy.fromMap({}).safeBrowsingEnabled, isTrue);
    expect(
      WebPolicy.fromMap({'safeBrowsingEnabled': false}).safeBrowsingEnabled,
      isFalse,
    );
  });

  for (final brightness in Brightness.values) {
    testWidgets(
      'SafeBrowsingOffBanner fits 320px in ${brightness.name}',
      (tester) async {
        _narrowView(tester);
        await tester.pumpWidget(_host(const SafeBrowsingOffBanner(), brightness));

        final banner = find.byType(SafeBrowsingOffBanner);
        final warning = find.text(
          'NOT PROTECTED: Safe Browsing is OFF\n'
          'Disabled by site admin; automatic website protection is unavailable.',
        );
        expect(warning, findsOneWidget);
        expect(tester.getSize(banner).width, 320);
        expect(Theme.of(tester.element(banner)).brightness, brightness);
        expect(tester.widget<Text>(warning).style?.color, Colors.white);
        expect(tester.widget<Text>(warning).maxLines, isNull);
        final background = find.descendant(
          of: banner,
          matching: find.byType(Container),
        ).first;
        expect(tester.widget<Container>(background).color, AppColors.danger);
        final textBounds = tester.getRect(warning);
        expect(textBounds.left, greaterThanOrEqualTo(0));
        expect(textBounds.right, lessThanOrEqualTo(320));
        expect(textBounds.bottom, lessThanOrEqualTo(tester.getRect(banner).bottom));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'update card states fit 320px in ${brightness.name}',
      (tester) async {
        _narrowView(tester);
        for (final entry in {
          'pending': 'Waiting for the child to update',
          'downloading': 'Downloading',
          'installing': 'Waiting for Android to finish installation',
          'actionRequired': 'Child must confirm installation',
          'failed': 'Last update attempt failed; retry on the child device',
          'futureState': 'Waiting for the child to update',
        }.entries) {
          final useFallback = entry.key == 'pending';
          final device = _updateDevice(
            label: useFallback ? '' : 'v1.0.0(61)',
            state: entry.key,
          );
          await tester.pumpWidget(
            _host(DeviceUpdateCard(device: device), brightness),
          );

          final target = useFallback ? 'build 61' : 'v1.0.0(61)';
          expect(find.text('${device.label}: update pending'), findsOneWidget);
          expect(
            find.text(
              '$target\n${entry.value}. '
              'Reminders are scheduled every 6 hours while Maryada can run and show notifications.',
            ),
            findsOneWidget,
          );
          expect(tester.takeException(), isNull);
        }
      },
    );
  }

  testWidgets(
    'demo web filter stays unknown across rebuilds without Firebase',
    (tester) async {
      addTearDown(() async => tester.pumpWidget(const SizedBox.shrink()));
      for (final brightness in Brightness.values) {
        await tester.pumpWidget(MaterialApp(
          theme: ThemeData(brightness: brightness, useMaterial3: true),
          home: const DashboardScreen(),
        ));
        await tester.pump(const Duration(seconds: 30));

        final badge = find.text('UNKNOWN');
        expect(badge, findsOneWidget);
        expect(find.text('ON'), findsNothing);
        expect(find.text('OFF'), findsNothing);
        expect(find.byTooltip('Safe browsing status unknown'), findsOneWidget);
        expect(
          tester.widget<Text>(badge).style?.color,
          AppColors.textSecondaryOf(tester.element(badge)),
        );
        expect(
          tester.widget<StreamBuilder<WebPolicy>>(
            find.byType(StreamBuilder<WebPolicy>),
          ).stream,
          isNull,
        );
        expect(find.text('Screen time'), findsOneWidget);
        expect(find.text('App rules'), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
    },
  );
}