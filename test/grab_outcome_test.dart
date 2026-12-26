import 'package:flutter_test/flutter_test.dart';
import 'package:lnu_elytra/models/grab_outcome.dart';
import 'package:lnu_elytra/src/rust/third_party/lnu_elytra.dart';
import 'package:lnu_elytra/src/rust/third_party/lnu_elytra/flutter.dart';

void main() {
  test('successful response is terminal success', () {
    const response = SelectCourseResponse(flag: '1');

    expect(classifyResponse(response), GrabOutcome.success);
    expect(selectionMessage(response), '选课成功');
  });

  for (final flag in ['3', '6']) {
    test(
      'core success $flag ends retries and preserves the server message',
      () {
        final response = SelectCourseResponse(flag: flag, msg: '请核对课程');
        expect(classifyResponse(response), GrabOutcome.success);
        expect(isAlreadySelectedResponse(response), isFalse);
        expect(selectionMessage(response), '请核对课程');
        expect(
          selectionMessage(SelectCourseResponse(flag: flag)),
          contains('状态 $flag'),
        );
      },
    );
  }

  test('already selected response is treated as success', () {
    const response = SelectCourseResponse(flag: '0', msg: '一门课程只能选一个教学班，不可再选！');

    expect(classifyResponse(response), GrabOutcome.success);
    expect(isAlreadySelectedResponse(response), isTrue);
  });

  test('documented category limits stop retries', () {
    const messages = [
      '超过体育分项本学期本专业最高选课门次限制，不可选！',
      '超过通识选修课本学期本专业最高选课门次限制，不可选！',
    ];

    for (final message in messages) {
      final response = SelectCourseResponse(flag: '0', msg: message);
      expect(classifyResponse(response), GrabOutcome.giveUp);
    }
  });

  test('not-open response keeps the normal polling interval', () {
    const response = SelectCourseResponse(flag: '0', msg: '对不起，当前未开放选课！');

    expect(classifyResponse(response), GrabOutcome.notOpen);
  });

  test('rate-limit response uses throttled retries', () {
    const response = SelectCourseResponse(flag: '0', msg: '选课频率过高，请稍后重试！');

    expect(classifyResponse(response), GrabOutcome.rateLimited);
  });

  test('unknown response remains retryable', () {
    const response = SelectCourseResponse(flag: '0', msg: '请求耗时超过预期，请稍后重试');

    expect(classifyResponse(response), GrabOutcome.retry);
  });

  test('only explicit capacity messages mean the teaching class is full', () {
    for (final text in [
      '对不起，该教学班选课人数已满！',
      '该教学班已满',
      '该班已满',
      '选课人数已达最大容量',
      '该课程名额已满，请选择其他课程',
      '选课人数已达到教学班容量！',
      '该班人数已达上限',
      '课程余量不足',
      '剩余名额为 0 人',
      '已满员',
    ]) {
      expect(
        classifyResponse(SelectCourseResponse(flag: '0', msg: text)),
        GrabOutcome.full,
        reason: text,
      );
    }
    for (final text in [
      '条件不满足',
      '系统在线人数已满',
      '当前访问人数已达上限',
      '已达到选课门数上限',
      '该课程已满足最低开课人数',
      '剩余名额为 10',
      '当前教学班选课人数未满',
      '学分已满',
      '时间冲突',
      '',
      null,
    ]) {
      expect(
        classifyResponse(SelectCourseResponse(flag: '0', msg: text)),
        GrabOutcome.retry,
        reason: text,
      );
    }
  });

  test(
    'success, rate limits and policy limits take precedence over capacity',
    () {
      for (final (flag, text, result) in [
        ('6', '人数已满', GrabOutcome.success),
        ('0', '操作频繁，无法判断人数已满', GrabOutcome.rateLimited),
        ('0', '未开放选课，课程已满', GrabOutcome.notOpen),
        ('0', '超过通识选修课门次限制，人数已满', GrabOutcome.giveUp),
        ('0', '只能选一个教学班，人数已满', GrabOutcome.success),
      ]) {
        expect(
          classifyResponse(SelectCourseResponse(flag: flag, msg: text)),
          result,
        );
      }
    },
  );

  test('bridge errors have explicit retry dispositions', () {
    const expected = {
      FErrorKind.loginFailed: GrabErrorDisposition.loginExpired,
      FErrorKind.notyetStarted: GrabErrorDisposition.notOpen,
      FErrorKind.jxbNotFound: GrabErrorDisposition.noMatch,
      FErrorKind.reqwest: GrabErrorDisposition.networkError,
      FErrorKind.missing: GrabErrorDisposition.fatal,
      FErrorKind.rsa: GrabErrorDisposition.fatal,
      FErrorKind.urlParseError: GrabErrorDisposition.fatal,
      FErrorKind.base64Decode: GrabErrorDisposition.fatal,
      FErrorKind.cookieError: GrabErrorDisposition.fatal,
    };

    for (final entry in expected.entries) {
      expect(classifyGrabError(entry.key), entry.value);
    }
    expect(expected.keys, containsAll(FErrorKind.values));
  });
}
