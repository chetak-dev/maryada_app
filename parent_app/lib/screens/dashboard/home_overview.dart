import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../data/family_repository.dart';
import '../../data/usage_repository.dart';
import '../../models/app_usage.dart';
import '../../models/child.dart';
import '../../services/urgent_alerts.dart';
import '../../theme/tokens.dart';
import '../report/weekly_report_screen.dart';

/// Home infographics: how protected the family is right now, unread urgent
/// alerts, and today's screen time per child.
class HomeOverview extends StatefulWidget {
  const HomeOverview({super.key, required this.uid, this.onOpenAlerts});

  final String uid;
  final VoidCallback? onOpenAlerts;

  @override
  State<HomeOverview> createState() => _HomeOverviewState();
}

class _HomeOverviewState extends State<HomeOverview> {
  late final Stream<List<({Child child, String familyId})>> _kids =
      FamilyRepository.instance.watchMyChildren(widget.uid);

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<({Child child, String familyId})>>(
      stream: _kids,
      builder: (context, snap) {
        final kids = snap.data ?? const <({Child child, String familyId})>[];
        final devices = [for (final k in kids) ...k.child.devices];
        final ok = devices.where((d) => d.severity == 0).length;
        final quiet = devices.where((d) => d.severity == 1).length;
        final attention = devices.where((d) => d.severity == 2).length;
        final removed = devices.where((d) => d.severity >= 3).length;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Today', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: AppSpacing.sm),
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    flex: 3,
                    child: _ProtectionCard(
                      ok: ok,
                      quiet: quiet,
                      attention: attention,
                      removed: removed,
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    flex: 2,
                    child: _UrgentTile(onTap: widget.onOpenAlerts),
                  ),
                ],
              ),
            ),
            if (kids.isNotEmpty) ...[
              const SizedBox(height: AppSpacing.sm),
              _ScreenTimeCard(kids: kids),
              const SizedBox(height: AppSpacing.sm),
              _WeeklyReportBanner(uid: widget.uid),
            ],
          ],
        );
      },
    );
  }
}

class _WeeklyReportBanner extends StatelessWidget {
  const _WeeklyReportBanner({required this.uid});
  final String uid;

  @override
  Widget build(BuildContext context) {
    final sunday = DateTime.now().weekday == DateTime.sunday;
    const color = Color(0xFFEA580C);
    return Card(
      clipBehavior: Clip.antiAlias,
      color: Color.alphaBlend(color.withValues(alpha: 0.08), AppColors.surfaceOf(context)),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.lg),
        side: BorderSide(color: color.withValues(alpha: 0.3)),
      ),
      child: InkWell(
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => WeeklyReportScreen(uid: uid)),
        ),
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.md),
          child: Row(
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(AppRadius.md),
                ),
                child: const Icon(Icons.assessment_rounded, color: color),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(sunday ? 'Your weekly report is ready' : 'Weekly report',
                        style: const TextStyle(fontWeight: FontWeight.w700)),
                    Text('Scores, screen-time trends and unsafe attempts',
                        style: TextStyle(fontSize: 12, color: AppColors.textSecondaryOf(context))),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right_rounded, color: color),
            ],
          ),
        ),
      ),
    );
  }
}

class _ProtectionCard extends StatelessWidget {
  const _ProtectionCard({
    required this.ok,
    required this.quiet,
    required this.attention,
    required this.removed,
  });

  final int ok;
  final int quiet;
  final int attention;
  final int removed;

  @override
  Widget build(BuildContext context) {
    final total = ok + quiet + attention + removed;
    final segments = [
      (ok, AppColors.success, 'Safe'),
      (quiet, AppColors.info, 'Silent'),
      (attention, AppColors.warning, 'Needs fix'),
      (removed, AppColors.danger, 'Off'),
    ];
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.md),
        child: Row(
          children: [
            SizedBox(
              width: 64,
              height: 64,
              child: CustomPaint(
                painter: _DonutPainter(
                  [for (final (n, c, _) in segments) (n, c)],
                  track: AppColors.borderOf(context),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: FittedBox(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text('$ok/$total',
                            style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
                        Text('safe',
                            style: TextStyle(fontSize: 10.5, color: AppColors.textSecondaryOf(context))),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: AppSpacing.sm + 4),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Devices', style: TextStyle(fontWeight: FontWeight.w700)),
                  const SizedBox(height: 4),
                  if (total == 0)
                    Text('No devices linked yet',
                        style: TextStyle(fontSize: 12, color: AppColors.textSecondaryOf(context)))
                  else
                    for (final (n, c, label) in segments)
                      if (n > 0)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Row(
                            children: [
                              Container(
                                width: 8,
                                height: 8,
                                decoration: BoxDecoration(color: c, shape: BoxShape.circle),
                              ),
                              const SizedBox(width: 6),
                              Flexible(
                                child: Text('$n $label',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                              ),
                            ],
                          ),
                        ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DonutPainter extends CustomPainter {
  _DonutPainter(this.segments, {required this.track});

  final List<(int, Color)> segments;
  final Color track;

  @override
  void paint(Canvas canvas, Size size) {
    const stroke = 9.0;
    final rect = Offset.zero & size;
    final arc = rect.deflate(stroke / 2);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.butt;
    canvas.drawArc(arc, 0, math.pi * 2, false, paint..color = track);
    final total = segments.fold<int>(0, (a, s) => a + s.$1);
    if (total == 0) return;
    var start = -math.pi / 2;
    for (final (n, color) in segments) {
      if (n == 0) continue;
      final sweep = math.pi * 2 * n / total;
      canvas.drawArc(arc, start, sweep, false, paint..color = color);
      start += sweep;
    }
  }

  @override
  bool shouldRepaint(covariant _DonutPainter old) =>
      old.track != track || old.segments.toString() != segments.toString();
}

class _UrgentTile extends StatelessWidget {
  const _UrgentTile({this.onTap});
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: UrgentAlerts.instance.unread,
      builder: (context, unread, _) {
        final color = unread > 0 ? AppColors.danger : AppColors.success;
        return Card(
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.all(AppSpacing.md),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(unread > 0 ? Icons.gpp_maybe_rounded : Icons.verified_user_rounded, color: color),
                  const SizedBox(height: 6),
                  Text('$unread',
                      style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800, color: color, height: 1.1)),
                  Text(
                    unread == 1 ? 'urgent alert' : 'urgent alerts',
                    style: TextStyle(fontSize: 12, color: AppColors.textSecondaryOf(context)),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _ScreenTimeCard extends StatefulWidget {
  const _ScreenTimeCard({required this.kids});
  final List<({Child child, String familyId})> kids;

  @override
  State<_ScreenTimeCard> createState() => _ScreenTimeCardState();
}

class _ScreenTimeCardState extends State<_ScreenTimeCard> {
  static const _shown = 5;
  // Bars share one scale so children compare at a glance.
  static const _scaleSeconds = 4 * 3600;

  final _seconds = <String, int>{};
  final _subs = <String, StreamSubscription<List<UsageDay>>>{};
  String _date = usageDate(DateTime.now());

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(covariant _ScreenTimeCard old) {
    super.didUpdateWidget(old);
    _sync();
  }

  @override
  void dispose() {
    for (final s in _subs.values) {
      s.cancel();
    }
    super.dispose();
  }

  /// Only children heard from in the last day can have screen time today.
  void _sync() {
    final today = usageDate(DateTime.now());
    if (today != _date) {
      for (final s in _subs.values) {
        s.cancel();
      }
      _subs.clear();
      _seconds.clear();
      _date = today;
    }
    final cutoff = DateTime.now().subtract(const Duration(days: 1));
    final active = {
      for (final k in widget.kids)
        if (k.familyId.isNotEmpty &&
            k.child.devices.any((d) => d.lastSeenAt?.isAfter(cutoff) ?? false))
          k.child.id: k.familyId,
    };
    for (final id in _subs.keys.where((id) => !active.containsKey(id)).toList()) {
      _subs.remove(id)?.cancel();
      _seconds.remove(id);
    }
    for (final e in active.entries) {
      _subs.putIfAbsent(
        e.key,
        () => UsageRepository.instance.watchRange(e.value, e.key, _date, _date).listen((days) {
          if (mounted) setState(() => _seconds[e.key] = UsageSummary(days).totalSeconds);
        }, onError: (_) {}),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final names = {for (final k in widget.kids) k.child.id: k.child.name};
    final used = _seconds.entries.where((e) => e.value > 0).toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Row(
              children: [
                Icon(Icons.hourglass_bottom_rounded, size: 18, color: AppColors.primary),
                SizedBox(width: 6),
                Expanded(
                  child: Text('Screen time today', style: TextStyle(fontWeight: FontWeight.w700)),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            if (used.isEmpty)
              Text('No screen time reported yet today.',
                  style: TextStyle(fontSize: 12.5, color: AppColors.textSecondaryOf(context)))
            else ...[
              for (final e in used.take(_shown))
                _UsageBar(name: names[e.key] ?? 'Child', seconds: e.value, scale: _scaleSeconds),
              if (used.length > _shown)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text('+${used.length - _shown} more in Activity',
                      style: TextStyle(fontSize: 12, color: AppColors.textSecondaryOf(context))),
                ),
            ],
          ],
        ),
      ),
    );
  }
}

class _UsageBar extends StatelessWidget {
  const _UsageBar({required this.name, required this.seconds, required this.scale});
  final String name;
  final int seconds;
  final int scale;

  @override
  Widget build(BuildContext context) {
    final fraction = (seconds / scale).clamp(0.0, 1.0);
    final color = seconds > 3 * 3600
        ? AppColors.danger
        : seconds > 2 * 3600
            ? AppColors.warning
            : AppColors.primary;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          SizedBox(
            width: 76,
            child: Text(name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
          ),
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(AppRadius.pill),
              child: LinearProgressIndicator(
                value: fraction,
                minHeight: 10,
                color: color,
                backgroundColor: AppColors.surfaceMutedOf(context),
              ),
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          SizedBox(
            width: 64,
            child: Text(
              formatUsage(seconds),
              textAlign: TextAlign.right,
              style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );
  }
}
