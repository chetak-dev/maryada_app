import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../data/family_repository.dart';
import '../../data/usage_repository.dart';
import '../../models/app_usage.dart';
import '../../models/child.dart';
import '../../models/weekly_report.dart';
import '../../theme/tokens.dart';
import '../../widgets/empty_state.dart';
import '../child_detail/child_detail_screen.dart';

/// The weekly report card: per child screen time against last week, top apps,
/// blocked attempts and a 0–100 score, worst first.
class WeeklyReportScreen extends StatefulWidget {
  const WeeklyReportScreen({super.key, required this.uid});

  final String uid;

  @override
  State<WeeklyReportScreen> createState() => _WeeklyReportScreenState();
}

class _WeeklyReportScreenState extends State<WeeklyReportScreen> {
  // Sunday shows the week that is ending; other days the last full week.
  late int _offset = DateTime.now().weekday == DateTime.sunday ? 0 : -1;
  Future<List<({ChildWeek week, Child child, String familyId})>>? _load;

  @override
  void initState() {
    super.initState();
    _load = _build();
  }

  DateTime get _weekStart =>
      weekOf(DateTime.now()).start.add(Duration(days: 7 * _offset));

  Future<List<({ChildWeek week, Child child, String familyId})>> _build() async {
    final start = _weekStart;
    final prevStart = start.subtract(const Duration(days: 7));
    final end = start.add(const Duration(days: 7));
    final kids = await FamilyRepository.instance.watchMyChildren(widget.uid).first;
    // A profile silent for the whole fortnight has nothing to report.
    final active = kids.where((k) =>
        k.child.paired &&
        k.familyId.isNotEmpty &&
        k.child.devices.any((d) => d.lastSeenAt?.isAfter(prevStart) ?? false)).toList();
    final blocksByFamily = <String, List<({String childId, String category, DateTime at})>>{};
    for (final f in active.map((k) => k.familyId).toSet()) {
      blocksByFamily[f] = await UsageRepository.instance.loadBlocks(f, prevStart);
    }
    final from = usageDate(prevStart);
    final to = usageDate(end.subtract(const Duration(days: 1)));
    final now = DateTime.now();
    final out = await Future.wait(active.map((k) async {
      final days = await UsageRepository.instance.loadRange(k.familyId, k.child.id, from, to);
      final week = buildChildWeek(
        childId: k.child.id,
        name: k.child.name,
        weekStart: start,
        now: now,
        days: days,
        blocks: [
          for (final b in blocksByFamily[k.familyId] ?? const <({String childId, String category, DateTime at})>[])
            if (b.childId == k.child.id) (category: b.category, at: b.at),
        ],
      );
      return (week: week, child: k.child, familyId: k.familyId);
    }));
    out.sort((a, b) => a.week.score.compareTo(b.week.score));
    return out;
  }

  void _setOffset(int o) {
    if (o == _offset) return;
    setState(() {
      _offset = o;
      _load = _build();
    });
  }

  static const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

  String _range(DateTime start) {
    final end = start.add(const Duration(days: 6));
    return start.month == end.month
        ? '${start.day}\u2013${end.day} ${_months[end.month - 1]}'
        : '${start.day} ${_months[start.month - 1]} \u2013 ${end.day} ${_months[end.month - 1]}';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Weekly report')),
      body: RefreshIndicator(
        onRefresh: () async {
          setState(() => _load = _build());
          await _load;
        },
        child: FutureBuilder<List<({ChildWeek week, Child child, String familyId})>>(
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
                  _Summary(range: _range(_weekStart), weeks: [for (final r in rows) r.week]),
                  const SizedBox(height: AppSpacing.lg),
                  for (final r in rows) ...[
                    _ChildCard(
                      week: r.week,
                      onTap: () => Navigator.of(context).push(MaterialPageRoute(
                        builder: (_) => ChildDetailScreen(child: r.child, familyId: r.familyId),
                      )),
                    ),
                    const SizedBox(height: AppSpacing.sm),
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

Color _scoreColor(int score) => switch (score) {
      >= 85 => AppColors.success,
      >= 70 => AppColors.info,
      >= 50 => AppColors.warning,
      _ => AppColors.danger,
    };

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
  const _ChildCard({required this.week, required this.onTap});
  final ChildWeek week;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = _scoreColor(week.score);
    final trend = week.trend;
    final peak = week.perDay.fold<int>(1, math.max);
    final muted = AppColors.textSecondaryOf(context);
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
                  SizedBox(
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
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 3),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.end,
                            children: [
                              Container(
                                height: 4 + 32 * (s / peak),
                                decoration: BoxDecoration(
                                  color: s > 3 * 3600
                                      ? AppColors.danger
                                      : s > 2 * 3600
                                          ? AppColors.warning
                                          : AppColors.primary.withValues(alpha: s == 0 ? 0.15 : 0.85),
                                  borderRadius: BorderRadius.circular(3),
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text('MTWTFSS'[i], style: TextStyle(fontSize: 10, color: muted)),
                            ],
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
                  _Pill(Icons.schedule_rounded, '${formatUsage(week.dailyAverageSeconds)} a day', AppColors.primary),
                  if (week.lateNightSeconds >= 600)
                    _Pill(Icons.bedtime_rounded, '${formatUsage(week.lateNightSeconds)} late night', AppColors.warning),
                  if (week.urgentBlocks > 0)
                    _Pill(Icons.gpp_bad_rounded, '${week.urgentBlocks} unsafe sites', AppColors.danger),
                  if (week.otherBlocks > 0)
                    _Pill(Icons.public_off_rounded, '${week.otherBlocks} other blocks', AppColors.info),
                  for (final a in week.topApps)
                    _Pill(Icons.apps_rounded, '${a.name} \u00b7 ${formatUsage(a.seconds)}', const Color(0xFF7C3AED)),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill(this.icon, this.label, this.color);
  final IconData icon;
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(AppRadius.pill),
        ),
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
          ],
        ),
      );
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
