import 'package:cloud_firestore/cloud_firestore.dart';

import 'db.dart';
import 'data_clear_repository.dart';
import 'family_repository.dart';
import 'site_policy_repository.dart';

/// Enforces the site admin's retention window.
///
/// There is no server-side scheduler on this project, so the purge runs from
/// the apps themselves: once a day, on open, everything older than the window
/// is deleted. The site admin's console covers every family; an editing
/// guardian covers their own, so a household whose admin rarely signs in still
/// gets the window it was promised. Each run is stamped in Firestore rather
/// than locally, so it stays once a day across people and devices.
class RetentionService {
  RetentionService._();

  static const _interval = Duration(hours: 20);
  static bool _running = false;
  static final _checkedFamilies = <String>{};

  /// Runs the purge if one is due. Safe to call on every app open; failures are
  /// swallowed because this is housekeeping, not something to interrupt an
  /// admin with.
  static Future<void> runIfDue() async {
    if (!Db.ready || _running) return;
    _running = true;
    try {
      final policy = await SitePolicyRepository.instance.loadRetention();
      if (!policy.enabled) return;
      final last = policy.lastRunAt;
      if (last != null && DateTime.now().difference(last) < _interval) return;

      final children = await DataClearRepository.instance.listAllChildren();
      if (children.isEmpty) return;
      await DataClearRepository.instance.clearActivity(
        children: children,
        cutoff: DateTime.now().subtract(Duration(days: policy.days)),
      );
      await SitePolicyRepository.instance.markRetentionRun();
    } catch (_) {
      // Retried on the next open.
    } finally {
      _running = false;
    }
  }

  /// The guardian's-own-family counterpart of [runIfDue]. Only for accounts
  /// with edit access: the deletes and the stamp are refused for anyone else.
  static Future<void> runForMyFamilyIfDue(String uid) async {
    if (!Db.ready || _running) return;
    _running = true;
    try {
      final familyId = await FamilyRepository.instance
          .watchMyFamilyId(uid)
          .first
          .timeout(const Duration(seconds: 30));
      // Once per family per app session; the Firestore stamp covers the rest.
      if (familyId.isEmpty || !_checkedFamilies.add(familyId)) return;
      final policy = await SitePolicyRepository.instance.loadRetention();
      if (!policy.enabled) return;
      final family = Db.families.doc(familyId);
      final last =
          ((await family.get()).data()?['retentionRanAt'] as Timestamp?)
              ?.toDate();
      if (last != null && DateTime.now().difference(last) < _interval) return;

      final children =
          await DataClearRepository.instance.listFamilyChildren(familyId);
      if (children.isNotEmpty) {
        await DataClearRepository.instance.clearActivity(
          children: children,
          cutoff: DateTime.now().subtract(Duration(days: policy.days)),
        );
      }
      await family.set(
        {'retentionRanAt': FieldValue.serverTimestamp()},
        SetOptions(merge: true),
      );
    } catch (_) {
      // Retried on the next open.
    } finally {
      _running = false;
    }
  }
}
