import 'package:cloud_firestore/cloud_firestore.dart';

import '../models/relaxation.dart';
import 'db.dart';

/// Categories every child device always blocks. Permanent by design — there is
/// no way to turn one off, not even for the site admin.
///
/// Must match `WebFilter.PROTECTIVE_CATEGORIES` in the child app, or this
/// screen reports a category as allowed while the device blocks it, or worse
/// the other way round.
const Set<String> kDefaultBlockedCategories = {
  'adult',
  'gambling',
  'drugs',
  'weapons',
  'violence',
  'malware',
  'phishing',
  'social',
};

/// A browser app seen on at least one child device.
class KnownBrowser {
  final String packageName;
  final String name;
  final int deviceCount;

  const KnownBrowser(this.packageName, this.name, this.deviceCount);

  /// Merges the `browsers` each device reports under `devices.<uid>`, sorted by name.
  static List<KnownBrowser> collect(Iterable<Map<String, dynamic>> children) {
    final names = <String, String>{};
    final counts = <String, int>{};
    for (final child in children) {
      final devices = child['devices'];
      if (devices is! Map) continue;
      for (final device in devices.values) {
        final browsers = device is Map ? device['browsers'] : null;
        if (browsers is! List) continue;
        for (final b in browsers) {
          if (b is! Map) continue;
          final pkg = b['packageName'];
          if (pkg is! String || pkg.isEmpty) continue;
          final name = b['appName'];
          names[pkg] = name is String && name.trim().isNotEmpty ? name.trim() : pkg;
          counts[pkg] = (counts[pkg] ?? 0) + 1;
        }
      }
    }
    final out = [
      for (final pkg in names.keys) KnownBrowser(pkg, names[pkg]!, counts[pkg]!),
    ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return out;
  }
}

/// The site admin's global browser / safe-browsing policy (`appConfig/webPolicy`).
///
/// The `*Setting` fields are what is stored; the getters apply [expiresAt], so a
/// timed setting reads as off once its end time passes, exactly as the child does.
class WebPolicy {
  final bool safeBrowsingSetting;
  final bool blockOtherBrowsers;
  final bool otherBrowsersBlockedSetting;
  final Set<String> allowedBrowsersSetting;
  final Set<String> blockedBrowsers;
  final bool youtubeInBrowserSetting;
  final bool incognitoSetting;
  final Map<String, DateTime> expiresAt;
  final Set<String> blockedCategories;

  const WebPolicy({
    this.safeBrowsingSetting = true,
    this.blockOtherBrowsers = false,
    this.otherBrowsersBlockedSetting = true,
    this.allowedBrowsersSetting = const {},
    this.blockedBrowsers = const {},
    this.youtubeInBrowserSetting = false,
    this.incognitoSetting = false,
    this.expiresAt = const {},
    this.blockedCategories = kDefaultBlockedCategories,
  });

  static const chrome = 'com.android.chrome';

  bool _live(String key) => relaxationLive(expiresAt[key]);

  bool get safeBrowsingEnabled => safeBrowsingSetting || !_live(RelaxKey.safeBrowsingOff);
  bool get youtubeInBrowserAllowed => youtubeInBrowserSetting && _live(RelaxKey.youtubeInBrowser);
  bool get allowIncognito => incognitoSetting && _live(RelaxKey.incognito);
  /// Android: browsers not in [allowedBrowsers]/[blockedBrowsers] are blocked
  /// when this is on (Chrome excepted); missing means on.
  bool get otherBrowsersBlocked => otherBrowsersBlockedSetting || !_live(RelaxKey.newBrowsers);
  Set<String> get allowedBrowsers =>
      {for (final p in allowedBrowsersSetting) if (_live(RelaxKey.browser(p))) p};

  /// Mirrors the child's BrowserAccess.blocks.
  bool blocksBrowser(String pkg) {
    if (blockedBrowsers.contains(pkg)) return true;
    if (allowedBrowsers.contains(pkg)) return false;
    if (pkg == chrome) return false;
    return otherBrowsersBlocked;
  }

  /// End time of a risky setting, or null when it has none.
  DateTime? endOf(String key) => expiresAt[key];

  /// Risky settings in force now; [names] labels browsers by package.
  List<ActiveRelaxation> activeRelaxations([Map<String, String> names = const {}]) => [
        if (!safeBrowsingEnabled)
          ActiveRelaxation(RelaxKey.safeBrowsingOff, 'Safe Browsing is off', endOf(RelaxKey.safeBrowsingOff)),
        if (youtubeInBrowserAllowed)
          ActiveRelaxation(RelaxKey.youtubeInBrowser, 'YouTube allowed in Chrome', endOf(RelaxKey.youtubeInBrowser)),
        if (allowIncognito)
          ActiveRelaxation(RelaxKey.incognito, 'Incognito mode allowed', endOf(RelaxKey.incognito)),
        if (!otherBrowsersBlocked)
          ActiveRelaxation(RelaxKey.newBrowsers, 'New browsers allowed', endOf(RelaxKey.newBrowsers)),
        for (final pkg in allowedBrowsers.toList()..sort())
          if (pkg != chrome && !blockedBrowsers.contains(pkg))
            ActiveRelaxation(RelaxKey.browser(pkg), '${names[pkg] ?? pkg} allowed',
                endOf(RelaxKey.browser(pkg))),
      ];

  /// The stored form of what is in force now: ended settings are written back
  /// as off and their end times dropped, so nothing can quietly come back.
  WebPolicy normalized() => WebPolicy(
        safeBrowsingSetting: safeBrowsingEnabled,
        blockOtherBrowsers: blockOtherBrowsers,
        otherBrowsersBlockedSetting: otherBrowsersBlocked,
        allowedBrowsersSetting: allowedBrowsers,
        blockedBrowsers: blockedBrowsers,
        youtubeInBrowserSetting: youtubeInBrowserAllowed,
        incognitoSetting: allowIncognito,
        expiresAt: {
          for (final e in expiresAt.entries)
            if (relaxationLive(e.value)) e.key: e.value,
        },
      );

  WebPolicy copyWith({
    bool? safeBrowsing,
    bool? otherBrowsersBlocked,
    Set<String>? allowedBrowsers,
    Set<String>? blockedBrowsers,
    bool? youtubeInBrowser,
    bool? incognito,
    Map<String, DateTime>? expiresAt,
  }) =>
      WebPolicy(
        safeBrowsingSetting: safeBrowsing ?? safeBrowsingSetting,
        blockOtherBrowsers: blockOtherBrowsers,
        otherBrowsersBlockedSetting: otherBrowsersBlocked ?? otherBrowsersBlockedSetting,
        allowedBrowsersSetting: allowedBrowsers ?? allowedBrowsersSetting,
        blockedBrowsers: blockedBrowsers ?? this.blockedBrowsers,
        youtubeInBrowserSetting: youtubeInBrowser ?? youtubeInBrowserSetting,
        incognitoSetting: incognito ?? incognitoSetting,
        expiresAt: expiresAt ?? this.expiresAt,
      );

  /// Sets ([until] non-null) or clears the end time of each of [keys].
  WebPolicy withEnds(Iterable<String> keys, DateTime? until) {
    final ends = {...expiresAt};
    for (final k in keys) {
      if (until == null) {
        ends.remove(k);
      } else {
        ends[k] = until;
      }
    }
    return copyWith(expiresAt: ends);
  }

  /// Turns one risky setting back off.
  WebPolicy turnedOff(String key) {
    final base = normalized().withEnds([key], null);
    if (key == RelaxKey.safeBrowsingOff) return base.copyWith(safeBrowsing: true);
    if (key == RelaxKey.youtubeInBrowser) return base.copyWith(youtubeInBrowser: false);
    if (key == RelaxKey.incognito) return base.copyWith(incognito: false);
    if (key == RelaxKey.newBrowsers) return base.copyWith(otherBrowsersBlocked: true);
    if (key.startsWith(RelaxKey.browserPrefix)) {
      final pkg = key.substring(RelaxKey.browserPrefix.length);
      return base.copyWith(
        allowedBrowsers: {...base.allowedBrowsersSetting}..remove(pkg),
        blockedBrowsers: {...base.blockedBrowsers, pkg},
      );
    }
    return base;
  }

  /// Every risky setting back off; an explicit Chrome allowance is kept.
  WebPolicy allTurnedOff() => normalized().copyWith(
        safeBrowsing: true,
        youtubeInBrowser: false,
        incognito: false,
        otherBrowsersBlocked: true,
        allowedBrowsers: allowedBrowsersSetting.contains(chrome) ? {chrome} : const {},
        expiresAt: const {},
      );

  Map<String, dynamic> toStored() => {
        'safeBrowsingEnabled': safeBrowsingSetting,
        'otherBrowsersBlocked': otherBrowsersBlockedSetting,
        'allowedBrowsers': allowedBrowsersSetting.toList()..sort(),
        'blockedBrowsers': blockedBrowsers.toList()..sort(),
        'youtubeInBrowserAllowed': youtubeInBrowserSetting,
        'allowIncognito': incognitoSetting,
        'expiresAt': {
          for (final e in expiresAt.entries) e.key: Timestamp.fromDate(e.value),
        },
      };

  static Set<String> _strings(Object? v) =>
      v is List ? {for (final e in v) if (e is String && e.isNotEmpty) e} : const {};

  static Map<String, DateTime> _ends(Object? v) => v is Map
      ? {
          for (final e in v.entries)
            if (e.key is String && e.value is Timestamp)
              e.key as String: (e.value as Timestamp).toDate(),
        }
      : const {};

  factory WebPolicy.fromMap(Map<String, dynamic>? m) {
    if (m == null) return const WebPolicy();
    return WebPolicy(
      safeBrowsingSetting: m['safeBrowsingEnabled'] != false,
      blockOtherBrowsers: m['blockOtherBrowsers'] == true,
      otherBrowsersBlockedSetting: m['otherBrowsersBlocked'] != false,
      allowedBrowsersSetting: _strings(m['allowedBrowsers']),
      blockedBrowsers: _strings(m['blockedBrowsers']),
      youtubeInBrowserSetting: m['youtubeInBrowserAllowed'] == true,
      incognitoSetting: m['allowIncognito'] == true,
      expiresAt: _ends(m['expiresAt']),
      // Deliberately NOT read from the doc: the categories are permanent, so
      // an old stored subset can't quietly re-enable anything.
      blockedCategories: kDefaultBlockedCategories,
    );
  }

  /// The stored Safe Browsing flag as the off-warning expects it (null when
  /// missing), but reading a timed "off" that has ended as on.
  static Object? effectiveSafeBrowsingField(Map<String, dynamic>? m) {
    final raw = m?['safeBrowsingEnabled'];
    if (raw == false && WebPolicy.fromMap(m).safeBrowsingEnabled) return true;
    return raw;
  }
}

/// A trusted site and, when it was added for a limited time, when it ends.
class TrustedSite {
  final String domain;
  final DateTime? until;
  const TrustedSite(this.domain, [this.until]);
}

/// Site-admin-only global web controls stored under `appConfig/*` (writable only
/// by the site admin per the security rules): per-category content keywords
/// (`appConfig/contentFilter`) and browser/safe-browsing policy
/// (`appConfig/webPolicy`). Read by every signed-in account and by child devices.
class SitePolicyRepository {
  SitePolicyRepository._();
  static final instance = SitePolicyRepository._();

  DocumentReference<Map<String, dynamic>> get _contentDoc =>
      Db.instance.collection('appConfig').doc('contentFilter');
  DocumentReference<Map<String, dynamic>> get _policyDoc =>
      Db.instance.collection('appConfig').doc('webPolicy');

  // ---- Content keywords, grouped by category ----------------------------

  Map<String, List<String>> _readCategories(Map<String, dynamic>? d) {
    final cats = d?['categories'];
    if (cats is! Map) return {};
    return {
      for (final e in cats.entries)
        e.key.toString(): (e.value is List)
            ? List<String>.from((e.value as List).map((x) => '$x'))
            : <String>[],
    };
  }

  Stream<Map<String, List<String>>> watchCategoryKeywords() =>
      _contentDoc.snapshots().map((d) => _readCategories(d.data()));

  /// Replaces the keyword list for one category. Other categories are untouched.
  Future<void> setCategoryKeywords(String category, List<String> keywords) {
    return _contentDoc.set(
      {
        'categories': {category: keywords},
        'updatedAt': FieldValue.serverTimestamp(),
      },
      SetOptions(merge: true),
    );
  }

  /// Site-admin exceptions to all website checks; app and schedule rules remain.
  /// Sites whose end time has passed are left out.
  Stream<List<TrustedSite>> watchTrustedSites() =>
      _contentDoc.snapshots().map((d) => _readSites(d.data()));

  Stream<List<String>> watchAllowedDomains() =>
      watchTrustedSites().map((s) => [for (final t in s) t.domain]);

  Future<List<String>> loadAllowedDomains() async =>
      [for (final t in _readSites((await _contentDoc.get()).data())) t.domain];

  static List<TrustedSite> _readSites(Map<String, dynamic>? m) {
    final raw = m?['allowedDomains'];
    if (raw is! List) return const [];
    final ends = WebPolicy._ends(m?['allowedDomainsExpiresAt']);
    return [
      for (final d in raw.map((e) => '$e').toList()..sort())
        if (relaxationLive(ends[d])) TrustedSite(d, ends[d]),
    ];
  }

  Future<void> setTrustedSites(List<TrustedSite> sites) {
    final live = [for (final s in sites) if (relaxationLive(s.until)) s]
      ..sort((a, b) => a.domain.compareTo(b.domain));
    final data = {
      'allowedDomains': [for (final s in live) s.domain],
      'allowedDomainsExpiresAt': {
        for (final s in live)
          if (s.until != null) s.domain: Timestamp.fromDate(s.until!),
      },
      'updatedAt': FieldValue.serverTimestamp(),
    };
    // mergeFields replaces the end-time map whole, so removed sites lose theirs.
    return _contentDoc.set(data, SetOptions(mergeFields: data.keys.toList()));
  }

  // ---- Browser / safe-browsing policy -----------------------------------

  Stream<WebPolicy> watchPolicy() =>
      _policyDoc.snapshots().map((d) => WebPolicy.fromMap(d.data()));

  /// Every browser any Android device has reported, newest devices included.
  /// Site admin only (reads all child profiles).
  Stream<List<KnownBrowser>> watchKnownBrowsers() => Db.instance
      .collectionGroup('children')
      .snapshots()
      .map((s) => KnownBrowser.collect(s.docs.map((d) => d.data())));

  /// Writes every policy setting and the end-time map as one replacement.
  Future<void> savePolicy(WebPolicy policy) {
    final data = {
      ...policy.toStored(),
      'updatedAt': FieldValue.serverTimestamp(),
    };
    return _policyDoc.set(data, SetOptions(mergeFields: data.keys.toList()));
  }

  // ---- Retention ---------------------------------------------------------

  DocumentReference<Map<String, dynamic>> get _retentionDoc =>
      Db.instance.collection('appConfig').doc('retention');

  Stream<RetentionPolicy> watchRetention() =>
      _retentionDoc.snapshots().map((d) => RetentionPolicy.fromMap(d.data()));

  Future<RetentionPolicy> loadRetention() async {
    final snap = await _retentionDoc.get();
    return RetentionPolicy.fromMap(snap.data());
  }

  /// [days] of 0 keeps activity forever.
  Future<void> setRetentionDays(int days) => _retentionDoc.set(
        {'days': days, 'updatedAt': FieldValue.serverTimestamp()},
        SetOptions(merge: true),
      );

  Future<void> markRetentionRun() => _retentionDoc.set(
        {'lastRunAt': FieldValue.serverTimestamp()},
        SetOptions(merge: true),
      );
}

/// How long children's activity is kept before it is deleted automatically
/// (`appConfig/retention`). Site-admin only, and global to every family.
class RetentionPolicy {
  const RetentionPolicy({this.days = 0, this.lastRunAt});

  /// 0 means "keep everything" — nothing is deleted automatically.
  final int days;
  final DateTime? lastRunAt;

  bool get enabled => days > 0;

  factory RetentionPolicy.fromMap(Map<String, dynamic>? m) {
    if (m == null) return const RetentionPolicy();
    final at = m['lastRunAt'];
    return RetentionPolicy(
      days: (m['days'] is num) ? (m['days'] as num).toInt() : 0,
      lastRunAt: at is Timestamp ? at.toDate() : null,
    );
  }
}
