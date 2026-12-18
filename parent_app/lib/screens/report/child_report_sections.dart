import 'package:flutter/material.dart';

import '../../data/call_history_repository.dart';
import '../../data/family_repository.dart';
import '../../data/weekly_report_repository.dart';
import '../../models/activity.dart';
import '../../models/app_usage.dart';
import '../../models/device.dart';
import '../../models/weekly_report.dart';
import '../../theme/tokens.dart';
import '../../widgets/access_scope.dart';
import '../../widgets/feedback.dart';
import '../activity/activity_screen.dart';
import '../call_history/call_history_screen.dart';
import '../chat_history/chat_history_screen.dart';
import '../youtube_history/youtube_history_screen.dart';
import 'report_common.dart';

/// Everything under a single child's report card. The sections built from the
/// report itself show at once; the activity feeds load after, in one batch, so
/// the page never waits on them.
class ChildReportSections extends StatefulWidget {
  const ChildReportSections({
    super.key,
    required this.report,
    required this.goalMinutes,
    this.onGoalChanged,
  });
  final ChildReport report;
  final int goalMinutes;
  final ValueChanged<int>? onGoalChanged;

  @override
  State<ChildReportSections> createState() => _ChildReportSectionsState();
}

class _ChildReportSectionsState extends State<ChildReportSections> {
  late final Future<ReportExtras> _extras = WeeklyReportRepository.instance.loadExtras(widget.report);
  late int _goal = widget.goalMinutes;

  ChildReport get r => widget.report;

  void _open(Widget screen) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => screen));

  @override
  Widget build(BuildContext context) {
    const gap = SizedBox(height: AppSpacing.sm);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _goalSection(),
        gap,
        _trendSection(),
        gap,
        _safetySection(),
        gap,
        _blockedSection(),
        gap,
        _healthSection(),
        gap,
        _categorySection(),
        FutureBuilder<ReportExtras>(
          future: _extras,
          builder: (context, snap) {
            if (snap.connectionState != ConnectionState.done) {
              return const Padding(
                padding: EdgeInsets.symmetric(vertical: AppSpacing.lg),
                child: Center(child: CircularProgressIndicator()),
              );
            }
            final x = snap.data ?? const ReportExtras();
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final s in [
                  _bedtimeSection(x),
                  _youtubeSection(x),
                  _webSection(x),
                  _callsSection(x),
                ])
                  if (s != null) ...[gap, s],
              ],
            );
          },
        ),
      ],
    );
  }

  // ---- Goal ---------------------------------------------------------------

  Widget _goalSection() {
    final canEdit = AccessScope.of(context);
    final w = r.week;
    final edit = canEdit
        ? TextButton(onPressed: _editGoal, child: Text(_goal > 0 ? 'Change' : 'Set goal'))
        : null;
    if (_goal <= 0) {
      return ReportSection(
        icon: Icons.flag_rounded,
        color: AppColors.success,
        title: 'Daily goal',
        trailing: edit,
        children: [emptyLine(context, 'No daily screen-time goal set.')],
      );
    }
    final met = goalDaysMet(w.perDay, w.daysElapsed, _goal);
    return ReportSection(
      icon: Icons.flag_rounded,
      color: AppColors.success,
      title: 'Daily goal \u00b7 ${formatUsage(_goal * 60)}',
      trailing: edit,
      children: [
        Text('Met on $met of ${w.daysElapsed} days',
            style: TextStyle(
              fontWeight: FontWeight.w700,
              color: met == w.daysElapsed ? AppColors.success : AppColors.warning,
            )),
        const SizedBox(height: AppSpacing.sm),
        Row(
          children: [
            for (final (i, s) in w.perDay.indexed)
              Expanded(
                child: Column(
                  children: [
                    Icon(
                      i >= w.daysElapsed
                          ? Icons.radio_button_unchecked_rounded
                          : s <= _goal * 60
                              ? Icons.check_circle_rounded
                              : Icons.cancel_rounded,
                      size: 20,
                      color: i >= w.daysElapsed
                          ? AppColors.borderOf(context)
                          : s <= _goal * 60
                              ? AppColors.success
                              : AppColors.danger,
                    ),
                    Text('MTWTFSS'[i],
                        style: TextStyle(fontSize: 10, color: AppColors.textSecondaryOf(context))),
                  ],
                ),
              ),
          ],
        ),
        const SizedBox(height: AppSpacing.xs),
      ],
    );
  }

  Future<void> _editGoal() async {
    const options = [0, 30, 60, 90, 120, 150, 180, 240, 300];
    final picked = await showReportSheetPicker(context, _goal, options);
    if (picked == null || picked == _goal || !mounted) return;
    final previous = _goal;
    setState(() => _goal = picked);
    widget.onGoalChanged?.call(picked);
    try {
      await FamilyRepository.instance.setDailyGoal(r.familyId, r.child.id, picked);
    } catch (e) {
      if (!mounted) return;
      setState(() => _goal = previous);
      widget.onGoalChanged?.call(previous);
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Couldn\u2019t save the goal \u2014 ${friendlyError(e)}')));
    }
  }

  // ---- Trend --------------------------------------------------------------

  Widget _trendSection() {
    final weeks = r.history;
    final peak = weeks.fold<int>(1, (a, w) => w.totalSeconds > a ? w.totalSeconds : a);
    final muted = AppColors.textSecondaryOf(context);
    return ReportSection(
      icon: Icons.show_chart_rounded,
      color: AppColors.primary,
      title: 'Last ${weeks.length} weeks',
      children: [
        SizedBox(
          height: 120,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              for (final w in weeks)
                Expanded(
                  child: InkWell(
                    borderRadius: BorderRadius.circular(6),
                    onTap: () => _showWeek(w),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          Text('${w.score}',
                              style: TextStyle(fontWeight: FontWeight.w800, color: scoreColor(w.score))),
                          const SizedBox(height: 2),
                          Container(
                            height: 4 + 60 * (w.totalSeconds / peak),
                            decoration: BoxDecoration(
                              color: identical(w, weeks.last)
                                  ? AppColors.primary
                                  : AppColors.primary.withValues(alpha: 0.35),
                              borderRadius: BorderRadius.circular(4),
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text('${w.weekStart.day} ${monthNames[w.weekStart.month - 1]}',
                              style: TextStyle(fontSize: 10.5, color: muted)),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(top: AppSpacing.xs, bottom: AppSpacing.xs),
          child: Text('Bars show screen time; numbers are the week\u2019s score.',
              style: TextStyle(fontSize: 11, color: muted)),
        ),
      ],
    );
  }

  void _showWeek(ChildWeek w) => showReportSheet(
        context,
        title: 'Week of ${weekRange(w.weekStart)}',
        subtitle: '${w.grade} \u00b7 score ${w.score}',
        children: [
          reportRow(context, 'Screen time', formatUsage(w.totalSeconds)),
          reportRow(context, 'Average a day', formatUsage(w.dailyAverageSeconds)),
          reportRow(context, 'Late night', formatUsage(w.lateNightSeconds)),
          reportRow(context, 'Unsafe sites blocked', '${w.urgentBlocks}',
              color: w.urgentBlocks > 0 ? AppColors.danger : null),
          reportRow(context, 'Other sites blocked', '${w.otherBlocks}'),
          for (final a in w.topApps) reportRow(context, a.name, formatUsage(a.seconds)),
        ],
      );

  // ---- Safety alerts ------------------------------------------------------

  static const _safetyTypes = [
    AlertType.unsafeMessage,
    AlertType.unsafeVideo,
    AlertType.unsafeSearch,
    AlertType.appInstalled,
    AlertType.vpnActive,
    AlertType.tamper,
    AlertType.safeBrowsingDisabled,
    AlertType.updatePending,
  ];

  Widget _safetySection() {
    final byType = <AlertType, List<WeekAlert>>{
      for (final t in _safetyTypes) t: [for (final a in r.alerts) if (a.type == t) a],
    }..removeWhere((_, v) => v.isEmpty);
    return ReportSection(
      icon: Icons.shield_rounded,
      color: AppColors.danger,
      title: 'Safety alerts',
      children: [
        if (byType.isEmpty)
          emptyLine(context, 'No safety alerts this week.')
        else
          for (final e in byType.entries)
            reportRow(context, e.key.label, '${e.value.length}',
                color: e.key.color, onTap: () => _showAlerts(e.key.label, e.value)),
      ],
    );
  }

  void _showAlerts(String title, List<WeekAlert> alerts) => showReportSheet(
        context,
        title: title,
        subtitle: '${alerts.length} this week',
        children: [
          for (final a in alerts)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(a.type.icon, color: a.type.color),
              title: Text(a.detail.isEmpty ? a.type.label : a.detail,
                  maxLines: 3, overflow: TextOverflow.ellipsis),
              subtitle: Text([
                whenLabel(a.at),
                if (a.category.isNotEmpty) blockLabel(a.category),
                if (a.deviceName.isNotEmpty) a.deviceName,
              ].join(' \u00b7 ')),
            ),
        ],
      );

  // ---- Blocked websites ---------------------------------------------------

  Widget _blockedSection() {
    final groups = groupBlocks(r.blocks);
    return ReportSection(
      icon: Icons.public_off_rounded,
      color: AppColors.danger,
      title: 'Blocked websites',
      trailing: r.blocks.isEmpty ? null : Text('${r.blocks.length}', style: const TextStyle(fontWeight: FontWeight.w800)),
      children: [
        if (groups.isEmpty)
          emptyLine(context, 'No websites were blocked this week.')
        else
          for (final g in groups) BlockedTile(group: g),
      ],
    );
  }

  // ---- Device health ------------------------------------------------------

  Widget _healthSection() {
    final silent = silentDates(r.days, r.dates, r.week.daysElapsed);
    final devices = r.child.devices;
    return ReportSection(
      icon: Icons.devices_rounded,
      color: AppColors.info,
      title: 'Device health',
      children: [
        if (devices.isEmpty) emptyLine(context, 'No device linked.'),
        for (final d in devices)
          ListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            leading: Icon(d.icon, color: d.platformColor),
            title: Text(d.label, style: const TextStyle(fontWeight: FontWeight.w600)),
            subtitle: Text([
              d.lastSeenLabel,
              if (d.missingProtectionLabels.isNotEmpty) 'Missing: ${d.missingProtectionLabels.join(', ')}',
              if (d.updatePending) 'Update pending',
            ].join(' \u00b7 ')),
            trailing: Text(d.statusLabel,
                style: TextStyle(color: d.statusColor, fontWeight: FontWeight.w700, fontSize: 12)),
          ),
        if (silent.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.xs),
            child: Text(
              'No activity reported on ${silent.map((d) => dateLabel(d).split(' ').first).join(', ')} \u2014 '
              'this week\u2019s figures may be incomplete.',
              style: const TextStyle(color: AppColors.warning, fontWeight: FontWeight.w600, fontSize: 12.5),
            ),
          ),
      ],
    );
  }

  // ---- App categories -----------------------------------------------------

  Widget _categorySection() {
    final shift = categoryShift(r.days, r.lastWeekDays).where((c) => c.seconds > 0).toList();
    return ReportSection(
      icon: Icons.category_rounded,
      color: const Color(0xFF7C3AED),
      title: 'Time by app type',
      onTap: () => openUsage(context, r),
      children: [
        if (shift.isEmpty)
          emptyLine(context, 'No app use reported this week.')
        else
          for (final c in shift.take(6))
            reportRow(
              context,
              usageCategoryLabel(c.category),
              formatUsage(c.seconds),
              subtitle: _change(c.seconds, c.lastSeconds),
            ),
      ],
    );
  }

  static String? _change(int now, int before) {
    if (before < 60) return now > 0 ? 'New this week' : null;
    final pct = ((now - before) / before * 100).round();
    if (pct == 0) return 'Same as last week';
    return '${pct > 0 ? '\u25B2' : '\u25BC'} ${pct.abs()}% vs last week';
  }

  // ---- Bedtime ------------------------------------------------------------

  Widget? _bedtimeSection(ReportExtras x) {
    final rule = x.rule;
    if (rule == null || !rule.bedtimeEnabled) return null;
    final nights = bedtimeUse(r.days, r.dates, rule.bedtimeStart, rule.bedtimeEnd);
    final broken = [for (final n in nights) if (n.seconds >= 300) n];
    String clock(int m) {
      final h = (m ~/ 60) % 24;
      return '${h % 12 == 0 ? 12 : h % 12}${m % 60 == 0 ? '' : ':${(m % 60).toString().padLeft(2, '0')}'}'
          ' ${h < 12 ? 'am' : 'pm'}';
    }

    final window = '${clock(rule.bedtimeStart)} \u2013 ${clock(rule.bedtimeEnd)}';
    return ReportSection(
      icon: Icons.nightlight_round,
      color: AppColors.warning,
      title: 'Bedtime \u00b7 $window',
      onTap: () => showNightsSheet(context, r,
          title: 'Use during bedtime', subtitle: '$window, counted by the hour', nights: nights),
      children: [
        Text(
          broken.isEmpty
              ? 'Bedtime was kept every night.'
              : 'Used during bedtime on ${broken.length} ${broken.length == 1 ? 'night' : 'nights'}.',
          style: TextStyle(
            fontWeight: FontWeight.w700,
            color: broken.isEmpty ? AppColors.success : AppColors.warning,
          ),
        ),
        const SizedBox(height: AppSpacing.xs),
      ],
    );
  }

  // ---- YouTube ------------------------------------------------------------

  Widget? _youtubeSection(ReportExtras x) {
    if (!DeviceFeature.supportedBy(r.child.devices, DeviceFeature.youtube)) return null;
    final channels = rankBy(x.videos, (v) => v.channel, seconds: (v) => v.watchedSeconds, limit: 3);
    final top = [...x.videos]..sort((a, b) => b.watchedSeconds.compareTo(a.watchedSeconds));
    return ReportSection(
      icon: Icons.smart_display_rounded,
      color: AppColors.danger,
      title: 'YouTube',
      trailing: _openButton(() => _open(
          YoutubeHistoryScreen(childName: r.child.name, familyId: r.familyId, childId: r.child.id))),
      children: [
        if (x.videos.isEmpty)
          emptyLine(context, 'No videos watched this week.')
        else ...[
          reportRow(context, '${x.videos.length} videos', formatUsage(x.youtubeSeconds),
              onTap: () => showReportSheet(
                    context,
                    title: 'Videos this week',
                    subtitle: 'Most watched first',
                    children: [
                      for (final v in top.take(60))
                        reportRow(context, v.title, formatUsage(v.watchedSeconds),
                            subtitle: [v.channel, if (v.at != null) whenLabel(v.at!)]
                                .where((s) => s.isNotEmpty)
                                .join(' \u00b7 ')),
                    ],
                  )),
          for (final c in channels)
            reportRow(context, c.label, formatUsage(c.seconds),
                subtitle: '${c.count} ${c.count == 1 ? 'video' : 'videos'}'),
        ],
      ],
    );
  }

  // ---- Web ----------------------------------------------------------------

  Widget? _webSection(ReportExtras x) {
    if (!DeviceFeature.supportedBy(r.child.devices, DeviceFeature.webHistory)) return null;
    final sites = rankBy(x.visits, (v) => v.domain, seconds: (v) => v.timeSpent.inSeconds);
    final queries = rankBy(x.searches, (s) => s.query);
    final repeated = [for (final q in queries) if (q.count > 1) q];
    final unsafeSearches = [for (final a in r.alerts) if (a.type == AlertType.unsafeSearch) a];
    return ReportSection(
      icon: Icons.public_rounded,
      color: AppColors.info,
      title: 'Web',
      trailing: _openButton(() => _open(
          ActivityScreen(childName: r.child.name, familyId: r.familyId, childId: r.child.id))),
      children: [
        if (sites.isEmpty && x.searches.isEmpty)
          emptyLine(context, 'No browsing reported this week.')
        else ...[
          reportRow(context, '${sites.length} sites visited', '',
              onTap: sites.isEmpty
                  ? null
                  : () => showReportSheet(
                        context,
                        title: 'Sites this week',
                        subtitle: 'Most time first',
                        children: [
                          for (final s in sites.take(60))
                            reportRow(context, s.label, formatUsage(s.seconds),
                                subtitle: '${s.count} ${s.count == 1 ? 'day' : 'days'}'),
                        ],
                      )),
          for (final s in sites.take(3)) reportRow(context, s.label, formatUsage(s.seconds)),
          reportRow(context, '${x.searches.length} searches', unsafeSearches.isEmpty ? '' : '${unsafeSearches.length} unsafe',
              color: AppColors.danger,
              onTap: x.searches.isEmpty
                  ? null
                  : () => showReportSheet(
                        context,
                        title: 'Searches this week',
                        subtitle: repeated.isEmpty
                            ? 'Newest first'
                            : 'Most searched: ${repeated.take(3).map((q) => '\u201C${q.label}\u201D').join(', ')}',
                        children: [
                          for (final s in x.searches.take(100))
                            reportRow(context, s.query, '',
                                subtitle: [s.engine, if (s.at != null) whenLabel(s.at!)].join(' \u00b7 ')),
                        ],
                      )),
        ],
      ],
    );
  }

  // ---- Calls & WhatsApp ---------------------------------------------------

  Widget? _callsSection(ReportExtras x) {
    final phone = DeviceFeature.supportedBy(r.child.devices, DeviceFeature.calls);
    final chats = DeviceFeature.supportedBy(r.child.devices, DeviceFeature.chats);
    if (!phone && !chats) return null;
    final talk = x.calls.fold(0, (a, c) => a + c.duration.inSeconds);
    final contacts = rankBy(x.calls, (c) => c.display, seconds: (c) => c.duration.inSeconds, limit: 3);
    final appTalk = x.appCalls.fold(0, (a, c) => a + c.duration.inSeconds);
    final appContacts = rankBy(x.appCalls, (c) => c.contact, seconds: (c) => c.duration.inSeconds);
    return ReportSection(
      icon: Icons.call_rounded,
      color: AppColors.success,
      title: 'Calls & chats',
      children: [
        if (phone)
          reportRow(context, '${x.calls.length} phone calls', formatUsage(talk),
              subtitle: x.calls.isEmpty
                  ? null
                  : '${x.calls.where((c) => c.kind == CallKind.missed).length} missed',
              onTap: () => _open(CallHistoryScreen(
                  childName: r.child.name, familyId: r.familyId, childId: r.child.id))),
        for (final c in contacts)
          reportRow(context, c.label, formatUsage(c.seconds), subtitle: '${c.count} ${c.count == 1 ? 'call' : 'calls'}'),
        if (chats) ...[
          reportRow(context, '${x.appCalls.length} WhatsApp calls', formatUsage(appTalk),
              onTap: x.appCalls.isEmpty
                  ? null
                  : () => showReportSheet(
                        context,
                        title: 'WhatsApp calls this week',
                        children: [
                          for (final c in appContacts)
                            reportRow(context, c.label, formatUsage(c.seconds),
                                subtitle: '${c.count} ${c.count == 1 ? 'call' : 'calls'}'),
                        ],
                      )),
          reportRow(context, '${x.chats.length} active chats', '',
              onTap: () => _open(ChatHistoryScreen(
                  childName: r.child.name, familyId: r.familyId, childId: r.child.id))),
          for (final c in x.chats.take(3))
            reportRow(context, c.sender.isEmpty ? c.number : c.sender, c.app,
                subtitle: c.at == null ? null : 'Last message ${whenLabel(c.at!)}'),
        ],
      ],
    );
  }

  Widget _openButton(VoidCallback onTap) => TextButton(onPressed: onTap, child: const Text('Open'));
}

/// A goal picker sheet; returns the chosen minutes (0 = no goal) or null.
Future<int?> showReportSheetPicker(BuildContext context, int current, List<int> options) =>
    showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(AppSpacing.md, 0, AppSpacing.md, AppSpacing.sm),
              child: Text('Daily screen-time goal', style: Theme.of(context).textTheme.titleLarge),
            ),
            for (final m in options)
              ListTile(
                title: Text(m == 0 ? 'No goal' : formatUsage(m * 60)),
                trailing: m == current ? const Icon(Icons.check_rounded, color: AppColors.primary) : null,
                onTap: () => Navigator.of(context).pop(m),
              ),
          ],
        ),
      ),
    );
