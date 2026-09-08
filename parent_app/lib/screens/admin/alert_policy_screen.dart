import 'package:flutter/material.dart';

import '../../data/alert_policy_repository.dart';
import '../../data/site_policy_repository.dart';
import '../../models/activity.dart';
import '../../theme/tokens.dart';
import '../../widgets/feedback.dart';

/// Site-admin control over which events are worth an alert.
///
/// Separate from blocking on purpose: switching an alert off here changes
/// nothing a child device enforces, only what a guardian is told about.
class AlertPolicyScreen extends StatefulWidget {
  const AlertPolicyScreen({super.key});

  @override
  State<AlertPolicyScreen> createState() => _AlertPolicyScreenState();
}

/// The types a guardian can silence. Tamper is absent because it never reaches
/// the feed, and unknown is not a real event.
const _controllable = <AlertType>[
  AlertType.blockedWebsite,
  AlertType.unsafeSearch,
  AlertType.unsafeMessage,
  AlertType.unsafeVideo,
  AlertType.appInstalled,
  AlertType.vpnActive,
  AlertType.deviceSilent,
];

String _explain(AlertType t) => switch (t) {
      AlertType.blockedWebsite => 'A site the filter stopped.',
      AlertType.unsafeSearch => 'A search that matched a blocked word.',
      AlertType.unsafeMessage => 'A chat message that matched a blocked word.',
      AlertType.unsafeVideo => 'A video title that matched a blocked word.',
      AlertType.appInstalled => 'A new app appeared on a device.',
      AlertType.vpnActive => 'A VPN was switched on.',
      AlertType.deviceSilent => 'A device stopped reporting for a day.',
      _ => '',
    };

class _AlertPolicyScreenState extends State<AlertPolicyScreen> {
  AlertPolicy? _policy;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    AlertPolicyRepository.instance.load().then((p) {
      if (mounted) setState(() => _policy = p);
    });
  }

  Future<void> _apply(AlertPolicy next) async {
    final previous = _policy;
    setState(() {
      _policy = next;
      _saving = true;
    });
    try {
      await AlertPolicyRepository.instance.save(next);
    } catch (e) {
      if (!mounted) return;
      setState(() => _policy = previous);
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(friendlyError(e))));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _toggleType(AlertType t, bool on) {
    final p = _policy!;
    final muted = Set<String>.from(p.mutedTypes);
    on ? muted.remove(t.id) : muted.add(t.id);
    _apply(AlertPolicy(mutedTypes: muted, mutedCategories: p.mutedCategories));
  }

  void _toggleCategory(String c, bool on) {
    final p = _policy!;
    final muted = Set<String>.from(p.mutedCategories);
    on ? muted.remove(c) : muted.add(c);
    _apply(AlertPolicy(mutedTypes: p.mutedTypes, mutedCategories: muted));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final p = _policy;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Alerts'),
        bottom: _saving
            ? const PreferredSize(
                preferredSize: Size.fromHeight(2),
                child: LinearProgressIndicator(minHeight: 2),
              )
            : null,
      ),
      body: p == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(AppSpacing.md),
              children: [
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(AppSpacing.md),
                    child: Text(
                      'Turning an alert off changes nothing a device blocks. '
                      'The site is still stopped and the activity is still '
                      'recorded \u2014 the guardian is simply not told about it.',
                      style: theme.textTheme.bodySmall
                          ?.copyWith(color: AppColors.textMuted),
                    ),
                  ),
                ),
                const SizedBox(height: AppSpacing.lg),
                Text('What raises an alert',
                    style: theme.textTheme.titleMedium),
                const SizedBox(height: AppSpacing.sm),
                Card(
                  child: Column(
                    children: [
                      for (final t in _controllable)
                        SwitchListTile(
                          value: !p.isTypeMuted(t),
                          onChanged: (v) => _toggleType(t, v),
                          secondary: Icon(t.icon, color: t.color),
                          title: Text(t.label),
                          subtitle: Text(_explain(t)),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: AppSpacing.lg),
                Text('By category', style: theme.textTheme.titleMedium),
                const SizedBox(height: AppSpacing.sm),
                Card(
                  child: Column(
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(AppSpacing.md,
                            AppSpacing.md, AppSpacing.md, AppSpacing.xs),
                        child: Text(
                          'Silences every alert carrying that category, whichever '
                          'kind it is. Use it when a category is worth blocking '
                          'but not worth reading about.',
                          style: theme.textTheme.bodySmall
                              ?.copyWith(color: AppColors.textMuted),
                        ),
                      ),
                      for (final c in kDefaultBlockedCategories)
                        SwitchListTile(
                          value: !p.isCategoryMuted(c),
                          onChanged: (v) => _toggleCategory(c, v),
                          title: Text(c[0].toUpperCase() + c.substring(1)),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: AppSpacing.xxl),
              ],
            ),
    );
  }
}
