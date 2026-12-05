import 'package:flutter/material.dart';

import '../theme/tokens.dart';
import 'child.dart';

/// Kinds of alert surfaced to the guardian. Deliberately narrow: a blocked
/// website, unsafe content the child met in a chat or a video, or a
/// tamper/removal attempt.
enum AlertType {
  blockedWebsite,
  unsafeMessage,
  unsafeVideo,
  unsafeSearch,
  tamper,
  appInstalled,
  vpnActive,
  deviceSilent,
  safeBrowsingDisabled,
  updatePending,
  unknown,
}

/// Parses the string `type` stored on an alert document (with a couple of
/// legacy tamper-ish types mapped to [AlertType.tamper]).
AlertType alertTypeFromId(String? id) => switch (id) {
  'blockedWebsite' => AlertType.blockedWebsite,
  'unsafeMessage' => AlertType.unsafeMessage,
  'unsafeVideo' => AlertType.unsafeVideo,
  'unsafeSearch' => AlertType.unsafeSearch,
  'appInstalled' => AlertType.appInstalled,
  'vpnActive' => AlertType.vpnActive,
  'deviceSilent' => AlertType.deviceSilent,
  'safeBrowsingDisabled' => AlertType.safeBrowsingDisabled,
  'updatePending' => AlertType.updatePending,
  'tamper' || 'protectionOff' || 'protection_disabled' || 'secureModeOn' =>
    AlertType.tamper,
  _ => AlertType.unknown,
};

/// A short human "x minutes ago" style label for an alert time.
String timeAgo(DateTime at) {
  final diff = DateTime.now().difference(at);
  if (diff.inMinutes < 1) return 'just now';
  if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
  if (diff.inHours < 24) return '${diff.inHours}h ago';
  if (diff.inDays < 7) return '${diff.inDays}d ago';
  return '${at.day}/${at.month}';
}

extension AlertTypeUi on AlertType {
  /// The string the child agent writes, and the key the alert policy mutes by.
  /// Must match the ids parsed in [alertTypeFromId] and the types raised in the
  /// Kotlin agent.
  String get id => switch (this) {
    AlertType.blockedWebsite => 'blockedWebsite',
    AlertType.unsafeMessage => 'unsafeMessage',
    AlertType.unsafeVideo => 'unsafeVideo',
    AlertType.unsafeSearch => 'unsafeSearch',
    AlertType.tamper => 'tamper',
    AlertType.appInstalled => 'appInstalled',
    AlertType.vpnActive => 'vpnActive',
    AlertType.deviceSilent => 'deviceSilent',
    AlertType.safeBrowsingDisabled => 'safeBrowsingDisabled',
    AlertType.updatePending => 'updatePending',
    AlertType.unknown => 'unknown',
  };

  String get label => switch (this) {
    AlertType.blockedWebsite => 'Blocked website',
    AlertType.unsafeMessage => 'Unsafe message',
    AlertType.unsafeVideo => 'Unsafe video',
    AlertType.unsafeSearch => 'Unsafe search',
    AlertType.tamper => 'App tampering',
    AlertType.appInstalled => 'New app installed',
    AlertType.vpnActive => 'VPN turned on',
    AlertType.deviceSilent => 'Device not reporting',
    AlertType.safeBrowsingDisabled => 'Safe Browsing is off',
    AlertType.updatePending => 'App update pending',
    AlertType.unknown => 'Alert',
  };

  IconData get icon => switch (this) {
    AlertType.blockedWebsite => Icons.public_off_rounded,
    AlertType.unsafeMessage => Icons.forum_rounded,
    AlertType.unsafeVideo => Icons.smart_display_rounded,
    AlertType.unsafeSearch => Icons.search_rounded,
    AlertType.tamper => Icons.gpp_bad_rounded,
    AlertType.appInstalled => Icons.install_mobile_rounded,
    AlertType.vpnActive => Icons.vpn_lock_rounded,
    AlertType.deviceSilent => Icons.cloud_off_rounded,
    AlertType.safeBrowsingDisabled => Icons.gpp_bad_rounded,
    AlertType.updatePending => Icons.system_update_rounded,
    AlertType.unknown => Icons.notifications_rounded,
  };

  Color get color => switch (this) {
    AlertType.blockedWebsite => AppColors.danger,
    AlertType.unsafeMessage => AppColors.warning,
    AlertType.unsafeVideo => AppColors.warning,
    AlertType.unsafeSearch => AppColors.warning,
    AlertType.tamper => AppColors.danger,
    AlertType.appInstalled => AppColors.warning,
    AlertType.vpnActive => AppColors.danger,
    AlertType.deviceSilent => AppColors.danger,
    AlertType.safeBrowsingDisabled => AppColors.danger,
    AlertType.updatePending => AppColors.warning,
    AlertType.unknown => AppColors.info,
  };

  /// Whether the event is about monitoring itself rather than about something
  /// the child saw. These are the ones that, left alone, make every other
  /// reading meaningless.
  bool get isSecurity =>
      this == AlertType.tamper ||
      this == AlertType.appInstalled ||
      this == AlertType.vpnActive ||
      this == AlertType.safeBrowsingDisabled ||
      this == AlertType.updatePending ||
      this == AlertType.deviceSilent;

  /// The website was stopped; a message or a video had already been seen by the
  /// time it was read, so saying "blocked" would be a lie.
  bool get wasBlocked =>
      this == AlertType.blockedWebsite || this == AlertType.tamper;
}

class Alert {
  final AlertType type;
  final String detail;
  final String timeAgo;
  final String childId;

  /// The reporting device's parent-given name, so a family with several
  /// devices can tell which one raised the alert. Empty on old alerts.
  final String deviceName;

  /// What kind of unsafe content, e.g. 'adult' or 'gambling'. Empty when the
  /// term came from a parent's own keyword list, which has no category.
  final String category;

  const Alert(
    this.type,
    this.detail,
    this.timeAgo, {
    this.childId = '',
    this.deviceName = '',
    this.category = '',
  });
}

/// How long a paired profile may stay quiet before it is called out. Well past
/// [Child.heartbeatTimeout], which drives the live status dot: a phone that is
/// off overnight is not a problem, one that has said nothing for a day is.
const silentAfter = Duration(hours: 24);

/// One alert per paired profile that has stopped reporting altogether.
///
/// A device that has gone quiet cannot say so itself, which makes it the one
/// failure nobody is told about — and it hides every other reading behind it.
/// Derived on the parent from the roster rather than stored, so it costs no
/// write and can never itself go stale.
List<Alert> silentDeviceAlerts(List<Child> kids, {DateTime? now}) {
  final at = now ?? DateTime.now();
  final out = <Alert>[];
  for (final c in kids) {
    if (!c.paired) continue;
    final seen = c.lastSeenAt;
    if (seen != null && at.difference(seen) < silentAfter) continue;
    out.add(Alert(
      AlertType.deviceSilent,
      seen == null
          ? 'This profile has never reported in.'
          : 'Nothing reported since ${timeAgo(seen)}. The app may have been '
              'removed, force-stopped or left switched off.',
      seen == null ? 'never' : timeAgo(seen),
      childId: c.id,
    ));
  }
  return out;
}

List<Alert> currentProtectionAlerts(List<Child> kids, {required bool safeBrowsingEnabled}) => [
  for (final child in kids)
    if (child.paired) ...[
      if (!safeBrowsingEnabled)
        Alert(AlertType.safeBrowsingDisabled,
            'Site admin disabled automatic website protection. Your child is not protected by Safe Browsing on devices using this policy.',
            'currently off', childId: child.id),
      if (safeBrowsingEnabled)
        for (final device in child.devices)
          if (device.safeBrowsingEnabled == false)
            Alert(AlertType.safeBrowsingDisabled,
                '${device.label} last reported Safe Browsing OFF and has not yet confirmed the enabled policy.',
                device.lastSeenLabel, childId: child.id, deviceName: device.label),
      for (final device in child.devices)
        if (device.updatePending)
          Alert(AlertType.updatePending,
              '${device.label} still needs ${device.updateAvailableLabel.isEmpty ? 'build ${device.updateAvailableVersionCode}' : device.updateAvailableLabel}. '
              'Ask the child to tap the update reminder and approve installation.',
              device.updatePendingSince == null ? 'pending' : timeAgo(device.updatePendingSince!),
              childId: child.id, deviceName: device.label),
    ],
];

/// One day's total screen time (minutes) for the weekly bar chart.
class DailyUsage {
  final String dayLabel; // Mon, Tue, ...
  final int minutes;
  const DailyUsage(this.dayLabel, this.minutes);
}

const demoWeekUsage = <DailyUsage>[
  DailyUsage('Mon', 95),
  DailyUsage('Tue', 140),
  DailyUsage('Wed', 60),
  DailyUsage('Thu', 175),
  DailyUsage('Fri', 210),
  DailyUsage('Sat', 240),
  DailyUsage('Sun', 130),
];