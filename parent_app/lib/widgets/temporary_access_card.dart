import 'package:flutter/material.dart';

import '../models/device.dart';
import '../theme/tokens.dart';

class TemporaryAccessCard extends StatelessWidget {
  const TemporaryAccessCard({super.key, required this.device});
  final Device device;

  @override
  Widget build(BuildContext context) {
    final unavailable = device.selectiveLockEnforcementAvailable == false;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: AppColors.danger.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: AppColors.danger.withValues(alpha: 0.30)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.shield_outlined, color: AppColors.danger),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${device.label}: Temporary Access',
                    style: const TextStyle(fontWeight: FontWeight.w700, color: AppColors.danger)),
                const SizedBox(height: 4),
                Text(
                  'Website filtering and on-screen monitoring are paused. '
                  'The child must restore App blocking after banking. '
                  '${unavailable ? 'The app-lock fallback is also unavailable; restore the missing permissions.' : 'Chrome, WhatsApp and YouTube are restricted while monitoring is off. Parent blocks and pause/bedtime still apply.'}',
                  style: TextStyle(fontSize: 12, color: AppColors.textSecondaryOf(context)),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}