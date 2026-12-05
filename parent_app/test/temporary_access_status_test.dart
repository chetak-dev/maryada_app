import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guardnest_parent/models/device.dart';
import 'package:guardnest_parent/widgets/temporary_access_card.dart';

void main() {
  test('banking access is not shown as fully protected', () {
    final device = Device.fromDoc('phone', {
      'permissionsOk': true,
      'protections': {'accessibility': true},
      'temporaryAccessActive': true,
      'selectiveLockEnforcementAvailable': false,
    });
    expect(device.temporaryAccessActive, isTrue);
    expect(device.allProtectionsOk, isFalse);
    expect(device.selectiveLockEnforcementAvailable, isFalse);
  });

  test('old device records keep existing status', () {
    final device = Device.fromDoc('phone', {'permissionsOk': true});
    expect(device.temporaryAccessActive, isFalse);
    expect(device.allProtectionsOk, isTrue);
    expect(device.selectiveLockEnforcementAvailable, isNull);
  });

  testWidgets('fallback unavailable is disclosed on the banking card', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: TemporaryAccessCard(
      device: Device(id: 'phone', deviceModel: 'Phone', temporaryAccessActive: true,
          selectiveLockEnforcementAvailable: false),
    ))));
    expect(find.text('Phone: Temporary Access'), findsOneWidget);
    expect(find.textContaining('app-lock fallback is also unavailable'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}