import 'package:flutter_test/flutter_test.dart';
import 'package:guardnest_parent/data/site_policy_repository.dart';

void main() {
  group('WebPolicy browser choices', () {
    test('defaults keep Chrome open and block other browsers', () {
      final p = WebPolicy.fromMap({});
      expect(p.blocksBrowser(WebPolicy.chrome), isFalse);
      expect(p.blocksBrowser('com.jio.web'), isTrue);
      expect(p.youtubeInBrowserAllowed, isFalse);
    });

    test('explicit choices override the default, including Chrome', () {
      final p = WebPolicy.fromMap({
        'otherBrowsersBlocked': true,
        'allowedBrowsers': ['com.jio.web'],
        'blockedBrowsers': [WebPolicy.chrome],
        'youtubeInBrowserAllowed': true,
      });
      expect(p.blocksBrowser('com.jio.web'), isFalse);
      expect(p.blocksBrowser(WebPolicy.chrome), isTrue);
      expect(p.blocksBrowser('org.mozilla.firefox'), isTrue);
      expect(p.youtubeInBrowserAllowed, isTrue);
    });

    test('the legacy blockOtherBrowsers field does not open browsers', () {
      final p = WebPolicy.fromMap({'blockOtherBrowsers': false});
      expect(p.blocksBrowser('org.mozilla.firefox'), isTrue);
    });
  });

  test('known browsers merge every device and count them', () {
    final list = KnownBrowser.collect([
      {
        'devices': {
          'a': {
            'browsers': [
              {'packageName': 'com.jio.web', 'appName': 'JioSphere'},
              {'packageName': 'com.android.chrome', 'appName': 'Chrome'},
            ],
          },
          'b': {'browsers': [{'packageName': 'com.jio.web', 'appName': 'JioSphere'}]},
        },
      },
      {'devices': {'c': {'browsers': 'bad'}}},
      {'name': 'no devices'},
    ]);
    expect(list.map((b) => b.name), ['Chrome', 'JioSphere']);
    expect(list.last.deviceCount, 2);
  });
}
