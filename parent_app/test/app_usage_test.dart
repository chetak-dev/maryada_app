import 'package:flutter_test/flutter_test.dart';
import 'package:guardnest_parent/models/app_usage.dart';

void main() {
  Map<String, dynamic> day(String device, String date, int total, List<Map<String, dynamic>> apps,
          {int hour = 20}) =>
      {
        'deviceUid': device,
        'date': date,
        'totalSeconds': total,
        'hourlySeconds': [for (var h = 0; h < 24; h++) h == hour ? total : 0],
        'apps': apps,
      };

  Map<String, dynamic> app(String pkg, String name, int seconds, {int opens = 1, String category = 'social'}) =>
      {'packageName': pkg, 'appName': name, 'seconds': seconds, 'opens': opens, 'category': category,
       'lastUsedAt': 1765460000000};

  test('days from two devices sum per app, hour and date', () {
    final days = [
      UsageDay.fromMap(day('phone', '2026-12-10', 3600, [app('com.whatsapp', 'WhatsApp', 3600, opens: 3)]))!,
      UsageDay.fromMap(day('tablet', '2026-12-10', 1800, [
        app('com.whatsapp', 'WhatsApp', 1200, opens: 2),
        app('com.game', 'Game', 600, category: 'games'),
      ], hour: 21))!,
      UsageDay.fromMap(day('phone', '2026-12-11', 600, [app('com.game', 'Game', 600, category: 'games')]))!,
    ];
    final s = UsageSummary(days);
    expect(s.totalSeconds, 6000);
    expect(s.perDate(['2026-12-10', '2026-12-11', '2026-12-12']), [5400, 600, 0]);
    expect(s.hourlySeconds[20], 4200);
    expect(s.hourlySeconds[21], 1800);
    expect(s.apps.map((a) => (a.name, a.seconds, a.opens)), [('WhatsApp', 4800, 5), ('Game', 1200, 2)]);
    expect(s.categories.first.key, 'social');
    expect(s.appPerDate('com.game', ['2026-12-10', '2026-12-11']), [600, 600]);
  });

  test('malformed documents are skipped or read safely', () {
    expect(UsageDay.fromMap({'totalSeconds': 10}), isNull);
    final d = UsageDay.fromMap({'date': '2026-12-11', 'apps': [{'appName': 'no package'}, 'bad']})!;
    expect(d.apps, isEmpty);
    expect(d.hourlySeconds, hasLength(24));
  });

  test('durations read naturally', () {
    expect(formatUsage(0), '0 m');
    expect(formatUsage(30), 'Under 1 m');
    expect(formatUsage(45 * 60), '45 m');
    expect(formatUsage(3 * 3600), '3 h');
    expect(formatUsage(3 * 3600 + 20 * 60), '3 h 20 m');
    expect(usageDate(DateTime(2026, 1, 5)), '2026-01-05');
  });
}
