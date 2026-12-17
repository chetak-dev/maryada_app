import 'package:flutter/material.dart';

import '../../data/db.dart';
import '../../data/family_repository.dart';
import '../../models/child.dart';
import '../../models/relaxation.dart';
import '../../theme/tokens.dart';
import '../../widgets/access_scope.dart';
import '../../widgets/profile_button.dart';
import '../../widgets/protection_mode_card.dart';
import '../../widgets/theme_toggle_button.dart';
import '../dashboard/dashboard_screen.dart';

/// Everything a parent can change: family rules, then each child's protection mode.
class ControlsScreen extends StatefulWidget {
  const ControlsScreen({super.key, this.uid});

  final String? uid;

  @override
  State<ControlsScreen> createState() => _ControlsScreenState();
}

class _ControlsScreenState extends State<ControlsScreen> {
  late final Stream<List<({Child child, String familyId})>>? _kids =
      widget.uid != null && Db.ready ? FamilyRepository.instance.watchMyChildren(widget.uid) : null;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final canEdit = AccessScope.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Controls'),
        actions: const [ThemeToggleButton(), ProfileButton(), SizedBox(width: AppSpacing.xs)],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(AppSpacing.md, AppSpacing.sm, AppSpacing.md, AppSpacing.xxl),
        children: [
          FamilyControls(uid: _kids == null ? null : widget.uid),
          const SizedBox(height: AppSpacing.sm),
          Text(
            'Screen time, app rules and blocked sites apply to every child in the family.',
            style: theme.textTheme.bodySmall?.copyWith(color: AppColors.textSecondaryOf(context)),
          ),
          if (_kids != null) ...[
            const SizedBox(height: AppSpacing.lg),
            Text('Protection mode', style: theme.textTheme.titleMedium),
            const SizedBox(height: AppSpacing.xs),
            Text(
              'Light protection blocks no apps — only adult and gambling sites and your block list. '
              'Use it instead of uninstalling Maryada.',
              style: theme.textTheme.bodySmall?.copyWith(color: AppColors.textSecondaryOf(context)),
            ),
            const SizedBox(height: AppSpacing.sm),
            StreamBuilder<List<({Child child, String familyId})>>(
              stream: _kids,
              builder: (context, snap) {
                if (!snap.hasData) {
                  return const Padding(
                    padding: EdgeInsets.all(AppSpacing.lg),
                    child: Center(child: CircularProgressIndicator()),
                  );
                }
                final kids = snap.data!.where((k) => k.child.paired && k.familyId.isNotEmpty).toList()
                  ..sort((a, b) {
                    final light = (b.child.lightProtection ? 1 : 0) - (a.child.lightProtection ? 1 : 0);
                    return light != 0 ? light : a.child.name.toLowerCase().compareTo(b.child.name.toLowerCase());
                  });
                if (kids.isEmpty) {
                  return Text('No linked devices yet.',
                      style: TextStyle(color: AppColors.textSecondaryOf(context)));
                }
                return Column(
                  children: [
                    for (final k in kids)
                      Padding(
                        padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                        child: _ModeCard(
                          key: ValueKey('mode-${k.child.id}'),
                          child: k.child,
                          familyId: k.familyId,
                          canEdit: canEdit,
                        ),
                      ),
                  ],
                );
              },
            ),
          ],
        ],
      ),
    );
  }
}

/// One child's protection mode: a status line and a Full / Light switch.
class _ModeCard extends StatefulWidget {
  const _ModeCard({super.key, required this.child, required this.familyId, required this.canEdit});
  final Child child;
  final String familyId;
  final bool canEdit;

  @override
  State<_ModeCard> createState() => _ModeCardState();
}

class _ModeCardState extends State<_ModeCard> {
  bool _saving = false;

  Future<void> _setLight(bool light) async {
    if (light == widget.child.lightProtection) return;
    setState(() => _saving = true);
    await changeProtectionMode(context, child: widget.child, familyId: widget.familyId, light: light);
    if (mounted) setState(() => _saving = false);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = widget.child;
    final light = c.lightProtection;
    final dnsOff = light && c.devices.any((d) => d.lightProtection && d.familyDns == false);
    final muted = AppColors.textSecondaryOf(context);

    final String status;
    final Color statusColor;
    if (dnsOff) {
      status = 'Light \u00b7 Safe DNS off';
      statusColor = AppColors.danger;
    } else if (light) {
      status = 'Light \u00b7 ${relaxationRemaining(c.protectionModeUntil).toLowerCase()}';
      statusColor = AppColors.success;
    } else {
      status = 'Full protection';
      statusColor = muted;
    }

    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                CircleAvatar(
                  radius: 20,
                  backgroundColor: c.avatarColor,
                  child: Text(c.initials,
                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(c.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
                      const SizedBox(height: 2),
                      Text(
                        status,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: statusColor,
                          fontWeight: light ? FontWeight.w600 : FontWeight.w400,
                        ),
                      ),
                    ],
                  ),
                ),
                if (_saving)
                  const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            SizedBox(
              width: double.infinity,
              child: SegmentedButton<bool>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(value: false, icon: Icon(Icons.shield_rounded), label: Text('Full')),
                  ButtonSegment(value: true, icon: Icon(Icons.shield_outlined), label: Text('Light')),
                ],
                selected: {light},
                onSelectionChanged: (!widget.canEdit || _saving) ? null : (s) => _setLight(s.first),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
