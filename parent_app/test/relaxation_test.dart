import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:guardnest_parent/data/app_rules_repository.dart';
import 'package:guardnest_parent/data/site_policy_repository.dart';
import 'package:guardnest_parent/models/relaxation.dart';
import 'package:guardnest_parent/services/relaxation_reminder.dart';
import 'package:guardnest_parent/widgets/relax_duration_dialog.dart';

void main() {
  final soon = DateTime.now().add(const Duration(hours: 2));
  final past = DateTime.now().subtract(const Duration(minutes: 1));
  const jio = 'com.jio.web';

  Map<String, dynamic> stored({required DateTime end}) => {
        'safeBrowsingEnabled': false,
        'youtubeInBrowserAllowed': true,
        'allowIncognito': true,
        'otherBrowsersBlocked': false,
        'allowedBrowsers': [jio],
        'expiresAt': {
          RelaxKey.safeBrowsingOff: Timestamp.fromDate(end),
          RelaxKey.youtubeInBrowser: Timestamp.fromDate(end),
          RelaxKey.incognito: Timestamp.fromDate(end),
          RelaxKey.newBrowsers: Timestamp.fromDate(end),
          RelaxKey.browser(jio): Timestamp.fromDate(end),
        },
      };

  group('timed web policy', () {
    test('settings are on until their end time', () {
      final p = WebPolicy.fromMap(stored(end: soon));
      expect(p.safeBrowsingEnabled, isFalse);
      expect(p.youtubeInBrowserAllowed, isTrue);
      expect(p.allowIncognito, isTrue);
      expect(p.otherBrowsersBlocked, isFalse);
      expect(p.blocksBrowser(jio), isFalse);
      expect(p.activeRelaxations({jio: 'JioSphere'}).map((r) => r.label), [
        'Safe Browsing is off',
        'YouTube allowed in Chrome',
        'Incognito mode allowed',
        'New browsers allowed',
        'JioSphere allowed',
      ]);
    });

    test('ended settings read as off and are written back as off', () {
      final p = WebPolicy.fromMap(stored(end: past));
      expect(p.safeBrowsingEnabled, isTrue);
      expect(p.youtubeInBrowserAllowed, isFalse);
      expect(p.allowIncognito, isFalse);
      expect(p.blocksBrowser(jio), isTrue);
      expect(p.activeRelaxations(), isEmpty);
      final written = p.normalized().toStored();
      expect(written['safeBrowsingEnabled'], isTrue);
      expect(written['youtubeInBrowserAllowed'], isFalse);
      expect(written['allowedBrowsers'], isEmpty);
      expect(written['expiresAt'], isEmpty);
    });

    test('turning one off keeps the others and their end times', () {
      final p = WebPolicy.fromMap(stored(end: soon)).turnedOff(RelaxKey.youtubeInBrowser);
      expect(p.youtubeInBrowserAllowed, isFalse);
      expect(p.allowIncognito, isTrue);
      expect(p.endOf(RelaxKey.youtubeInBrowser), isNull);
      expect(p.endOf(RelaxKey.incognito), isNotNull);
      final browser = p.turnedOff(RelaxKey.browser(jio));
      expect(browser.blocksBrowser(jio), isTrue);
    });

    test('turn off all restores every protected default', () {
      final p = WebPolicy.fromMap({...stored(end: soon), 'expiresAt': {}}).allTurnedOff();
      expect(p.activeRelaxations(), isEmpty);
      expect(p.expiresAt, isEmpty);
      expect(p.blocksBrowser(WebPolicy.chrome), isFalse);
    });

    test('the off-warning treats an ended Safe Browsing pause as on', () {
      expect(WebPolicy.effectiveSafeBrowsingField(stored(end: past)), isTrue);
      expect(WebPolicy.effectiveSafeBrowsingField(stored(end: soon)), isFalse);
      expect(WebPolicy.effectiveSafeBrowsingField({}), isNull);
    });
  });

  test('a per-child exception ends with its end time', () {
    expect(AppRuleData.fromMap({'allowed': true}).allowed, isTrue);
    expect(AppRuleData.fromMap({'allowed': true, 'allowedUntil': Timestamp.fromDate(soon)}).allowedUntil,
        isNotNull);
    final ended = AppRuleData.fromMap({'allowed': true, 'allowedUntil': Timestamp.fromDate(past)});
    expect(ended.allowed, isFalse);
    expect(ended.allowedUntil, isNull);
  });

  test('durations end when expected', () {
    final now = DateTime(2026, 12, 11, 22, 30);
    expect(relaxDurationEnd(RelaxDuration.hour, now), DateTime(2026, 12, 11, 23, 30));
    expect(relaxDurationEnd(RelaxDuration.today, now), DateTime(2026, 12, 12));
    expect(relaxDurationEnd(RelaxDuration.week, now), DateTime(2026, 12, 18, 22, 30));
    expect(relaxDurationEnd(RelaxDuration.untilOff, now), isNull);
    expect(relaxationRemaining(null), 'Until turned off');
    expect(relaxationRemaining(now.add(const Duration(minutes: 45)), now), 'Ends in 45 min');
    expect(relaxationRemaining(now.add(const Duration(hours: 3)), now), 'Ends in 3 h');
  });

  group('daily reminder', () {
    final now = DateTime(2026, 12, 11, 12);
    test('nothing left on clears the clock', () {
      expect(reminderAction(now: now, hasItems: false, firstSeen: now), ReminderAction.clear);
    });
    test('waits a full day before the first reminder', () {
      expect(reminderAction(now: now, hasItems: true), ReminderAction.startClock);
      expect(reminderAction(now: now, hasItems: true, firstSeen: now.subtract(const Duration(hours: 23))),
          ReminderAction.wait);
      expect(reminderAction(now: now, hasItems: true, firstSeen: now.subtract(const Duration(hours: 24))),
          ReminderAction.notify);
    });
    test('then reminds once a day', () {
      final first = now.subtract(const Duration(days: 3));
      expect(reminderAction(now: now, hasItems: true, firstSeen: first,
          lastNotified: now.subtract(const Duration(hours: 5))), ReminderAction.wait);
      expect(reminderAction(now: now, hasItems: true, firstSeen: first,
          lastNotified: now.subtract(const Duration(hours: 24))), ReminderAction.notify);
    });
  });
}
