import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../data/weekly_report_repository.dart';
import '../../models/app_usage.dart';
import '../../models/child.dart';
import '../../models/weekly_report.dart';
import '../../theme/tokens.dart';
import '../../widgets/empty_state.dart';
import 'child_report_sections.dart';
import 'report_common.dart';
import 'report_share.dart';

/// The weekly report card: per child screen time against last week, top apps,
/// blocked attempts and a 0–100 score, worst first. Given a [child] it reports
/// on that profile alone, in detail.
class WeeklyReportScreen extends StatefulWidget {
  const WeeklyReportScreen({
    super.key,
    required this.uid,
    this.child,
    this.familyId,
    this.weekOffset,
  });

  final String uid;
  final Child? child;
  final String? familyId;

  /// 0 = this week, -1 = last week; null picks by the day of the week.
  final int? weekOffset;

  @override
  State<WeeklyReportScreen> createState() => _WeeklyReportScreenState();
}

class _WeeklyReportScreenState extends State<WeeklyReportScreen> {
  // Sunday shows the week that is ending; other days the last full week.
  late int _offset = widget.weekOffset ?? (DateTime.now().weekday == DateTime.sunday ? 0 : -1);
  late Future<List<ChildReport>> _load = _build();
  List<ChildReport>? _loaded;
  int? _goalOverride;

  bool get _single => widget.child != null && widget.familyId != null;

  DateTime get _weekStart =>
      weekOf(DateTime.now()).start.add(Duration(days: 7 * _offset));

  Future<List<ChildReport>> _build({bool refresh = false}) async {
    final repo = WeeklyReportRepository.instance;
    final out = _single
        ? [await repo.loadChild(widget.child!, widget.familyId!, _weekStart, refresh: refresh)]
        : await repo.loadFamily(widget.uid, _weekStart, refresh: refresh);
    _loaded = out;
    return out;
  }

  void _setOffset(int o) {
    if (o == _offset) return;
    setState(() {
      _offset = o;
      _loaded = null;
      _load = _build();
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(
          _single ? '${widget.child!.name} \u00b7 weekly report' : 'Weekly report',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          IconButton(
            tooltip: 'Share report',
            icon: const Icon(Icons.ios_share_rounded),
            onPressed: () async {
              final rows = _loaded ?? await _load;
              if (rows.isEmpty || !context.mounted) return;
              final text = _single
                  ? childReportText(rows.first,
                      await WeeklyReportRepository.instance.loadExtras(rows.first),
                      goalMinutes: _goalOverride)
                  : familyReportText(weekRange(_weekStart), rows);
              if (context.mounted) showShareSheet(context, text);
            },
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () async {
          setState(() => _load = _build(refresh: true));
          await _load;
        },
        child: FutureBuilder<List<ChildReport>>(
          future: _load,
          builder: (context, snap) {
            final header = <Widget>[
              Center(
                child: SegmentedButton<int>(
                  segments: const [
                    ButtonSegment(value: -1, label: Text('Last week')),
                    ButtonSegment(value: 0, label: Text('This week')),
                  ],
                  selected: {_offset},
                  onSelectionChanged: (s) => _setOffset(s.first),
                ),
              ),
              const SizedBox(height: AppSpacing.md),
            ];
            if (snap.connectionState != ConnectionState.done) {
              return ListView(
                padding: const EdgeInsets.all(AppSpacing.md),
                children: [
                  ...header,
                  const Padding(
                    padding: EdgeInsets.all(AppSpacing.xl),
                    child: Center(child: CircularProgressIndicator()),
                  ),
                ],
              );
            }
            final rows = snap.data ?? const [];
            return ListView(
              padding: const EdgeInsets.fromLTRB(AppSpacing.md, AppSpacing.md, AppSpacing.md, AppSpacing.xxl),
              children: [
                ...header,
                if (snap.hasError)
                  const EmptyState(
                    icon: Icons.cloud_off_rounded,
                    title: 'Couldn\u2019t load the report',
                    message: 'Pull down to try again.',
                  )
                else if (rows.isEmpty)
                  const EmptyState(
                    icon: Icons.assessment_outlined,
                    title: 'Nothing to report',
                    message: 'No linked device reported this week.',
                  )
                else ...[
                  if (!_single) ...[
                    _Summary(range: weekRange(_weekStart), weeks: [for (final r in rows) r.week]),
                    const SizedBox(height: AppSpacing.lg),
                  ],
                  for (final r in rows) ...[
                    _ChildCard(
                      report: r,
                      goalMinutes: _single ? _goalOverride : null,
                      onTap: _single
                          ? null
                          : () => Navigator.of(context).push(MaterialPageRoute(
                                builder: (_) => WeeklyReportScreen(
                                  uid: widget.uid,
                                  child: r.child,
                                  familyId: r.familyId,
                                  weekOffset: _offset,
                                ),
                              )),
                    ),
                    const SizedBox(height: AppSpacing.sm),
                  ],
                  if (_single) ...[
                    Text(
                      'Week of ${weekRange(_weekStart)}. Tap the score, a day or any tag for details.',
                      style: TextStyle(fontSize: 12, color: AppColors.textSecondaryOf(context)),
                    ),
                    const SizedBox(height: AppSpacing.md),
                    ChildReportSections(
                      key: ValueKey(rows.first),
                      report: rows.first,
                      goalMinutes: _goalOverride ?? rows.first.child.dailyGoalMinutes,
                      onGoalChanged: (m) => setState(() => _goalOverride = m),
                    ),
                  ],
                  const SizedBox(height: AppSpacing.sm),
                  Text(
                    'Score: starts at 100, minus points for more than 2 h a day, use after 10 pm, '
                    'and attempts to open adult, gambling or blocked sites.',
                    style: TextStyle(fontSize: 11.5, color: AppColors.textSecondaryOf(context)),
                  ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}

class _Summary extends StatelessWidget {
  const _Summary({required this.range, required this.weeks});
  final String range;
  final List<ChildWeek> weeks;

  @override
  Widget build(BuildContext context) {
    final avgScore = weeks.fold<int>(0, (a, w) => a + w.score) ~/ weeks.length;
    final avgDaily = weeks.fold<int>(0, (a, w) => a + w.dailyAverageSeconds) ~/ weeks.length;
    final urgent = weeks.fold<int>(0, (a, w) => a + w.urgentBlocks);
    Widget stat(String value, String label) => Expanded(
          child: Column(
            children: [
              Text(value, style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w800)),
              Text(label, style: TextStyle(color: Colors.white.withValues(alpha: 0.8), fontSize: 11.5)),
            ],
          ),
        );
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        gradient: AppColors.brandGradient,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        boxShadow: AppShadow.raised,
      ),
      child: Column(
        children: [
          Text('WEEK OF ${range.toUpperCase()}',
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.75),
                fontSize: 11,
                fontWeight: FontWeight.w700,
                letterSpacing: 1,
              )),
          const SizedBox(height: AppSpacing.md),
          Row(
            children: [
              stat('$avgScore', 'Family score'),
              stat(formatUsage(avgDaily), 'Avg a day'),
              stat('$urgent', 'Unsafe attempts'),
            ],
          ),
        ],
      ),
    );
  }
}

class _ChildCard extends StatelessWidget {
  const _ChildCard({required this.report, required this.onTap, this.goalMinutes});
  final ChildReport report;
  final VoidCallback? onTap;
  final int? goalMinutes;

  @override
  Widget build(BuildContext context) {
    final week = report.week;
    final goal = goalMinutes ?? report.child.dailyGoalMinutes;
    final color = scoreColor(week.score);
    final trend = week.trend;
    final peak = week.perDay.fold<int>(1, math.max);
    final muted = AppColors.textSecondaryOf(context);
    final urgent = [for (final b in report.blocks) if (isUrgentBlock(b.category)) b];
    final other = [for (final b in report.blocks) if (!isUrgentBlock(b.category)) b];
    return Card(
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.lg),
        side: BorderSide(color: color.withValues(alpha: 0.35)),
      ),
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  InkWell(
                    customBorder: const CircleBorder(),
                    onTap: () => showScoreSheet(context, report),
                    child: SizedBox(
                      width: 52,
                      height: 52,
                      child: CustomPaint(
                        painter: _RingPainter(week.score / 100, color, AppColors.borderOf(context)),
                        child: Center(
                          child: Text('${week.score}',
                              style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16, color: color)),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(week.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
                        Text(week.grade, style: TextStyle(color: color, fontWeight: FontWeight.w600, fontSize: 12.5)),
                      ],
                    ),
                  ),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(formatUsage(week.totalSeconds),
                          style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                      if (trend != null)
                        Text(
                          '${trend >= 0 ? '\u25B2' : '\u25BC'} ${(trend.abs() * 100).round()}% vs last week',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: trend > 0.1
                                ? AppColors.danger
                                : trend < -0.1
                                    ? AppColors.success
                                    : muted,
                          ),
                        ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.md),
              SizedBox(
                height: 54,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    for (final (i, s) in week.perDay.indexed)
                      Expanded(
                        child: InkWell(
                          borderRadius: BorderRadius.circular(4),
                          onTap: () => showDaySheet(context, report, i),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 3),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.end,
                              children: [
                                Container(
                                  height: 4 + 32 * (s / peak),
                                  decoration: BoxDecoration(
                                    color: dayColor(s),
                                    borderRadius: BorderRadius.circular(3),
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text('MTWTFSS'[i], style: TextStyle(fontSize: 10, color: muted)),
                              ],
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  ReportPill(Icons.schedule_rounded, '${formatUsage(week.dailyAverageSeconds)} a day', AppColors.primary,
                      onTap: () => showDaysSheet(context, report)),
                  if (goal > 0)
                    ReportPill(
                        Icons.flag_rounded,
                        'Goal met ${goalDaysMet(week.perDay, week.daysElapsed, goal)}'
                            '/${week.daysElapsed} days',
                        AppColors.success,
                        onTap: () => showDaysSheet(context, report)),
                  if (week.lateNightSeconds >= 600)
                    ReportPill(Icons.bedtime_rounded, '${formatUsage(week.lateNightSeconds)} late night', AppColors.warning,
                        onTap: () => showLateNightSheet(context, report)),
                  if (week.urgentBlocks > 0)
                    ReportPill(Icons.gpp_bad_rounded, '${week.urgentBlocks} unsafe sites', AppColors.danger,
                        onTap: () => showBlockedSheet(context, 'Unsafe sites blocked', urgent)),
                  if (week.otherBlocks > 0)
                    ReportPill(Icons.public_off_rounded, '${week.otherBlocks} other blocks', AppColors.info,
                        onTap: () => showBlockedSheet(context, 'Other sites blocked', other)),
                  for (final a in week.topApps)
                    ReportPill(Icons.apps_rounded, '${a.name} \u00b7 ${formatUsage(a.seconds)}', const Color(0xFF7C3AED),
                        onTap: () => showAppSheet(context, report, a)),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  _RingPainter(this.fraction, this.color, this.track);
  final double fraction;
  final Color color;
  final Color track;

  @override
  void paint(Canvas canvas, Size size) {
    const stroke = 5.0;
    final rect = (Offset.zero & size).deflate(stroke / 2);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round;
    canvas.drawArc(rect, 0, math.pi * 2, false, paint..color = track);
    canvas.drawArc(rect, -math.pi / 2, math.pi * 2 * fraction, false, paint..color = color);
  }

  @override
  bool shouldRepaint(covariant _RingPainter old) =>
      old.fraction != fraction || old.color != color || old.track != track;
}
