import 'package:cloud_firestore/cloud_firestore.dart';

import '../models/activity.dart';
import '../models/app_usage.dart';
import '../models/child.dart';
import '../models/device.dart';
import '../models/screen_time_rule.dart';
import '../models/weekly_report.dart';
import 'app_calls_repository.dart';
import 'call_history_repository.dart';
import 'chat_history_repository.dart';
import 'db.dart';
import 'family_repository.dart';
import 'rules_repository.dart';
import 'usage_repository.dart';
import 'web_history_repository.dart';
import 'youtube_history_repository.dart';

/// One child's week plus the raw data behind each figure.
class ChildReport {
  const ChildReport({
    required this.week,
    required this.history,
    required this.child,
    required this.familyId,
    required this.dates,
    required this.days,
    required this.lastWeekDays,
    required this.alerts,
  });

  final ChildWeek week;

  /// Up to [trendWeeks] weeks, oldest first, ending with [week].
  final List<ChildWeek> history;
  final Child child;
  final String familyId;

  /// The week's dates, Monday first.
  final List<String> dates;

  /// Usage for [dates] only.
  final List<UsageDay> days;
  final List<UsageDay> lastWeekDays;

  /// This child's alerts during the week, newest first.
  final List<WeekAlert> alerts;

  List<WeekAlert> get blocks => [for (final a in alerts) if (a.type == AlertType.blockedWebsite) a];
  DateTime get weekStart => week.weekStart;
  DateTime get weekEnd => weekStart.add(const Duration(days: 7));
}

/// The activity feeds behind a single child's report. Loaded only when one
/// child is opened, and only for features its devices actually report.
class ReportExtras {
  const ReportExtras({
    this.videos = const [],
    this.visits = const [],
    this.searches = const [],
    this.calls = const [],
    this.appCalls = const [],
    this.chats = const [],
    this.rule,
  });

  final List<YoutubeVideo> videos;
  final List<WebVisit> visits;
  final List<WebSearch> searches;
  final List<CallRecord> calls;
  final List<AppCall> appCalls;
  final List<ChatSummary> chats;
  final ScreenTimeRule? rule;

  int get youtubeSeconds => videos.fold(0, (a, v) => a + v.watchedSeconds);
}

class WeeklyReportRepository {
  WeeklyReportRepository._();
  static final instance = WeeklyReportRepository._();

  // The family alert read is the costly one (up to [_alertLimit] documents),
  // so a drill-down from the family report reuses it instead of re-reading.
  static const _cacheFor = Duration(minutes: 3);
  static const _alertLimit = 2000;
  final _alertCache = <String, ({DateTime from, DateTime loadedAt, Future<List<WeekAlert>> data})>{};

  /// The first day read for a report on the week starting [weekStart].
  static DateTime historyStart(DateTime weekStart) =>
      weekStart.subtract(const Duration(days: 7 * (trendWeeks - 1)));

  Future<List<WeekAlert>> _alerts(String familyId, DateTime from, {bool refresh = false}) async {
    final hit = _alertCache[familyId];
    final fresh = hit != null &&
        !refresh &&
        !hit.from.isAfter(from) &&
        DateTime.now().difference(hit.loadedAt) < _cacheFor;
    if (!fresh) {
      final data = _readAlerts(familyId, from);
      _alertCache[familyId] = (from: from, loadedAt: DateTime.now(), data: data);
      data.catchError((_) {
        _alertCache.remove(familyId);
        return const <WeekAlert>[];
      });
    }
    final all = await _alertCache[familyId]!.data;
    return [for (final a in all) if (!a.at.isBefore(from)) a];
  }

  Future<List<WeekAlert>> _readAlerts(String familyId, DateTime from) async {
    final s = await Db.families
        .doc(familyId)
        .collection('alerts')
        .where('at', isGreaterThanOrEqualTo: Timestamp.fromDate(from))
        .orderBy('at', descending: true)
        .limit(_alertLimit)
        .get();
    return [
      for (final d in s.docs)
        if (d.data()['at'] is Timestamp)
          WeekAlert(
            type: alertTypeFromId(d.data()['type'] as String?),
            childId: '${d.data()['childId'] ?? ''}',
            at: (d.data()['at'] as Timestamp).toDate(),
            category: '${d.data()['category'] ?? ''}'.toLowerCase(),
            detail: '${d.data()['detail'] ?? ''}',
            deviceName: '${d.data()['deviceName'] ?? ''}',
          ),
    ];
  }

  /// Every profile with something to report, worst score first.
  Future<List<ChildReport>> loadFamily(String uid, DateTime weekStart, {bool refresh = false}) async {
    final prevStart = weekStart.subtract(const Duration(days: 7));
    final kids = await FamilyRepository.instance.watchMyChildren(uid).first;
    // A profile silent for the whole fortnight has nothing to report.
    final active = kids.where((k) =>
        k.child.paired &&
        k.familyId.isNotEmpty &&
        k.child.devices.any((d) => d.lastSeenAt?.isAfter(prevStart) ?? false));
    final out = await Future.wait(active.map((k) =>
        _load(k.child, k.familyId, weekStart, weeks: 2, refresh: refresh)));
    return out..sort((a, b) => a.week.score.compareTo(b.week.score));
  }

  /// One profile, with [trendWeeks] weeks of history.
  Future<ChildReport> loadChild(Child child, String familyId, DateTime weekStart, {bool refresh = false}) =>
      _load(child, familyId, weekStart, weeks: trendWeeks, refresh: refresh);

  Future<ChildReport> _load(
    Child child,
    String familyId,
    DateTime weekStart, {
    required int weeks,
    required bool refresh,
  }) async {
    if (refresh) _extrasCache.removeWhere((k, _) => k.startsWith('$familyId/${child.id}/'));
    final from = weekStart.subtract(Duration(days: 7 * (weeks - 1)));
    final end = weekStart.add(const Duration(days: 7));
    final results = await Future.wait([
      // Always the full trend span, so opening a child after the family view is a cache hit.
      _alerts(familyId, historyStart(weekStart), refresh: refresh),
      UsageRepository.instance.loadRange(
          familyId, child.id, usageDate(from), usageDate(end.subtract(const Duration(days: 1)))),
    ]);
    final alerts = [for (final a in results[0] as List<WeekAlert>) if (a.childId == child.id) a];
    final days = results[1] as List<UsageDay>;
    final blocks = [
      for (final a in alerts)
        if (a.type == AlertType.blockedWebsite) (category: a.category, at: a.at),
    ];
    final now = DateTime.now();
    final history = [
      for (var i = weeks - 1; i >= 0; i--)
        buildChildWeek(
          childId: child.id,
          name: child.name,
          weekStart: weekStart.subtract(Duration(days: 7 * i)),
          now: now,
          days: days,
          blocks: blocks,
        ),
    ];
    final dates = weekDates(weekStart);
    final lastDates = weekDates(weekStart.subtract(const Duration(days: 7))).toSet();
    return ChildReport(
      week: history.last,
      history: history,
      child: child,
      familyId: familyId,
      dates: dates,
      days: [for (final d in days) if (dates.contains(d.date)) d],
      lastWeekDays: [for (final d in days) if (lastDates.contains(d.date)) d],
      alerts: [for (final a in alerts) if (!a.at.isBefore(weekStart) && a.at.isBefore(end)) a],
    );
  }

  /// The feeds behind [r], read once and in parallel. A feed that fails comes
  /// back empty rather than hiding the others.
  Future<ReportExtras> loadExtras(ChildReport r, {bool refresh = false}) {
    final key = '${r.familyId}/${r.child.id}/${r.weekStart.millisecondsSinceEpoch}';
    final hit = _extrasCache[key];
    if (hit != null && !refresh && DateTime.now().difference(hit.loadedAt) < _cacheFor) return hit.data;
    final data = _readExtras(r);
    _extrasCache[key] = (loadedAt: DateTime.now(), data: data);
    return data;
  }

  final _extrasCache = <String, ({DateTime loadedAt, Future<ReportExtras> data})>{};

  Future<ReportExtras> _readExtras(ChildReport r) async {
    final c = r.child;
    final f = r.familyId;
    bool has(String feature) => DeviceFeature.supportedBy(c.devices, feature);
    bool inWeek(DateTime? at) => at != null && !at.isBefore(r.weekStart) && at.isBefore(r.weekEnd);
    Future<T> safe<T>(Future<T> Function() read, T empty) async {
      try {
        return await read();
      } catch (_) {
        return empty;
      }
    }

    final videos = has(DeviceFeature.youtube)
        ? safe(() => YoutubeHistoryRepository.instance.watch(f, c.id).first, const <YoutubeVideo>[])
        : Future.value(const <YoutubeVideo>[]);
    final web = has(DeviceFeature.webHistory)
        ? safe(() => WebHistoryRepository.instance.watch(f, c.id).first, const WebHistory())
        : Future.value(const WebHistory());
    final calls = has(DeviceFeature.calls)
        ? safe(() => CallHistoryRepository.instance.watch(f, c.id).first, const <CallRecord>[])
        : Future.value(const <CallRecord>[]);
    final chats = has(DeviceFeature.chats);
    final appCalls = chats
        ? safe(() => AppCallsRepository.instance.watch(f, c.id).first, const <AppCall>[])
        : Future.value(const <AppCall>[]);
    final threads = chats
        ? safe(() => ChatHistoryRepository.instance.loadActive(f, c.id, r.weekStart, r.weekEnd),
            const <ChatSummary>[])
        : Future.value(const <ChatSummary>[]);
    final rule = safe<ScreenTimeRule?>(() => RulesRepository.instance.watchScreenTime(f).first, null);

    final w = await web;
    return ReportExtras(
      videos: [for (final v in await videos) if (inWeek(v.at)) v],
      visits: [for (final v in w.visited) if (inWeek(v.at)) v],
      searches: [for (final s in w.searches) if (inWeek(s.at)) s],
      calls: [for (final x in await calls) if (inWeek(x.at)) x],
      appCalls: [for (final x in await appCalls) if (inWeek(x.at)) x],
      chats: await threads,
      rule: await rule,
    );
  }
}
