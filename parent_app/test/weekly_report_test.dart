import 'package:flutter_test/flutter_test.dart';
import 'package:guardnest_parent/models/activity.dart';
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
    expect(w.deductions.map((d) => d.reason), [
      'More than 2 h a day',
      'Use after 10 pm',
      'Adult or gambling sites',
      'Other blocked sites',
    ]);
    expect(100 - w.deductions.fold<double>(0, (a, d) => a + d.points), closeTo(w.score, 0.5));
  });

  test('Sunday reminder fires once per week from 6 pm', () {
    final sunday = DateTime(2026, 12, 20, 19);
    expect(WeeklyReportReminder.due(sunday, null), isTrue);
    expect(WeeklyReportReminder.due(sunday, '2026-12-14'), isFalse);
    expect(WeeklyReportReminder.due(DateTime(2026, 12, 20, 10), null), isFalse);
    expect(WeeklyReportReminder.due(DateTime(2026, 12, 19, 19), null), isFalse);
  });

  test('blocked-site alerts name their site', () {
    WeekAlert a(String detail) =>
        WeekAlert(type: AlertType.blockedWebsite, childId: 'c', at: DateTime(2026), detail: detail);
    expect(a('Blocked bet365.com (Category list: gambling)').site, 'bet365.com');
    expect(a('Blocked example.org').site, 'example.org');
    expect(a('Something else').site, 'Something else');
  });

  test('rankBy groups case-insensitively, most time first', () {
    final ranked = rankBy<(String, int)>(
      [('Kids TV', 60), ('kids tv', 120), ('Music', 300), ('', 999)],
      (e) => e.$1,
      seconds: (e) => e.$2,
    );
    expect(ranked.map((r) => r.label), ['Music', 'Kids TV']);
    expect(ranked.last.count, 2);
    expect(ranked.last.seconds, 180);
    expect(rankBy<String>(['a', 'b', 'b'], (s) => s, limit: 1).single.label, 'b');
  });

  test('bedtime use counts whole hours inside a window crossing midnight', () {
    final d = UsageDay(
      deviceId: 'd',
      date: '2026-12-08',
      totalSeconds: 0,
      hourlySeconds: [for (var h = 0; h < 24; h++) h == 21 || h == 22 || h == 6 || h == 7 ? 600 : 0],
      apps: const [],
    );
    // 21:30 to 07:00: hour 21 is only half inside, so 22 and 06 count.
    final nights = bedtimeUse([d], ['2026-12-08', '2026-12-09'], 21 * 60 + 30, 7 * 60);
    expect(nights.first.seconds, 1200);
    expect(nights.last.seconds, 0);
  });

  test('silent days, goals and category shift', () {
    final dates = weekDates(DateTime(2026, 12, 7));
    expect(silentDates([day('2026-12-08', 60)], dates, 3), ['2026-12-07', '2026-12-09']);
    expect(goalDaysMet([3600, 7200, 0, 9000, 0, 0, 0], 4, 60), 2);
    final shift = categoryShift([day('2026-12-08', 600)], [day('2026-12-01', 300)]);
    expect(shift.single.seconds, 600);
    expect(shift.single.lastSeconds, 300);
  });

  test('Sunday notice line summarises a child', () {
    final w = buildChildWeek(
      childId: 'c',
      name: 'Asha',
      weekStart: DateTime(2026, 12, 7),
      now: DateTime(2026, 12, 17),
      days: [day('2026-12-08', 7 * 3600, lateHour: 23), day('2026-12-01', 7 * 1800)],
      blocks: [(category: 'gambling', at: DateTime(2026, 12, 9))],
    );
    expect(WeeklyReportReminder.childBody(w), '1 h a day \u00b7 \u25B2 100% \u00b7 1 unsafe site \u00b7 7 h late night');
  });
}
