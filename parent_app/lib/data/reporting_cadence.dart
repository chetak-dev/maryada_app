/// How often each child device should report that it is alive.
///
/// Firestore's free tier allows 20,000 writes a day for the whole project, and
/// every heartbeat is one write. The more devices share that allowance, the
/// less often each one may speak — so the cadence is derived from the number of
/// profiles rather than fixed, and a small household gets a much fresher screen
/// than a large one without anybody having to tune it.
class ReportingCadence {
  ReportingCadence._();

  /// Heartbeat writes a day for the whole family. The rest of the allowance is
  /// left for activity (web, calls, messages), which only writes when there is
  /// something new to say.
  static const dailyWriteBudget = 6000;

  /// Never faster than this: the gain in freshness stops being visible to a
  /// parent well before the cost in battery and radio wake-ups does.
  static const floor = Duration(minutes: 5);

  /// Never slower than this. A device is called "not reporting" after an hour
  /// of silence, so the slowest cadence still leaves room for three missed
  /// beats before a healthy phone would be accused of being offline.
  static const ceiling = Duration(minutes: 20);

  /// The interval for a family of [childCount] profiles, clamped to
  /// [floor]..[ceiling].
  static Duration forChildCount(int childCount) {
    if (childCount <= 0) return ceiling;
    final perDevicePerDay = dailyWriteBudget / childCount;
    final ms = Duration.millisecondsPerDay / perDevicePerDay;
    if (ms <= floor.inMilliseconds) return floor;
    if (ms >= ceiling.inMilliseconds) return ceiling;
    return Duration(milliseconds: ms.round());
  }

  /// How many calls and messages each device keeps in the cloud.
  ///
  /// These are NOT a write-count question: the whole feed is one document and
  /// one write however long the array is. What scales is EGRESS. A report
  /// replaces the entire array, and every guardian watching that document
  /// re-reads all of it, so a longer history multiplies bandwidth by the number
  /// of devices and the number of people looking — against a free tier that
  /// allows 10 GiB a month for the whole project.
  ///
  /// So the depth of history is a shared allowance, exactly like the heartbeat:
  /// a small household keeps months, and a large one keeps what it can afford
  /// without anybody having to tune it.
  static const callEntryBudget = 6500;
  static const callFloor = 150;
  static const callCeiling = 500;

  /// Messages carry their body, so they cost roughly twice a call each.
  static const smsEntryBudget = 4000;
  static const smsFloor = 100;
  static const smsCeiling = 300;

  static int _share(int budget, int childCount, int floorAt, int ceilingAt) {
    if (childCount <= 0) return floorAt;
    final share = budget ~/ childCount;
    return share.clamp(floorAt, ceilingAt);
  }

  static int callHistoryCap(int childCount) =>
      _share(callEntryBudget, childCount, callFloor, callCeiling);

  static int smsHistoryCap(int childCount) =>
      _share(smsEntryBudget, childCount, smsFloor, smsCeiling);
}
