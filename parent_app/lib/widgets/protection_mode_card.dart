import 'package:flutter/material.dart';

import '../data/family_repository.dart';
import '../models/child.dart';
import '../models/relaxation.dart';
import '../theme/tokens.dart';
import 'feedback.dart';
import 'relax_duration_dialog.dart';

/// Asks (with a duration for Light) and saves the mode. Returns true when saved.
Future<bool> changeProtectionMode(
  BuildContext context, {
  required Child child,
  required String familyId,
  required bool light,
}) async {
  final name = child.name;
  DateTime? until;
  if (light) {
    final choice = await askRelaxDuration(
      context,
      title: 'Switch $name to Light protection?',
      message: 'No app will be blocked: app rules, limits, pause and bedtime '
          'are off. Only adult and gambling sites and your block list stay '
          'blocked. Activity is still reported and Maryada still can\u2019t '
          'be removed.',
      action: 'Switch',
    );
    if (choice == null || !context.mounted) return false;
    until = choice.until;
  }
  try {
    await FamilyRepository.instance.setProtectionMode(familyId, child.id, light: light, until: until);
    if (context.mounted) {
      context.showMessage(light
          ? '$name is switching to Light protection.'
          : '$name is back on full protection.');
    }
    return true;
  } catch (e) {
    if (context.mounted) context.showError('Couldn\u2019t change protection', e);
    return false;
  }
}

/// Full vs Light protection for one profile — the alternative to uninstalling
/// when App blocking gets in the way (banking apps, false blocks, a slow phone).
class ProtectionModeCard extends StatefulWidget {
  const ProtectionModeCard({
    super.key,
    required this.child,
    required this.familyId,
    required this.canEdit,
  });

  final Child child;
  final String familyId;
  final bool canEdit;

  @override
  State<ProtectionModeCard> createState() => _ProtectionModeCardState();
}

class _ProtectionModeCardState extends State<ProtectionModeCard> {
  bool _saving = false;

  Future<void> _switch(bool light) async {
    setState(() => _saving = true);
    await changeProtectionMode(context, child: widget.child, familyId: widget.familyId, light: light);
    if (mounted) setState(() => _saving = false);
  }

  @override
  Widget build(BuildContext context) {
    final child = widget.child;
    final light = child.lightProtection;
    final devices = child.devices;
    final applied = devices.where((d) => d.lightProtection == light).length;
    final waiting = devices.isNotEmpty && applied < devices.length;
    final dnsOff = light && devices.any((d) => d.lightProtection && d.familyDns == false);
    final color = light ? AppColors.success : AppColors.primary;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(AppRadius.md),
                  ),
                  child: Icon(light ? Icons.eco_rounded : Icons.shield_rounded, color: color),
                ),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(light ? 'Light protection' : 'Full protection',
                          style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15.5)),
                      Text(
                        light
                            ? relaxationRemaining(child.protectionModeUntil)
                            : 'Every safeguard on',
                        style: TextStyle(fontSize: 12.5, color: AppColors.textSecondaryOf(context)),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (waiting) ...[
              const SizedBox(height: AppSpacing.sm),
              Text(
                'Waiting for ${devices.length - applied} device${devices.length - applied == 1 ? '' : 's'} to apply it.',
                style: const TextStyle(fontSize: 12.5, color: AppColors.warning, fontWeight: FontWeight.w600),
              ),
            ],
            if (dnsOff) ...[
              const SizedBox(height: AppSpacing.sm),
              const Text(
                'Safe DNS is not set on the phone yet. The child app shows how.',
                style: TextStyle(fontSize: 12.5, color: AppColors.danger, fontWeight: FontWeight.w600),
              ),
            ],
            const SizedBox(height: AppSpacing.sm),
            Text(
              light
                  ? 'Use this instead of uninstalling when App blocking gets in the way.'
                  : 'Problems with banking apps or wrong blocks? Switch to Light protection instead of uninstalling.',
              style: TextStyle(fontSize: 12.5, color: AppColors.textSecondaryOf(context)),
            ),
            if (widget.canEdit) ...[
              const SizedBox(height: AppSpacing.md),
              Align(
                alignment: Alignment.centerRight,
                child: _saving
                    ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2))
                    : light
                        ? FilledButton.icon(
                            style: FilledButton.styleFrom(minimumSize: const Size(0, 44)),
                            onPressed: () => _switch(false),
                            icon: const Icon(Icons.shield_rounded, size: 18),
                            label: const Text('Back to full protection'),
                          )
                        : OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(minimumSize: const Size(0, 44)),
                            onPressed: () => _switch(true),
                            icon: const Icon(Icons.eco_rounded, size: 18),
                            label: const Text('Switch to Light'),
                          ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
