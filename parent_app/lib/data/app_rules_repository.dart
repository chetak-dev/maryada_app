import 'package:cloud_firestore/cloud_firestore.dart';

import '../models/relaxation.dart';
import 'db.dart';
import 'family_repository.dart';

/// The persisted per-app rule (keyed by package name).
class AppRuleData {
  final bool blocked;
  final int dailyLimitMinutes;
  final bool bankingAllowed;

  /// Child scope only: this child may use the app despite a family-wide block.
  /// False once a timed exception has ended.
  final bool allowed;

  /// When a timed exception ends; null when it stays until turned off.
  final DateTime? allowedUntil;
  const AppRuleData({
    this.blocked = false,
    this.dailyLimitMinutes = 0,
    this.bankingAllowed = false,
    this.allowed = false,
    this.allowedUntil,
  });

  factory AppRuleData.fromMap(Map<String, dynamic> m) {
    final raw = m['allowedUntil'];
    final until = raw is Timestamp ? raw.toDate() : null;
    final allowed = m['allowed'] == true && relaxationLive(until);
    return AppRuleData(
      blocked: m['blocked'] == true,
      dailyLimitMinutes: (m['dailyLimitMinutes'] as num?)?.toInt() ?? 0,
      bankingAllowed: m['bankingAllowed'] == true,
      allowed: allowed,
      allowedUntil: allowed ? until : null,
    );
  }
}

/// A real installed app reported by a child device.
class InstalledAppInfo {
  /// The package a rule is keyed by. When several packages share a display
  /// name this is the first of them, and [packageNames] holds them all.
  final String packageName;
  final String appName;

  /// Names of the children who have this app installed (family view).
  final List<String> owners;

  /// Every package that reported this display name.
  ///
  /// Each manufacturer ships its own Calculator, Clock and Weather, so across a
  /// household of mixed phones one app arrives under half a dozen package ids.
  /// A parent means "Calculator", not com.miui.calculator, so the row is one
  /// and a rule set on it is written to all of them.
  final List<String> packageNames;

  const InstalledAppInfo({
    required this.packageName,
    required this.appName,
    this.owners = const [],
    this.packageNames = const [],
  });

  /// All packages this row governs, never empty.
  List<String> get allPackages =>
      packageNames.isEmpty ? [packageName] : packageNames;
}

/// The one rule a row can show for the several packages it governs.
///
/// Reading only the first ruled package hid a mixed state (one manufacturer's
/// build blocked, the rest open). The strictest setting wins so the switch
/// says what the child actually feels, and the next save aligns them all.
AppRuleData? mergeRules(Iterable<AppRuleData?> rules) {
  AppRuleData? out;
  for (final r in rules) {
    if (r == null) continue;
    if (out == null) {
      out = r;
      continue;
    }
    final a = out.dailyLimitMinutes;
    final b = r.dailyLimitMinutes;
    out = AppRuleData(
      blocked: out.blocked || r.blocked,
      dailyLimitMinutes: a == 0 ? b : (b == 0 ? a : (a < b ? a : b)),
      bankingAllowed: out.bankingAllowed || r.bankingAllowed,
    );
  }
  return out;
}

/// Collapses apps that share a display name into a single row governing every
/// one of their packages.
///
/// Six rows all reading "Calculator" is not a list a parent can act on, and
/// blocking one manufacturer's while the rest stay open achieves nothing.
List<InstalledAppInfo> groupAppsByName(List<InstalledAppInfo> apps) {
  final byName = <String, List<InstalledAppInfo>>{};
  for (final a in apps) {
    (byName[a.appName.toLowerCase()] ??= <InstalledAppInfo>[]).add(a);
  }
  final out = <InstalledAppInfo>[];
  for (final group in byName.values) {
    final packages = <String>{for (final a in group) ...a.allPackages}.toList()
      ..sort();
    final owners = <String>{for (final a in group) ...a.owners}.toList()..sort();
    out.add(InstalledAppInfo(
      packageName: packages.first,
      appName: group.first.appName,
      owners: owners,
      packageNames: packages,
    ));
  }
  out.sort((a, b) => a.appName.toLowerCase().compareTo(b.appName.toLowerCase()));
  return out;
}

/// Reads/writes family-wide app rules. Firestore:
/// `families/{familyId}/appRules/{packageName}` -> { appName, blocked, dailyLimitMinutes }.
/// The child device reads this collection and enforces blocks locally.
class AppRulesRepository {
  AppRulesRepository._();
  static final instance = AppRulesRepository._();

  CollectionReference<Map<String, dynamic>> _col(
    String familyId, [
    String? childId,
  ]) => (childId == null || childId.isEmpty)
      ? Db.families.doc(familyId).collection('appRules')
      : Db.families
            .doc(familyId)
            .collection('children')
            .doc(childId)
            .collection('appRules');

  /// One-shot load of saved rules, keyed by package name. When [childId] is set,
  /// loads that child's own rules; otherwise the family-wide ("common") rules.
  Future<Map<String, AppRuleData>> load(
    String familyId, {
    String? childId,
  }) async {
    final snap = await _col(familyId, childId).get();
    return {
      for (final d in snap.docs) d.id: AppRuleData.fromMap(d.data()),
    };
  }

  /// Children with an exception per package, among [children] (id -> name).
  Future<Map<String, List<String>>> loadExceptions(
    String familyId,
    Map<String, String> children,
  ) async {
    final out = <String, List<String>>{};
    for (final entry in children.entries) {
      final snap = await _col(familyId, entry.key)
          .where('allowed', isEqualTo: true)
          .get();
      for (final d in snap.docs) {
        if (!AppRuleData.fromMap(d.data()).allowed) continue;
        (out[d.id] ??= <String>[]).add(entry.value);
      }
    }
    return out;
  }

  /// Saves a rule. When [childId] is set, it applies only to that child;
  /// otherwise it's a family-wide ("common") rule that applies to all children.
  Future<void> setRule(
    String familyId, {
    required String packageName,
    required String appName,
    required bool blocked,
    required int dailyLimitMinutes,
    required bool bankingAllowed,
    bool allowed = false,
    DateTime? allowedUntil,
    String? childId,
  }) => setRules(
        familyId,
        packageNames: [packageName],
        appName: appName,
        blocked: blocked,
        dailyLimitMinutes: dailyLimitMinutes,
        bankingAllowed: bankingAllowed,
        allowed: allowed,
        allowedUntil: allowedUntil,
        childId: childId,
      );

  /// Writes the same rule to every package in one batch, so a row governing
  /// several packages is never left half-applied by one rejected write.
  Future<void> setRules(
    String familyId, {
    required List<String> packageNames,
    required String appName,
    required bool blocked,
    required int dailyLimitMinutes,
    required bool bankingAllowed,
    bool allowed = false,
    DateTime? allowedUntil,
    String? childId,
  }) {
    final col = _col(familyId, childId);
    final batch = col.firestore.batch();
    final child = childId != null && childId.isNotEmpty;
    for (final pkg in packageNames) {
      batch.set(col.doc(pkg), {
        'appName': appName,
        'blocked': blocked,
        'dailyLimitMinutes': dailyLimitMinutes,
        'bankingAllowed': bankingAllowed,
        if (child) 'allowed': allowed,
        if (child)
          'allowedUntil': allowed && allowedUntil != null
              ? Timestamp.fromDate(allowedUntil)
              : FieldValue.delete(),
      }, SetOptions(merge: true));
    }
    return batch.commit();
  }

  /// Loads the real installed apps reported by the family's child devices,
  /// unioned by package name, each tagged with which children have it. Empty if
  /// no device has reported yet.
  Future<List<InstalledAppInfo>> loadInstalledApps(String familyId) async {
    // Scoped: a parent limited to one group must not see the apps of profiles
    // their grant excluded.
    final kids = await FamilyRepository.instance.scopedChildren(familyId);
    final names = <String, String>{};
    // A set, not a list: each of a child's devices reports its own inventory,
    // so a shared app used to name that child once per device.
    final owners = <String, Set<String>>{};
    for (final kid in kids.docs) {
      // A profile whose devices were all removed keeps its old report doc;
      // its apps must vanish from this list the moment it unpairs.
      if (kid.data()['paired'] != true) continue;
      final raw = (kid.data()['name'] as String?)?.trim();
      final label = (raw == null || raw.isEmpty) ? 'Child' : raw;
      for (final a in await _childApps(kid.reference)) {
        if (a is! Map) continue;
        final pkg = a['packageName'] as String?;
        final name = a['appName'] as String?;
        if (pkg == null || pkg.isEmpty) continue;
        names[pkg] = (name == null || name.isEmpty) ? pkg : name;
        (owners[pkg] ??= <String>{}).add(label);
      }
    }
    final list =
        names.entries
            .map(
              (e) => InstalledAppInfo(
                packageName: e.key,
                appName: e.value,
                owners: owners[e.key]?.toList() ?? const [],
              ),
            )
            .toList();
    return groupAppsByName(list);
  }

  /// Loads the installed apps reported by a single child device. Empty once
  /// the profile has no linked device — stale reports don't show.
  Future<List<InstalledAppInfo>> loadInstalledAppsForChild(
    String familyId,
    String childId, {
    String? deviceId,
    String? platform,
  }) async {
    final ref = Db.families.doc(familyId).collection('children').doc(childId);
    final childDoc = await ref.get();
    if (childDoc.data()?['paired'] != true) return const [];
    final byPackage = <String, String>{};
    _mergeReport(
      await _childApps(ref, deviceId: deviceId, platform: platform),
      byPackage,
    );
    return _sorted(byPackage);
  }

  /// Every device reports its own installed-apps document. A phone and a PC on
  /// one profile hold different apps, so they are merged rather than the last
  /// writer winning; `installedApps` is the shared document single-device
  /// builds wrote.
  Future<List<dynamic>> _childApps(
    DocumentReference<Map<String, dynamic>> childRef, {
    String? deviceId,
    String? platform,
  }) async {
    final reports = await childRef.collection('reports').get();
    final apps = <dynamic>[];
    for (final doc in reports.docs) {
      if (!acceptsInstalledAppsReport(
        doc.id,
        deviceId: deviceId,
        platform: platform,
      )) {
        continue;
      }
      apps.addAll((doc.data()['apps'] as List?) ?? const []);
    }
    return apps;
  }

  void _mergeReport(List<dynamic> apps, Map<String, String> into) {
    for (final a in apps) {
      if (a is Map) {
        final pkg = a['packageName'] as String?;
        final name = a['appName'] as String?;
        if (pkg != null && pkg.isNotEmpty) {
          into[pkg] = (name == null || name.isEmpty) ? pkg : name;
        }
      }
    }
  }

  List<InstalledAppInfo> _sorted(Map<String, String> byPackage) {
    final list =
        byPackage.entries
            .map((e) => InstalledAppInfo(packageName: e.key, appName: e.value))
            .toList()
          ..sort(
            (a, b) =>
                a.appName.toLowerCase().compareTo(b.appName.toLowerCase()),
          );
    return list;
  }
}

/// Whether one report document belongs in the current app-rules view.
bool acceptsInstalledAppsReport(
  String reportId, {
  String? deviceId,
  String? platform,
}) {
  if (!reportId.startsWith('installedApps')) return false;
  if (deviceId == null) return true;
  if (reportId == 'installedApps-$deviceId') return true;
  // Current Android builds still write one shared legacy report. Windows has
  // a per-device report and must never inherit this document.
  return platform == 'android' && reportId == 'installedApps';
}
