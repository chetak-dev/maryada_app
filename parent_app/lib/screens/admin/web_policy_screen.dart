import 'package:flutter/material.dart';

import '../../data/site_policy_repository.dart';
import '../../theme/tokens.dart';
import '../../widgets/feedback.dart';

/// Site-admin editor for the global browser / safe-browsing policy. These apply
/// to every child device and cannot be changed by org admins. The protective
/// content categories are always on and deliberately not listed here.
class WebPolicyScreen extends StatefulWidget {
  const WebPolicyScreen({super.key});

  @override
  State<WebPolicyScreen> createState() => _WebPolicyScreenState();
}

class _WebPolicyScreenState extends State<WebPolicyScreen> {
  late final _policy = SitePolicyRepository.instance.watchPolicy();
  bool _saving = false;

  Future<void> _setEnabled(bool enabled) async {
    if (_saving) return;
    if (!enabled) {
      final confirmed = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
        title: const Text('Turn off Safe Browsing?'),
        content: const Text('Automatic website protection will be disabled on updated Android devices. '
            'Parents will see a red protection warning. Explicit website blocks, Chrome-only access '
            'and pause/bedtime remain active.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Turn off')),
        ],
      ));
      if (confirmed != true || !mounted) return;
    }
    setState(() => _saving = true);
    try {
      await SitePolicyRepository.instance.setPolicy(safeBrowsingEnabled: enabled);
    } catch (e) {
      if (mounted) context.showError('Could not change Safe Browsing', e);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Browser & safe browsing')),
      body: StreamBuilder<WebPolicy>(
        stream: _policy,
        builder: (context, snap) {
          final p = snap.data ?? const WebPolicy();
          return ListView(
            padding: const EdgeInsets.fromLTRB(
                AppSpacing.md, AppSpacing.md, AppSpacing.md, AppSpacing.xxl),
            children: [
              Card(
                child: Column(
                  children: [
                    SwitchListTile(
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.md, vertical: AppSpacing.xs),
                      secondary: _icon(Icons.shield_rounded, p.safeBrowsingEnabled ? AppColors.success : AppColors.danger),
                      title: const Text('Safe browsing',
                          style: TextStyle(fontWeight: FontWeight.w700)),
                      subtitle: const Text(
                          'Controls automatic website protection. Only site admins can change this; '
                          'parents are warned when it is off.'),
                      value: p.safeBrowsingEnabled,
                      onChanged: _saving || !snap.hasData || snap.hasError ? null : _setEnabled,
                    ),
                    const Divider(height: 1, indent: 56),
                    ListTile(
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.md, vertical: AppSpacing.xs),
                      leading: _icon(Icons.public_off_rounded,
                          AppColors.primary),
                      title: const Text('Chrome only on Android',
                          style: TextStyle(fontWeight: FontWeight.w700)),
                      subtitle: const Text(
                        'Other browser apps stay blocked, including during '
                        'Temporary Access. This does not restrict banking or other non-browser apps.'),
                      trailing: const Icon(Icons.lock_rounded, color: AppColors.primary),
                    ),
                    const Divider(height: 1, indent: 56),
                    SwitchListTile(
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.md, vertical: AppSpacing.xs),
                      secondary:
                          _icon(Icons.visibility_off_rounded, AppColors.warning),
                      title: const Text('Allow incognito mode',
                          style: TextStyle(fontWeight: FontWeight.w700)),
                      subtitle: const Text(
                          'When off, incognito / private browsing is disabled in '
                          'Chrome so the filter can’t be bypassed.'),
                      value: p.allowIncognito,
                      onChanged: (v) => SitePolicyRepository.instance
                          .setPolicy(allowIncognito: v),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: AppSpacing.xs),
                child: Text(
                  'New controls require child v1.0.1(1) or later. Older Android builds keep their '
                  'previous behavior. Turning off Safe Browsing does not remove app blocks or pause/bedtime. '
                  'Trusted sites override website filtering; choose exceptions carefully.',
                  style: TextStyle(
                      color: AppColors.textSecondaryOf(context),
                      fontSize: 13),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _icon(IconData icon, Color color) => Container(
        width: 44,
        height: 44,
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(AppRadius.md),
        ),
        child: Icon(icon, color: color),
      );
}
