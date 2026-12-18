import 'package:flutter/material.dart';

import '../../data/weekly_report_repository.dart';
import '../../models/app_usage.dart';
import '../../models/weekly_report.dart';
import '../../theme/tokens.dart';
import '../activity/activity_screen.dart';
import '../app_usage/app_usage_screen.dart';

// Shared pieces of the weekly report: colours, labels, detail sheets.

Color scoreColor(int score) => switch (score) {
      >= 85 => AppColors.success,
      >= 70 => AppColors.info,
      >= 50 => AppColors.warning,
      _ => AppColors.danger,
    };

Color dayColor(int seconds) => seconds > 3 * 3600
    ? AppColors.danger
    : seconds > 2 * 3600
        ? AppColors.warning
        : AppColors.primary.withValues(alpha: seconds == 0 ? 0.15 : 0.85);

const _weekdayNames = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
const monthNames = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/// "Tuesday 9 Dec" for a yyyy-MM-dd usage date.
String dateLabel(String date) {
  final d = DateTime.tryParse(date);
  if (d == null) return date;
  return '${_weekdayNames[d.weekday - 1]} ${d.day} ${monthNames[d.month - 1]}';
}

/// "Tue 9 Dec, 9:41 pm".
String whenLabel(DateTime at) {
  final h = at.hour % 12 == 0 ? 12 : at.hour % 12;
  final m = at.minute.toString().padLeft(2, '0');
  return '${_weekdayNames[at.weekday - 1].substring(0, 3)} ${at.day} ${monthNames[at.month - 1]}, '
      '$h:$m ${at.hour < 12 ? 'am' : 'pm'}';
}

/// "9–15 Dec" or "29 Dec – 4 Jan".
String weekRange(DateTime start) {
  final end = start.add(const Duration(days: 6));
  return start.month == end.month
      ? '${start.day}\u2013${end.day} ${monthNames[end.month - 1]}'
      : '${start.day} ${monthNames[start.month - 1]} \u2013 ${end.day} ${monthNames[end.month - 1]}';
}

String blockLabel(String category) => blockReasonLabels[category] ?? 'Others';

void openUsage(BuildContext context, ChildReport r) => Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => AppUsageScreen(childName: r.child.name, familyId: r.familyId, childId: r.child.id),
    ));

Future<void> showReportSheet(
  BuildContext context, {
  required String title,
  String? subtitle,
  required List<Widget> children,
  Widget? action,
}) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.6,
        maxChildSize: 0.92,
        builder: (context, controller) => ListView(
          controller: controller,
          padding: const EdgeInsets.fromLTRB(AppSpacing.md, 0, AppSpacing.md, AppSpacing.xl),
          children: [
            Text(title, style: Theme.of(context).textTheme.titleLarge),
            if (subtitle != null)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(subtitle, style: TextStyle(color: AppColors.textSecondaryOf(context))),
              ),
            const SizedBox(height: AppSpacing.md),
            ...children,
            if (action != null) ...[const SizedBox(height: AppSpacing.md), action],
          ],
        ),
      ),
    );

Widget reportRow(
  BuildContext context,
  String label,
  String value, {
  String? subtitle,
  Color? color,
  VoidCallback? onTap,
}) =>
    ListTile(
      contentPadding: EdgeInsets.zero,
      dense: true,
      onTap: onTap,
      title: Text(label,
          maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
      subtitle: subtitle == null ? null : Text(subtitle, maxLines: 2, overflow: TextOverflow.ellipsis),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(value, style: TextStyle(fontWeight: FontWeight.w700, color: color)),
          if (onTap != null) Icon(Icons.chevron_right_rounded, color: AppColors.textSecondaryOf(context)),
        ],
      ),
    );

Widget emptyLine(BuildContext context, String text) => Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
      child: Text(text, style: TextStyle(color: AppColors.textSecondaryOf(context))),
    );

Widget _usageButton(BuildContext context, ChildReport r) => OutlinedButton.icon(
      onPressed: () {
        Navigator.of(context).pop();
        openUsage(context, r);
      },
      icon: const Icon(Icons.insights_rounded),
      label: const Text('Open app usage'),
    );

void showScoreSheet(BuildContext context, ChildReport r) {
  final w = r.week;
  showReportSheet(
    context,
    title: 'Score ${w.score} \u00b7 ${w.grade}',
    subtitle: 'Every week starts at 100.',
    children: [
      if (w.deductions.isEmpty)
        emptyLine(context, 'Nothing was taken off this week.')
      else
        for (final d in w.deductions)
          reportRow(context, d.reason, '\u2212${d.points.round()}', color: AppColors.danger),
    ],
  );
}

void showDaysSheet(BuildContext context, ChildReport r) {
  showReportSheet(
    context,
    title: 'Screen time by day',
    subtitle: '${formatUsage(r.week.totalSeconds)} this week \u00b7 '
        '${formatUsage(r.week.dailyAverageSeconds)} a day on average',
    children: [
      for (final (i, s) in r.week.perDay.indexed)
        reportRow(context, dateLabel(r.dates[i]), formatUsage(s), color: s > 2 * 3600 ? dayColor(s) : null,
            onTap: () {
          Navigator.of(context).pop();
          showDaySheet(context, r, i);
        }),
    ],
    action: _usageButton(context, r),
  );
}

void showDaySheet(BuildContext context, ChildReport r, int index) {
  final date = r.dates[index];
  final summary = UsageSummary([for (final d in r.days) if (d.date == date) d]);
  final apps = summary.apps;
  showReportSheet(
    context,
    title: dateLabel(date),
    subtitle: '${formatUsage(summary.totalSeconds)} screen time',
    children: [
      if (apps.isEmpty)
        emptyLine(context, 'No app use was reported on this day.')
      else
        for (final a in apps.take(15)) reportRow(context, a.name, formatUsage(a.seconds)),
    ],
    action: _usageButton(context, r),
  );
}

/// Use per night inside a window, e.g. late night or the family bedtime.
void showNightsSheet(
  BuildContext context,
  ChildReport r, {
  required String title,
  required String subtitle,
  required List<({String date, int seconds})> nights,
}) {
  final used = [for (final n in nights) if (n.seconds > 0) n];
  showReportSheet(
    context,
    title: title,
    subtitle: subtitle,
    children: [
      if (used.isEmpty)
        emptyLine(context, 'No use in this window.')
      else
        for (final n in used) reportRow(context, dateLabel(n.date), formatUsage(n.seconds), color: AppColors.warning),
    ],
    action: _usageButton(context, r),
  );
}

void showLateNightSheet(BuildContext context, ChildReport r) => showNightsSheet(
      context,
      r,
      title: 'Late-night use',
      subtitle: 'Time on the device between 10 pm and 6 am',
      nights: bedtimeUse(r.days, r.dates, 22 * 60, 6 * 60),
    );

void showAppSheet(BuildContext context, ChildReport r, UsageApp app) {
  final perDay = UsageSummary(r.days).appPerDate(app.packageName, r.dates);
  showReportSheet(
    context,
    title: app.name,
    subtitle: '${formatUsage(app.seconds)} this week',
    children: [
      for (final (i, s) in perDay.indexed) reportRow(context, dateLabel(r.dates[i]), formatUsage(s)),
    ],
    action: _usageButton(context, r),
  );
}

void showBlockedSheet(BuildContext context, String title, List<WeekAlert> blocks) {
  showReportSheet(
    context,
    title: title,
    subtitle: '${blocks.length} blocked ${blocks.length == 1 ? 'attempt' : 'attempts'} this week',
    children: [for (final g in groupBlocks(blocks)) BlockedTile(group: g)],
  );
}

typedef BlockGroup = ({String site, String category, int count, DateTime last});

/// One row per site, most recent first.
List<BlockGroup> groupBlocks(List<WeekAlert> blocks) {
  final bySite = <String, BlockGroup>{};
  for (final b in blocks) {
    final site = b.site;
    final key = site.toLowerCase();
    final prev = bySite[key];
    bySite[key] = prev == null
        ? (site: site, category: b.category, count: 1, last: b.at)
        : (
            site: prev.site,
            category: prev.category,
            count: prev.count + 1,
            last: b.at.isAfter(prev.last) ? b.at : prev.last,
          );
  }
  return bySite.values.toList()..sort((a, b) => b.last.compareTo(a.last));
}

class BlockedTile extends StatelessWidget {
  const BlockedTile({super.key, required this.group});
  final BlockGroup group;

  @override
  Widget build(BuildContext context) {
    final color = isUrgentBlock(group.category) ? AppColors.danger : AppColors.info;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: CircleAvatar(
        backgroundColor: color.withValues(alpha: 0.12),
        child: Icon(Icons.public_off_rounded, color: color, size: 20),
      ),
      title: Text(group.site, maxLines: 1, overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontWeight: FontWeight.w600)),
      subtitle: Text(
        '${blockLabel(group.category)} \u00b7 '
        '${group.count == 1 ? '' : '${group.count} times \u00b7 last '}${whenLabel(group.last)}',
      ),
    );
  }
}

class ReportPill extends StatelessWidget {
  const ReportPill(this.icon, this.label, this.color, {super.key, this.onTap});
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Material(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(AppRadius.pill),
        child: InkWell(
          borderRadius: BorderRadius.circular(AppRadius.pill),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 13, color: color),
                const SizedBox(width: 4),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 180),
                  child: Text(label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: color)),
                ),
                if (onTap != null) Icon(Icons.chevron_right_rounded, size: 14, color: color),
              ],
            ),
          ),
        ),
      );
}

/// A titled card section of a single child's report.
class ReportSection extends StatelessWidget {
  const ReportSection({
    super.key,
    required this.icon,
    required this.color,
    required this.title,
    required this.children,
    this.trailing,
    this.onTap,
  });

  final IconData icon;
  final Color color;
  final String title;
  final List<Widget> children;
  final Widget? trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Card(
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.lg),
          side: BorderSide(color: AppColors.borderOf(context)),
        ),
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(AppSpacing.md, AppSpacing.md, AppSpacing.md, AppSpacing.sm),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(icon, color: color, size: 20),
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(child: Text(title, style: Theme.of(context).textTheme.titleMedium)),
                    ?trailing,
                  ],
                ),
                const SizedBox(height: AppSpacing.xs),
                ...children,
              ],
            ),
          ),
        ),
      );
}
