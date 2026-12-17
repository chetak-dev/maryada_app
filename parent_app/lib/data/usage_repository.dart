import 'package:cloud_firestore/cloud_firestore.dart';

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

  /// One-shot read of the same range.
  Future<List<UsageDay>> loadRange(String familyId, String childId, String from, String to) async {
    final s = await Db.child(familyId, childId)
        .collection('usage')
        .where('date', isGreaterThanOrEqualTo: from)
        .where('date', isLessThanOrEqualTo: to)
        .get();
    return [for (final d in s.docs) ?UsageDay.fromMap(d.data())];
  }

  /// Blocked-site alerts since [from], newest first, for the weekly report.
  Future<List<({String childId, String category, DateTime at})>> loadBlocks(
      String familyId, DateTime from) async {
    final s = await Db.families
        .doc(familyId)
        .collection('alerts')
        .where('at', isGreaterThanOrEqualTo: Timestamp.fromDate(from))
        .orderBy('at', descending: true)
        .limit(2000)
        .get();
    return [
      for (final d in s.docs)
        if (d.data()['type'] == 'blockedWebsite' && d.data()['at'] is Timestamp)
          (
            childId: '${d.data()['childId'] ?? ''}',
            category: '${d.data()['category'] ?? ''}'.toLowerCase(),
            at: (d.data()['at'] as Timestamp).toDate(),
          ),
    ];
  }
}
