import 'package:flutter/material.dart';
import '../models/device.dart';
import '../theme/tokens.dart';

class DeviceUpdateCard extends StatelessWidget {
  const DeviceUpdateCard({super.key, required this.device});
  final Device device;

  @override
  Widget build(BuildContext context) {
    final target = device.updateAvailableLabel.isEmpty
        ? 'build ${device.updateAvailableVersionCode}' : device.updateAvailableLabel;
    final state = switch (device.updateState) {
      'downloading' => 'Downloading',
      'installing' => 'Waiting for Android to finish installation',
      'actionRequired' => 'Child must confirm installation',
      'failed' => 'Last update attempt failed; retry on the child device',
      _ => 'Waiting for the child to update',
    };
    return Card(
      color: AppColors.warning.withValues(alpha: 0.12),
      child: ListTile(
        leading: const Icon(Icons.system_update_rounded, color: AppColors.warning),
        title: Text('${device.label}: update pending'),
        subtitle: Text('$target\n$state. Reminders are scheduled every 6 hours while Maryada can run and show notifications.'),
        isThreeLine: true,
      ),
    );
  }
}