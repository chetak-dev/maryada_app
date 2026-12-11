/// Risky settings that can be switched on for a limited time. Keys must match
/// `Relaxations` in the child app.
class RelaxKey {
  RelaxKey._();
  static const safeBrowsingOff = 'safeBrowsingOff';
  static const youtubeInBrowser = 'youtubeInBrowser';
  static const incognito = 'incognito';
  static const newBrowsers = 'newBrowsers';
  static const browserPrefix = 'browser:';
  static String browser(String pkg) => '$browserPrefix$pkg';
}

/// A risky setting that is currently on. [until] is null when it stays on
/// until someone turns it off.
class ActiveRelaxation {
  final String key;
  final String label;
  final DateTime? until;
  const ActiveRelaxation(this.key, this.label, this.until);
}

/// True while a setting with end time [until] is still in force.
bool relaxationLive(DateTime? until, [DateTime? now]) =>
    until == null || (now ?? DateTime.now()).isBefore(until);

/// "Ends in 45 min" / "Ends in 3 h" / "Ends in 2 days" / "Until turned off".
String relaxationRemaining(DateTime? until, [DateTime? now]) {
  if (until == null) return 'Until turned off';
  final left = until.difference(now ?? DateTime.now());
  if (left.inMinutes < 1) return 'Ending now';
  if (left.inMinutes < 60) return 'Ends in ${left.inMinutes} min';
  if (left.inHours < 48) {
    final h = left.inHours;
    final m = left.inMinutes % 60;
    return m == 0 || h >= 10 ? 'Ends in $h h' : 'Ends in $h h $m min';
  }
  return 'Ends in ${left.inDays} days';
}
