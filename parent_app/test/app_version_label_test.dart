import 'package:flutter_test/flutter_test.dart';
import 'package:guardnest_parent/services/app_version.dart';

void main() {
  test('release revision label is separate from upgrade build codes', () {
    expect(AppVersion.displayLabel('1.0.1'), 'v1.0.1(3)');
  });
}