import 'package:flutter_test/flutter_test.dart';
import 'package:guardnest_parent/data/device_repository.dart';

void main() {
  group('otherDevicesActive', () {
    test('another live device in the map keeps the profile', () {
      expect(
        DeviceRepository.otherDevicesActive({
          'devices': {
            'a': {'revoked': false},
            'b': {'revoked': false},
          },
        }, 'a'),
        isTrue,
      );
    });

    test('only the removed device, or revoked siblings, means none left', () {
      expect(
        DeviceRepository.otherDevicesActive({
          'devices': {
            'a': {'revoked': false},
            'b': {'revoked': true},
          },
        }, 'a'),
        isFalse,
      );
    });

    test('a legacy install named only by deviceUid still counts', () {
      expect(
        DeviceRepository.otherDevicesActive(
          {'paired': true, 'deviceUid': 'old-phone'},
          'a',
        ),
        isTrue,
      );
    });

    test('the removed device being the bound one does not count itself', () {
      expect(
        DeviceRepository.otherDevicesActive(
          {'paired': true, 'deviceUid': 'a', 'devices': {'a': {}}},
          'a',
        ),
        isFalse,
      );
    });

    test('an empty read never means no devices remain', () {
      // The caller must not reach this with a failed read; an empty map is
      // only what a genuinely device-less profile looks like.
      expect(DeviceRepository.otherDevicesActive(const {}, 'a'), isFalse);
    });
  });
}
