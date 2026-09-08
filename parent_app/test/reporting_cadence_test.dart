import 'package:flutter_test/flutter_test.dart';
import 'package:guardnest_parent/data/reporting_cadence.dart';

void main() {
  group('history depth', () {
    // Not a write-count question: the feed is one document and one write
    // however long the array is. What grows is the bytes re-read by everybody
    // watching, so the depth is a shared allowance like the cadence.
    test('a small household keeps the deepest history', () {
      expect(ReportingCadence.callHistoryCap(1), ReportingCadence.callCeiling);
      expect(ReportingCadence.smsHistoryCap(1), ReportingCadence.smsCeiling);
      expect(ReportingCadence.callHistoryCap(13), ReportingCadence.callCeiling);
      expect(ReportingCadence.smsHistoryCap(13), ReportingCadence.smsCeiling);
    });

    test('history shortens as the family grows', () {
      final calls26 = ReportingCadence.callHistoryCap(26);
      final calls45 = ReportingCadence.callHistoryCap(45);
      expect(calls26, lessThan(ReportingCadence.callCeiling));
      expect(calls45, lessThan(calls26));

      final sms26 = ReportingCadence.smsHistoryCap(26);
      final sms45 = ReportingCadence.smsHistoryCap(45);
      expect(sms26, lessThan(ReportingCadence.smsCeiling));
      expect(sms45, lessThan(sms26));
    });

    test('it never shortens past the point of being useful', () {
      expect(ReportingCadence.callHistoryCap(500), ReportingCadence.callFloor);
      expect(ReportingCadence.smsHistoryCap(500), ReportingCadence.smsFloor);
    });

    // A count of zero means we could not read it, not that nobody is watched.
    test('an unknown profile count falls back to the safest depth', () {
      expect(ReportingCadence.callHistoryCap(0), ReportingCadence.callFloor);
      expect(ReportingCadence.smsHistoryCap(-1), ReportingCadence.smsFloor);
    });

    test('messages are always kept more shallowly than calls', () {
      for (final n in [1, 13, 26, 45, 200]) {
        expect(
          ReportingCadence.smsHistoryCap(n),
          lessThan(ReportingCadence.callHistoryCap(n)),
          reason: 'a message carries its body, so it costs more per entry',
        );
      }
    });
  });

  group('heartbeat cadence', () {
    test('a small household reports at the fastest allowed rate', () {
      expect(ReportingCadence.forChildCount(1), ReportingCadence.floor);
      expect(ReportingCadence.forChildCount(6), ReportingCadence.floor);
      expect(ReportingCadence.forChildCount(20), ReportingCadence.floor);
    });

    test('the interval grows with the number of profiles', () {
      final at25 = ReportingCadence.forChildCount(25);
      final at50 = ReportingCadence.forChildCount(50);
      expect(at25, greaterThan(ReportingCadence.floor));
      expect(at50, greaterThan(at25));
      expect(at50, lessThanOrEqualTo(ReportingCadence.ceiling));
    });

    test('a big family is still inside the free tier', () {
      final interval = ReportingCadence.forChildCount(50);
      final perDevice = Duration.millisecondsPerDay / interval.inMilliseconds;
      expect((perDevice * 50).round(),
          lessThanOrEqualTo(ReportingCadence.dailyWriteBudget));
    });

    test('never slower than the ceiling, however many profiles', () {
      expect(ReportingCadence.forChildCount(500), ReportingCadence.ceiling);
    });

    test('an empty or unknown count falls back to the safest rate', () {
      expect(ReportingCadence.forChildCount(0), ReportingCadence.ceiling);
      expect(ReportingCadence.forChildCount(-3), ReportingCadence.ceiling);
    });
  });
}
