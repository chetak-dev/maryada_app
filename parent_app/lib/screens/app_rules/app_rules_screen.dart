import 'package:flutter/material.dart';

import '../../data/app_rules_repository.dart';
import '../../data/db.dart';
import '../../data/family_repository.dart';
import '../../models/app_rule.dart';
import '../../models/relaxation.dart';
import '../../theme/tokens.dart';
import '../../widgets/access_scope.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/feedback.dart';
import '../../widgets/read_only_banner.dart';
import '../../widgets/relax_duration_dialog.dart';

/// Which apps the list is showing.
enum _AppFilter { all, blocked }

String formatLimit(int m) => m % 60 == 0
    ? '${m ~/ 60} h'
    : m > 60
        ? '${m ~/ 60} h ${m % 60} min'
        : '$m min';

/// App rules editor: search installed apps, block them, or set a per-app daily
/// limit. Persists to Firestore when [familyId] is set and connected.
class AppRulesScreen extends StatefulWidget {
  const AppRulesScreen({
    super.key,
    this.childName,
    this.familyId,
    this.childId,
    this.deviceId,
    this.deviceLabel,
    this.platform,
  });

  final String? childName;
  final String? familyId;
  final String? childId;
  final String? deviceId;

  /// The device this list belongs to, shown so a parent can tell at a glance
  /// that they are looking at the PC's apps and not the phone's.
  final String? deviceLabel;
  final String? platform;

  @override
  State<AppRulesScreen> createState() => _AppRulesScreenState();
}

class _AppRulesScreenState extends State<AppRulesScreen> {
  late List<AppRule> _apps;
  bool _loading = false;
  String _query = '';
  bool _canEdit = true;
  _AppFilter _filter = _AppFilter.all;

  bool get _live => widget.familyId != null && Db.ready;

  @override
  void initState() {
    super.initState();
    if (_live) {
      // Start empty and show a loader; the child device's real apps load in.
      _apps = [];
      _loading = true;
      _load();
    } else {
      _apps = demoAppRules();
    }
  }

  Future<void> _load() async {
    try {
      final reported = widget.childId != null
          ? await AppRulesRepository.instance.loadInstalledAppsForChild(
              widget.familyId!,
              widget.childId!,
              deviceId: widget.deviceId,
              platform: widget.platform,
            )
          : await AppRulesRepository.instance.loadInstalledApps(
              widget.familyId!,
            );
      final saved = await AppRulesRepository.instance.load(
        widget.familyId!,
        childId: widget.childId,
      );
      // On a child's screen the family-wide rules apply too, unless this
      // child has an exception.
      final family = widget.childId == null
          ? const <String, AppRuleData>{}
          : await AppRulesRepository.instance.load(widget.familyId!);
      final exceptions = widget.childId == null
          ? await _loadExceptions()
          : const <String, List<String>>{};
      if (!mounted) return;
      setState(() {
        _apps = reported
            .map(
              (a) => AppRule.installed(
                a.packageName,
                a.appName,
                owners: a.owners,
                packageNames: a.packageNames,
              ),
            )
            .toList();
        for (final app in _apps) {
          // A row can govern several packages, and an older build wrote the
          // rule against whichever one it happened to show.
          final r = mergeRules(app.allPackages.map((p) => saved[p]));
          if (r != null) {
            app.blocked = r.blocked;
            app.dailyLimitMinutes = r.dailyLimitMinutes;
            app.bankingAllowed = r.bankingAllowed;
          }
          final f = mergeRules(app.allPackages.map((p) => family[p]));
          if (f != null) {
            app.blockedByFamily = f.blocked;
          }
          final familyBlocked =
              app.allPackages.where((p) => family[p]?.blocked == true);
          app.allowedForChild = familyBlocked.isNotEmpty &&
              familyBlocked.every((p) => saved[p]?.allowed == true);
          final ends = [
            for (final p in familyBlocked)
              if (saved[p]?.allowedUntil != null) saved[p]!.allowedUntil!,
          ]..sort();
          app.allowedUntil = app.allowedForChild && ends.isNotEmpty ? ends.first : null;
          app.exceptions = {
            for (final p in app.allPackages)
              if (saved[p]?.blocked == true) ...?exceptions[p],
          }.toList()
            ..sort();
        }
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      // Otherwise this looks identical to "the child has no apps yet".
      context.showError('Couldn’t load app rules', e);
    }
  }

  Future<Map<String, List<String>>> _loadExceptions() async {
    final kids = await FamilyRepository.instance.scopedChildren(widget.familyId!);
    final names = <String, String>{};
    for (final kid in kids.docs) {
      if (kid.data()['paired'] != true) continue;
      final name = (kid.data()['name'] as String?)?.trim() ?? '';
      names[kid.id] = name.isEmpty ? 'Child' : name;
    }
    return AppRulesRepository.instance.loadExceptions(widget.familyId!, names);
  }

  /// Writes one app's rule, undoing [revert] if the save is rejected — a switch
  /// that stays on after a failed write would tell the parent an app is blocked
  /// when the child device never got the rule.
  Future<void> _persist(AppRule app, VoidCallback revert) async {
    if (!_live || !_canEdit) return;
    try {
      // Every package behind this name, or the child would simply open the
      // manufacturer's build of the app that was left unruled.
      await AppRulesRepository.instance.setRules(
        widget.familyId!,
        packageNames: app.allPackages,
        appName: app.appName,
        blocked: app.blocked,
        dailyLimitMinutes: app.dailyLimitMinutes,
        bankingAllowed: app.bankingAllowed,
        allowed: app.allowedForChild,
        allowedUntil: app.allowedUntil,
        childId: widget.childId,
      );
    } catch (e) {
      if (!mounted) return;
      setState(revert);
      context.showError('Couldn’t save the rule for ${app.appName}', e);
    }
  }

  Future<void> _pickLimit(AppRule app) async {
    if (!_canEdit) return;
    final picked = await showDialog<int>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text('Daily limit for ${app.appName}'),
        children: [
          for (final m in const [0, 15, 30, 45, 60, 90, 120, 180])
            ListTile(
              title: Text(m == 0 ? 'No limit' : '${formatLimit(m)} a day'),
              trailing: m == app.dailyLimitMinutes
                  ? const Icon(Icons.check_rounded, color: AppColors.primary)
                  : null,
              onTap: () => Navigator.pop(ctx, m),
            ),
        ],
      ),
    );
    if (picked == null || picked == app.dailyLimitMinutes || !mounted) return;
    final was = app.dailyLimitMinutes;
    setState(() => app.dailyLimitMinutes = picked);
    _persist(app, () => app.dailyLimitMinutes = was);
  }

  List<AppRule> get _filtered {
    final q = _query.trim().toLowerCase();
    return _apps.where((a) {
      if (q.isNotEmpty && !a.appName.toLowerCase().contains(q)) return false;
      return switch (_filter) {
        _AppFilter.all => true,
        _AppFilter.blocked => a.effectivelyBlocked,
      };
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    _canEdit = AccessScope.of(context);
    final title = widget.childName == null
        ? 'App rules'
        : 'App rules · ${widget.childName}';
    final blocked = _apps.where((a) => a.effectivelyBlocked).length;
    final list = _filtered;
    final device = widget.deviceLabel;
    return Scaffold(
      appBar: AppBar(title: Text(title)),
      body: Column(
        children: [
          if (!_canEdit)
            const Padding(
              padding: EdgeInsets.fromLTRB(
                AppSpacing.md,
                AppSpacing.sm,
                AppSpacing.md,
                0,
              ),
              child: ReadOnlyBanner(),
            ),
          if (device != null && device.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.md,
                AppSpacing.sm,
                AppSpacing.md,
                0,
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.devices_rounded,
                    size: 14,
                    color: AppColors.textMuted,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'Apps installed on $device',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textSecondaryOf(context),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.md,
              AppSpacing.md,
              AppSpacing.md,
              AppSpacing.sm,
            ),
            child: _RulesSummary(
              total: _apps.length,
              blocked: blocked,
              filter: _filter,
              // Tapping the active stat clears it, so "all" needs no chip.
              onFilter: (f) =>
                  setState(() => _filter = _filter == f ? _AppFilter.all : f),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.md,
              0,
              AppSpacing.md,
              AppSpacing.sm,
            ),
            child: TextField(
              onChanged: (v) => setState(() => _query = v),
              decoration: const InputDecoration(
                isDense: true,
                hintText: 'Search apps',
                prefixIcon: Icon(Icons.search_rounded),
              ),
            ),
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _apps.isEmpty
                ? const EmptyState(
                    icon: Icons.apps_rounded,
                    title: 'No apps yet',
                    message: 'Apps appear here once the child device syncs.',
                  )
                : list.isEmpty
                ? const EmptyState(
                    icon: Icons.search_off_rounded,
                    title: 'No apps in this view',
                  )
                : ListView.separated(
                    padding: const EdgeInsets.fromLTRB(
                      AppSpacing.md,
                      0,
                      AppSpacing.md,
                      AppSpacing.xxl,
                    ),
                    itemCount: list.length,
                    separatorBuilder: (_, _) =>
                        const SizedBox(height: AppSpacing.sm),
                    itemBuilder: (_, i) => _AppTile(
                      app: list[i],
                      canEdit: _canEdit,
                      onLimit: () => _pickLimit(list[i]),
                      onBlockChanged: (v) async {
                        if (!_canEdit) return;
                        final app = list[i];
                        DateTime? until;
                        // Lifting a family-wide block for one child is an exception worth timing.
                        if (widget.childId != null && app.blockedByFamily && !v) {
                          final choice = await askRelaxDuration(context,
                              title: 'Allow ${app.appName} for ${widget.childName ?? 'this child'}?',
                              message: 'This lifts the family-wide block on this child’s devices only.');
                          if (choice == null || !mounted) return;
                          until = choice.until;
                        }
                        final was = (app.blocked, app.allowedForChild, app.allowedUntil);
                        setState(() {
                          if (widget.childId == null) {
                            app.blocked = v;
                          } else {
                            app.setBlockedForChild(v);
                            if (app.allowedForChild) app.allowedUntil = until;
                          }
                        });
                        _persist(app, () {
                          app.blocked = was.$1;
                          app.allowedForChild = was.$2;
                          app.allowedUntil = was.$3;
                        });
                      },
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

/// Installed-app count with a selectable blocked-app count.
class _RulesSummary extends StatelessWidget {
  const _RulesSummary({
    required this.total,
    required this.blocked,
    required this.filter,
    required this.onFilter,
  });

  final int total;
  final int blocked;
  final _AppFilter filter;
  final ValueChanged<_AppFilter> onFilter;

  @override
  Widget build(BuildContext context) {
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
          Text(
            'APPS ACROSS YOUR DEVICES',
            style: TextStyle(
              color: Colors.white.withValues(alpha: 0.75),
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
              letterSpacing: 1,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            '$total',
            style: const TextStyle(
              color: Colors.white,
              fontSize: 32,
              fontWeight: FontWeight.w700,
              height: 1.15,
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          Container(height: 1, color: Colors.white.withValues(alpha: 0.18)),
          const SizedBox(height: AppSpacing.xs),
          Row(
            children: [
              _Stat(
                value: blocked,
                label: 'Blocked',
                icon: Icons.block_rounded,
                active: filter == _AppFilter.blocked,
                onTap: () => onFilter(_AppFilter.blocked),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _Stat extends StatelessWidget {
  const _Stat({
    required this.value,
    required this.label,
    required this.icon,
    required this.active,
    required this.onTap,
  });

  final int value;
  final String label;
  final IconData icon;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => onTap(),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 90),
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
          decoration: BoxDecoration(
            color: active
                ? Colors.white.withValues(alpha: 0.20)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(AppRadius.md),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 15, color: Colors.white.withValues(alpha: 0.75)),
              const SizedBox(width: 5),
              Text(
                '$value',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.75),
                    fontSize: 11,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AppTile extends StatelessWidget {
  const _AppTile({
    required this.app,
    required this.canEdit,
    required this.onLimit,
    required this.onBlockChanged,
  });

  final AppRule app;
  final bool canEdit;
  final VoidCallback onLimit;
  final ValueChanged<bool> onBlockChanged;

  @override
  Widget build(BuildContext context) {
    final owners = app.owners.isNotEmpty ? app.owners.join(', ') : null;
    final exceptions = app.blocked && app.exceptions.isNotEmpty
        ? 'Allowed for ${app.exceptions.join(', ')}'
        : null;
    return Container(
      decoration: BoxDecoration(
        color: AppColors.surfaceOf(context),
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(
          color: app.effectivelyBlocked
              ? AppColors.danger.withValues(alpha: 0.35)
              : AppColors.borderOf(context),
        ),
      ),
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.sm,
        AppSpacing.sm,
        AppSpacing.sm,
      ),
      child: Row(
        children: [
          Container(
            width: 44,
            height: 44,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: app.color.withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(AppRadius.md),
            ),
            child: Text(
              app.initials,
              style: TextStyle(
                color: app.color,
                fontWeight: FontWeight.w700,
                fontSize: 18,
              ),
            ),
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  app.appName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 15,
                    color: AppColors.textPrimaryOf(context),
                  ),
                ),
                if (app.packageNames.length > 1)
                  Text(
                    'On ${app.packageNames.length} device versions',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: AppColors.textMuted,
                      fontSize: 11.5,
                    ),
                  ),
                if (owners != null || app.effectivelyBlocked ||
                    app.blockedByFamily || exceptions != null ||
                    app.dailyLimitMinutes > 0) ...[
                  const SizedBox(height: 5),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (app.effectivelyBlocked)
                        const _Tag(label: 'Blocked', color: AppColors.danger),
                      if (!app.effectivelyBlocked && app.dailyLimitMinutes > 0)
                        _Tag(
                          label: '${formatLimit(app.dailyLimitMinutes)}/day',
                          color: AppColors.warning,
                          icon: Icons.hourglass_bottom_rounded,
                        ),
                      if (app.blockedByFamily)
                        const _Tag(
                          label: 'All children',
                          color: AppColors.info,
                          icon: Icons.groups_2_rounded,
                        ),
                      if (app.blockedByFamily && app.allowedForChild)
                        _Tag(
                          label: 'Exception · ${relaxationRemaining(app.allowedUntil).toLowerCase()}',
                          color: app.allowedUntil == null ? AppColors.warning : AppColors.success,
                          icon: app.allowedUntil == null
                              ? Icons.all_inclusive_rounded
                              : Icons.schedule_rounded,
                        ),
                      if (exceptions != null)
                        Text(
                          exceptions,
                          style: const TextStyle(
                            color: AppColors.success,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      if (owners != null)
                        Text(
                          owners,
                          style: const TextStyle(
                            color: AppColors.textMuted,
                            fontSize: 12,
                          ),
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          if (!app.effectivelyBlocked)
            IconButton(
              tooltip: 'Daily limit',
              onPressed: canEdit ? onLimit : null,
              icon: Icon(
                Icons.hourglass_bottom_rounded,
                color: app.dailyLimitMinutes > 0
                    ? AppColors.warning
                    : AppColors.textMuted,
              ),
            ),
          Switch(
            value: app.effectivelyBlocked,
            onChanged: canEdit ? onBlockChanged : null,
          ),
        ],
      ),
    );
  }
}

/// A small state chip on an app row — what rule it carries, at a glance.
class _Tag extends StatelessWidget {
  const _Tag({required this.label, required this.color, this.icon});

  final String label;
  final Color color;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(AppRadius.sm),
        border: Border.all(color: color.withValues(alpha: 0.25)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 11, color: color),
            const SizedBox(width: 3),
          ],
          Text(
            label,
            style: TextStyle(
              color: color,
              fontSize: 11,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.2,
            ),
          ),
        ],
      ),
    );
  }
}
