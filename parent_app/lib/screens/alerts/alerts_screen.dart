import 'package:flutter/material.dart';

import '../../data/alert_policy_repository.dart';
import '../../data/alerts_repository.dart';
import '../../data/db.dart';
import '../../data/family_repository.dart';
import '../../data/website_input.dart';
import '../../data/site_policy_repository.dart';
import '../../models/activity.dart';
import '../../models/child.dart';
import '../../services/safe_browsing_watch.dart';
import '../../theme/tokens.dart';
import '../../widgets/profile_button.dart';
import '../../widgets/theme_toggle_button.dart';

/// Recent notable events — a blocked website, or unsafe content the child met
/// in a chat or a video. Shown newest-first across the whole family, filterable
/// by kind. Shows real alerts from the live `families/{id}/alerts` feed only.
class AlertsScreen extends StatelessWidget {
  const AlertsScreen({super.key, this.uid});

  final String? uid;

  bool get _live => uid != null && Db.ready;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Alerts'),
        actions: const [
          ThemeToggleButton(),
          ProfileButton(),
          SizedBox(width: AppSpacing.xs)
        ],
      ),
      body: _live ? _LiveAlerts(uid: uid!) : _EmptyAlerts(),
    );
  }
}

/// Resolves the guardian's granted family, then streams its children (for
/// names) and its alert feed, grouped per child.
///
/// Stateful purely to hold the streams: built inside `build()` they were
/// re-subscribed on every rebuild, and each fresh subscription starts in
/// `waiting` — which is why the screen flickered through a spinner.
class _LiveAlerts extends StatefulWidget {
  const _LiveAlerts({required this.uid});
  final String uid;

  @override
  State<_LiveAlerts> createState() => _LiveAlertsState();
}

class _LiveAlertsState extends State<_LiveAlerts> {
  late final Stream<String> _family =
      FamilyRepository.instance.watchMyFamilyId(widget.uid);
  late final Stream<AlertPolicy> _policy =
      AlertPolicyRepository.instance.watch();
  late final Stream<WebPolicy> _webPolicy = SitePolicyRepository.instance.watchPolicy();

  String _forFamily = '';
  int _limit = AlertsRepository.pageSize;
  Stream<List<Child>>? _kids;
  Stream<List<Alert>>? _alerts;

  /// Rebuilds the dependent streams only when the family actually changes.
  void _bind(String familyId) {
    if (familyId == _forFamily && _kids != null) return;
    _forFamily = familyId;
    _kids = FamilyRepository.instance.watchScopedChildren(familyId);
    _alerts = AlertsRepository.instance.watch(familyId, limit: _limit);
  }

  void _loadOlder() {
    setState(() {
      _limit += AlertsRepository.pageSize;
      _alerts = AlertsRepository.instance.watch(_forFamily, limit: _limit);
    });
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<String>(
      stream: _family,
      builder: (context, famSnap) {
        if (famSnap.connectionState == ConnectionState.waiting) {
          return const Center(child: CircularProgressIndicator());
        }
        final familyId = famSnap.data ?? '';
        if (familyId.isEmpty) return _EmptyAlerts();
        _bind(familyId);
        return StreamBuilder<List<Child>>(
          stream: _kids,
          builder: (context, kidSnap) {
            // The feed is filtered against this roster, so acting on an empty
            // one would flash every alert as unattributed. Once it has arrived
            // the last value is kept, so a later rebuild doesn't blank it.
            if (!kidSnap.hasData) {
              return const Center(child: CircularProgressIndicator());
            }
            final names = <String, String>{
              for (final c in (kidSnap.data ?? const <Child>[])) c.id: c.name,
            };
            return StreamBuilder<List<Alert>>(
              stream: _alerts,
              builder: (context, snap) {
                if (!snap.hasData) {
                  return const Center(child: CircularProgressIndicator());
                }
                return StreamBuilder<AlertPolicy>(
                  stream: _policy,
                  // Nothing muted until the policy arrives: a feed that starts
                  // empty and fills in reads as broken.
                  initialData: const AlertPolicy(),
                  builder: (context, polSnap) {
                    final policy = polSnap.data ?? const AlertPolicy();
                    // Tamper is deliberately absent: the parent asked not to be
                    // told every time a protection is toggled. It still reaches
                    // them through the profile and device screens.
                    //
                    // The feed is family-wide, so it is cut to the profiles this
                    // guardian may see. Without that a scoped parent still got
                    // an alert for every other child, merely without their name.
                    final relevant = (snap.data ?? const <Alert>[])
                        .where((a) =>
                            a.type != AlertType.unknown &&
                            a.type != AlertType.tamper &&
                            !(a.type == AlertType.blockedWebsite && isMalformedWebsiteBlock(a.detail)) &&
                            names.containsKey(a.childId) &&
                            policy.allows(a.type, a.category))
                        .toList();
                    // A full page means the feed was cut, not exhausted.
                    final more = (snap.data?.length ?? 0) >= _limit;
                    // A device that has stopped reporting cannot say so itself,
                    // so the one failure that hides every other one is the one
                    // nobody was told about. Worked out here, from the roster,
                    // and put at the top because it outranks anything the feed
                    // can carry.
                    final feed = [
                      if (!policy.isTypeMuted(AlertType.deviceSilent))
                        ...silentDeviceAlerts(
                            kidSnap.data ?? const <Child>[]),
                      ...relevant,
                    ];
                    return StreamBuilder<WebPolicy>(
                      stream: _webPolicy,
                      builder: (context, webSnap) => ValueListenableBuilder<bool>(
                        valueListenable: SafeBrowsingWatch.instance.disabled,
                        builder: (context, disabled, _) {
                          final current = currentProtectionAlerts(
                            kidSnap.data ?? const <Child>[],
                            safeBrowsingEnabled: !disabled &&
                                (webSnap.data?.safeBrowsingEnabled ?? true),
                          );
                          final complete = [...current, ...feed];
                          if (complete.isEmpty && !more) return _EmptyAlerts();
                          return _AlertFeed(
                            alerts: complete,
                            nameFor: (id) => names[id] ?? 'Device',
                            onLoadOlder: more ? _loadOlder : null,
                          );
                        },
                      ),
                    );
                  },
                );
              },
            );
          },
        );
      },
    );
  }
}

/// What the feed is narrowed to. Alerts are worth acting on in different ways —
/// a blocked site is handled, a message the child actually received is not.
enum _Filter { all, security, websites, searches, messages, videos }

extension on _Filter {
  String get label => switch (this) {
    _Filter.all => 'All',
    _Filter.security => 'Security',
    _Filter.websites => 'Websites',
    _Filter.searches => 'Searches',
    _Filter.messages => 'Messages',
    _Filter.videos => 'Videos',
  };

  bool matches(Alert a) => switch (this) {
    _Filter.all => true,
    _Filter.security => a.type.isSecurity,
    _Filter.websites => a.type == AlertType.blockedWebsite,
    _Filter.searches => a.type == AlertType.unsafeSearch,
    _Filter.messages => a.type == AlertType.unsafeMessage,
    _Filter.videos => a.type == AlertType.unsafeVideo,
  };
}

/// Alerts grouped under the profile they belong to, newest profile first.
///
/// A flat feed read as one long list in which every row had to repeat the
/// child's name; grouping puts each child's alerts together while a profile
/// with nothing to report simply doesn't appear.
class _AlertFeed extends StatefulWidget {
  const _AlertFeed({
    required this.alerts,
    required this.nameFor,
    this.onLoadOlder,
  });
  final List<Alert> alerts;
  final String Function(String childId) nameFor;

  /// Set while the feed was cut at a page boundary.
  final VoidCallback? onLoadOlder;

  @override
  State<_AlertFeed> createState() => _AlertFeedState();
}

class _AlertFeedState extends State<_AlertFeed> {
  _Filter _filter = _Filter.all;

  // Collapsed by default: with a dozen profiles the page opened as a wall of
  // cards, and the point of grouping is to see who needs attention first.
  final _expanded = <String>{};

  int _countFor(_Filter f) => widget.alerts.where(f.matches).length;

  /// Profiles in the order their newest alert arrived. The incoming list is
  /// already newest-first, so first sighting is the freshest.
  List<MapEntry<String, List<Alert>>> _grouped(List<Alert> visible) {
    final byChild = <String, List<Alert>>{};
    for (final a in visible) {
      (byChild[a.childId] ??= <Alert>[]).add(a);
    }
    return byChild.entries.toList();
  }

  @override
  Widget build(BuildContext context) {
    final visible = widget.alerts.where(_filter.matches).toList();
    final groups = _grouped(visible);
    final loadOlder = widget.onLoadOlder;
    final footer = loadOlder == null
        ? null
        : Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
            child: OutlinedButton(
              onPressed: loadOlder,
              child: const Text('Load older alerts'),
            ),
          );
    return Column(
      children: [
        SizedBox(
          height: 44,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
            children: [
              for (final f in _Filter.values)
                Padding(
                  padding: const EdgeInsets.only(right: AppSpacing.sm),
                  child: FilterChip(
                    label: Text('${f.label} (${_countFor(f)})'),
                    selected: _filter == f,
                    onSelected: (_) => setState(() => _filter = f),
                  ),
                ),
            ],
          ),
        ),
        Expanded(
          child: visible.isEmpty
              ? (footer == null
                  ? _EmptyAlerts()
                  : ListView(
                      padding: const EdgeInsets.all(AppSpacing.md),
                      children: [footer],
                    ))
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(
                    AppSpacing.md,
                    AppSpacing.sm,
                    AppSpacing.md,
                    AppSpacing.xxl,
                  ),
                  itemCount: groups.length + (footer == null ? 0 : 1),
                  itemBuilder: (_, i) {
                    if (i == groups.length) return footer;
                    final g = groups[i];
                    final open = _expanded.contains(g.key);
                    return Padding(
                      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _ProfileHeading(
                            name: widget.nameFor(g.key),
                            count: g.value.length,
                            expanded: open,
                            newest: g.value.first,
                            onTap: () => setState(() {
                              if (open) {
                                _expanded.remove(g.key);
                              } else {
                                _expanded.add(g.key);
                              }
                            }),
                          ),
                          if (open) ...[
                            const SizedBox(height: AppSpacing.sm),
                            for (final a in g.value) ...[
                              _AlertCard(alert: a, childName: ''),
                              const SizedBox(height: AppSpacing.sm),
                            ],
                          ],
                        ],
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}

/// The tappable summary row for one profile's alerts.
class _ProfileHeading extends StatelessWidget {
  const _ProfileHeading({
    required this.name,
    required this.count,
    required this.expanded,
    required this.newest,
    required this.onTap,
  });

  final String name;
  final int count;
  final bool expanded;

  /// Shown while collapsed, so the row still says what happened.
  final Alert newest;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppColors.surfaceOf(context),
      borderRadius: BorderRadius.circular(AppRadius.md),
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadius.md),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(AppSpacing.md),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadius.md),
            border: Border.all(color: AppColors.borderOf(context)),
          ),
          child: Row(
            children: [
              CircleAvatar(
                radius: 15,
                backgroundColor: AppColors.avatarFor(name),
                child: Text(
                  name.trim().isEmpty ? '?' : name.trim()[0].toUpperCase(),
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w800,
                    fontSize: 13,
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 15,
                        color: AppColors.textPrimaryOf(context),
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      expanded
                          ? '$count alert${count == 1 ? '' : 's'}'
                          : '$count \u00b7 latest ${newest.type.label.toLowerCase()} \u00b7 ${newest.timeAgo}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: newest.type.color,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(
                expanded
                    ? Icons.keyboard_arrow_up_rounded
                    : Icons.keyboard_arrow_down_rounded,
                color: AppColors.textMuted,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AlertCard extends StatelessWidget {
  const _AlertCard({required this.alert, required this.childName});
  final Alert alert;
  final String childName;

  @override
  Widget build(BuildContext context) {
    final color = alert.type.color;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: AppColors.surfaceOf(context),
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: AppColors.borderOf(context)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(AppRadius.md),
            ),
            child: Icon(alert.type.icon, color: color, size: 20),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        // The profile is named by the group heading, so the row
                        // leads with what happened instead of repeating it.
                        childName.isEmpty ? alert.type.label : childName,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                    Text(
                      alert.timeAgo,
                      style: const TextStyle(
                        color: AppColors.textMuted,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Wrap(
                  spacing: AppSpacing.xs,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _Pill(
                      text: alert.type.label,
                      color: color,
                      // Only say "blocked" when it actually was.
                      icon: alert.type.wasBlocked
                          ? Icons.block_rounded
                          : Icons.visibility_rounded,
                    ),
                    if (alert.category.isNotEmpty)
                      _Pill(text: alert.category, color: AppColors.textMuted),
                  ],
                ),
                if (alert.detail.isNotEmpty) ...[
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    alert.detail,
                    style: TextStyle(
                      color: AppColors.textSecondaryOf(context),
                      fontSize: 13,
                    ),
                  ),
                ],
                if (alert.deviceName.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    alert.deviceName,
                    style: const TextStyle(
                      color: AppColors.textMuted,
                      fontSize: 12,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill({required this.text, required this.color, this.icon});
  final String text;
  final Color color;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 12, color: color),
            const SizedBox(width: 4),
          ],
          Text(
            text,
            style: TextStyle(
              color: color,
              fontSize: 11,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }
}

class _EmptyAlerts extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 84,
              height: 84,
              decoration: BoxDecoration(
                color: AppColors.success.withValues(alpha: 0.12),
                shape: BoxShape.circle,
              ),
              child: const Icon(Icons.notifications_none_rounded,
                  color: AppColors.success, size: 40),
            ),
            const SizedBox(height: AppSpacing.md),
            Text("You're all caught up",
                style: theme.textTheme.titleMedium
                    ?.copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(height: AppSpacing.xs),
            Text(
              'New alerts about your family will appear here.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium
                  ?.copyWith(color: AppColors.textSecondaryOf(context)),
            ),
          ],
        ),
      ),
    );
  }
}
