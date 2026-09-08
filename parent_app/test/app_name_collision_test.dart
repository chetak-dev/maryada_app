import 'package:flutter_test/flutter_test.dart';
import 'package:guardnest_parent/data/app_rules_repository.dart';

InstalledAppInfo _app(String pkg, String name, {List<String> owners = const []}) =>
    InstalledAppInfo(packageName: pkg, appName: name, owners: owners);

void main() {
  group('apps that share a display name', () {
    test('a list of unique names is left alone', () {
      final out = groupAppsByName([
        _app('com.whatsapp', 'WhatsApp'),
        _app('com.android.chrome', 'Chrome'),
      ]);
      expect(out, hasLength(2));
      expect(out.every((a) => a.allPackages.length == 1), isTrue);
    });

    // Measured on the live family: six manufacturers each ship a Calculator,
    // so the parent was shown the same name six times over.
    test('every manufacturer version collapses into one row', () {
      final out = groupAppsByName([
        _app('com.coloros.calculator', 'Calculator'),
        _app('com.miui.calculator', 'Calculator'),
        _app('com.vivo.calculator', 'Calculator'),
        _app('com.oneplus.calculator', 'Calculator'),
        _app('com.google.android.calculator', 'Calculator'),
        _app('com.whatsapp', 'WhatsApp'),
      ]);
      expect(out, hasLength(2));
      expect(
        out.firstWhere((a) => a.appName == 'Calculator').allPackages,
        hasLength(5),
      );
    });

    // The point of grouping: a rule has to reach every package, or the child
    // opens whichever manufacturer's build was left unruled.
    test('the row carries all the packages a rule must be written to', () {
      final out = groupAppsByName([
        _app('com.miui.calculator', 'Calculator'),
        _app('com.vivo.calculator', 'Calculator'),
      ]);
      expect(
        out.single.allPackages,
        ['com.miui.calculator', 'com.vivo.calculator'],
      );
    });

    test('the children who have any version are all named', () {
      final out = groupAppsByName([
        _app('com.miui.calculator', 'Calculator', owners: ['Ritesh']),
        _app('com.vivo.calculator', 'Calculator', owners: ['Narayan']),
      ]);
      expect(out.single.owners, ['Narayan', 'Ritesh']);
    });

    test('a child with two versions is named once', () {
      final out = groupAppsByName([
        _app('com.miui.calculator', 'Calculator', owners: ['Ritesh']),
        _app('com.vivo.calculator', 'Calculator', owners: ['Ritesh']),
      ]);
      expect(out.single.owners, ['Ritesh']);
    });

    test('names differing only in case are one app', () {
      final out = groupAppsByName([
        _app('a.b', 'Photos'),
        _app('c.d', 'photos'),
      ]);
      expect(out, hasLength(1));
    });

    test('rows come back in name order', () {
      final out = groupAppsByName([
        _app('a.b', 'Zoom'),
        _app('c.d', 'Calculator'),
        _app('e.f', 'maps'),
      ]);
      expect(out.map((a) => a.appName), ['Calculator', 'maps', 'Zoom']);
    });

    // The row is keyed by a package, so that choice must not depend on the
    // order the devices happened to report in.
    test('the keying package is stable, not whichever arrived first', () {
      final one = groupAppsByName([
        _app('com.vivo.calculator', 'Calculator'),
        _app('com.miui.calculator', 'Calculator'),
      ]);
      final other = groupAppsByName([
        _app('com.miui.calculator', 'Calculator'),
        _app('com.vivo.calculator', 'Calculator'),
      ]);
      expect(one.single.packageName, other.single.packageName);
    });
  });
}
