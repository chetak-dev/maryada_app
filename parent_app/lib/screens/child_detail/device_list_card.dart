import 'package:flutter/material.dart';

import '../../models/device.dart';
import '../../theme/tokens.dart';

/// A profile's devices as one grouped card, a row per device. With several
/// devices, tapping a row picks which one the feature screens show.
class DeviceListCard extends StatelessWidget {
  const DeviceListCard({
    super.key,
    required this.devices,
    required this.selectedId,
    required this.onSelect,
    this.latestVersionCode = 0,
    this.onRename,
    this.onRemove,
  });

  final List<Device> devices;
  final String? selectedId;
  final ValueChanged<String> onSelect;
  final int latestVersionCode;

  /// Null hides the action for read-only guardians.
  final ValueChanged<Device>? onRename;
  final ValueChanged<Device>? onRemove;

  @override
  Widget build(BuildContext context) {
    final border = AppColors.borderOf(context);
    final several = devices.length > 1;
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < devices.length; i++) ...[
            if (i > 0) Divider(height: 1, indent: 66, color: border),
            _DeviceRow(
              device: devices[i],
              selectable: several,
              selected: several && devices[i].id == selectedId,
              updatePending: latestVersionCode > 0 &&
                  devices[i].appVersionCode > 0 &&
                  devices[i].appVersionCode < latestVersionCode,
              onTap: () => onSelect(devices[i].id),
              onRename: onRename == null ? null : () => onRename!(devices[i]),
              onRemove: onRemove == null ? null : () => onRemove!(devices[i]),
            ),
          ],
        ],
      ),
    );
  }
}

class _DeviceRow extends StatelessWidget {
  const _DeviceRow({
    required this.device,
    required this.selectable,
    required this.selected,
    required this.updatePending,
    required this.onTap,
    this.onRename,
    this.onRemove,
  });

  final Device device;
  final bool selectable;
  final bool selected;
  final bool updatePending;
  final VoidCallback onTap;
  final VoidCallback? onRename;
  final VoidCallback? onRemove;

  IconData get _statusIcon {
    if (device.likelyRemoved || device.removalUnlocked) return Icons.gpp_bad_rounded;
    if (device.temporaryAccessActive) return Icons.pause_circle_rounded;
    if (!device.allProtectionsOk) return Icons.warning_amber_rounded;
    if (device.isSilent) return Icons.cloud_off_rounded;
    return Icons.verified_user_rounded;
  }

  @override
  Widget build(BuildContext context) {
    final secondary = AppColors.textSecondaryOf(context);
    final showModel = device.deviceModel.isNotEmpty && device.deviceModel != device.label;
    // Healthy devices reported moments ago; only say when it matters.
    final status = device.severity > 0 && device.lastSeenAt != null
        ? '${device.statusLabel} \u00b7 ${device.lastSeenLabel.replaceFirst('Last seen ', '')}'
        : device.statusLabel;
    final hasMenu = onRename != null || onRemove != null;
    return Material(
      color: selected ? AppColors.primary.withValues(alpha: 0.06) : Colors.transparent,
      child: InkWell(
        onTap: selectable ? onTap : null,
        child: Padding(
          padding: EdgeInsets.fromLTRB(AppSpacing.md - 2, 10, hasMenu ? 0 : AppSpacing.md, 10),
          child: Row(
            children: [
              _DeviceAvatar(device: device),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(children: [
                      Flexible(
                        child: Text.rich(
                          TextSpan(children: [
                            TextSpan(
                              text: device.label,
                              style: TextStyle(
                                fontSize: 14.5,
                                fontWeight: FontWeight.w700,
                                color: AppColors.textPrimaryOf(context),
                              ),
                            ),
                            if (showModel)
                              TextSpan(
                                text: '  ${device.deviceModel}',
                                style: TextStyle(fontSize: 12, color: secondary),
                              ),
                          ]),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (selected) ...[
                        const SizedBox(width: 6),
                        const Icon(Icons.check_circle_rounded, size: 16, color: AppColors.primary),
                      ],
                    ]),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        _Chip(label: status, color: device.statusColor, icon: _statusIcon),
                        if (updatePending)
                          const _Chip(
                            label: 'Update pending',
                            color: AppColors.warning,
                            icon: Icons.system_update_rounded,
                          ),
                        if (device.versionLabel.isNotEmpty)
                          Text(device.versionLabel, style: TextStyle(color: secondary, fontSize: 11.5)),
                      ],
                    ),
                    if (device.missingProtectionLabels.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        'Missing: ${device.missingProtectionLabels.join(', ')}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: secondary, fontSize: 11.5),
                      ),
                    ],
                  ],
                ),
              ),
              if (hasMenu)
                PopupMenuButton<String>(
                  tooltip: 'Device options',
                  position: PopupMenuPosition.under,
                  icon: Icon(Icons.more_vert_rounded, size: 20, color: secondary),
                  onSelected: (v) {
                    if (v == 'rename') onRename?.call();
                    if (v == 'remove') onRemove?.call();
                  },
                  itemBuilder: (_) => [
                    if (onRename != null)
                      const PopupMenuItem(
                        value: 'rename',
                        child: ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(Icons.edit_outlined),
                          title: Text('Rename'),
                        ),
                      ),
                    if (onRemove != null)
                      const PopupMenuItem(
                        value: 'remove',
                        child: ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(Icons.delete_outline_rounded, color: AppColors.danger),
                          title: Text('Remove', style: TextStyle(color: AppColors.danger)),
                        ),
                      ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A small status chip sized for dense rows.
class _Chip extends StatelessWidget {
  const _Chip({required this.label, required this.color, required this.icon});
  final String label;
  final Color color;
  final IconData icon;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.11),
          borderRadius: BorderRadius.circular(AppRadius.pill),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 12, color: color),
          const SizedBox(width: 4),
          Text(label, style: TextStyle(color: color, fontSize: 11, fontWeight: FontWeight.w700)),
        ]),
      );
}

/// Platform icon in a tinted square, with the device's status as a corner dot.
class _DeviceAvatar extends StatelessWidget {
  const _DeviceAvatar({required this.device});
  final Device device;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 40,
      height: 40,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Container(
            width: 38,
            height: 38,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: device.platformColor.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(AppRadius.sm),
            ),
            child: Icon(device.icon, color: device.platformColor, size: 21),
          ),
          Positioned(
            right: 0,
            bottom: 0,
            child: Container(
              width: 12,
              height: 12,
              decoration: BoxDecoration(
                color: device.statusColor,
                shape: BoxShape.circle,
                border: Border.all(color: AppColors.surfaceOf(context), width: 2.5),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
