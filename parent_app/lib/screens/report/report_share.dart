import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../data/weekly_report_repository.dart';
import '../../models/activity.dart';
import '../../models/app_usage.dart';
import '../../models/weekly_report.dart';
import '../../theme/tokens.dart';
import 'report_common.dart';

/// The family report as plain text, one line per child.
String familyReportText(String range, List<ChildReport> rows) {
  final b = StringBuffer('Maryada weekly report \u00b7 $range\n');
  for (final r in rows) {
    final w = r.week;
    b.writeln();
    b.writeln('${w.name}: ${w.score}/100 (${w.grade})');
    b.writeln('Screen time ${formatUsage(w.totalSeconds)} \u00b7 ${formatUsage(w.dailyAverageSeconds)} a day'
        '${_trend(w)}');
    if (w.urgentBlocks > 0) b.writeln('Unsafe sites blocked: ${w.urgentBlocks}');
  }
  return b.toString().trimRight();
}

/// One child's report as plain text, with the feeds when they are loaded.
String childReportText(ChildReport r, ReportExtras? x, {int? goalMinutes}) {
  final w = r.week;
  final goal = goalMinutes ?? r.child.dailyGoalMinutes;
  final b = StringBuffer('Maryada weekly report \u00b7 ${w.name} \u00b7 ${weekRange(w.weekStart)}\n\n')
    ..writeln('Score ${w.score}/100 (${w.grade})')
    ..writeln('Screen time ${formatUsage(w.totalSeconds)} \u00b7 ${formatUsage(w.dailyAverageSeconds)} a day${_trend(w)}');
  if (goal > 0) {
    b.writeln('Goal ${formatUsage(goal * 60)} a day: met ${goalDaysMet(w.perDay, w.daysElapsed, goal)} '
        'of ${w.daysElapsed} days');
  }
  if (w.lateNightSeconds >= 600) b.writeln('Late night: ${formatUsage(w.lateNightSeconds)}');
  if (w.topApps.isNotEmpty) {
    b.writeln('Top apps: ${w.topApps.map((a) => '${a.name} ${formatUsage(a.seconds)}').join(', ')}');
  }
  final blocked = groupBlocks(r.blocks);
  if (blocked.isNotEmpty) {
    b.writeln('Blocked websites (${r.blocks.length}): ${blocked.take(5).map((g) => g.site).join(', ')}'
        '${blocked.length > 5 ? ' and ${blocked.length - 5} more' : ''}');
  }
  final safety = <AlertType, int>{};
  for (final a in r.alerts) {
    if (a.type != AlertType.blockedWebsite) safety[a.type] = (safety[a.type] ?? 0) + 1;
  }
  if (safety.isNotEmpty) {
    b.writeln('Alerts: ${safety.entries.map((e) => '${e.key.label} ${e.value}').join(', ')}');
  }
  if (x != null) {
    if (x.videos.isNotEmpty) {
      b.writeln('YouTube: ${x.videos.length} videos, ${formatUsage(x.youtubeSeconds)}');
    }
    if (x.searches.isNotEmpty) b.writeln('Web searches: ${x.searches.length}');
    if (x.calls.isNotEmpty || x.appCalls.isNotEmpty) {
      b.writeln('Calls: ${x.calls.length} phone, ${x.appCalls.length} WhatsApp');
    }
  }
  return b.toString().trimRight();
}

String _trend(ChildWeek w) {
  final t = w.trend;
  if (t == null) return '';
  return ' (${t >= 0 ? 'up' : 'down'} ${(t.abs() * 100).round()}% on last week)';
}

/// Share on WhatsApp or copy; no share plugin, so nothing is added to the app size.
Future<void> showShareSheet(BuildContext context, String text) => showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(AppSpacing.md, 0, AppSpacing.md, AppSpacing.sm),
              child: Text('Share report', style: Theme.of(sheet).textTheme.titleLarge),
            ),
            ListTile(
              leading: const Icon(Icons.chat_rounded, color: Color(0xFF25D366)),
              title: const Text('Send on WhatsApp'),
              onTap: () async {
                Navigator.of(sheet).pop();
                final ok = await launchUrl(
                  Uri.parse('https://wa.me/?text=${Uri.encodeComponent(text)}'),
                  mode: LaunchMode.externalApplication,
                );
                if (!ok && context.mounted) {
                  ScaffoldMessenger.of(context)
                      .showSnackBar(const SnackBar(content: Text('Couldn\u2019t open WhatsApp.')));
                }
              },
            ),
            ListTile(
              leading: const Icon(Icons.copy_rounded),
              title: const Text('Copy text'),
              onTap: () async {
                Navigator.of(sheet).pop();
                await Clipboard.setData(ClipboardData(text: text));
                if (context.mounted) {
                  ScaffoldMessenger.of(context)
                      .showSnackBar(const SnackBar(content: Text('Report copied.')));
                }
              },
            ),
            const SizedBox(height: AppSpacing.sm),
          ],
        ),
      ),
    );
