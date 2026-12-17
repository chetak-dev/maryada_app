import 'package:flutter_test/flutter_test.dart';
import 'package:guardnest_parent/models/app_usage.dart';
import 'package:guardnest_parent/models/weekly_report.dart';
import 'package:guardnest_parent/services/weekly_report_reminder.dart';

UsageDay day(String date, int seconds, {int lateHour = -1}) => UsageDay(
      deviceId: 'd',
      date: date,
      totalSeconds: seconds,
      hourlySeconds: [for (var h = 0; h < 24; h++) h == lateHour ? seconds : 0],
      apps: [UsageApp(packageName: 'p', name: 'YouTube', seconds: seconds)],
    );

void main() {
  test('week runs Monday to Sunday', () {
    final w = weekOf(DateTime(2026, 12, 17)); // Thursday
    expect(w.start, DateTime(2026, 12, 14));
    expect(w.end, DateTime(2026, 12, 21));
    expect(weekOf(DateTime(2026, 12, 20, 22)).start, DateTime(2026, 12, 14));
  });

  test('a calm week scores 100 and compares with last week', () {
    final w = buildChildWeek(
      childId: 'c',
      name: 'Asha',
      weekStart: DateTime(2026, 12, 7),
      now: DateTime(2026, 12, 17),
      days: [day('2026-12-08', 3600), day('2026-12-01', 1800)],
      blocks: const [],
    );
    expect(w.score, 100);
    expect(w.totalSeconds, 3600);
    expect(w.perDay[1], 3600);
    expect(w.trend, closeTo(1.0, 0.001));
    expect(w.topApps.single.name, 'YouTube');
  });

  test('long days, late nights and unsafe attempts lower the score', () {
    final w = buildChildWeek(
      childId: 'c',
      name: 'Asha',
      weekStart: DateTime(2026, 12, 7),
      now: DateTime(2026, 12, 17),
      days: [for (var d = 7; d <= 13; d++) day('2026-12-${d.toString().padLeft(2, '0')}', 5 * 3600, lateHour: 23)],
      blocks: [
        for (var i = 0; i < 3; i++) (category: 'adult', at: DateTime(2026, 12, 9, 20)),
        (category: 'social', at: DateTime(2026, 12, 9, 20)),
        (category: 'adult', at: DateTime(2026, 12, 1)), // previous week, ignored
      ],
    );
    expect(w.urgentBlocks, 3);
    expect(w.otherBlocks, 1);
    expect(w.score, lessThan(50));
    expect(w.grade, 'Concerning');
  });

  test('Sunday reminder fires once per week from 6 pm', () {
    final sunday = DateTime(2026, 12, 20, 19);
    expect(WeeklyReportReminder.due(sunday, null), isTrue);
    expect(WeeklyReportReminder.due(sunday, '2026-12-14'), isFalse);
    expect(WeeklyReportReminder.due(DateTime(2026, 12, 20, 10), null), isFalse);
    expect(WeeklyReportReminder.due(DateTime(2026, 12, 19, 19), null), isFalse);
  });
}
