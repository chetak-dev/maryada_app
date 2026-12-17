import 'package:flutter/material.dart';

import '../../data/db.dart';
import '../../data/family_repository.dart';
import '../../data/usage_repository.dart';
import '../../models/app_usage.dart';
import '../../models/child.dart';
import '../../models/device.dart';
import '../../theme/tokens.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/profile_button.dart';
import '../../widgets/theme_toggle_button.dart';
import '../../widgets/whatsapp_mark.dart';
import '../app_rules/app_rules_screen.dart';
import '../app_usage/app_usage_screen.dart';
import '../call_history/call_history_screen.dart';
import '../chat_history/chat_history_screen.dart';
import '../location/location_screen.dart';
import '../report/weekly_report_screen.dart';
import '../sms_history/sms_history_screen.dart';
import '../youtube_history/youtube_history_screen.dart';
import 'activity_screen.dart';

/// Everything a child did, one child at a time: today's screen time and top
/// apps, then every activity feed their devices report.
class ActivityHubScreen extends StatefulWidget {
  const ActivityHubScreen({super.key, this.uid});

  final String? uid;

  @override
  State<ActivityHubScreen> createState() => _ActivityHubScreenState();
}

class _ActivityHubScreenState extends State<ActivityHubScreen> {
  late final Stream<List<({Child child, String familyId})>>? _kids =
      widget.uid != null && Db.ready ? FamilyRepository.instance.watchMyChildren(widget.uid) : null;
  String? _selectedId;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Activity'),
        actions: [
          if (widget.uid != null)
            IconButton(
              tooltip: 'Weekly report',
              icon: const Icon(Icons.assessment_rounded, color: Color(0xFFEA580C)),
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => WeeklyReportScreen(uid: widget.uid!)),
              ),
            ),
          const ThemeToggleButton(),
          const ProfileButton(),
          const SizedBox(width: AppSpacing.xs),
        ],
      ),
      body: _kids == null
          ? const EmptyState(
              icon: Icons.insights_rounded,
              title: 'No activity yet',
              message: 'Link a device to see what your child does here.',
            )
          : StreamBuilder<List<({Child child, String familyId})>>(
              stream: _kids,
              builder: (context, snap) {
                if (!snap.hasData) return const Center(child: CircularProgressIndicator());
                final kids = snap.data!.where((k) => k.child.paired && k.familyId.isNotEmpty).toList();
                if (kids.isEmpty) {
                  return const EmptyState(
                    icon: Icons.insights_rounded,
                    title: 'No linked devices',
                    message: 'Activity appears once a child\u2019s device is linked.',
                  );
                }
                final selected = kids.firstWhere(
                  (k) => k.child.id == _selectedId,
                  orElse: () => kids.first,
                );
                return ListView(
                  padding: const EdgeInsets.fromLTRB(AppSpacing.md, AppSpacing.sm, AppSpacing.md, AppSpacing.xxl),
                  children: [
                    if (kids.length > 1) ...[
                      SizedBox(
                        height: 44,
                        child: ListView.separated(
                          scrollDirection: Axis.horizontal,
                          itemCount: kids.length,
                          separatorBuilder: (_, _) => const SizedBox(width: AppSpacing.sm),
                          itemBuilder: (_, i) {
                            final c = kids[i].child;
                            return ChoiceChip(
                              avatar: CircleAvatar(
                                backgroundColor: c.avatarColor,
                                child: Text(c.initials,
                                    style: const TextStyle(color: Colors.white, fontSize: 11)),
                              ),
                              label: Text(c.name),
                              selected: c.id == selected.child.id,
                              onSelected: (_) => setState(() => _selectedId = c.id),
                            );
                          },
                        ),
                      ),
                      const SizedBox(height: AppSpacing.md),
                    ],
                    ChildTodayCard(
                      key: ValueKey('today-${selected.child.id}'),
                      child: selected.child,
                      familyId: selected.familyId,
                    ),
                    const SizedBox(height: AppSpacing.lg),
                    Text('Reports', style: Theme.of(context).textTheme.titleMedium),
                    const SizedBox(height: AppSpacing.sm),
                    ChildFeedGrid(child: selected.child, familyId: selected.familyId),
                  ],
                );
              },
            ),
    );
  }
}

/// Today's total, a 24-hour strip and the three most used apps.
class ChildTodayCard extends StatefulWidget {
  const ChildTodayCard({super.key, required this.child, required this.familyId, this.deviceId});
  final Child child;
  final String familyId;

  /// Only this device's usage; null sums every device.
  final String? deviceId;

  @override
  State<ChildTodayCard> createState() => _ChildTodayCardState();
}

class _ChildTodayCardState extends State<ChildTodayCard> {
  late final String _today = usageDate(DateTime.now());
  late final Stream<List<UsageDay>> _days =
      UsageRepository.instance.watchRange(widget.familyId, widget.child.id, _today, _today);

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<UsageDay>>(
      stream: _days,
      builder: (context, snap) {
        final summary = UsageSummary([
          for (final d in snap.data ?? const <UsageDay>[])
            if (widget.deviceId == null || d.deviceId == widget.deviceId) d,
        ]);
        final hourly = summary.hourlySeconds;
        final peak = hourly.fold<int>(1, (a, b) => a > b ? a : b);
        final apps = summary.apps.take(3).toList();
        final top = apps.isEmpty ? 1 : apps.first.seconds;
        return Container(
          padding: const EdgeInsets.all(AppSpacing.md),
          decoration: BoxDecoration(
            gradient: AppColors.brandGradient,
            borderRadius: BorderRadius.circular(AppRadius.lg),
            boxShadow: AppShadow.raised,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('${widget.child.name.toUpperCase()} \u00b7 TODAY',
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.75),
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1,
                  )),
              const SizedBox(height: 2),
              Text(
                snap.hasData ? formatUsage(summary.totalSeconds) : '\u2026',
                style: const TextStyle(color: Colors.white, fontSize: 30, fontWeight: FontWeight.w800),
              ),
              Text('screen time',
                  style: TextStyle(color: Colors.white.withValues(alpha: 0.8), fontSize: 12.5)),
              const SizedBox(height: AppSpacing.md),
              SizedBox(
                height: 40,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    for (final s in hourly)
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 1),
                          child: Container(
                            height: 3 + 37 * (s / peak),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: s == 0 ? 0.2 : 0.85),
                              borderRadius: BorderRadius.circular(2),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    for (final l in const ['12a', '6a', '12p', '6p', '12a'])
                      Text(l, style: TextStyle(color: Colors.white.withValues(alpha: 0.7), fontSize: 10)),
                  ],
                ),
              ),
              if (apps.isNotEmpty) ...[
                const SizedBox(height: AppSpacing.md),
                for (final a in apps)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 90,
                          child: Text(a.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 12.5)),
                        ),
                        Expanded(
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(AppRadius.pill),
                            child: LinearProgressIndicator(
                              value: a.seconds / top,
                              minHeight: 7,
                              color: Colors.white,
                              backgroundColor: Colors.white.withValues(alpha: 0.2),
                            ),
                          ),
                        ),
                        const SizedBox(width: AppSpacing.sm),
                        Text(formatUsage(a.seconds),
                            style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w700)),
                      ],
                    ),
                  ),
              ],
            ],
          ),
        );
      },
    );
  }
}

/// Every report a child's devices send, as colourful tiles.
class ChildFeedGrid extends StatelessWidget {
  const ChildFeedGrid({
    super.key,
    required this.child,
    required this.familyId,
    this.deviceId,
    this.includeAppRules = false,
  });
  final Child child;
  final String familyId;

  /// Narrows every report to one device; null shows them all.
  final String? deviceId;
  final bool includeAppRules;

  @override
  Widget build(BuildContext context) {
    final scope = deviceId == null
        ? child.devices
        : child.devices.where((d) => d.id == deviceId).toList();
    final platform = deviceId == null || scope.isEmpty ? null : scope.first.platform;
    final label = deviceId == null || scope.isEmpty ? null : scope.first.label;
    bool has(String f) => DeviceFeature.supportedBy(scope, f);
    void open(Widget screen) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => screen));
    final name = child.name;
    final id = child.id;
    final tiles = <Widget>[
      if (has(DeviceFeature.usage))
        _FeedTile(
          icon: Icons.insights_rounded,
          color: AppColors.primary,
          title: 'App usage',
          subtitle: 'Day & week',
          onTap: () => open(AppUsageScreen(
              childName: name, familyId: familyId, childId: id, deviceId: deviceId,
              deviceLabel: label, platform: platform)),
        ),
      if (has(DeviceFeature.webHistory))
        _FeedTile(
          icon: Icons.public_rounded,
          color: AppColors.info,
          title: 'Web activity',
          subtitle: 'Searches & sites',
          onTap: () => open(ActivityScreen(
              childName: name, familyId: familyId, childId: id, deviceId: deviceId, platform: platform)),
        ),
      if (has(DeviceFeature.youtube))
        _FeedTile(
          icon: Icons.smart_display_rounded,
          color: AppColors.danger,
          title: 'YouTube',
          subtitle: 'Videos watched',
          onTap: () => open(YoutubeHistoryScreen(
              childName: name, familyId: familyId, childId: id, deviceId: deviceId, platform: platform)),
        ),
      if (has(DeviceFeature.calls))
        _FeedTile(
          icon: Icons.call_rounded,
          color: AppColors.success,
          title: 'Calls',
          subtitle: 'Call history',
          onTap: () => open(CallHistoryScreen(childName: name, familyId: familyId, childId: id, deviceId: deviceId)),
        ),
      if (has(DeviceFeature.sms))
        _FeedTile(
          icon: Icons.sms_rounded,
          color: AppColors.accent,
          title: 'Messages',
          subtitle: 'SMS',
          onTap: () => open(SmsHistoryScreen(childName: name, familyId: familyId, childId: id, deviceId: deviceId)),
        ),
      if (has(DeviceFeature.chats))
        _FeedTile(
          mark: const WhatsAppMark(size: 26),
          icon: Icons.forum_rounded,
          color: WhatsAppMark.brandGreen,
          title: 'WhatsApp',
          subtitle: 'Chats & calls',
          onTap: () => open(ChatHistoryScreen(
              childName: name, familyId: familyId, childId: id, deviceId: deviceId, platform: platform)),
        ),
      if (has(DeviceFeature.location))
        _FeedTile(
          icon: Icons.location_on_rounded,
          color: AppColors.warning,
          title: 'Location',
          subtitle: 'Map & history',
          onTap: () => open(LocationScreen(childName: name, familyId: familyId, childId: id)),
        ),
      if (includeAppRules && has(DeviceFeature.appBlocking))
        _FeedTile(
          icon: Icons.apps_rounded,
          color: const Color(0xFF7C3AED),
          title: 'App rules',
          subtitle: 'Block & limit apps',
          onTap: () => open(AppRulesScreen(
              childName: name, familyId: familyId, childId: id, deviceId: deviceId,
              deviceLabel: label, platform: platform)),
        ),
    ];
    return LayoutBuilder(builder: (context, c) {
      final columns = c.maxWidth > 560 ? 3 : 2;
      final w = (c.maxWidth - AppSpacing.sm * (columns - 1)) / columns;
      return Wrap(
        spacing: AppSpacing.sm,
        runSpacing: AppSpacing.sm,
        children: [for (final t in tiles) SizedBox(width: w, child: t)],
      );
    });
  }
}

class _FeedTile extends StatelessWidget {
  const _FeedTile({
    required this.icon,
    required this.color,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.mark,
  });

  final IconData icon;
  final Color color;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  final Widget? mark;

  @override
  Widget build(BuildContext context) {
    return Card(
      color: Color.alphaBlend(color.withValues(alpha: 0.07), AppColors.surfaceOf(context)),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.lg),
        side: BorderSide(color: color.withValues(alpha: 0.22)),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.md),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(AppRadius.md),
                ),
                child: mark ?? Icon(icon, color: color, size: 22),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
                    Text(subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11.5, color: AppColors.textSecondaryOf(context))),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
