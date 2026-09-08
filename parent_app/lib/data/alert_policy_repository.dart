import 'package:cloud_firestore/cloud_firestore.dart';

import '../models/activity.dart';
import 'db.dart';

/// Which alerts are worth telling a guardian about (`appConfig/alertPolicy`).
///
/// Blocking and alerting were the same decision, and they are not the same
/// question. A keyword is added so a *site* is blocked; the same word appearing
/// in a chat is then reported as well, which is noise the guardian never asked
/// for and cannot switch off without also unblocking the site.
///
/// So this is a separate, purely presentational control: enforcement on the
/// child device is untouched, only whether an event is worth an alert. Stored
/// as what is MUTED rather than what is on, so an alert type added in a later
/// release is heard by default rather than silently suppressed.
class AlertPolicy {
  final Set<String> mutedTypes;
  final Set<String> mutedCategories;

  const AlertPolicy({
    this.mutedTypes = const {},
    this.mutedCategories = const {},
  });

  factory AlertPolicy.fromMap(Map<String, dynamic>? m) {
    Set<String> read(String key, {bool lower = false}) {
      final v = m?[key];
      if (v is! List) return const {};
      return v
          .map((x) => lower ? '$x'.trim().toLowerCase() : '$x'.trim())
          .where((x) => x.isNotEmpty)
          .toSet();
    }

    return AlertPolicy(
      // Type ids are camelCase and must survive verbatim; categories are
      // lower-case everywhere, so only those are folded.
      mutedTypes: read('mutedTypes'),
      mutedCategories: read('mutedCategories', lower: true),
    );
  }

  bool allows(AlertType type, String category) {
    if (mutedTypes.contains(type.id)) return false;
    if (category.isNotEmpty &&
        mutedCategories.contains(category.toLowerCase())) {
      return false;
    }
    return true;
  }

  bool isTypeMuted(AlertType type) => mutedTypes.contains(type.id);
  bool isCategoryMuted(String category) =>
      mutedCategories.contains(category.toLowerCase());

  Map<String, dynamic> toMap() => {
        'mutedTypes': mutedTypes.toList()..sort(),
        'mutedCategories': mutedCategories.toList()..sort(),
        'updatedAt': FieldValue.serverTimestamp(),
      };
}

class AlertPolicyRepository {
  AlertPolicyRepository._();
  static final instance = AlertPolicyRepository._();

  DocumentReference<Map<String, dynamic>> get _doc =>
      Db.instance.collection('appConfig').doc('alertPolicy');

  Stream<AlertPolicy> watch() =>
      _doc.snapshots().map((s) => AlertPolicy.fromMap(s.data()));

  Future<AlertPolicy> load() async =>
      AlertPolicy.fromMap((await _doc.get()).data());

  Future<void> save(AlertPolicy policy) =>
      _doc.set(policy.toMap(), SetOptions(merge: true));
}
