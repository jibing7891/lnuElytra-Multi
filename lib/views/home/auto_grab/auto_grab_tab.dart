import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform, listEquals;
import 'package:flutter/material.dart';

import '../../../models/grab_outcome.dart';
import '../../../models/start_schedule.dart';
import '../../../services/session.dart';
import '../../../services/toaster.dart';
import '../../../src/rust/third_party/lnu_elytra.dart';
import '../../../src/rust/third_party/lnu_elytra/flutter.dart';
import 'auto_run.dart';
import 'backup_editor.dart';
import 'schedule_editor.dart';

/// Processing strategy for the keyword list.
enum GrabStrategy { parallel, sequential }

/// Runtime status of a single keyword.
enum KeywordStatus { pending, running, success, giveUp, failed }

enum _RetryReason { polling, awaitingOpening, rateLimited, networkError }

enum _JxbAttemptResult {
  success,
  full,
  usedByOtherGroup,
  giveUp,
  notOpen,
  retry,
  rateLimited,
  networkError,
  cancelled,
}

class _KeywordTask {
  _KeywordTask(this.keyword, {this.teacherFilter, this.timeFilter});

  final String keyword;
  final String? teacherFilter;
  final String? timeFilter;
  List<String> backups = const [];
  int choice = 0;
  bool skippedShared = false;
  bool restoredSuccess = false;
  bool paused = false;
  String? selectedCourseId;
  String get current => choice == 0 ? keyword : backups[choice - 1];
  String get choiceLabel => choice == 0 ? '主选课' : '备选课 $choice';
  KeywordStatus status = KeywordStatus.pending;
  String note = '';
  int attempts = 0;
  _RetryReason retryReason = _RetryReason.polling;
  int backoffStreak = 0;

  bool get hasFilters =>
      (teacherFilter != null && teacherFilter!.isNotEmpty) ||
      (timeFilter != null && timeFilter!.isNotEmpty);

  // Keep only course choices and durable outcomes. Notes can contain server
  // messages or network errors, and must not be written to the local plan.
  Map<String, dynamic> toPlan() => {
    'keyword': keyword,
    if (teacherFilter != null) 'teacherFilter': teacherFilter,
    if (timeFilter != null) 'timeFilter': timeFilter,
    'backups': backups,
    'choice': choice,
    if (skippedShared) 'skippedShared': true,
    if (selectedCourseId != null) 'selectedCourseId': selectedCourseId,
    if (paused) 'paused': true,
    'status': switch (status) {
      KeywordStatus.success || KeywordStatus.giveUp => status.name,
      _ => KeywordStatus.pending.name,
    },
  };

  static _KeywordTask? fromPlan(Map data, {required bool interrupted}) {
    String? field(String key) {
      final value = data[key];
      if (value is! String || value.trim().isEmpty) return null;
      return value.trim();
    }

    final keyword = field('keyword');
    if (keyword == null) return null;
    final task = _KeywordTask(
      keyword,
      teacherFilter: field('teacherFilter'),
      timeFilter: field('timeFilter'),
    );
    final backups = data['backups'];
    if (backups is List) {
      task.backups = List.unmodifiable(
        backups
            .whereType<String>()
            .map((s) => s.trim())
            .where((s) => s.isNotEmpty && s != keyword)
            .toSet()
            .take(2),
      );
    }
    final choice = data['choice'];
    if (choice is int && choice >= 0 && choice <= task.backups.length) {
      task.choice = choice;
    }
    task.skippedShared = data['skippedShared'] == true;
    switch (data['status']) {
      case 'success':
        task.status = KeywordStatus.success;
        task.restoredSuccess = true;
        task.selectedCourseId = field('selectedCourseId');
        task.note = '上次已选中，本次跳过';
      case 'giveUp':
        task.status = KeywordStatus.giveUp;
        task.note = '上次未选中，已停止';
      default:
        task.paused = interrupted || data['paused'] == true;
        if (task.paused) task.note = '已暂停';
    }
    return task;
  }

  void reset() {
    choice = 0;
    skippedShared = false;
    restoredSuccess = false;
    paused = false;
    selectedCourseId = null;
    status = KeywordStatus.pending;
    note = '';
    attempts = 0;
    retryReason = _RetryReason.polling;
    backoffStreak = 0;
  }
}

class _TaskNotifier extends ChangeNotifier {
  void notify() => notifyListeners();
}

/// Auto course-grabbing tab with a collapsible strategy panel.
class AutoGrabTab extends StatefulWidget {
  const AutoGrabTab({super.key, required this.session});
  final AppSession session;

  @override
  State<AutoGrabTab> createState() => _AutoGrabTabState();
}

class _AutoGrabTabState extends State<AutoGrabTab>
    with AutomaticKeepAliveClientMixin {
  AppSession get session => widget.session;

  @override
  bool get wantKeepAlive => true;

  static const _kButtonShape = RoundedRectangleBorder(
    borderRadius: BorderRadius.all(Radius.circular(8)),
  );
  static final _kAddStyle = FilledButton.styleFrom(
    padding: EdgeInsets.zero,
    shape: _kButtonShape,
  );
  static final _kFilledStyle = FilledButton.styleFrom(shape: _kButtonShape);
  static final _kOutlinedStyle = OutlinedButton.styleFrom(shape: _kButtonShape);

  final _inputCtrl = TextEditingController();
  final _teacherFilterCtrl = TextEditingController();
  final _timeFilterCtrl = TextEditingController();
  final _retryIntervalCtrl = TextEditingController();
  final _taskNotifier = _TaskNotifier();
  final List<_KeywordTask> _tasks = [];
  bool get _hasBackups => _tasks.any((t) => t.backups.isNotEmpty);
  bool get _allSelected =>
      _tasks.isNotEmpty &&
      (_hasBackups || _tasks.every((t) => t.restoredSuccess)) &&
      _tasks.every((t) => t.status == KeywordStatus.success);

  static const _kMinRetryIntervalMs = 100;
  static const _kMaxRetryIntervalMs = 30000;
  static const _kRateLimitBackoffStartMs = 500;
  static const _kRateLimitBackoffCapMs = 5000;
  static const _kNetworkBackoffStartMs = 1000;
  static const _kNetworkBackoffCapMs = 8000;

  GrabStrategy _strategy = GrabStrategy.parallel;
  int _retryIntervalMs = 100;

  bool _running = false;
  bool _cancelRequested = false;
  bool _strategyExpanded = true;
  bool _optionsExpanded = false;
  AutoRun? _activeRun;

  @override
  void initState() {
    super.initState();
    final plan = session.savedPlan;
    if (plan['strategy'] == GrabStrategy.sequential.name) {
      _strategy = GrabStrategy.sequential;
    }
    final retry = plan['retryIntervalMs'];
    if (retry is int && retry >= 0) _retryIntervalMs = retry;
    final tasks = plan['tasks'];
    if (tasks is List) {
      for (final item in tasks.whereType<Map>()) {
        final task = _KeywordTask.fromPlan(
          item,
          interrupted: plan['running'] == true,
        );
        if (task != null) _tasks.add(task);
      }
    }
    _retryIntervalCtrl.text = '$_retryIntervalMs';
    session.onScheduledStart = (opening) {
      if (mounted) unawaited(_start(automaticOpening: opening));
    };
  }

  @override
  void dispose() {
    _requestCancel();
    session.onScheduledStart = null;
    session.stopAuto = null;
    _inputCtrl.dispose();
    _teacherFilterCtrl.dispose();
    _timeFilterCtrl.dispose();
    _retryIntervalCtrl.dispose();
    _taskNotifier.dispose();
    super.dispose();
  }

  void _report() {
    if (!mounted || session.isDisposed) return;
    session.reportAuto(
      running: _running,
      stopping: _running && _cancelRequested,
      targets: _tasks.map((t) => t.keyword).toList(),
      succeeded: _tasks.where((t) => t.status == KeywordStatus.success).length,
      failed: _tasks.where((t) => t.status == KeywordStatus.giveUp).length,
      plan: {
        'strategy': _strategy.name,
        'retryIntervalMs': _retryIntervalMs,
        'running': _running,
        'tasks': _tasks.map((t) => t.toPlan()).toList(),
      },
    );
  }

  void _addKeyword() {
    final kw = _inputCtrl.text.trim();
    if (kw.isEmpty) return;
    final tf = _teacherFilterCtrl.text.trim();
    final st = _timeFilterCtrl.text.trim();
    final teacherFilter = tf.isEmpty ? null : tf;
    final timeFilter = st.isEmpty ? null : st;
    if (_tasks.any(
      (t) =>
          t.keyword == kw &&
          t.teacherFilter == teacherFilter &&
          t.timeFilter == timeFilter,
    )) {
      _inputCtrl.clear();
      return;
    }
    setState(() {
      _tasks.add(
        _KeywordTask(kw, teacherFilter: teacherFilter, timeFilter: timeFilter),
      );
      _inputCtrl.clear();
      _teacherFilterCtrl.clear();
      _timeFilterCtrl.clear();
    });
    _report();
  }

  void _removeAt(int i) {
    if (_running) return;
    setState(() => _tasks.removeAt(i));
    if (_allSelected) session.cancelScheduledStart();
    _report();
  }

  Future<void> _editBackups(_KeywordTask t) async {
    if (_running) return;
    final backups = await showBackupEditor(
      context,
      primary: t.keyword,
      backups: t.backups,
    );
    // A reservation can complete while this dialog is still open.
    if (backups == null ||
        !mounted ||
        _running ||
        t.status == KeywordStatus.success ||
        !_tasks.contains(t)) {
      return;
    }
    if (listEquals(backups, t.backups)) return;
    setState(() {
      t.backups = List.unmodifiable(backups);
      t.reset();
    });
    _report();
  }

  Future<void> _editSchedule() async {
    if (_running || _allSelected || !session.isLoggedIn) return;
    if (_tasks.isEmpty) {
      toaster.info('请先添加要抢的课程，再设置选课开始时间');
      return;
    }
    final previous = session.scheduledOpening;
    final savedTime = session.savedOpening;
    final client = session.client;
    final opening = await showScheduleEditor(
      context,
      initial: savedTime != null && savedTime.isAfter(session.now())
          ? savedTime
          : null,
      now: session.now,
    );
    if (opening == null || !mounted || session.isDisposed) return;
    // An existing reservation may have fired while its dialog was open.
    if (_running ||
        !identical(client, session.client) ||
        session.scheduledOpening != previous) {
      toaster.info('账号或任务状态已变化，本次定时未保存');
      return;
    }
    _reserve(opening);
  }

  void _toggleSchedule(bool enabled) {
    if (!enabled) {
      session.cancelScheduledStart();
      return;
    }
    final saved = session.savedOpening;
    if (saved == null || !saved.isAfter(session.now()) || _tasks.isEmpty) {
      unawaited(_editSchedule());
      return;
    }
    _reserve(saved);
  }

  void _reserve(DateTime opening) {
    final saved = session.scheduleStart(opening, () {
      if (mounted) unawaited(_start(automaticOpening: opening));
    });
    if (!saved) {
      toaster.info('定时未保存，请检查选课时间和课程列表');
    } else if (session.scheduledOpening != null) {
      setState(() => _strategyExpanded = false);
    }
  }

  Future<void> _start({DateTime? automaticOpening}) async {
    if (_tasks.isEmpty ||
        _allSelected ||
        _running ||
        !session.isLoggedIn ||
        session.refreshing) {
      return;
    }

    // Retain successes in groups with backups and any successful course
    // restored from disk. A fresh plan without backups can still be rerun.
    final keepSuccesses = _hasBackups;
    bool skip(_KeywordTask t) =>
        t.status == KeywordStatus.success &&
        (keepSuccesses || t.restoredSuccess);
    final run = AutoRun(
      session,
      opening: automaticOpening ?? session.scheduledOpening,
      selectedCourses: [
        for (final task in _tasks)
          if (skip(task)) ?task.selectedCourseId,
      ],
    );
    _activeRun = run;
    setState(() {
      _running = true;
      _cancelRequested = false;
      _strategyExpanded = false;
      for (final t in _tasks) {
        if (skip(t)) continue;
        if (t.paused) {
          // A previously interrupted group resumes at its recorded choice.
          t.paused = false;
          t.note = '';
        } else {
          t.reset();
        }
      }
    });

    session.stopAuto = _cancel;
    final count = _tasks.where((t) => !_isSettled(t)).length;
    session.logs.info('已开始自动任务，本轮尝试 $count 个目标');
    _report();
    try {
      await _runLoop(run);
    } finally {
      // Complete the cancellation future even after a normal finish so any
      // losing branches created by Future.any can release their listeners.
      run.cancel();
      if (identical(_activeRun, run)) {
        _activeRun = null;
      }
      if (mounted) {
        setState(() {
          _running = false;
          _cancelRequested = false;
          for (final t in _tasks) {
            if (!_isSettled(t)) {
              t.status = KeywordStatus.pending;
              t.note = '';
            }
          }
        });
      }
      if (mounted && !session.isDisposed) {
        session.stopAuto = null;
        _report();
        session.logs.info(
          '本轮任务结束，成功 ${session.succeeded}，未选中 ${session.failed}',
        );
        if (run.loginExpired && identical(session.client, run.sessionClient)) {
          session.expire();
        }
      }
    }
  }

  void _requestCancel() {
    _cancelRequested = true;
    _activeRun?.cancel();
  }

  void _cancel() {
    if (!_running) return;
    _requestCancel();
    if (!mounted) return;
    setState(() {
      for (final t in _tasks) {
        if (!_isSettled(t)) {
          t.status = KeywordStatus.running;
          t.note = '停止中，正在等待已发送的请求结束...';
        }
      }
    });
    _report();
  }

  bool _isActive(AutoRun run) =>
      mounted &&
      identical(session.client, run.sessionClient) &&
      !_cancelRequested &&
      !run.isCancelled &&
      identical(_activeRun, run);

  bool _isSettled(_KeywordTask t) =>
      t.status == KeywordStatus.success || t.status == KeywordStatus.giveUp;

  Future<void> _runLoop(AutoRun run) async {
    final remaining = _tasks.where((t) => !_isSettled(t)).toList();
    if (_strategy == GrabStrategy.parallel) {
      await Future.wait(remaining.map((t) => _runTask(t, run)));
      return;
    }

    for (final t in remaining) {
      if (!_isActive(run)) break;
      await _runTask(t, run);
    }
  }

  Future<void> _runTask(_KeywordTask t, AutoRun run) async {
    while (_isActive(run) && !_isSettled(t)) {
      await _waitForRateLimit(run);
      if (!_isActive(run) || _isSettled(t)) break;

      final choice = t.choice;
      final reason = await _attempt(t, run);
      // Moving to a different course does not consume a retry interval.
      // The account-wide rate limit above still applies.
      if (t.choice != choice) continue;
      if (reason == null || !_isActive(run) || _isSettled(t)) break;
      if (reason == _RetryReason.awaitingOpening) {
        _update(t, KeywordStatus.running, '选课信息暂未开放，到点重新查询', run: run);
        while (_isActive(run) && run.beforeOpening) {
          final remaining = run.opening!.difference(session.now());
          await _delay(run, remaining.inMilliseconds.clamp(1, 1000));
        }
        continue;
      }
      _recordRetryReason(t, reason);
      final delay = _retryDelayMs(t);
      if (reason == _RetryReason.rateLimited) {
        run.deferAfterRateLimit(Duration(milliseconds: delay));
      }
      await _delay(run, delay);
    }
  }

  Future<void> _waitForRateLimit(AutoRun run) async {
    while (_isActive(run)) {
      final delay = run.rateLimitDelay;
      if (delay == Duration.zero) return;
      await _delay(run, delay.inMilliseconds);
    }
  }

  int _effectiveRetryBaseMs() {
    if (_retryIntervalMs < _kMinRetryIntervalMs) {
      return _kMinRetryIntervalMs;
    }
    if (_retryIntervalMs > _kMaxRetryIntervalMs) {
      return _kMaxRetryIntervalMs;
    }
    return _retryIntervalMs;
  }

  void _recordRetryReason(_KeywordTask t, _RetryReason reason) {
    if (reason == _RetryReason.polling) {
      t.retryReason = reason;
      t.backoffStreak = 0;
      return;
    }

    if (t.retryReason == reason) {
      t.backoffStreak++;
    } else {
      t.retryReason = reason;
      t.backoffStreak = 1;
    }
  }

  int _retryDelayMs(_KeywordTask t) {
    final base = _effectiveRetryBaseMs();
    return switch (t.retryReason) {
      _RetryReason.polling || _RetryReason.awaitingOpening => base,
      _RetryReason.rateLimited => _backoffDelayMs(
        base: base,
        minimum: _kRateLimitBackoffStartMs,
        cap: _kRateLimitBackoffCapMs,
        streak: t.backoffStreak,
      ),
      _RetryReason.networkError => _backoffDelayMs(
        base: base,
        minimum: _kNetworkBackoffStartMs,
        cap: _kNetworkBackoffCapMs,
        streak: t.backoffStreak,
      ),
    };
  }

  int _backoffDelayMs({
    required int base,
    required int minimum,
    required int cap,
    required int streak,
  }) {
    var delay = base > minimum ? base : minimum;
    final effectiveCap = base > cap ? base : cap;
    final exponent = streak <= 1 ? 0 : (streak - 1 > 6 ? 6 : streak - 1);
    for (var i = 0; i < exponent && delay < effectiveCap; i++) {
      delay = delay > effectiveCap ~/ 2 ? effectiveCap : delay * 2;
    }
    return delay > effectiveCap ? effectiveCap : delay;
  }

  Future<void> _delay(AutoRun run, int milliseconds) async {
    if (!_isActive(run)) return;
    final done = Completer<void>();
    final timer = Timer(Duration(milliseconds: milliseconds), done.complete);
    await Future.any<void>([done.future, run.whenCancelled]);
    timer.cancel();
  }

  /// Match teaching classes against filter criteria.
  ///
  /// Return only teaching classes matching the requested teacher and schedule
  /// filters.  A non-empty filter must never silently select another class.
  List<Jxb> _matchJxbs(Course course, _KeywordTask t) {
    if (t.choice != 0 || !t.hasFilters) return course.jxb;

    final tf = t.teacherFilter ?? '';
    final st = t.timeFilter ?? '';

    final matched = course.jxb.where((jxb) {
      final teacherOk = tf.isEmpty || jxb.jsxx.contains(tf);
      final timeOk = st.isEmpty || jxb.sksj.contains(st);
      return teacherOk && timeOk;
    }).toList();

    return matched;
  }

  void _advance(_KeywordTask t, AutoRun run, {required bool shared}) {
    if (!_isActive(run)) return;
    final previous = t.current;
    final reason = shared ? '已由另一组选中' : '已满';
    if (shared) t.skippedShared = true;
    if (t.choice == t.backups.length) {
      final message = t.skippedShared
          ? '本组无可用课程，部分课程已由其他组选中，已停止'
          : '主选课和备选课全部已满，已停止本组';
      session.logs.warn('「${t.keyword}」$message');
      _update(t, KeywordStatus.giveUp, message, run: run);
      return;
    }
    t.choice++;
    t.attempts = 0;
    t.backoffStreak = 0;
    t.retryReason = _RetryReason.polling;
    session.logs.info(
      '「${t.keyword}」$previous$reason，切换到${t.choiceLabel}「${t.current}」',
    );
    _update(t, KeywordStatus.running, '正在切换课程', run: run);
    _report();
  }

  Future<_RetryReason?> _attempt(_KeywordTask t, AutoRun run) async {
    if (!_isActive(run)) return null;
    final early = run.beforeOpening;
    _update(t, KeywordStatus.running, '查询中...', run: run);
    t.attempts++;

    try {
      // Bridge requests cannot be cancelled. Await the in-flight operation so
      // a stopped run cannot overlap a newly started run.
      final course = await run.fetch(t.current);
      if (!_isActive(run)) return null;
      session.logs.info(
        'Course fetched: keyword="${t.current}", kchId=${course.kchId}, jxb_count=${course.jxb.length}',
      );

      if (run.alreadySelected(course)) {
        _advance(t, run, shared: true);
        return null;
      }
      final jxbs = _matchJxbs(course, t);
      if (jxbs.isEmpty) {
        if (early) return _RetryReason.awaitingOpening;
        if (t.choice == 0 && t.hasFilters) {
          _update(t, KeywordStatus.giveUp, '未找到符合筛选条件的教学班，已停止', run: run);
          return null;
        } else {
          _update(
            t,
            KeywordStatus.running,
            '暂无教学班，重试中（第 ${t.attempts} 次）',
            run: run,
          );
        }
        return _RetryReason.polling;
      }

      var fullClasses = 0;
      for (final jxb in jxbs) {
        if (!_isActive(run)) return null;
        final result = await _tryJxb(t, course, jxb, run);
        switch (result) {
          case _JxbAttemptResult.full:
            fullClasses++;
          case _JxbAttemptResult.usedByOtherGroup:
            _advance(t, run, shared: true);
            return null;
          case _JxbAttemptResult.success:
          case _JxbAttemptResult.giveUp:
          case _JxbAttemptResult.cancelled:
            return null;
          case _JxbAttemptResult.notOpen:
            if (early) return _RetryReason.awaitingOpening;
            return _handleNotOpenError(t, run);
          case _JxbAttemptResult.rateLimited:
            _update(
              t,
              KeywordStatus.running,
              '服务器限流，短暂退避后重试（第 ${t.attempts} 次）',
              run: run,
            );
            return _RetryReason.rateLimited;
          case _JxbAttemptResult.networkError:
            _update(
              t,
              KeywordStatus.failed,
              '网络异常，短暂退避后重试（第 ${t.attempts} 次）',
              run: run,
            );
            return _RetryReason.networkError;
          case _JxbAttemptResult.retry:
            break;
        }
      }
      if (fullClasses == jxbs.length && t.backups.isNotEmpty) {
        _advance(t, run, shared: false);
        return null;
      }
      if (!_isSettled(t)) {
        _update(
          t,
          KeywordStatus.running,
          fullClasses == jxbs.length
              ? '人数已满，继续等待空位（第 ${t.attempts} 次）'
              : '匹配 ${jxbs.length} 个教学班，重试中（第 ${t.attempts} 次）',
          run: run,
        );
      }
      return _RetryReason.polling;
    } on FError catch (e) {
      final disposition = classifyGrabError(e.kind);
      if (disposition == GrabErrorDisposition.loginExpired) {
        _markLoginExpired(run);
        return null;
      }
      if (!_isActive(run)) return null;
      // Some rounds do not expose a searchable course list until opening.
      if (early &&
          (disposition == GrabErrorDisposition.noMatch ||
              disposition == GrabErrorDisposition.notOpen ||
              e.kind == FErrorKind.missing)) {
        return _RetryReason.awaitingOpening;
      }
      session.logs.error('Auto-grab error: keyword="${t.current}", ${e.error}');
      switch (disposition) {
        case GrabErrorDisposition.loginExpired:
          _markLoginExpired(run);
          return null;
        case GrabErrorDisposition.notOpen:
          return _handleNotOpenError(t, run);
        case GrabErrorDisposition.networkError:
          return _handleNetworkError(t, e, run);
        case GrabErrorDisposition.noMatch:
          return _stopAfterError(t, '未找到对应课程或教学班，已停止', run);
        case GrabErrorDisposition.fatal:
          return _stopAfterError(t, '无法继续：${e.error}（已停止）', run);
      }
    } catch (e) {
      if (!_isActive(run)) return null;
      session.logs.error(
        'Exception during grab: keyword="${t.current}", error=$e',
      );
      _update(
        t,
        KeywordStatus.failed,
        '错误：$e（第 ${t.attempts} 次，将重试）',
        run: run,
      );
      return _RetryReason.networkError;
    }
  }

  Future<_JxbAttemptResult> _tryJxb(
    _KeywordTask t,
    Course course,
    Jxb jxb,
    AutoRun run,
  ) async {
    try {
      final resp = await run.submit(course, jxb);
      if (resp == null) {
        return _isActive(run)
            ? _JxbAttemptResult.usedByOtherGroup
            : _JxbAttemptResult.cancelled;
      }
      session.logs.info(
        'SelectCourseResponse: keyword="${t.current}", jxbId=${jxb.jxbId}, flag=${resp.flag}, msg=${resp.msg}',
      );
      final outcome = classifyResponse(resp);
      if (isAlreadySelectedResponse(resp) && t.choice == 0 && t.hasFilters) {
        _update(
          t,
          KeywordStatus.giveUp,
          '课程已有教学班，无法确认是否符合筛选条件，已停止',
          run: run,
          allowCancelled: true,
        );
        return _JxbAttemptResult.giveUp;
      }
      if (outcome == GrabOutcome.success) {
        t.selectedCourseId = course.kchId;
        final msg = selectionMessage(resp);
        _update(
          t,
          KeywordStatus.success,
          '${jxb.jsxx} - $msg',
          run: run,
          allowCancelled: true,
        );
      }
      if (outcome == GrabOutcome.giveUp) {
        _update(
          t,
          KeywordStatus.giveUp,
          '${jxb.jsxx} - 无法选择（第 ${t.attempts} 次）',
          run: run,
          allowCancelled: true,
        );
      }
      if (!_isActive(run) &&
          outcome != GrabOutcome.success &&
          outcome != GrabOutcome.giveUp) {
        return _JxbAttemptResult.cancelled;
      }
      return switch (outcome) {
        GrabOutcome.success => _JxbAttemptResult.success,
        GrabOutcome.full => _JxbAttemptResult.full,
        GrabOutcome.giveUp => _JxbAttemptResult.giveUp,
        GrabOutcome.notOpen => _JxbAttemptResult.notOpen,
        GrabOutcome.rateLimited => _JxbAttemptResult.rateLimited,
        GrabOutcome.retry => _JxbAttemptResult.retry,
      };
    } on FError catch (e) {
      final disposition = classifyGrabError(e.kind);
      if (disposition == GrabErrorDisposition.loginExpired) {
        _markLoginExpired(run);
        return _JxbAttemptResult.cancelled;
      }
      if (!_isActive(run)) return _JxbAttemptResult.cancelled;
      session.logs.error(
        'SelectCourse error: keyword="${t.current}", jxbId=${jxb.jxbId}, ${e.error}',
      );
      switch (disposition) {
        case GrabErrorDisposition.loginExpired:
          _markLoginExpired(run);
          return _JxbAttemptResult.cancelled;
        case GrabErrorDisposition.notOpen:
          return _JxbAttemptResult.notOpen;
        case GrabErrorDisposition.networkError:
          return _JxbAttemptResult.networkError;
        case GrabErrorDisposition.noMatch:
        case GrabErrorDisposition.fatal:
          return _stopJxbAfterError(t, e, run);
      }
    } catch (e) {
      if (!_isActive(run)) return _JxbAttemptResult.cancelled;
      session.logs.error(
        'SelectCourse exception: keyword="${t.current}", jxbId=${jxb.jxbId}, error=$e',
      );
      return _JxbAttemptResult.networkError;
    }
  }

  void _markLoginExpired(AutoRun run) {
    if (!run.loginExpired) {
      session.logs.error('检测到登录失效，等待已发送的请求结束后退出登录...');
    }
    run.loginExpired = true;
    _cancelRequested = true;
    run.cancel();
  }

  _RetryReason _handleNotOpenError(_KeywordTask t, AutoRun run) {
    _update(
      t,
      KeywordStatus.running,
      '选课尚未开放，继续轮询（第 ${t.attempts} 次）',
      run: run,
    );
    return _RetryReason.polling;
  }

  _RetryReason _handleNetworkError(_KeywordTask t, FError error, AutoRun run) {
    _update(
      t,
      KeywordStatus.failed,
      '网络错误：${error.error}（第 ${t.attempts} 次，将重试）',
      run: run,
    );
    return _RetryReason.networkError;
  }

  _RetryReason? _stopAfterError(_KeywordTask t, String message, AutoRun run) {
    _update(t, KeywordStatus.giveUp, message, run: run);
    return null;
  }

  _JxbAttemptResult _stopJxbAfterError(
    _KeywordTask t,
    FError error,
    AutoRun run,
  ) {
    _update(t, KeywordStatus.giveUp, '无法继续：${error.error}（已停止）', run: run);
    return _JxbAttemptResult.giveUp;
  }

  void _update(
    _KeywordTask t,
    KeywordStatus status,
    String note, {
    AutoRun? run,
    bool allowCancelled = false,
  }) {
    if (run != null) {
      final canUpdate = allowCancelled
          ? mounted && identical(_activeRun, run)
          : _isActive(run);
      if (!canUpdate) return;
    }
    t.status = status;
    t.note = note;
    if (mounted) _taskNotifier.notify();
    if (_isSettled(t)) _report();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);

    return LayoutBuilder(
      builder: (context, box) {
        final maxHeight = box.maxHeight;
        final phone = box.maxWidth < 520;
        return Column(
          children: [
            // Keep button access and a visible task list even on short windows.
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: maxHeight * (phone ? 0.71 : 0.80),
              ),
              child: SingleChildScrollView(
                primary: false,
                child: _buildControls(phone),
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: ListenableBuilder(
                listenable: _taskNotifier,
                builder: (context, _) => _buildList(),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildControls(bool phone) {
    return Padding(
      padding: EdgeInsets.fromLTRB(16, phone ? 8 : 16, 16, phone ? 10 : 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AnimatedCrossFade(
            duration: const Duration(milliseconds: 300),
            sizeCurve: Curves.easeInOut,
            crossFadeState: _strategyExpanded
                ? CrossFadeState.showFirst
                : CrossFadeState.showSecond,
            firstChild: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Leave room for the floating label inside the cross-fade clip.
                const SizedBox(height: 9),
                _buildInputRow(),
                if (phone)
                  TextButton.icon(
                    onPressed: () =>
                        setState(() => _optionsExpanded = !_optionsExpanded),
                    icon: Icon(
                      _optionsExpanded ? Icons.expand_less : Icons.tune,
                      size: 18,
                    ),
                    label: Text(
                      _optionsExpanded
                          ? '收起筛选与策略'
                          : '筛选与策略 · ${_strategy == GrabStrategy.parallel ? "并行" : "按顺序"} · $_retryIntervalMs ms',
                    ),
                  ),
                if (!phone || _optionsExpanded) ...[
                  const SizedBox(height: 12),
                  _buildFilterSection(),
                  const SizedBox(height: 16),
                  _buildStrategyPanel(),
                ],
              ],
            ),
            secondChild: const SizedBox(width: double.infinity),
          ),
          _buildScheduleControls(phone),
          if (session.scheduledOpening == null && _tasks.any((t) => t.paused))
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text('上次运行的任务已暂停。请先在教务系统核对已选课程，再手动启动任务。'),
            ),
          const SizedBox(height: 12),
          _buildActionButtons(),
          if (_running || (phone && session.scheduledOpening != null))
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                phone && defaultTargetPlatform == TargetPlatform.android
                    ? '${_running ? "任务运行中" : "等待启动"}，请保持应用在前台，锁屏可能暂停任务。'
                    : _running
                    ? '任务运行中'
                    : '等待启动',
                style: const TextStyle(color: Color(0xff915009), fontSize: 12),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildScheduleControls(bool phone) {
    final opening = session.savedOpening;
    final armed = session.scheduledOpening != null;
    final canToggle = !_running && !_allSelected;
    final colors = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: phone ? 4 : 12,
          children: [
            if (phone)
              IconButton(
                tooltip: _strategyExpanded ? '收起' : '展开',
                icon: Icon(
                  _strategyExpanded ? Icons.expand_less : Icons.expand_more,
                ),
                onPressed: _running
                    ? null
                    : () => setState(
                        () => _strategyExpanded = !_strategyExpanded,
                      ),
              )
            else
              TextButton.icon(
                onPressed: _running
                    ? null
                    : () => setState(
                        () => _strategyExpanded = !_strategyExpanded,
                      ),
                icon: Icon(
                  _strategyExpanded ? Icons.expand_less : Icons.expand_more,
                ),
                label: Text(_strategyExpanded ? '收起' : '展开'),
              ),
            if (!_running)
              TextButton.icon(
                key: const ValueKey('edit-schedule'),
                style: phone
                    ? TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                      )
                    : null,
                onPressed: _allSelected ? null : _editSchedule,
                icon: const Icon(Icons.alarm_add_rounded, size: 19),
                label: Text(opening == null ? '选课开始时间' : '修改时间'),
              ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Checkbox(
                  key: const ValueKey('schedule-enabled'),
                  semanticLabel: '预约启动',
                  value: armed,
                  onChanged: canToggle
                      ? (v) => _toggleSchedule(v == true)
                      : null,
                ),
                InkWell(
                  onTap: canToggle ? () => _toggleSchedule(!armed) : null,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Text(
                      '预约启动',
                      style: TextStyle(
                        fontWeight: armed ? FontWeight.w600 : FontWeight.normal,
                        color: armed ? colors.primary : colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
        if (opening != null)
          Container(
            decoration: BoxDecoration(
              color: armed
                  ? colors.primaryContainer.withValues(alpha: 0.36)
                  : colors.surfaceContainerLow,
              borderRadius: BorderRadius.circular(10),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Wrap(
              alignment: WrapAlignment.center,
              spacing: 20,
              runSpacing: 4,
              children: [
                Text(
                  armed
                      ? '自动启动  ${formatScheduleTime(autoStartAt(opening))}'
                      : _running
                      ? '任务已启动'
                      : '未预约',
                  style: TextStyle(
                    color: armed ? colors.primary : colors.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text('选课开始  ${formatScheduleTime(opening)}'),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildInputRow() {
    return Row(
      children: [
        Expanded(
          child: TextField(
            controller: _inputCtrl,
            enabled: !_running,
            decoration: const InputDecoration(
              labelText: '输入课程号或精确教学班',
              hintText: '建议使用精确教学班',
              border: OutlineInputBorder(),
              prefixIcon: Icon(Icons.add_task),
            ),
            onSubmitted: (_) {
              if (!_running) _addKeyword();
            },
          ),
        ),
        const SizedBox(width: 8),
        SizedBox(
          height: 56,
          width: 56,
          child: FilledButton(
            onPressed: _running ? null : _addKeyword,
            style: _kAddStyle,
            child: const Icon(Icons.add),
          ),
        ),
      ],
    );
  }

  Widget _buildFilterSection() {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              Icons.tune,
              size: 14,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            const SizedBox(width: 6),
            Text(
              '筛选条件',
              style: theme.textTheme.labelMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        LayoutBuilder(
          builder: (context, constraints) {
            final teacher = _buildTeacherFilterInput();
            final time = _buildTimeFilterInput();
            if (constraints.maxWidth < 520) {
              return Column(
                children: [teacher, const SizedBox(height: 8), time],
              );
            }
            return Row(
              children: [
                Expanded(child: teacher),
                const SizedBox(width: 8),
                Expanded(child: time),
              ],
            );
          },
        ),
      ],
    );
  }

  Widget _buildTeacherFilterInput() {
    return TextField(
      controller: _teacherFilterCtrl,
      enabled: !_running,
      decoration: const InputDecoration(
        labelText: '教师（jsxx）',
        hintText: '可选，如：张三',
        border: OutlineInputBorder(),
        isDense: true,
        prefixIcon: Icon(Icons.person_outline, size: 20),
      ),
    );
  }

  Widget _buildTimeFilterInput() {
    return TextField(
      controller: _timeFilterCtrl,
      enabled: !_running,
      decoration: const InputDecoration(
        labelText: '时间（sksj）',
        hintText: '可选，如：星期四第9-10节{9-16周}',
        border: OutlineInputBorder(),
        isDense: true,
        prefixIcon: Icon(Icons.schedule, size: 20),
      ),
    );
  }

  Widget _buildStrategyPanel() {
    return Column(
      children: [
        _buildKeywordStrategySelector(),
        const SizedBox(height: 12),
        _buildRetryIntervalInput(),
        const SizedBox(height: 12),
      ],
    );
  }

  Widget _buildKeywordStrategySelector() {
    final strategy = SegmentedButton<GrabStrategy>(
      segments: const [
        ButtonSegment(value: GrabStrategy.parallel, label: Text('并行')),
        ButtonSegment(value: GrabStrategy.sequential, label: Text('按顺序')),
      ],
      selected: {_strategy},
      onSelectionChanged: _running
          ? null
          : (s) {
              if (_strategy == s.first) return;
              setState(() => _strategy = s.first);
              _report();
            },
    );
    return LayoutBuilder(
      builder: (_, box) => box.maxWidth < 360
          ? strategy
          : Row(
              children: [
                const Text('课程策略：'),
                const SizedBox(width: 8),
                Expanded(child: strategy),
              ],
            ),
    );
  }

  Widget _buildRetryIntervalInput() {
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        const Text('重试间隔(ms)：'),
        const SizedBox(width: 8),
        SizedBox(
          width: 120,
          child: TextField(
            enabled: !_running,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(
              border: OutlineInputBorder(),
              isDense: true,
            ),
            controller: _retryIntervalCtrl,
            onChanged: (v) {
              final val = int.tryParse(v);
              if (val != null && val >= 0 && val != _retryIntervalMs) {
                setState(() => _retryIntervalMs = val);
                _report();
              }
            },
          ),
        ),
      ],
    );
  }

  Widget _buildActionButtons() {
    final scheduled = session.scheduledOpening != null;
    return Row(
      children: [
        Expanded(
          child: FilledButton.icon(
            onPressed:
                (_running ||
                    _tasks.isEmpty ||
                    _allSelected ||
                    session.refreshing)
                ? null
                : _start,
            style: _kFilledStyle,
            icon: _running
                ? const SizedBox(
                    height: 18,
                    width: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.play_arrow),
            label: Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(
                _running
                    ? '抢课中...'
                    : _allSelected
                    ? '已全部选中'
                    : '启动任务',
              ),
            ),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: OutlinedButton.icon(
            onPressed: scheduled
                ? session.cancelScheduledStart
                : (_running && !_cancelRequested)
                ? _cancel
                : null,
            style: _kOutlinedStyle,
            icon: Icon(scheduled ? Icons.alarm_off : Icons.stop),
            label: Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(
                scheduled
                    ? '取消定时'
                    : _cancelRequested
                    ? '停止中...'
                    : '取消任务',
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildList() {
    if (_tasks.isEmpty) {
      return const Center(
        child: Text('请先添加主选课，再按需设置备选课', style: TextStyle(color: Colors.grey)),
      );
    }
    return ListView.separated(
      primary: false,
      padding: const EdgeInsets.all(16),
      itemCount: _tasks.length,
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (context, i) => _buildTaskTile(i, _tasks[i]),
    );
  }

  Widget _buildTaskTile(int i, _KeywordTask t) {
    final colors = Theme.of(context).colorScheme;
    final active = t.status != KeywordStatus.pending || t.paused;
    final compact = MediaQuery.sizeOf(context).width < 520;
    final actions = _running
        ? null
        : Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (t.status != KeywordStatus.success)
                TextButton.icon(
                  key: ValueKey('backups-$i'),
                  onPressed: () => _editBackups(t),
                  icon: const Icon(Icons.alt_route_rounded, size: 18),
                  label: Text(t.backups.isEmpty ? '备选课' : '编辑备选'),
                ),
              IconButton(
                icon: const Icon(Icons.close, size: 18),
                tooltip: '移除',
                onPressed: () => _removeAt(i),
              ),
            ],
          );
    return ListTile(
      contentPadding: EdgeInsets.zero,
      titleAlignment: compact ? ListTileTitleAlignment.top : null,
      leading: _buildStatusIcon(t.status),
      title: Text(t.keyword),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (t.hasFilters) _buildFilterChips(t),
          if (t.backups.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Wrap(
                spacing: 12,
                runSpacing: 4,
                children: [
                  for (final (index, name) in t.backups.indexed)
                    Text(
                      '备选 ${index + 1} · $name',
                      style: TextStyle(
                        fontSize: 13,
                        color: active && t.choice == index + 1
                            ? colors.primary
                            : colors.onSurfaceVariant,
                        fontWeight: active && t.choice == index + 1
                            ? FontWeight.w600
                            : FontWeight.normal,
                      ),
                    ),
                ],
              ),
            ),
          if (t.note.isNotEmpty)
            Text(
              t.backups.isNotEmpty && t.status != KeywordStatus.giveUp
                  ? '${t.choiceLabel} · ${t.note}'
                  : t.note,
              style: TextStyle(
                color: switch (t.status) {
                  KeywordStatus.giveUp => colors.error,
                  KeywordStatus.success => const Color(0xff087657),
                  _ => colors.onSurfaceVariant,
                },
              ),
            ),
          if (compact && actions != null)
            Align(alignment: Alignment.centerRight, child: actions),
        ],
      ),
      trailing: compact ? null : actions,
    );
  }

  Widget _buildFilterChips(_KeywordTask t) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Wrap(
        spacing: 4,
        runSpacing: 2,
        children: [
          if (t.teacherFilter != null)
            _chip(Icons.person_outline, t.teacherFilter!),
          if (t.timeFilter != null) _chip(Icons.schedule, t.timeFilter!),
        ],
      ),
    );
  }

  Widget _chip(IconData icon, String label) {
    return Chip(
      avatar: Icon(icon, size: 14),
      label: Text(label, style: const TextStyle(fontSize: 11)),
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      visualDensity: VisualDensity.compact,
      padding: EdgeInsets.zero,
      labelPadding: const EdgeInsets.only(right: 4),
    );
  }

  Widget _buildStatusIcon(KeywordStatus s) {
    switch (s) {
      case KeywordStatus.pending:
        return const Icon(Icons.schedule, color: Colors.grey);
      case KeywordStatus.running:
        return const SizedBox(
          height: 20,
          width: 20,
          child: CircularProgressIndicator(strokeWidth: 2),
        );
      case KeywordStatus.success:
        return const Icon(Icons.check_circle, color: Colors.green);
      case KeywordStatus.giveUp:
        return const Icon(Icons.do_not_disturb_on, color: Colors.redAccent);
      case KeywordStatus.failed:
        return const Icon(Icons.error_outline, color: Colors.orange);
    }
  }
}
