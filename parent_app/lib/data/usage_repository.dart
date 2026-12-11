import '../models/app_usage.dart';
import 'db.dart';

/// Reads the per-device, per-day app usage the child devices upload.
class UsageRepository {
  UsageRepository._();
  static final instance = UsageRepository._();

  /// Every device's days from [from] to [to] (yyyy-MM-dd, inclusive).
  Stream<List<UsageDay>> watchRange(String familyId, String childId, String from, String to) =>
      Db.child(familyId, childId)
          .collection('usage')
          .where('date', isGreaterThanOrEqualTo: from)
          .where('date', isLessThanOrEqualTo: to)
          .snapshots()
          .map((s) => [for (final d in s.docs) ?UsageDay.fromMap(d.data())]);
}
