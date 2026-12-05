import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guardnest_parent/data/call_history_repository.dart';
import 'package:guardnest_parent/screens/call_history/call_history_screen.dart';

Future<void> _pumpRow(WidgetTester tester, CallRecord call) {
  return tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(width: 360, child: CallHistoryRow(call: call)),
        ),
      ),
    ),
  );
}

void main() {
  for (final kind in CallKind.values) {
    testWidgets('${kind.name} shows the recorded number below the name',
        (tester) async {
      await _pumpRow(
        tester,
        CallRecord(
          name: 'Riya',
          number: '+1 202 555 0123',
          kind: kind,
          at: DateTime(2026, 9, 21, 10, 30),
          duration: const Duration(seconds: 45),
        ),
      );

      final name = find.text('Riya');
      final number = find.text('+1 202 555 0123');
      final details = find.text('${kind.label} \u00b7 45s');
      expect(name, findsOneWidget);
      expect(number, findsOneWidget);
      expect(details, findsOneWidget);
      expect(find.text('Not in contacts'), findsNothing);
      expect(tester.getTopLeft(number).dy,
          greaterThanOrEqualTo(tester.getBottomLeft(name).dy));
      expect(tester.getTopLeft(number).dx, tester.getTopLeft(name).dx);
      expect(tester.getTopLeft(details).dy,
          greaterThanOrEqualTo(tester.getBottomLeft(number).dy));
      expect(tester.takeException(), isNull);
    });
  }

  for (final name in <String?>[null, '', '   ']) {
    testWidgets('number-only row appears once for name "$name"', (tester) async {
      await _pumpRow(
        tester,
        CallRecord(
          name: name,
          number: '+1 202 555 0123',
          kind: CallKind.incoming,
        ),
      );

      expect(find.text('+1 202 555 0123'), findsOneWidget);
      expect(find.text('Not in contacts'), findsOneWidget);
      expect(find.text('Incoming'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  for (final number in ['', '   ', 'Unknown', '-1', '-2', '-3']) {
    testWidgets('unavailable number "$number" has no secondary number line',
        (tester) async {
      await _pumpRow(
        tester,
        CallRecord(name: 'Riya', number: number, kind: CallKind.outgoing),
      );

      final identity = find.byType(CallRowIdentity);
      expect(
        find.descendant(of: identity, matching: find.byType(Text)),
        findsOneWidget,
      );
      expect(find.text('Riya'), findsOneWidget);
    });
  }

  testWidgets('identity never derives a number from a WhatsApp contact label',
      (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: CallRowIdentity(name: 'WhatsApp contact 123', number: ''),
        ),
      ),
    );

    expect(find.text('WhatsApp contact 123'), findsOneWidget);
    expect(find.text('123'), findsNothing);
    expect(find.byType(Text), findsOneWidget);
  });

  testWidgets('identity keeps the recorded number formatting', (tester) async {
    await _pumpRow(
      tester,
      const CallRecord(
        name: '  Riya  ',
        number: '  +1 (202) 555-0123  ',
        kind: CallKind.missed,
      ),
    );

    expect(find.text('Riya'), findsOneWidget);
    expect(find.text('+1 (202) 555-0123'), findsOneWidget);
  });
}