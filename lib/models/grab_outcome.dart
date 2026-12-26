import '../src/rust/third_party/lnu_elytra.dart';
import '../src/rust/third_party/lnu_elytra/flutter.dart';

/// Classification of [SelectCourseResponse] for the auto-grab loop.
enum GrabOutcome {
  /// Course selected successfully (or already selected): stop trying this keyword.
  success,

  /// Hard limit reached: give up on this keyword.
  giveUp,

  /// This teaching class has no seats. Other classes may still have space.
  full,

  /// Course selection is not open yet: keep polling at the user's interval.
  notOpen,

  /// The server is throttling requests: retry with a short backoff.
  rateLimited,

  /// Other transient response: keep polling at the user's interval.
  retry,
}

/// How the auto-grab worker should react to a bridge error.
enum GrabErrorDisposition {
  loginExpired,
  notOpen,
  noMatch,
  networkError,
  fatal,
}

GrabErrorDisposition classifyGrabError(FErrorKind kind) {
  return switch (kind) {
    FErrorKind.loginFailed => GrabErrorDisposition.loginExpired,
    FErrorKind.notyetStarted => GrabErrorDisposition.notOpen,
    FErrorKind.jxbNotFound => GrabErrorDisposition.noMatch,
    FErrorKind.reqwest => GrabErrorDisposition.networkError,
    FErrorKind.missing ||
    FErrorKind.rsa ||
    FErrorKind.urlParseError ||
    FErrorKind.base64Decode ||
    FErrorKind.cookieError => GrabErrorDisposition.fatal,
  };
}

/// Mirrors lnu-elytra 1.0.0 SelectCourseResponse::is_success.
bool isSuccessfulResponse(SelectCourseResponse response) =>
    const {'1', '3', '6'}.contains(response.flag);

String selectionMessage(SelectCourseResponse response) {
  final message = response.msg?.trim();
  if (message != null && message.isNotEmpty) return message;
  if (response.flag == '1') return '选课成功';
  if (isSuccessfulResponse(response)) {
    return '教务系统返回状态 ${response.flag}，请核对选课结果';
  }
  return '选课失败（未知原因）';
}

/// Whether a response means that another teaching class for this course was
/// already selected.
bool isAlreadySelectedResponse(SelectCourseResponse response) =>
    !isSuccessfulResponse(response) &&
    (response.msg ?? '').contains('只能选一个教学班');

// The core has no capacity flag. Require an explicit class/seat message, not
// a generic limit such as a student's maximum number of electives.
final _serverLoad = RegExp(r'(?:在线|访问|并发|排队|登录|登陆|连接|系统)(?:用户)?人数');
final _noSeats = RegExp(
  r'(?:人数|教学班|该班|班级|课程|容量|名额|余量)(?:已经|已)?(?:选满|报满|满(?!足))'
  r'|(?:人数|容量)(?:已经|已)?(?:达到?|超过)了?该?(?:教学班|班级|课程|选课)?(?:人数上限|上限|最大容量|容量|最大人数)'
  r'|(?:余量|剩余容量|剩余名额|剩余人数|可选人数|可选名额)已?(?:不足|为[：:]?[0零](?!\d))'
  r'|(?:已无|没有)(?:剩余|可选)?(?:名额|余量)'
  r'|^(?:已满|已满员|满员)[！!。.]*$',
);

GrabOutcome classifyResponse(SelectCourseResponse r) {
  if (isSuccessfulResponse(r)) return GrabOutcome.success;
  final msg = r.msg ?? '';
  // "Only one class can be selected per course, cannot select again!" -> already has a class, treat as success.
  if (isAlreadySelectedResponse(r)) return GrabOutcome.success;
  // Only the documented per-category course limits are terminal. Avoid using
  // a broad "超过" match because unrelated server messages may contain it.
  if (msg.contains('超过体育分项') || msg.contains('超过通识选修课')) {
    return GrabOutcome.giveUp;
  }
  if (msg.contains('未开放选课') || msg.contains('选课未开放')) {
    return GrabOutcome.notOpen;
  }
  if (msg.contains('频率过高') || msg.contains('操作频繁')) {
    return GrabOutcome.rateLimited;
  }
  final compact = msg.replaceAll(RegExp(r'\s+'), '');
  if (!_serverLoad.hasMatch(compact) && _noSeats.hasMatch(compact)) {
    return GrabOutcome.full;
  }
  return GrabOutcome.retry;
}
