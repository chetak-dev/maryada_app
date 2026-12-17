import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../data/db.dart';
import '../../services/app_version.dart';
import '../../services/auth_service.dart';
import '../../theme/tokens.dart';
import '../../widgets/brand_mark.dart';
import '../../widgets/feedback.dart';
import '../profile/profile_screen.dart';
import '../settings/settings_screen.dart';

/// Account, settings, help and support.
class MoreScreen extends StatelessWidget {
  const MoreScreen({super.key, this.uid});

  final String? uid;

  void _open(BuildContext context, Widget screen) =>
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => screen));

  @override
  Widget build(BuildContext context) {
    final email = AuthService.instance.currentUser?.email ?? '';
    return Scaffold(
      appBar: AppBar(title: const Text('More')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(AppSpacing.md, AppSpacing.sm, AppSpacing.md, AppSpacing.xxl),
        children: [
          Card(
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () => _open(context, const ProfileScreen()),
              child: Padding(
                padding: const EdgeInsets.all(AppSpacing.md),
                child: Row(
                  children: [
                    const BrandMark(size: 44, showGlow: false),
                    const SizedBox(width: AppSpacing.md),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text('Your account', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
                          if (email.isNotEmpty)
                            Text(email,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(color: AppColors.textSecondaryOf(context))),
                        ],
                      ),
                    ),
                    const Icon(Icons.chevron_right_rounded, color: AppColors.textMuted),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          Card(
            child: Column(
              children: [
                _Tile(
                  icon: Icons.manage_accounts_rounded,
                  title: 'Profile & sign out',
                  onTap: () => _open(context, const ProfileScreen()),
                ),
                const Divider(height: 1, indent: 56),
                _Tile(
                  icon: Icons.palette_outlined,
                  color: const Color(0xFFDB2777),
                  title: 'Appearance & settings',
                  onTap: () => _open(context, SettingsScreen(uid: uid)),
                ),
                const Divider(height: 1, indent: 56),
                _Tile(
                  icon: Icons.help_outline_rounded,
                  color: AppColors.info,
                  title: 'Help & FAQ',
                  onTap: () => _open(context, const _ParentFaqScreen()),
                ),
                if (Db.ready) ...[
                  const Divider(height: 1, indent: 56),
                  const _SupportTile(),
                ],
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.xl),
          Center(
            child: Text(
              'Maryada ${AppVersion.label}\nMade with \u2764\ufe0f by ISKCON Brahmapur',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: AppColors.textMuted),
            ),
          ),
        ],
      ),
    );
  }
}

class _Tile extends StatelessWidget {
  const _Tile({required this.icon, required this.title, required this.onTap, this.color = AppColors.primary});
  final IconData icon;
  final String title;
  final VoidCallback onTap;
  final Color color;

  @override
  Widget build(BuildContext context) => ListTile(
        leading: _IconChip(icon: icon, color: color),
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
        trailing: const Icon(Icons.chevron_right_rounded, color: AppColors.textMuted),
        onTap: onTap,
      );
}

/// The site admin's support contact (`appConfig/support`), callable from here.
class _SupportTile extends StatefulWidget {
  const _SupportTile();

  @override
  State<_SupportTile> createState() => _SupportTileState();
}

class _SupportTileState extends State<_SupportTile> {
  late final Future<DocumentSnapshot<Map<String, dynamic>>> _doc =
      Db.instance.collection('appConfig').doc('support').get();

  Future<void> _launch(Uri uri) async {
    final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!ok && mounted) context.showError('Couldn\u2019t open that.');
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      future: _doc,
      builder: (context, snap) {
        final data = snap.data?.data();
        final phone = '${data?['phone'] ?? ''}'.trim();
        if (phone.isEmpty) return const SizedBox.shrink();
        final name = '${data?['name'] ?? ''}'.trim();
        final digits = phone.replaceAll(RegExp(r'[^0-9]'), '');
        return ListTile(
          leading: const _IconChip(icon: Icons.support_agent_rounded, color: AppColors.success),
          title: const Text('Contact support', style: TextStyle(fontWeight: FontWeight.w600)),
          subtitle: Text(name.isEmpty ? phone : '$name \u00b7 $phone'),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                tooltip: 'Call',
                icon: const Icon(Icons.call_rounded),
                onPressed: () => _launch(Uri(scheme: 'tel', path: phone)),
              ),
              IconButton(
                tooltip: 'WhatsApp',
                icon: const Icon(Icons.chat_rounded),
                onPressed: () => _launch(Uri.https('wa.me', '/$digits')),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _IconChip extends StatelessWidget {
  const _IconChip({required this.icon, required this.color});
  final IconData icon;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
        width: 38,
        height: 38,
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.13),
          borderRadius: BorderRadius.circular(AppRadius.md),
        ),
        child: Icon(icon, color: color, size: 20),
      );
}

class _ParentFaqScreen extends StatelessWidget {
  const _ParentFaqScreen();

  static const _faqs = [
    (
      'How do I add a child\u2019s phone?',
      'Open the child\u2019s profile from Home, tap Add device and enter the code in the Maryada app on the child\u2019s phone.'
    ),
    (
      'Which alerts are sent as notifications?',
      'Only attempts to open adult or gambling sites, and Maryada being uninstalled. Everything else waits in the Alerts tab.'
    ),
    (
      'What is Light protection?',
      'A gentler mode instead of uninstalling. No app is blocked (no app rules, limits, pause or bedtime); '
          'only adult and gambling sites and your block list stay blocked. Activity is still reported.'
    ),
    (
      'How do daily limits work?',
      'Set a family limit in Controls \u2192 Screen time, or a per-app limit with the hourglass in App rules. Nothing is '
          'limited until you set one. Calls always work.'
    ),
    (
      'Why does a phone say \u201cUpdate required\u201d?',
      'Every Maryada update is mandatory. The phone stays locked (calls still work) until the child taps Update now and installs it.'
    ),
    (
      'A device shows \u201cPermission missing\u201d',
      'Open the child\u2019s profile to see which permission is off, then ask the child to switch it back on in the Maryada app.'
    ),
    (
      'Can my child remove Maryada?',
      'Not while device admin is on. If it is switched off and the phone goes quiet, you get an uninstall alert.'
    ),
  ];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Help & FAQ')),
      body: ListView(
        padding: const EdgeInsets.all(AppSpacing.md),
        children: [
          Card(
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                for (final (i, (q, a)) in _faqs.indexed) ...[
                  if (i > 0) const Divider(height: 1),
                  ExpansionTile(
                    shape: const Border(),
                    title: Text(q, style: const TextStyle(fontWeight: FontWeight.w600)),
                    childrenPadding: const EdgeInsets.fromLTRB(AppSpacing.md, 0, AppSpacing.md, AppSpacing.md),
                    expandedCrossAxisAlignment: CrossAxisAlignment.start,
                    children: [Text(a)],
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
