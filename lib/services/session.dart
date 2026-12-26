import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/start_schedule.dart';
import '../src/rust/third_party/lnu_elytra.dart';
import '../src/rust/third_party/lnu_elytra/flutter.dart';
import 'local_vault.dart';
import 'log_store.dart';

part 'session_persistence.dart';

/// One confirmed account, its client and the plan for its own workspace.
class AppSession extends ChangeNotifier {
  AppSession({
    required int number,
    required this.isDuplicate,
    this.now = DateTime.now,
    this.canPersist = false,
  }) : _number = number;

  // Display position only. The session object identifies the workspace.
  int _number;
  int get number => _number;
  final bool Function(String identity, String site) isDuplicate;
  final DateTime Function() now;
  final bool canPersist;
  String? _sessionData;
  String? _rememberedPassword;
  bool get remembersPassword => _rememberedPassword != null;
  bool restoring = false;
  String? recoveryMessage;
  bool get canRetryRestore => _sessionData != null && !isLoggedIn && !restoring;
  bool _resumeSchedule = false;
  bool get hasReservation => _resumeSchedule || scheduledOpening != null;
  bool Function()? _storageHealthy;
  Future<void>? Function()? _pendingSave;
  Object? _starting;
  void _publish() {
    if (!_disposed) notifyListeners();
  }

  void Function(DateTime opening)? onScheduledStart;
  Map<String, dynamic> savedPlan = const {};
  final logs = LogStore();
  bool _disposed = false;
  bool get isDisposed => _disposed;
  String? endpoint;
  bool signingIn = false;
  bool awaitingConfirmation = false;
  bool refreshing = false;

  // Only summaries cross into the account list. The actual jobs and their
  // controllers stay in the corresponding account's mounted workspace.
  List<String> targets = const [];
  int succeeded = 0;
  int failed = 0;
  bool running = false;
  bool stopping = false;
  VoidCallback? stopAuto;
  Timer? _startTimer;
  // Retain the chosen time after a manual start or cancellation. Only a
  // live timer means that the reservation checkbox should be checked.
  DateTime? _savedOpening;
  DateTime? get savedOpening => _savedOpening;
  DateTime? get scheduledOpening =>
      _startTimer == null && _starting == null ? null : _savedOpening;
  bool manualBusy = false;
  String manualTarget = '';
  String manualResult = '';

  String get label => username ?? '账号 $number';
  bool get expired => !isLoggedIn && username != null;
  bool get busy => running || manualBusy || refreshing;
  String get status {
    if (restoring) return '验证登录中';
    if (canRetryRestore) return '待验证';
    if (awaitingConfirmation) return '待确认';
    if (signingIn) return '登录中';
    if (expired) return '登录失效';
    if (!isLoggedIn) return '未登录';
    if (stopping) return '停止中';
    if (running || manualBusy) return '运行中';
    if (refreshing) return '检查中';
    if (scheduledOpening != null) return '已预约';
    return '已登录';
  }

  /// One pending start per logged-in account, independent of tab visibility.
  /// Check the local clock again after each short wait to handle clock changes.
  bool scheduleStart(DateTime opening, VoidCallback onDue) {
    if (_disposed ||
        !isLoggedIn ||
        running ||
        targets.isEmpty ||
        !opening.isAfter(now())) {
      return false;
    }
    _clearSchedule();
    _savedOpening = opening;
    final due = autoStartAt(opening);
    void check() async {
      if (_disposed || _savedOpening != opening || !isLoggedIn || running) {
        return;
      }
      final remaining = due.difference(now());
      const tick = Duration(seconds: 1);
      if (remaining > Duration.zero) {
        _startTimer = Timer(remaining < tick ? remaining : tick, check);
      } else if (refreshing || manualBusy) {
        // Do not race an in-flight manual submission or context refresh.
        _startTimer = Timer(const Duration(milliseconds: 250), check);
      } else {
        _clearSchedule();
        final token = _starting = Object();
        // Commit consumption before any submission. Only the first of two
        // windows holding the same saved reservation can update the vault.
        notifyListeners();
        final saving = _pendingSave?.call();
        if (saving != null) await saving;
        if (_disposed || _starting != token) return;
        _starting = null;
        if (!isLoggedIn || running) return;
        if (_storageHealthy?.call() == false) {
          logs.warn('预约状态保存失败，已暂停自动启动。请核对选课结果。');
          notifyListeners();
          return;
        }
        if (manualBusy || refreshing) {
          _startTimer = Timer(const Duration(milliseconds: 250), check);
          notifyListeners();
          return;
        }
        logs.info('已到定时启动时间，自动启动任务');
        onDue();
        if (!_disposed && !running) notifyListeners();
      }
    }

    final effectiveStart = due.isAfter(now()) ? formatScheduleTime(due) : '立即';
    logs.info('选课开始时间 ${formatScheduleTime(opening)}，$effectiveStart 自动启动');
    check();
    if (scheduledOpening != null) notifyListeners();
    return true;
  }

  void _clearSchedule() {
    _starting = null;
    _startTimer?.cancel();
    _startTimer = null;
    _resumeSchedule = false;
  }

  void cancelScheduledStart() {
    if ((scheduledOpening == null && !_resumeSchedule) || _disposed) return;
    _clearSchedule();
    logs.info('已取消定时启动');
    notifyListeners();
  }

  void setSigningIn(bool value) {
    if (_disposed || signingIn == value) return;
    signingIn = value;
    notifyListeners();
  }

  void setAwaitingConfirmation(bool value) {
    if (_disposed || awaitingConfirmation == value) return;
    awaitingConfirmation = value;
    notifyListeners();
  }

  void reportAuto({
    required bool running,
    required bool stopping,
    required List<String> targets,
    required int succeeded,
    required int failed,
    required Map<String, dynamic> plan,
  }) {
    if (_disposed) return;
    savedPlan = plan;
    this.running = running;
    this.stopping = stopping;
    this.targets = List.unmodifiable(targets);
    if (hasReservation && (running || targets.isEmpty)) {
      _clearSchedule();
      logs.info(running ? '已手动启动，到点不会再次启动' : '课程列表已清空，已取消定时启动');
    }
    this.succeeded = succeeded;
    this.failed = failed;
    notifyListeners();
  }

  void reportManual({
    required bool busy,
    required String target,
    required String result,
  }) {
    if (_disposed) return;
    manualBusy = busy;
    manualTarget = target;
    manualResult = result;
    notifyListeners();
  }

  /// Username used for login (student ID / account name).
  String? username;

  /// Client, bound on login. `null` before login and after logout.
  FClient? _client;

  /// Whether `init()` has completed successfully for the current client.
  bool inited = false;

  /// In-flight `init()`, so concurrent callers share the same invocation.
  Future<void>? _initFuture;

  /// Changes whenever the bound client or its initialization epoch changes.
  ///
  /// An older async `init()` must never mark a newer client as initialized.
  int _generation = 0;

  /// A course and its teaching class IDs are valid only for this generation.
  int get courseGeneration => _generation;

  /// Number of bridge calls that have not completed yet.
  ///
  /// A logout invalidates these calls immediately, but Rust network requests
  /// cannot be force-cancelled. The next login waits for this count to reach
  /// zero before binding a new course-selection client.
  int _activeRequests = 0;
  Completer<void>? _idleCompleter;

  bool get isLoggedIn => _client != null;
  FClient? get client => _client;

  /// Completes once all requests issued by the previous session have drained.
  Future<void> waitForIdle() => _idleCompleter?.future ?? Future.value();

  static String canonicalEndpoint(String endpoint) {
    final uri = Uri.tryParse(endpoint);
    if (uri == null ||
        !{'http', 'https'}.contains(uri.scheme) ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty) {
      throw StateError('教务系统地址无效');
    }
    final path = uri.path.split('xtgl/login_slogin.html').first;
    return uri.origin + (path.endsWith('/') ? path : '$path/');
  }

  /// Binds a newly built, logged-in client for [username].
  void attachClient(
    String username,
    FClient client, {
    required String endpoint,
    String? passwordToRemember,
    String? sessionData,
  }) {
    if (_disposed || isLoggedIn || _activeRequests != 0 || busy) {
      throw StateError('账号状态已变化，请重新登录');
    }
    final identity = username.trim();
    if (identity.isEmpty) throw StateError('教务系统未返回有效账号');
    final site = canonicalEndpoint(endpoint);
    if (expired && (this.username != identity || this.endpoint != site)) {
      throw StateError('请使用原账号和教务地址重新登录，其他账号请点「添加账号」');
    }
    if (isDuplicate(identity, site)) throw StateError('该账号已在列表中，请切换到原账号');
    _generation++;
    this.username = identity;
    this.endpoint = site;
    _sessionData = canPersist ? sessionData : null;
    _rememberedPassword = canPersist ? passwordToRemember : null;
    recoveryMessage = null;
    _client = client;
    inited = false;
    _initFuture = null;
    awaitingConfirmation = signingIn = false;
    logs.info('已确认登录，教务站点为 ${Uri.parse(site).host}');
    if (canPersist && _sessionData == null) {
      logs.warn('未取得可保存的登录状态，重启后可能需要重新登录。');
    }
    notifyListeners();
    _restoreSchedule();
  }

  void _releaseClient() {
    final client = _client;
    _client = null;
    if (client == null) return;
    if (_activeRequests == 0) {
      client.dispose();
    } else {
      unawaited(waitForIdle().then((_) => client.dispose()));
    }
  }

  /// Invalidate the old client before trying one explicitly authorized login.
  void expire({bool allowRelogin = true}) {
    if (_disposed || !isLoggedIn) return;
    final resume =
        scheduledOpening != null && allowRelogin && remembersPassword;
    _clearSchedule();
    _resumeSchedule = resume;
    _sessionData = null;
    if (!allowRelogin) _rememberedPassword = null;
    _generation++;
    _releaseClient();
    stopAuto?.call();
    inited = false;
    _initFuture = null;
    logs.warn('登录已失效，已停止此账号的任务。');
    if (remembersPassword) {
      unawaited(_recover(confirmedExpiry: true));
    }
    notifyListeners();
  }

  /// Check the identity returned by the server before refreshing course data.
  Future<void> refresh() async {
    if (_disposed || !isLoggedIn || busy) return;
    refreshing = true;
    notifyListeners();
    try {
      final identity = await verifyLogin();
      if (identity.trim() != username) {
        expire(allowRelogin: false);
        throw StateError('登录身份已变化，请重新登录');
      }
      await reinit();
      logs.info('登录有效，已更新选课信息');
    } on FError catch (e) {
      if (e.kind == FErrorKind.loginFailed) expire();
      rethrow;
    } finally {
      refreshing = false;
      if (!_disposed) notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _clearSchedule();
    onScheduledStart = null;
    _sessionData = null;
    _rememberedPassword = null;
    _generation++;
    _releaseClient();
    stopAuto = null;
    logs.dispose();
    super.dispose();
  }

  /// Runs `init()` at most once for the current client.
  ///
  /// Only course-selection paths need it, so it runs lazily before those calls
  /// (see [fetchCourse] / [selectCourseJk]). On failure the cached Future is
  /// cleared so subsequent calls can retry.
  Future<void> ensureInit() {
    final c = _client;
    if (c == null) return Future.error(StateError('not logged in'));
    if (inited) return Future.value();

    final pending = _initFuture;
    if (pending != null) return pending;

    final generation = _generation;
    final future = _runInit(c, generation);
    _initFuture = future;
    return future;
  }

  Future<void> _runInit(FClient client, int generation) async {
    await _trackRequest(() async {
      try {
        await client.init();
        _ensureCurrent(client, generation);
        inited = true;
        if (canPersist) unawaited(_refreshSessionData(client, generation));
        notifyListeners();
      } catch (_) {
        // Do not clear a newer client's in-flight initialization.
        if (_generation == generation) {
          _initFuture = null;
        }
        rethrow;
      }
    });
  }

  /// Forces a re-run of `init()`.
  ///
  /// Clears the cached init state and calls [ensureInit] again,
  /// for manual triggering when the course-selection context expires or needs resetting.
  Future<void> reinit() {
    _generation++;
    inited = false;
    _initFuture = null;
    return ensureInit();
  }

  /// Searches courses, running [ensureInit] first.
  Future<Course> fetchCourse(String q) async {
    return _trackRequest(() async {
      final c = _client;
      final generation = _generation;
      if (c == null) throw StateError('not logged in');
      await ensureInit();
      _ensureCurrent(c, generation);
      final course = await c.fetchCourse(q: q);
      _ensureCurrent(c, generation);
      return course;
    });
  }

  /// Submits a course-selection request, running [ensureInit] first.
  Future<SelectCourseResponse> selectCourseJk({
    required Course course,
    required String courseDoId,
  }) async {
    return _trackRequest(() async {
      final c = _client;
      final generation = _generation;
      if (c == null) throw StateError('not logged in');
      await ensureInit();
      _ensureCurrent(c, generation);
      final response = await c.selectCourseJk(
        course: course,
        courseDoId: courseDoId,
      );
      _ensureCurrent(c, generation);
      return response;
    });
  }

  /// Verifies whether the current session is still valid by calling `checkLogin`.
  Future<String> verifyLogin() async {
    return _trackRequest(() async {
      final c = _client;
      final generation = _generation;
      if (c == null) throw StateError('not logged in');
      final account = await c.checkLogin();
      _ensureCurrent(c, generation);
      if (canPersist && account.trim() == username) {
        await _refreshSessionData(c, generation);
        _ensureCurrent(c, generation);
      }
      return account;
    });
  }

  Future<T> _trackRequest<T>(Future<T> Function() operation) async {
    if (_activeRequests++ == 0) {
      _idleCompleter = Completer<void>();
    }
    try {
      return await operation();
    } finally {
      _activeRequests--;
      if (_activeRequests == 0) {
        _idleCompleter?.complete();
        _idleCompleter = null;
      }
    }
  }

  void _ensureCurrent(FClient client, int generation) {
    if (_generation != generation || !identical(_client, client)) {
      throw StateError('session changed while the request was running');
    }
  }
}

/// Keeps stable account identities across insertion, switching and removal.
class AccountBook extends ChangeNotifier {
  AccountBook({this.now = DateTime.now, AccountVault? vault}) : _vault = vault {
    if (vault != null) _load();
    if (_entries.isEmpty) add();
  }
  final AccountVault? _vault;
  Future<void>? _pendingSave;
  Future<void> get saved => _pendingSave ?? Future<void>.value();
  bool _closed = false;
  bool _readFailed = false;
  List<Map<String, dynamic>> _lastProfiles = const [];
  int _lastSelected = 0;
  String? storageWarning;
  bool get canPersist => _vault != null && !_readFailed;
  final DateTime Function() now;
  final List<AppSession> _entries = [];
  List<AppSession> get entries => List.unmodifiable(_entries);
  late AppSession _selected;
  AppSession get selected => _selected;

  AppSession _newSlot() {
    late final AppSession slot;
    slot = AppSession(
      number: _entries.length + 1,
      now: now,
      canPersist: canPersist,
      isDuplicate: (id, site) => _entries.any(
        (e) => e != slot && e.username == id && e.endpoint == site,
      ),
    );
    _entries.add(slot);
    slot._storageHealthy = () => storageWarning == null;
    slot._pendingSave = () => _pendingSave;
    slot.addListener(_changed);
    return slot;
  }

  void _changed() {
    if (canPersist) _save();
    notifyListeners();
  }

  void _storageChanged() {
    if (!_closed) notifyListeners();
  }

  AppSession add() {
    final slot = _newSlot();
    select(slot);
    return slot;
  }

  void select(AppSession slot) {
    if (!_entries.contains(slot)) return;
    _selected = slot;
    _changed();
  }

  bool remove(AppSession slot) {
    final i = _entries.indexOf(slot);
    if (i < 0 || slot.busy) return false;
    _entries.removeAt(i);
    slot.removeListener(_changed);
    slot.dispose();
    if (_entries.isEmpty) {
      add();
    } else {
      for (var index = i; index < _entries.length; index++) {
        _entries[index]._number = index + 1;
      }
      if (_selected == slot) {
        _selected = _entries[i.clamp(0, _entries.length - 1)];
      }
      _changed();
    }
    return true;
  }

  void stopAll() {
    for (final slot in _entries) {
      slot.cancelScheduledStart();
      if (slot.running && !slot.stopping) slot.stopAuto?.call();
    }
  }

  @override
  void dispose() {
    _closed = true;
    _lastProfiles = const [];
    for (final slot in _entries) {
      slot.dispose();
    }
    super.dispose();
  }
}
