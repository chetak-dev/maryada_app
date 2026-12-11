import 'dart:async';

import 'package:flutter/material.dart';

import '../../data/usage_repository.dart';
import '../../models/app_usage.dart';
import '../../theme/tokens.dart';
import '../../widgets/empty_state.dart';
import '../app_rules/app_rules_screen.dart';

enum _Range { day, week }

/// A child's app usage: today or a week, hour/day chart, categories and apps.
class AppUsageScreen extends StatefulWidget {
  const AppUsageScreen({
    super.key,
    required this.childName,
    required this.familyId,
    required this.childId,
    this.deviceId,
    this.deviceLabel,
    this.platform,
  });

  final String childName;
  final String familyId;
  final String childId;

  /// Limits the view to one device; null sums every device on the profile.
  final String? deviceId;
  final String? deviceLabel;
  final String? platform;

  @override
  State<AppUsageScreen> createState() => _AppUsageScreenState();
}

class _AppUsageScreenState extends State<AppUsageScreen> {
  _Range _range = _Range.day;
  late DateTime _anchor = _today();
  late Stream<List<UsageDay>> _stream = _watch();
  Timer? _clock;

  static DateTime _today() {
    final n = DateTime.now();
    return DateTime(n.year, n.month, n.day);
  }

  List<DateTime> get _dates => _range == _Range.day
      ? [_anchor]
      : [for (var i = 6; i >= 0; i--) DateTime(_anchor.year, _anchor.month, _anchor.day - i)];

  Stream<List<UsageDay>> _watch() {
    final dates = _dates;
    return UsageRepository.instance.watchRange(
        widget.familyId, widget.childId, usageDate(dates.first), usageDate(dates.last));
  }

  @override
  void initState() {
    super.initState();
    _clock = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _clock?.cancel();
    super.dispose();
  }

  void _set({_Range? range, DateTime? anchor}) => setState(() {
        _range = range ?? _range;
        _anchor = anchor ?? _anchor;
        _stream = _watch();
      });

  void _shift(int direction) {
    final step = _range == _Range.day ? 1 : 7;
    final next = DateTime(_anchor.year, _anchor.month, _anchor.day + step * direction);
    if (next.isAfter(_today())) return;
    _set(anchor: next);
  }

  static const _weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  static const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

  String _dayLabel(DateTime d) {
    final today = _today();
    if (d == today) return 'Today';
    if (d == DateTime(today.year, today.month, today.day - 1)) return 'Yesterday';
    return '${_weekdays[d.weekday - 1]} ${d.day} ${_months[d.month - 1]}';
  }

  String get _rangeLabel {
    if (_range == _Range.day) return _dayLabel(_anchor);
    final first = _dates.first;
    return '${first.day} ${_months[first.month - 1]} \u2013 ${_anchor.day} ${_months[_anchor.month - 1]}';
  }

  @override
  Widget build(BuildContext context) {
    final secondary = AppColors.textSecondaryOf(context);
    return Scaffold(
      appBar: AppBar(
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('App usage'),
          Text(
            widget.deviceLabel == null ? widget.childName : '${widget.childName} \u00b7 ${widget.deviceLabel}',
            style: TextStyle(fontSize: 12, color: secondary, fontWeight: FontWeight.w500),
          ),
        ]),
      ),
      body: StreamBuilder<List<UsageDay>>(
        stream: _stream,
        builder: (context, snap) {
          final all = snap.data ?? const <UsageDay>[];
          final days = widget.deviceId == null ? all : all.where((d) => d.deviceId == widget.deviceId).toList();
          final summary = UsageSummary(days);
          final dates = [for (final d in _dates) usageDate(d)];
          final controls = _controls();
          if (snap.hasError) {
            return Column(children: [controls, const Expanded(child: EmptyState(
              icon: Icons.error_outline_rounded, title: 'Couldn\u2019t load app usage', color: AppColors.danger))]);
          }
          if (!snap.hasData) {
            return Column(children: [controls, const Expanded(child: Center(child: CircularProgressIndicator()))]);
          }
          if (summary.totalSeconds == 0) {
            return Column(children: [
              controls,
              const Expanded(child: EmptyState(
                icon: Icons.insights_rounded,
                title: 'No app usage yet',
                message: 'Usage appears once the child\u2019s phone runs the latest Maryada with Usage access on. '
                    'It updates about every 15 minutes.',
              )),
            ]);
          }
          final overview = [
            _totalCard(summary, dates),
            const SizedBox(height: AppSpacing.md),
            _chartCard(summary, dates),
            if (summary.categories.isNotEmpty) ...[
              const SizedBox(height: AppSpacing.md),
              _categoriesCard(summary),
            ],
          ];
          final apps = _appsCard(summary, dates);
          return LayoutBuilder(builder: (context, box) {
            final wide = box.maxWidth >= 760;
            return ListView(
              padding: const EdgeInsets.fromLTRB(AppSpacing.md, 0, AppSpacing.md, AppSpacing.xxl),
              children: [
                controls,
                if (wide)
                  Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Expanded(flex: 5, child: Column(children: overview)),
                    const SizedBox(width: AppSpacing.md),
                    Expanded(flex: 6, child: apps),
                  ])
                else ...[
                  ...overview,
                  const SizedBox(height: AppSpacing.md),
                  apps,
                ],
              ],
            );
          });
        },
      ),
    );
  }

  Widget _controls() {
    final atToday = _anchor == _today();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: AppSpacing.md,
        runSpacing: AppSpacing.sm,
        children: [
          SegmentedButton<_Range>(
            segments: const [
              ButtonSegment(value: _Range.day, label: Text('Day'), icon: Icon(Icons.today_rounded)),
              ButtonSegment(value: _Range.week, label: Text('Week'), icon: Icon(Icons.date_range_rounded)),
            ],
            selected: {_range},
            showSelectedIcon: false,
            onSelectionChanged: (s) => _set(range: s.first, anchor: _today()),
          ),
          Row(mainAxisSize: MainAxisSize.min, children: [
            IconButton(
              tooltip: 'Previous',
              onPressed: () => _shift(-1),
              icon: const Icon(Icons.chevron_left_rounded),
            ),
            ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 110),
              child: Text(_rangeLabel, textAlign: TextAlign.center,
                  style: const TextStyle(fontWeight: FontWeight.w700)),
            ),
            IconButton(
              tooltip: 'Next',
              onPressed: atToday ? null : () => _shift(1),
              icon: const Icon(Icons.chevron_right_rounded),
            ),
          ]),
        ],
      ),
    );
  }

  Widget _card({required Widget child, EdgeInsets padding = const EdgeInsets.all(AppSpacing.md)}) =>
      Card(margin: EdgeInsets.zero, child: Padding(padding: padding, child: child));

  Widget _cardTitle(String text) => Padding(
        padding: const EdgeInsets.only(bottom: AppSpacing.sm),
        child: Text(text.toUpperCase(), style: TextStyle(
          color: AppColors.textSecondaryOf(context),
          fontSize: 12,
          fontWeight: FontWeight.w700,
          letterSpacing: 1.1,
        )),
      );

  Widget _totalCard(UsageSummary s, List<String> dates) {
    final secondary = AppColors.textSecondaryOf(context);
    final top = s.apps.isEmpty ? null : s.apps.first;
    final updated = s.updatedAt;
    final activeDays = s.perDate(dates).where((v) => v > 0).length;
    return _card(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      _cardTitle(_range == _Range.day ? 'Screen time' : 'Screen time this week'),
      Text(formatUsage(s.totalSeconds),
          style: const TextStyle(fontSize: 34, fontWeight: FontWeight.w800, letterSpacing: -0.5)),
      const SizedBox(height: 4),
      Wrap(spacing: AppSpacing.md, runSpacing: 4, children: [
        if (_range == _Range.week && activeDays > 0)
          _fact(Icons.functions_rounded, 'Daily average ${formatUsage(s.totalSeconds ~/ activeDays)}'),
        if (top != null) _fact(Icons.star_rounded, 'Most used: ${top.name}'),
        if (updated != null) _fact(Icons.sync_rounded, 'Updated ${_ago(updated)}'),
      ]),
      if (updated != null && _range == _Range.day && _anchor == _today()) ...[
        const SizedBox(height: AppSpacing.sm),
        Text('Updates about every 15 minutes while the phone is in use.',
            style: TextStyle(color: secondary, fontSize: 12)),
      ],
    ]));
  }

  Widget _fact(IconData icon, String text) => Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 15, color: AppColors.textSecondaryOf(context)),
        const SizedBox(width: 4),
        Text(text, style: TextStyle(color: AppColors.textSecondaryOf(context), fontSize: 13)),
      ]);

  static String _ago(DateTime at) {
    final d = DateTime.now().difference(at);
    if (d.inMinutes < 1) return 'just now';
    if (d.inMinutes < 60) return '${d.inMinutes} min ago';
    if (d.inHours < 24) return '${d.inHours} h ago';
    return '${d.inDays} d ago';
  }

  Widget _chartCard(UsageSummary s, List<String> dates) {
    final day = _range == _Range.day;
    final values = day ? s.hourlySeconds : s.perDate(dates);
    final labels = day
        ? [for (var h = 0; h < 24; h++) h % 6 == 0 ? _hourLabel(h) : '']
        : [for (final d in _dates) _weekdays[d.weekday - 1]];
    final tips = day
        ? [for (var h = 0; h < 24; h++) '${_hourLabel(h)}\u2013${_hourLabel((h + 1) % 24)}: ${formatUsage(values[h])}']
        : [for (var i = 0; i < 7; i++) '${_dayLabel(_dates[i])}: ${formatUsage(values[i])}'];
    return _card(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      _cardTitle(day ? 'By hour' : 'By day'),
      _BarChart(values: values, labels: labels, tooltips: tips,
          highlight: day ? null : (_anchor == _today() ? 6 : null)),
    ]));
  }

  static String _hourLabel(int h) => h == 0 ? '12 am' : h < 12 ? '$h am' : h == 12 ? '12 pm' : '${h - 12} pm';

  static const _categoryColors = <String, Color>{
    'social': Color(0xFF0891B2),
    'video': Color(0xFFDC2626),
    'games': Color(0xFF7C3AED),
    'audio': Color(0xFFDB2777),
    'productivity': Color(0xFF16A34A),
    'photos': Color(0xFFCA8A04),
    'news': Color(0xFF0D9488),
    'maps': Color(0xFFEA580C),
  };

  Widget _categoriesCard(UsageSummary s) {
    final total = s.totalSeconds == 0 ? 1 : s.totalSeconds;
    final cats = s.categories;
    return _card(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      _cardTitle('Categories'),
      ClipRRect(
        borderRadius: BorderRadius.circular(AppRadius.pill),
        child: SizedBox(
          height: 10,
          child: Row(children: [
            for (final c in cats)
              Expanded(
                flex: (c.value * 1000 ~/ total).clamp(1, 1000),
                child: ColoredBox(color: _categoryColors[c.key] ?? AppColors.textMuted),
              ),
          ]),
        ),
      ),
      const SizedBox(height: AppSpacing.md),
      for (final c in cats)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(children: [
            Container(width: 10, height: 10, decoration: BoxDecoration(
              color: _categoryColors[c.key] ?? AppColors.textMuted, shape: BoxShape.circle)),
            const SizedBox(width: AppSpacing.sm),
            Expanded(child: Text(usageCategoryLabel(c.key))),
            Text(formatUsage(c.value), style: const TextStyle(fontWeight: FontWeight.w600)),
            SizedBox(
              width: 48,
              child: Text('${(c.value * 100 / total).round()}%', textAlign: TextAlign.end,
                  style: TextStyle(color: AppColors.textSecondaryOf(context), fontSize: 12)),
            ),
          ]),
        ),
    ]));
  }

  Widget _appsCard(UsageSummary s, List<String> dates) {
    final apps = s.apps;
    final max = apps.isEmpty ? 1 : apps.first.seconds;
    final border = AppColors.borderOf(context);
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(AppSpacing.md, AppSpacing.md, AppSpacing.md, 0),
          child: _cardTitle('Apps (${apps.length})'),
        ),
        for (var i = 0; i < apps.length; i++) ...[
          if (i > 0) Divider(height: 1, indent: 72, color: border),
          _appRow(apps[i], max, s, dates),
        ],
      ]),
    );
  }

  Widget _appRow(UsageApp a, int max, UsageSummary s, List<String> dates) {
    final tint = AppColors.avatarFor(a.packageName);
    final secondary = AppColors.textSecondaryOf(context);
    final details = [
      if (a.opens > 0) 'Opened ${a.opens} time${a.opens == 1 ? '' : 's'}',
      if (_range == _Range.day && a.lastUsedAt != null) 'last at ${_clockTime(a.lastUsedAt!)}',
    ].join(' \u00b7 ');
    return InkWell(
      onTap: () => _showApp(a, s, dates),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(AppSpacing.md, 12, AppSpacing.md, 12),
        child: Row(children: [
          Container(
            width: 40,
            height: 40,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: tint.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(AppRadius.sm),
            ),
            child: Text(a.name.characters.first.toUpperCase(),
                style: TextStyle(color: tint, fontWeight: FontWeight.w800, fontSize: 18)),
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(child: Text(a.name, maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15))),
                Text(formatUsage(a.seconds), style: const TextStyle(fontWeight: FontWeight.w700)),
              ]),
              const SizedBox(height: 6),
              ClipRRect(
                borderRadius: BorderRadius.circular(AppRadius.pill),
                child: LinearProgressIndicator(
                  value: a.seconds / max,
                  minHeight: 5,
                  color: tint,
                  backgroundColor: tint.withValues(alpha: 0.12),
                ),
              ),
              if (details.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(details, style: TextStyle(color: secondary, fontSize: 12)),
              ],
            ]),
          ),
        ]),
      ),
    );
  }

  static String _clockTime(DateTime t) {
    final h = t.hour % 12 == 0 ? 12 : t.hour % 12;
    return '$h:${t.minute.toString().padLeft(2, '0')} ${t.hour < 12 ? 'am' : 'pm'}';
  }

  void _showApp(UsageApp a, UsageSummary s, List<String> dates) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      constraints: const BoxConstraints(maxWidth: 560),
      builder: (ctx) {
        final secondary = AppColors.textSecondaryOf(ctx);
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(AppSpacing.lg, 0, AppSpacing.lg, AppSpacing.lg),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text(a.name, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
              Text('${usageCategoryLabel(a.category)} \u00b7 ${a.packageName}',
                  style: TextStyle(color: secondary, fontSize: 12)),
              const SizedBox(height: AppSpacing.md),
              Row(children: [
                Expanded(child: _stat(_range == _Range.day ? 'Time today' : 'Time this week', formatUsage(a.seconds))),
                Expanded(child: _stat('Opened', '${a.opens}\u00d7')),
                if (a.lastUsedAt != null) Expanded(child: _stat('Last used', _clockTime(a.lastUsedAt!))),
              ]),
              if (_range == _Range.week) ...[
                const SizedBox(height: AppSpacing.md),
                _BarChart(
                  values: s.appPerDate(a.packageName, dates),
                  labels: [for (final d in _dates) _weekdays[d.weekday - 1]],
                  tooltips: [
                    for (var i = 0; i < 7; i++)
                      '${_dayLabel(_dates[i])}: ${formatUsage(s.appPerDate(a.packageName, dates)[i])}',
                  ],
                  height: 110,
                ),
              ],
              const SizedBox(height: AppSpacing.lg),
              FilledButton.icon(
                onPressed: () {
                  Navigator.pop(ctx);
                  Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => AppRulesScreen(
                      childName: widget.childName,
                      familyId: widget.familyId,
                      childId: widget.childId,
                      deviceId: widget.deviceId,
                      deviceLabel: widget.deviceLabel,
                      platform: widget.platform,
                    ),
                  ));
                },
                icon: const Icon(Icons.tune_rounded),
                label: const Text('Block or limit in App rules'),
              ),
            ]),
          ),
        );
      },
    );
  }

  Widget _stat(String label, String value) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(value, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
        Text(label, style: TextStyle(color: AppColors.textSecondaryOf(context), fontSize: 12)),
      ]);
}

/// Simple vertical bars; drawn with plain widgets so it renders the same on web.
class _BarChart extends StatelessWidget {
  const _BarChart({
    required this.values,
    required this.labels,
    required this.tooltips,
    this.highlight,
    this.height = 150,
  });

  final List<int> values;
  final List<String> labels;
  final List<String> tooltips;
  final int? highlight;
  final double height;

  @override
  Widget build(BuildContext context) {
    final max = values.fold(0, (m, v) => v > m ? v : m);
    final muted = AppColors.textSecondaryOf(context);
    final track = AppColors.surfaceMutedOf(context);
    final peakMinutes = (max / 60).ceil();
    return Column(children: [
      Align(
        alignment: Alignment.centerRight,
        child: Text(max == 0 ? '' : 'Peak ${formatUsage(max)}', style: TextStyle(color: muted, fontSize: 11)),
      ),
      const SizedBox(height: 4),
      SizedBox(
        height: height,
        child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          for (var i = 0; i < values.length; i++)
            Expanded(
              child: Tooltip(
                message: tooltips[i],
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: values.length > 12 ? 1.5 : 6),
                  child: Stack(alignment: Alignment.bottomCenter, children: [
                    Container(decoration: BoxDecoration(
                      color: track, borderRadius: BorderRadius.circular(4))),
                    FractionallySizedBox(
                      heightFactor: max == 0 || peakMinutes == 0 ? 0 : (values[i] / max).clamp(0.0, 1.0),
                      child: Container(decoration: BoxDecoration(
                        color: highlight == null || highlight == i
                            ? AppColors.primary
                            : AppColors.primary.withValues(alpha: 0.55),
                        borderRadius: BorderRadius.circular(4),
                      )),
                    ),
                  ]),
                ),
              ),
            ),
        ]),
      ),
      const SizedBox(height: 6),
      Row(children: [
        for (final l in labels)
          Expanded(
            child: Text(l, textAlign: TextAlign.center, maxLines: 1, overflow: TextOverflow.visible, softWrap: false,
                style: TextStyle(color: muted, fontSize: 11)),
          ),
      ]),
    ]);
  }
}
