import 'package:package_info_plus/package_info_plus.dart';

/// The running build's own version, read from the installed package rather
/// than a constant — a hand-maintained copy drifts, and the whole point is to
/// know exactly which build a device is on.
class AppVersion {
  AppVersion._();

  static const releaseRevision = 3;

  /// Display revision is independent of the monotonic package build code.
  static String label = '';

  /// The build number Android compares when deciding whether an APK is newer.
  static int build = 0;

  static Future<void> load() async {
    try {
      final info = await PackageInfo.fromPlatform();
      label = displayLabel(info.version);
      build = int.tryParse(info.buildNumber) ?? 0;
    } catch (_) {
      label = '';
      build = 0;
    }
  }

  static String displayLabel(String version) => 'v$version($releaseRevision)';
}
