import 'dart:async';

import '../../../models/grab_outcome.dart';
import '../../../services/session.dart';
import '../../../src/rust/third_party/lnu_elytra.dart';

/// A single run for a single account. No requests or course choices are shared
/// between accounts, even when they have identical plans.
class AutoRun {
  AutoRun(
    this.session, {
    required Iterable<String> selectedCourses,
    this.opening,
  }) : sessionClient = session.client,
       _selected = selectedCourses.toSet();

  final AppSession session;
  final DateTime? opening;
  bool get beforeOpening => opening?.isAfter(session.now()) ?? false;
  final _queries = <String, Future<Course>>{};
  final Set<String> _selected;
  final _pending =
      <String, ({String classId, Future<SelectCourseResponse> result})>{};

  final Object? sessionClient;
  final _cancelled = Completer<void>();
  bool isCancelled = false;
  bool loginExpired = false;
  DateTime? _rateLimitedUntil;

  Future<void> get whenCancelled => _cancelled.future;

  void cancel() {
    if (isCancelled) return;
    isCancelled = true;
    _cancelled.complete();
  }

  void deferAfterRateLimit(Duration delay) {
    final until = DateTime.now().add(delay);
    final current = _rateLimitedUntil;
    if (current == null || until.isAfter(current)) {
      _rateLimitedUntil = until;
    }
  }

  Duration get rateLimitDelay {
    final until = _rateLimitedUntil;
    if (until == null) return Duration.zero;
    final delay = until.difference(DateTime.now());
    return delay.isNegative ? Duration.zero : delay;
  }

  Future<Course> fetch(String keyword) => _queries.putIfAbsent(
    keyword,
    () => session.fetchCourse(keyword).whenComplete(() {
      _queries.remove(keyword);
    }),
  );

  bool alreadySelected(Course course) => _selected.contains(course.kchId);

  /// A shared course may count toward only one target. Serialize submissions
  /// by server course ID even if two search terms point to different classes.
  /// A null result means another target got the course or the run was stopped.
  Future<SelectCourseResponse?> submit(Course course, Jxb jxb) async {
    final id = course.kchId;
    while (!isCancelled && !alreadySelected(course)) {
      final inFlight = _pending[id];
      if (inFlight != null) {
        final response = await inFlight.result;
        if (isCancelled || alreadySelected(course)) return null;
        // Concurrent waiters for the same class share the negative response.
        final outcome = classifyResponse(response);
        if (inFlight.classId == jxb.jxbId ||
            outcome == GrabOutcome.rateLimited ||
            outcome == GrabOutcome.notOpen ||
            outcome == GrabOutcome.giveUp) {
          return response;
        }
        continue;
      }

      final result = session
          .selectCourseJk(course: course, courseDoId: jxb.doId)
          .then((response) {
            if (classifyResponse(response) == GrabOutcome.success) {
              _selected.add(id);
            }
            return response;
          })
          .whenComplete(() {
            _pending.remove(id);
          });
      _pending[id] = (classId: jxb.jxbId, result: result);
      return result;
    }
    return null;
  }
}
