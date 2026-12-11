import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/site_policy_repository.dart';
import '../models/app_user.dart';
import 'safe_browsing_alert.dart';

class SafeBrowsingWatch with WidgetsBindingObserver {
  SafeBrowsingWatch._();
  static final instance = SafeBrowsingWatch._();

  final disabled = ValueNotifier<bool>(false);
  static const _accountKey = 'safeBrowsingAlertAccount';
  static const _permissionAskedKey = 'protectionNotificationPermissionAsked';
  static final _prefs = SharedPreferencesAsync();
  static final _notifications = SafeBrowsingNotifications();
  static final _controller = SafeBrowsingAlertController(
    store: _SafeBrowsingAlertPreferences(),
    notifications: _notifications,
    isCurrent: (uid) async =>
        FirebaseAuth.instance.currentUser?.uid == uid &&
        await _prefs.getString(_accountKey) == uid,
    now: DateTime.now,
  );

  StreamSubscription<User?>? _auth;
  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? _account;
  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? _policy;
  DocumentSnapshot<Map<String, dynamic>>? _lastPolicy;
  Timer? _timer;
  Future<void> _pending = Future.value();
  String? _uid;
  bool? _eligible;
  int _generation = 0;
  int _authGeneration = 0;

  static DocumentReference<Map<String, dynamic>> get _policyDoc =>
      FirebaseFirestore.instance.collection('appConfig').doc('webPolicy');

  static bool _allowed(String uid, Map<String, dynamic>? data) {
    if (data == null) return false;
    final user = AppUser.fromMap(uid, data);
    return user.hasAccess && !user.suspended;
  }

  void start() {
    if (_auth != null) return;
    WidgetsBinding.instance.addObserver(this);
    _auth = FirebaseAuth.instance.authStateChanges().listen(_bind);
  }

  void _enqueue(Future<void> Function() action) {
    _pending = _pending.then((_) => action()).catchError((Object error) {
      debugPrint('Safe Browsing warning could not sync: $error');
    });
  }

  void _bind(User? user) {
    final uid = user?.uid;
    final authGeneration = ++_authGeneration;
    _generation++;
    final generation = _generation;
    _uid = uid;
    _eligible = null;
    disabled.value = false;
    unawaited(_account?.cancel());
    unawaited(_policy?.cancel());
    _account = null;
    _policy = null;
    _lastPolicy = null;
    _timer?.cancel();
    _enqueue(() async {
      final previous = await _prefs.getString(_accountKey);
      if (previous != null && previous != uid) {
        await _notifications.cancel(previous);
      }
      if (generation != _generation) return;
      if (uid == null) await _prefs.remove(_accountKey);
    });
    if (uid == null) return;
    _account = FirebaseFirestore.instance.collection('users').doc(uid)
        .snapshots().listen((snapshot) {
      if (_uid != uid || authGeneration != _authGeneration) return;
      if (!snapshot.exists && snapshot.metadata.isFromCache) return;
      final allowed = _allowed(uid, snapshot.data());
      if (allowed == _eligible) return;
      _eligible = allowed;
      final token = ++_generation;
      unawaited(_policy?.cancel());
      _policy = null;
      _timer?.cancel();
      if (!allowed) disabled.value = false;
      _enqueue(() async {
        if (token != _generation) return;
        if (!allowed) {
          await _prefs.remove(_accountKey);
          await _notifications.cancel(uid);
          return;
        }
        await _prefs.setString(_accountKey, uid);
        await _sync(uid, token);
      });
      if (!allowed) return;
      _policy = _policyDoc.snapshots(includeMetadataChanges: true).listen(
        (snapshot) {
          _lastPolicy = snapshot;
          _enqueue(() => _sync(uid, token, snapshot: snapshot));
        },
        onError: (Object _) {
          // Keep the last OFF warning while the policy is unavailable.
        },
      );
      _timer = Timer.periodic(const Duration(minutes: 1), (_) {
        if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
          // The same snapshot reads differently once a timed "off" has ended.
          _enqueue(() => _sync(uid, token, snapshot: _lastPolicy));
        }
      });
    }, onError: (Object _) {});
  }

  Future<void> _sync(String uid, int token, {
    DocumentSnapshot<Map<String, dynamic>>? snapshot,
  }) async {
    if (token != _generation || _eligible != true || _uid != uid) return;
    final state = await _controller.sync(
      uid,
      enabled: WebPolicy.effectiveSafeBrowsingField(snapshot?.data()),
      policyRevision: _revision(snapshot),
      confirmed: snapshot != null && snapshot.exists &&
          !snapshot.metadata.isFromCache && !snapshot.metadata.hasPendingWrites,
    );
    if (token != _generation || state == null) return;
    disabled.value = state.enabled == false;
    if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
        SafeBrowsingNotifications.supported &&
        await _prefs.getBool(_permissionAskedKey) != true) {
      if (token != _generation ||
          WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
        return;
      }
      await _prefs.setBool(_permissionAskedKey, true);
      await _notifications.requestPermission();
      if (token == _generation) await _controller.sync(uid);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final uid = _uid;
    final token = _generation;
    if (state == AppLifecycleState.resumed && uid != null && _eligible == true) {
      _enqueue(() => _sync(uid, token));
    }
  }

  /// Uses the existing 15-minute Workmanager task, not a second dispatcher.
  static Future<void> checkInBackground() async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    final active = await _prefs.getString(_accountKey);
    if (active == null) return;
    if (uid != active) {
      await _notifications.cancel(active);
      return;
    }
    DocumentSnapshot<Map<String, dynamic>>? policy;
    try {
      final account = await FirebaseFirestore.instance.collection('users').doc(active)
          .get(const GetOptions(source: Source.server))
          .timeout(const Duration(seconds: 10));
      if (!_allowed(active, account.data())) {
        if (await _prefs.getString(_accountKey) == active) {
          await _prefs.remove(_accountKey);
        }
        await _notifications.cancel(active);
        return;
      }
      policy = await _policyDoc.get(const GetOptions(source: Source.server))
          .timeout(const Duration(seconds: 10));
    } catch (_) {
      // Offline or failed reads do not mean protection has been restored.
    }
    await _controller.sync(
      active,
      enabled: WebPolicy.effectiveSafeBrowsingField(policy?.data()),
      policyRevision: _revision(policy),
      confirmed: policy != null && policy.exists &&
          !policy.metadata.isFromCache && !policy.metadata.hasPendingWrites,
    );
  }

  static int? _revision(DocumentSnapshot<Map<String, dynamic>>? snapshot) {
    final at = snapshot?.data()?['updatedAt'];
    return at is Timestamp ? at.toDate().microsecondsSinceEpoch : null;
  }
}

class _SafeBrowsingAlertPreferences implements SafeBrowsingAlertStore {
  final _prefs = SharedPreferencesAsync();
  String _key(String uid) => 'safeBrowsingAlert.$uid';

  @override
  Future<SafeBrowsingAlertState> load(String uid) async {
    final raw = await _prefs.getString(_key(uid));
    if (raw != null) {
      try {
        final data = jsonDecode(raw);
        if (data is Map<String, dynamic>) return SafeBrowsingAlertState.fromMap(data);
      } on FormatException {
        // Wait for a real policy instead of assuming protection is enabled.
      }
    }
    return const SafeBrowsingAlertState();
  }

  @override
  Future<void> save(String uid, SafeBrowsingAlertState state) =>
      _prefs.setString(_key(uid), jsonEncode(state.toMap()));
}

class SafeBrowsingNotifications implements SafeBrowsingAlertNotifications {
  static const notificationId = 710601;
  static const channelId = 'maryada_safe_browsing';
  static bool get supported => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  final _plugin = FlutterLocalNotificationsPlugin();
  bool _initialized = false;
  String _tag(String uid) => '$channelId:$uid';

  Future<void> _initialize() async {
    if (!supported || _initialized) return;
    await _plugin.initialize(settings: const InitializationSettings(
      android: AndroidInitializationSettings('@mipmap/ic_launcher'),
    ));
    _initialized = true;
  }

  Future<void> requestPermission() async {
    if (!supported) return;
    await _initialize();
    await _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
        ?.requestNotificationsPermission();
  }

  static AndroidNotificationDetails details(String uid, {required bool remind}) =>
      AndroidNotificationDetails(
        channelId, 'Safe Browsing protection',
        channelDescription: 'Ongoing warning and reminders while Safe Browsing is off.',
        importance: Importance.high,
        priority: Priority.high,
        ongoing: true,
        autoCancel: false,
        onlyAlertOnce: !remind,
        silent: !remind,
        category: AndroidNotificationCategory.status,
        visibility: NotificationVisibility.private,
        color: const Color(0xFFDC2626),
        styleInformation: const BigTextStyleInformation(''),
        tag: '$channelId:$uid',
      );

  @override
  Future<bool> isVisible(String uid) async {
    if (!supported) return false;
    await _initialize();
    return (await _plugin.getActiveNotifications()).any(
      (notification) => notification.id == notificationId && notification.tag == _tag(uid),
    );
  }

  @override
  Future<bool> show(String uid, {required bool remind}) async {
    if (!supported) return false;
    await _initialize();
    final android = _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
    if (await android?.areNotificationsEnabled() == false) return false;
    final channels = await android?.getNotificationChannels();
    if (channels?.any((channel) => channel.id == channelId && channel.importance == Importance.none) == true) {
      return false;
    }
    await _plugin.show(
      id: notificationId,
      title: 'Safe Browsing is OFF',
      body: 'Automatic website protection was turned off. This warning stays active '
          'until the site admin turns Safe Browsing ON and the app confirms it.',
      notificationDetails: NotificationDetails(android: details(uid, remind: remind)),
      payload: 'safeBrowsingDisabled',
    );
    return true;
  }

  @override
  Future<void> cancel(String uid) async {
    if (!supported) return;
    await _initialize();
    await _plugin.cancel(id: notificationId, tag: _tag(uid));
  }
}