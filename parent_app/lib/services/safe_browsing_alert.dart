enum SafeBrowsingAlertAction { none, cancel, restoreSilently, remind }

class SafeBrowsingAlertState {
  const SafeBrowsingAlertState({this.enabled, this.lastReminderMs, this.policyRevision});

  static const reminderInterval = Duration(minutes: 15);

  final bool? enabled;
  final int? lastReminderMs;
  final int? policyRevision;

  factory SafeBrowsingAlertState.fromMap(Map<String, dynamic> data) =>
      SafeBrowsingAlertState(
        enabled: data['enabled'] is bool ? data['enabled'] as bool : null,
        lastReminderMs: data['lastReminderMs'] is int &&
                (data['lastReminderMs'] as int) > 0
            ? data['lastReminderMs'] as int
            : null,
        policyRevision: data['policyRevision'] is int
            ? data['policyRevision'] as int
            : null,
      );

  Map<String, dynamic> toMap() => {
        'enabled': enabled,
        'lastReminderMs': lastReminderMs,
        'policyRevision': policyRevision,
      };

  SafeBrowsingAlertState observe(Object? value, {required bool confirmed, int? revision}) {
    if (value is! bool) return this;
    if (revision != null && policyRevision != null && revision < policyRevision!) return this;
    // A cache can seed an OFF warning, but cannot clear one or overturn a
    // known policy. Missing documents, pending writes and errors are not ON.
    if (!confirmed && (enabled != null || value)) return this;
    final nextRevision = confirmed ? (revision ?? policyRevision) : policyRevision;
    if (value == enabled && nextRevision == policyRevision) return this;
    return SafeBrowsingAlertState(
      enabled: value,
      lastReminderMs: value == enabled ? lastReminderMs : null,
      policyRevision: nextRevision,
    );
  }

  SafeBrowsingAlertAction action(DateTime now, {required bool visible}) {
    if (enabled == null) return SafeBrowsingAlertAction.none;
    if (enabled!) return SafeBrowsingAlertAction.cancel;
    final elapsed = now.millisecondsSinceEpoch - (lastReminderMs ?? 0);
    if (lastReminderMs == null || elapsed < 0 ||
        elapsed >= reminderInterval.inMilliseconds) {
      return SafeBrowsingAlertAction.remind;
    }
    return visible
        ? SafeBrowsingAlertAction.none
        : SafeBrowsingAlertAction.restoreSilently;
  }

  SafeBrowsingAlertState reminded(DateTime now) => SafeBrowsingAlertState(
        enabled: enabled,
        lastReminderMs: now.millisecondsSinceEpoch,
      policyRevision: policyRevision,
      );
}

abstract interface class SafeBrowsingAlertStore {
  Future<SafeBrowsingAlertState> load(String uid);
  Future<void> save(String uid, SafeBrowsingAlertState state);
}

abstract interface class SafeBrowsingAlertNotifications {
  Future<bool> isVisible(String uid);
  Future<bool> show(String uid, {required bool remind});
  Future<void> cancel(String uid);
}

class SafeBrowsingAlertController {
  SafeBrowsingAlertController({
    required this.store,
    required this.notifications,
    required this.isCurrent,
    required this.now,
  });

  final SafeBrowsingAlertStore store;
  final SafeBrowsingAlertNotifications notifications;
  final Future<bool> Function(String uid) isCurrent;
  final DateTime Function() now;

  Future<SafeBrowsingAlertState?> sync(
    String uid, {
    Object? enabled,
    bool confirmed = false,
    int? policyRevision,
  }) async {
    if (!await isCurrent(uid)) return null;
    final saved = await store.load(uid);
    if (!await isCurrent(uid)) return null;
    var state = saved.observe(enabled, confirmed: confirmed, revision: policyRevision);
    if (!identical(saved, state)) await store.save(uid, state);
    if (!await isCurrent(uid)) return null;
    try {
      final at = now();
      final visible = state.enabled == false && await notifications.isVisible(uid);
      if (!await isCurrent(uid)) return null;
      state = await store.load(uid);
      final action = state.action(at, visible: visible);
      switch (action) {
        case SafeBrowsingAlertAction.none:
          break;
        case SafeBrowsingAlertAction.cancel:
          await notifications.cancel(uid);
        case SafeBrowsingAlertAction.restoreSilently:
        case SafeBrowsingAlertAction.remind:
          final remind = action == SafeBrowsingAlertAction.remind;
          final shown = await notifications.show(uid, remind: remind);
          if (!await isCurrent(uid)) {
            // Tags are account-scoped: never cancel another parent's warning.
            await notifications.cancel(uid);
            return null;
          }
          final latest = await store.load(uid);
          if (latest.enabled != state.enabled || latest.policyRevision != state.policyRevision) {
            if (latest.enabled == true) await notifications.cancel(uid);
            return latest;
          }
          if (shown && remind) {
            state = latest.reminded(at);
            await store.save(uid, state);
          }
      }
    } catch (_) {
      // A denied notification or unavailable plugin cannot erase the banner.
    }
    return state;
  }
}