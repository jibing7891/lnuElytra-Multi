import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lnu_elytra/components/log_panel.dart';
import 'package:lnu_elytra/models/start_schedule.dart';
import 'package:lnu_elytra/services/local_vault.dart';
import 'package:lnu_elytra/services/session.dart';
import 'package:lnu_elytra/src/rust/frb_generated.dart';
import 'package:lnu_elytra/src/rust/third_party/lnu_elytra.dart';
import 'package:lnu_elytra/src/rust/third_party/lnu_elytra/flutter.dart';
import 'package:lnu_elytra/views/home/auto_grab/auto_grab_tab.dart';
import 'package:lnu_elytra/views/responsive_shell.dart';

const site = 'https://example.invalid/';

class _MockClient extends Fake implements FClient {
  _MockClient(this.user);
  String user;
  final submitted = <String>[];
  final fetchedCourses = <Course>[];
  final submittedCourses = <Course>[];
  final queries = <String>[];
  final courseIds = <String, String>{};
  final classes = <String, List<Jxb>>{};
  Future<SelectCourseResponse> Function(String)? onSubmit;
  late final outcome = Completer<SelectCourseResponse>();
  Completer<void>? gate;
  int initializations = 0;
  int loginCalls = 0;
  FErrorKind? checkError;
  Completer<void>? checking;
  @override
  Future<void> insertCookies({required String cookies}) async {}
  @override
  bool isDisposed = false;
  @override
  void dispose() => isDisposed = true;

  @override
  Future<String> login({
    required String username,
    required String password,
  }) async {
    loginCalls++;
    user = username;
    await gate?.future;
    return username;
  }

  @override
  Future<String> checkLogin() async {
    await checking?.future;
    if (checkError case final error?) {
      throw FError(kind: error, error: 'mock-private-error');
    }
    return user;
  }

  String? restoredSession;
  @override
  Future<void> restoreSession({required String data}) async {
    restoredSession = data;
  }

  @override
  Future<String?> saveSession() async => 'fixture-$user';

  @override
  Future<void> init() async {
    initializations++;
    await gate?.future;
  }

  @override
  Future<Course> fetchCourse({required String q}) async {
    queries.add(q);
    final course = Course(
      xkkzId: user,
      kchId: courseIds[q] ?? q,
      kcmc: '($q)测试课程 - 2 学分',
      cxbj: '0',
      xxkbj: '1',
      jxb:
          classes[q] ??
          [Jxb(jxbId: '$q-01', doId: '$user-$q', jsxx: '教师', sksj: '星期三')],
    );
    fetchedCourses.add(course);
    return course;
  }

  @override
  Future<SelectCourseResponse> selectCourseJk({
    required Course course,
    required String courseDoId,
  }) {
    submitted.add(courseDoId);
    submittedCourses.add(course);
    return onSubmit?.call(courseDoId) ?? outcome.future;
  }
}

class _MockApi extends Fake implements RustLibApi {
  late _MockClient client;
  @override
  Future<FClient> lnuElytraFlutterFClientNewWithBase({
    required String backend,
  }) async => client;
}

class _DelayedVault implements AccountVault {
  Map<String, dynamic>? data;
  Completer<void>? block;
  bool fail = false;
  @override
  Map<String, dynamic>? read() => data;
  @override
  Future<void> write(Map<String, dynamic> state) async {
    await block?.future;
    if (fail) throw const LocalVaultException('save failed');
    data = state;
  }
}

Future<void> mount(WidgetTester t, AccountBook book) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = const Size(1280, 800);
  addTearDown(t.view.resetDevicePixelRatio);
  addTearDown(t.view.resetPhysicalSize);
  await t.pumpWidget(MaterialApp(home: ResponsiveShell(accounts: book)));
  await t.pumpAndSettle();
}

Future<void> tap(WidgetTester t, Finder f) async {
  await t.ensureVisible(f);
  await t.tap(f);
  await t.pump();
  await t.pump(const Duration(milliseconds: 400));
}

Future<void> plan(WidgetTester t, String keyword) async {
  await t.enterText(find.byType(TextField).first, keyword);
  await tap(t, find.byIcon(Icons.add));
}

Future<void> setBackups(WidgetTester t, int index, List<String> choices) async {
  await tap(t, find.byKey(ValueKey('backups-$index')));
  await t.pumpAndSettle();
  for (final (i, name) in choices.indexed) {
    await t.enterText(find.byKey(ValueKey('backup-${i + 1}')), name);
  }
  await tap(t, find.text('保存'));
  await t.pumpAndSettle();
}

Future<void> run(WidgetTester t, String keyword) async {
  await plan(t, keyword);
  await tap(t, find.text('启动任务'));
}

void main() {
  final api = _MockApi();
  setUpAll(() => RustLib.initMock(api: api));

  late AccountBook book;
  late AppSession a;
  late _MockClient ca;
  late _MockClient cb;
  setUp(() {
    book = AccountBook(
      now: () => TestWidgetsFlutterBinding.instance.clock.now().toLocal(),
    );
    a = book.selected;
    ca = _MockClient('A');
    cb = _MockClient('B');
  });
  tearDown(() => book.dispose());

  testWidgets('a delayed mobile write cannot resurrect a removed account', (
    t,
  ) async {
    final vault = _DelayedVault()..block = Completer<void>();
    final phone = AccountBook(vault: vault);
    addTearDown(phone.dispose);
    final first = phone.selected
      ..attachClient('A', ca, endpoint: site, sessionData: 'fixture-A');
    phone.add().attachClient('B', cb, endpoint: site, sessionData: 'fixture-B');
    expect(phone.remove(first), isTrue);
    vault.block!.complete();
    await phone.saved;
    final reopened = AccountBook(vault: vault);
    addTearDown(reopened.dispose);
    expect(reopened.entries.single.username, 'B');
    expect(reopened.selected.canRetryRestore, isTrue);
  });

  for (final action in ['cancel', 'fail', 'start']) {
    testWidgets('mobile reservation waits for encrypted commit: $action', (
      t,
    ) async {
      final vault = _DelayedVault();
      final phone = AccountBook(vault: vault, now: book.now);
      addTearDown(phone.dispose);
      final slot = phone.selected
        ..attachClient('A', ca, endpoint: site, sessionData: 'fixture-A');
      await mount(t, phone);
      await plan(t, 'mobile');
      var calls = 0;
      slot.scheduleStart(
        phone.now().add(const Duration(minutes: 2)),
        () => calls++,
      );
      await phone.saved;
      expect(vault.data!['accounts'].single['armed'], isTrue);
      vault.block = Completer<void>();
      await t.pump(const Duration(minutes: 1));
      expect(calls, 0);
      if (action == 'cancel') phone.stopAll();
      if (action == 'fail') vault.fail = true;
      vault.block!.complete();
      await t.pump();
      await phone.saved;
      expect(calls, action == 'start' ? 1 : 0);
      expect(slot.scheduledOpening, isNull);
      expect(phone.storageWarning != null, action == 'fail');
      if (!vault.fail) expect(vault.data!['accounts'].single['armed'], isFalse);
    });
  }

  for (final width in [320.0, 360.0, 390.0]) {
    testWidgets(
      'phone $width: edit a plan, switch accounts and search with keyboard',
      (t) async {
        t.view.devicePixelRatio = 1;
        t.view.physicalSize = Size(width, 640);
        addTearDown(t.view.resetDevicePixelRatio);
        addTearDown(t.view.resetPhysicalSize);
        addTearDown(t.view.resetViewInsets);
        await t.pumpWidget(MaterialApp(home: ResponsiveShell(accounts: book)));
        await t.pumpAndSettle();
        t.view.viewInsets = const FakeViewPadding(bottom: 280);
        await t.enterText(find.byKey(const ValueKey('username')), 'mock');
        await t.pumpAndSettle();
        t.view.resetViewInsets();
        a.attachClient('20260000000001', ca, endpoint: site);
        await t.pumpAndSettle();
        await plan(t, '(2026-2027-1)-123456789-01');
        await setBackups(t, 0, ['course-B', 'course-C']);
        await tap(t, find.byKey(const ValueKey('edit-schedule')));
        await t.pumpAndSettle();
        expect(find.text('保存定时'), findsOneWidget);
        await tap(t, find.text('取消'));
        await t.pumpAndSettle();
        await tap(t, find.byTooltip('切换账号'));
        await tap(t, find.byKey(const ValueKey('add-account')));
        await t.pumpAndSettle();
        expect(book.entries, hasLength(2));
        expect(find.byKey(const ValueKey('username')), findsOneWidget);
        await tap(t, find.byTooltip('切换账号'));
        await tap(t, find.byKey(const ValueKey('select-1')));
        await t.pumpAndSettle();
        expect(find.textContaining('course-B'), findsOneWidget);
        await tap(t, find.text('手动抢课'));
        await t.pumpAndSettle();
        t.view.viewInsets = const FakeViewPadding(bottom: 280);
        await t.enterText(find.byType(TextField).first, 'manual');
        await tap(t, find.byIcon(Icons.search).last);
        t.view.resetViewInsets();
        await t.pumpAndSettle();
        expect(find.text('抢课'), findsOneWidget);
        expect(ca.queries, ['manual']);
        expect(cb.queries, isEmpty);
        await tap(t, find.byTooltip('当前账号日志'));
        await t.pumpAndSettle();
        expect(find.byTooltip('关闭日志'), findsOneWidget);
        expect(t.takeException(), isNull);
      },
    );
  }

  testWidgets('password visibility is per account and cookies stay hidden', (
    t,
  ) async {
    await mount(t, book);
    final password = find.byKey(const ValueKey('password'));
    TextField field() => t.widget<TextField>(password);
    expect(field().obscureText, isFalse);
    await t.enterText(password, 'mock-secret');
    await tap(t, find.byTooltip('隐藏密码'));
    expect(field().obscureText, isTrue);
    expect(field().controller!.text, 'mock-secret');

    await tap(t, find.byKey(const ValueKey('add-account')));
    expect(field().obscureText, isFalse);
    expect(field().controller!.text, isEmpty);
    await tap(t, find.byKey(const ValueKey('select-1')));
    expect(field().obscureText, isTrue);
    await tap(t, find.byTooltip('显示密码'));
    expect(field().obscureText, isFalse);
    expect(field().controller!.text, 'mock-secret');

    await tap(t, find.text('Cookie 登录'));
    final cookie = t.widget<TextField>(find.byKey(const ValueKey('cookie')));
    expect(cookie.obscureText, isTrue);
  });

  testWidgets('the menu shows the locked course selection core version', (
    t,
  ) async {
    final lock = File('rust/Cargo.lock').readAsStringSync();
    final version = RegExp(
      r'name = "lnu-elytra"\s+version = "([^"]+)"',
    ).allMatches(lock).single.group(1);
    await mount(t, book);
    await tap(t, find.byTooltip('账号操作'));
    expect(find.text('选课核心 $version'), findsOneWidget);
  });

  testWidgets(
    'removing the only account repeatedly resets the blank form to 1',
    (t) async {
      await mount(t, book);
      for (var i = 0; i < 4; i++) {
        final removed = book.selected;
        await t.enterText(find.byKey(const ValueKey('username')), 'draft-$i');
        await tap(t, find.byTooltip('账号操作'));
        await tap(t, find.text('退出并移除账号'));
        await tap(t, find.text('确认移除'));
        await t.pumpAndSettle();
        expect(removed.isDisposed, isTrue);
        expect(book.entries.single, same(book.selected));
        expect(book.selected.number, 1);
        expect(find.text('账号 1'), findsNWidgets(2));
        expect(find.text('1'), findsOneWidget);
        expect(find.text('draft-$i'), findsNothing);
      }
      await tap(t, find.byKey(const ValueKey('add-account')));
      expect(book.selected.label, '账号 2');
    },
  );

  test(
    'removing a middle entry renumbers without replacing other sessions',
    () {
      final b = book.add();
      final c = book.add();
      expect(book.remove(b), isTrue);
      expect(book.selected, same(c));
      expect(c.label, '账号 2');
      expect(book.remove(b), isFalse);
      final d = book.add();
      expect(d.number, 3);
      expect(book.remove(a), isTrue);
      expect(book.remove(d), isTrue);
      expect(book.selected, same(c));
      expect(c.label, '账号 1');
    },
  );

  test(
    'duplicate account guarded per site, removal closes only its own client',
    () {
      a.attachClient(
        ' A ',
        ca,
        endpoint: '${site}xtgl/login_slogin.html?x=private',
      );
      final b = book.add();
      expect(() => b.attachClient('A', cb, endpoint: site), throwsStateError);
      expect(b.isLoggedIn, isFalse);
      b.attachClient('A', cb, endpoint: 'https://other.invalid');
      expect(a.endpoint, site);
      expect(a.logs.exportAll(), isNot(contains('private')));
      expect(book.remove(a), isTrue);
      expect(ca.isDisposed, isTrue);
      expect(cb.isDisposed, isFalse);
      expect(book.selected, b);
      book.remove(b);
      expect(book.entries, hasLength(1));
      expect(book.selected.isLoggedIn, isFalse);
    },
  );

  test('late request cannot use a new client after expiration', () async {
    a.attachClient('A', ca, endpoint: site);
    ca.gate = Completer<void>();
    final stale = expectLater(a.fetchCourse('old'), throwsStateError);
    a.expire();
    expect(() => a.attachClient('A', cb, endpoint: site), throwsStateError);
    ca.gate!.complete();
    await stale;
    await a.waitForIdle();
    expect(ca.queries, isEmpty);
    expect(ca.isDisposed, isTrue);
    expect(() => a.attachClient('B', cb, endpoint: site), throwsStateError);
    expect(
      () => a.attachClient('A', cb, endpoint: 'https://other.invalid'),
      throwsStateError,
    );
    a.attachClient('A', _MockClient('A'), endpoint: site);
    expect(a.inited, isFalse);
  });

  test('changed server identity invalidates just that session', () async {
    a.attachClient('A', ca, endpoint: site);
    final b = book.add()..attachClient('B', cb, endpoint: site);
    ca.user = 'wrong';
    await expectLater(a.refresh(), throwsStateError);
    expect(a.expired, isTrue);
    expect(b.isLoggedIn, isTrue);
    await b.refresh();
    expect(b.inited, isTrue);
  });

  testWidgets(
    'login returning in the background waits for confirmation in its own tab',
    (t) async {
      ca.gate = Completer<void>();
      api.client = ca;
      await mount(t, book);
      await t.enterText(find.byKey(const ValueKey('username')), 'A');
      await t.enterText(find.byKey(const ValueKey('password')), 'mock-secret');
      await tap(t, find.text('登录'));
      expect(a.signingIn, isTrue);
      await tap(t, find.byKey(const ValueKey('add-account')));
      final b = book.selected;
      ca.gate!.complete();
      await t.pumpAndSettle();
      expect(a.awaitingConfirmation, isTrue);
      expect(find.text('确认登录账号'), findsNothing);
      expect(b.isLoggedIn, isFalse);
      await tap(t, find.byKey(const ValueKey('select-1')));
      await tap(t, find.text('确认'));
      expect(a.client, same(ca));
      expect(a.logs.exportAll(), isNot(contains('mock-secret')));
      expect(b.client, isNull);
      await tap(t, find.byTooltip('账号操作'));
      await tap(t, find.text('退出并移除账号'));
      await tap(t, find.text('确认移除'));
      expect(book.selected, b);
      expect(ca.isDisposed, isTrue);
    },
  );

  testWidgets(
    'two jobs overlap, finish in reverse order, and never share results or logs',
    (t) async {
      a.attachClient('A', ca, endpoint: site);
      final b = book.add()..attachClient('B', cb, endpoint: site);
      book.select(a);
      await mount(t, book);
      await run(t, 'class-a');
      await tap(t, find.byKey(const ValueKey('select-2')));
      await run(t, 'class-b');
      expect(a.running && b.running, isTrue);
      expect(ca.submitted, ['A-class-a']);
      expect(cb.submitted, ['B-class-b']);
      expect(ca.submittedCourses.single, same(ca.fetchedCourses.single));
      expect(cb.submittedCourses.single, same(cb.fetchedCourses.single));
      expect(book.remove(a), isFalse);
      cb.outcome.complete(const SelectCourseResponse(flag: '3'));
      await t.pump();
      expect(b.succeeded, 1);
      expect(a.running, isTrue);
      ca.outcome.complete(
        const SelectCourseResponse(flag: '0', msg: '超过通识选修课'),
      );
      await t.pumpAndSettle();
      expect(a.failed, 1);
      expect(cb.submitted, hasLength(1));
      expect(a.succeeded, 0);
      expect(a.logs.exportAll(), isNot(contains('class-b')));
      expect(b.logs.exportAll(), isNot(contains('class-a')));
      await tap(t, find.byTooltip('当前账号日志'));
      expect(
        find.textContaining('keyword="class-b"', findRichText: true),
        findsWidgets,
      );
      expect(
        find.textContaining('keyword="class-a"', findRichText: true),
        findsNothing,
      );
      await tap(t, find.byTooltip('关闭日志'));
      book.remove(a);
      await t.pumpAndSettle();
      expect(find.text('class-b'), findsOneWidget);
      expect(b.targets, ['class-b']);
    },
  );

  group('saved logins', () {
    late File file;
    AccountBook open() => AccountBook(
      now: () => TestWidgetsFlutterBinding.instance.clock.now().toLocal(),
      vault: LocalVault(file),
    );

    setUp(() {
      final dir = Directory.systemTemp.createTempSync('lnuElytra-logins-');
      addTearDown(() => dir.deleteSync(recursive: true));
      file = File('${dir.path}/state.bin');
      book.dispose();
      book = open();
      a = book.selected;
      api.client = ca;
    });

    void restart() {
      book.dispose();
      book = open();
      a = book.selected;
    }

    void attach() => a.attachClient(
      'A',
      ca,
      endpoint: site,
      sessionData: 'fixture-A',
      passwordToRemember: 'mock-only',
    );

    testWidgets(
      'only confirmed password opt-ins survive, with per-account controls',
      (t) async {
        await mount(t, book);
        final check = find.byKey(const ValueKey('remember-password'));
        final pw = find.byKey(const ValueKey('password'));
        bool checked() => t.widget<CheckboxListTile>(check).value!;
        expect(checked(), isFalse);
        await t.enterText(find.byKey(const ValueKey('username')), 'A');
        await t.enterText(pw, 'mock-only');
        await tap(t, check);
        await tap(t, find.text('登录'));
        expect(a.awaitingConfirmation, isTrue);
        expect(file.existsSync(), isFalse);
        await tap(t, find.text('取消'));
        expect(checked(), isFalse);
        expect(file.existsSync(), isFalse);
        api.client = _MockClient('A');
        await t.enterText(pw, 'mock-only');
        await tap(t, check);
        await tap(t, find.text('登录'));
        await tap(t, find.text('确认'));
        expect(a.remembersPassword, isTrue);
        await tap(t, find.byKey(const ValueKey('add-account')));
        expect(checked(), isFalse);
        await tap(t, check);
        await tap(t, find.text('Cookie 登录'));
        expect(check, findsNothing);
        api.client = cb;
        await t.enterText(find.byKey(const ValueKey('cookie')), 'MOCK=B');
        await tap(t, find.text('登录'));
        await tap(t, find.text('确认'));
        expect(book.selected.remembersPassword, isFalse);
        await t.pumpWidget(const SizedBox.shrink());
        restart();
        expect(a.username, 'B');
        expect(a.remembersPassword, isFalse);
        final first = book.entries.first;
        expect(first.remembersPassword, isTrue);
        expect(book.remove(a), isTrue);
        api.client = _MockClient('A');
        await mount(t, book);
        expect(first.isLoggedIn, isTrue);
        expect(api.client.loginCalls, 0);
        await tap(t, find.byTooltip('账号操作'));
        await tap(t, find.text('忘记已保存的密码'));
        expect(first.remembersPassword, isFalse);
        expect(first.isLoggedIn, isTrue);
        await t.pumpWidget(const SizedBox.shrink());
        restart();
        expect(a.remembersPassword, isFalse);
        expect(a.canRetryRestore, isTrue);
        expect(book.remove(a), isTrue);
        restart();
        expect(book.entries.single.username, isNull);
        expect(a.canRetryRestore, isFalse);
      },
    );

    testWidgets(
      'network errors keep session and password hidden for manual retry',
      (t) async {
        attach();
        restart();
        api.client = _MockClient('A')..checkError = FErrorKind.reqwest;
        await mount(t, book);
        expect(api.client.loginCalls, 0);
        expect(a.remembersPassword, isTrue);
        expect(
          t
              .widget<TextField>(find.byKey(const ValueKey('password')))
              .controller!
              .text,
          isEmpty,
        );
        expect(a.logs.visible.any((e) => e.message.contains('mock-')), isFalse);
        api.client = _MockClient('A');
        await tap(t, find.text('重试验证'));
        await t.pumpAndSettle();
        expect(a.isLoggedIn, isTrue);
        expect(api.client.loginCalls, 0);
        expect(api.client.restoredSession, 'fixture-A');
      },
    );

    testWidgets('a runtime expiry refreshes only the affected account once', (
      t,
    ) async {
      attach();
      final other = book.add()
        ..attachClient('B', cb, endpoint: site, sessionData: 'fixture-B');
      book.select(a);
      await mount(t, book);
      ca.checkError = FErrorKind.loginFailed;
      api.client = _MockClient('A');
      await tap(t, find.byTooltip('刷新登录状态'));
      await t.pumpAndSettle();
      expect(ca.isDisposed, isTrue);
      expect(a.client, same(api.client));
      expect(api.client.loginCalls, 1);
      expect(a.remembersPassword, isTrue);
      expect(other.client, same(cb));
      expect(cb.loginCalls, 0);
    });

    testWidgets('removal while checking cannot reattach a deleted account', (
      t,
    ) async {
      attach();
      restart();
      final gate = Completer<void>();
      api.client = _MockClient('A')..checking = gate;
      final restoring = book.restoreLogins();
      await t.pump();
      expect(api.client.restoredSession, 'fixture-A');
      expect(book.remove(a), isTrue);
      gate.complete();
      await restoring;
      expect(api.client.isDisposed, isTrue);
      restart();
      expect(a.username, isNull);
    });

    testWidgets('two open windows cannot start the same reservation twice', (
      t,
    ) async {
      attach();
      await mount(t, book);
      await plan(t, 'shared');
      final opening = book.now().add(const Duration(minutes: 2));
      int count = 0;
      a.scheduleStart(opening, () => count++);
      final second = open();
      addTearDown(second.dispose);
      second.selected.onScheduledStart = (_) => count++;
      api.client = _MockClient('A');
      await second.restoreLogins();
      expect(second.selected.scheduledOpening, opening);
      await t.pump(const Duration(minutes: 1));
      expect(count, 1);
      expect(
        [book, second].where((b) => b.storageWarning != null),
        hasLength(1),
      );
    });

    test('an unknown document version is preserved without overwriting', () {
      book.dispose();
      LocalVault(file).write({'version': 42});
      final original = file.readAsBytesSync();
      book = open();
      expect(book.canPersist, isFalse);
      expect(book.storageWarning, isNotNull);
      book.add();
      expect(file.readAsBytesSync(), original);
    });
  }, skip: !Platform.isWindows);

  group('restore saved plans after closing the client', () {
    const success = SelectCourseResponse(flag: '1');
    const full = SelectCourseResponse(flag: '0', msg: '该教学班人数已满！');
    late File file;

    late DateTime Function() now;

    void openBook() {
      book = AccountBook(now: now, vault: LocalVault(file));
      a = book.selected;
    }

    setUp(() {
      final dir = Directory.systemTemp.createTempSync('lnuElytra-test-plan-');
      addTearDown(() => dir.deleteSync(recursive: true));
      file = File('${dir.path}/state.bin');
      now = book.now;
      book.dispose();
      openBook();
      a.attachClient('A', ca, endpoint: site, sessionData: 'fixture-A');
    });

    Future<void> restart(
      WidgetTester t, {
      Duration closed = Duration.zero,
    }) async {
      await t.pumpWidget(const SizedBox.shrink());
      book.dispose();
      await t.pump(closed);
      ca = api.client = _MockClient('A')..onSubmit = (_) async => success;
      openBook();
      await mount(t, book);
      expect(book.storageWarning, isNull);
      expect(ca.restoredSession, 'fixture-A');
      expect(a.client, same(ca));
    }

    testWidgets(
      'filters, alternatives, strategy and interval survive restart',
      (t) async {
        await mount(t, book);
        await t.enterText(find.byType(TextField).at(1), '甲');
        await t.enterText(find.byType(TextField).at(2), '星期四');
        await plan(t, 'main');
        await setBackups(t, 0, ['second', 'third']);
        await tap(t, find.text('按顺序'));
        await t.enterText(find.byType(TextField).at(3), '735');
        await t.pump();
        await restart(t);
        expect(a.targets, ['main']);
        expect(find.text('甲'), findsOneWidget);
        expect(find.text('星期四'), findsOneWidget);
        expect(find.text('备选 1 · second'), findsOneWidget);
        expect(find.text('备选 2 · third'), findsOneWidget);
        expect(find.text('735'), findsOneWidget);
        final strategy = t.widget<SegmentedButton<GrabStrategy>>(
          find.byType(SegmentedButton<GrabStrategy>),
        );
        expect(strategy.selected, {GrabStrategy.sequential});
        expect(ca.queries, isEmpty);
        ca.classes['main'] = const [
          Jxb(jxbId: '1', doId: 'wrong-day', jsxx: '甲', sksj: '星期五'),
          Jxb(jxbId: '2', doId: 'wrong-person', jsxx: '乙', sksj: '星期四'),
          Jxb(jxbId: '3', doId: 'match', jsxx: '甲', sksj: '星期四'),
        ];
        ca.onSubmit = (id) async => id == 'A-third' ? success : full;
        await tap(t, find.text('启动任务'));
        await t.pumpAndSettle();
        expect(ca.submitted, ['match', 'A-second', 'A-third']);
        expect(a.succeeded, 1);
      },
    );

    testWidgets('restored successes without backups are not submitted again', (
      t,
    ) async {
      await mount(t, book);
      ca.onSubmit = (_) async => success;
      await run(t, 'already-done');
      await t.pumpAndSettle();
      expect(a.succeeded, 1);
      await restart(t);
      expect(a.succeeded, 1);
      expect(find.text('已全部选中'), findsOneWidget);
      await run(t, 'new-choice');
      await t.pumpAndSettle();
      expect(ca.queries, ['new-choice']);
      expect(ca.submitted, ['A-new-choice']);
      expect(a.succeeded, 2);
    });

    testWidgets(
      'interrupted jobs wait for a manual start at the saved backup',
      (t) async {
        await mount(t, book);
        final old = ca;
        old.onSubmit = (id) async => id == 'A-main' ? full : old.outcome.future;
        await plan(t, 'main');
        await setBackups(t, 0, ['second', 'third']);
        await tap(t, find.text('启动任务'));
        expect(old.submitted, ['A-main', 'A-second']);
        expect(a.running, isTrue);
        await restart(t);
        old.outcome.complete(success);
        await t.pump(const Duration(minutes: 2));
        expect(a.running, isFalse);
        expect(a.succeeded, 0);
        expect(ca.queries, isEmpty);
        expect(find.textContaining('上次运行的任务已暂停'), findsOneWidget);
        await tap(t, find.text('启动任务'));
        await t.pumpAndSettle();
        expect(ca.submitted, ['A-second']);
        expect(a.succeeded, 1);
      },
    );

    testWidgets(
      'future reservations run once and stay consumed after restart',
      (t) async {
        await mount(t, book);
        await plan(t, 'planned');
        final opening = book.now().add(const Duration(minutes: 4));
        expect(a.scheduleStart(opening, () => fail('old timer fired')), isTrue);
        await restart(t, closed: const Duration(minutes: 1));
        expect(a.scheduledOpening, opening);
        final check = find.byKey(const ValueKey('schedule-enabled'));
        expect(t.widget<Checkbox>(check).value, isTrue);
        await t.pump(autoStartAt(opening).difference(book.now()));
        await t.pumpAndSettle();
        expect(ca.submitted, ['A-planned']);
        expect(a.scheduledOpening, isNull);
        await restart(t);
        expect(t.widget<Checkbox>(check).value, isFalse);
        await t.pump(const Duration(minutes: 2));
        expect(ca.submitted, isEmpty);
      },
    );

    testWidgets('reopening in the final minute starts an armed plan once', (
      t,
    ) async {
      await mount(t, book);
      await plan(t, 'planned');
      final opening = book.now().add(const Duration(minutes: 2));
      expect(a.scheduleStart(opening, () => fail('old timer fired')), isTrue);
      await restart(t, closed: const Duration(seconds: 80));
      expect(a.scheduledOpening, isNull);
      expect(ca.submitted, ['A-planned']);
      await t.pump(const Duration(minutes: 2));
      expect(ca.submitted, hasLength(1));
    });

    testWidgets('a cancelled reservation stays unchecked until rearmed', (
      t,
    ) async {
      await mount(t, book);
      await plan(t, 'planned');
      final opening = book.now().add(const Duration(minutes: 2));
      expect(a.scheduleStart(opening, () => fail('old timer fired')), isTrue);
      a.cancelScheduledStart();
      await restart(t, closed: const Duration(seconds: 80));
      final check = find.byKey(const ValueKey('schedule-enabled'));
      expect(t.widget<Checkbox>(check).value, isFalse);
      expect(a.savedOpening, opening);
      expect(ca.queries, isEmpty);
      await tap(t, check);
      await t.pumpAndSettle();
      expect(ca.submitted, ['A-planned']);
    });

    testWidgets('an opening already past on restart does not trigger a job', (
      t,
    ) async {
      await mount(t, book);
      await plan(t, 'planned');
      final opening = book.now().add(const Duration(minutes: 2));
      expect(a.scheduleStart(opening, () => fail('old timer fired')), isTrue);
      await restart(t, closed: const Duration(minutes: 3));
      expect(a.targets, ['planned']);
      expect(a.scheduledOpening, isNull);
      await t.pump(const Duration(minutes: 1));
      expect(ca.queries, isEmpty);
    });
  }, skip: !Platform.isWindows);

  group('scheduled start', () {
    const success = SelectCourseResponse(flag: '1');
    const notOpen = SelectCourseResponse(flag: '0', msg: '选课未开放');
    final checkbox = find.byKey(const ValueKey('schedule-enabled'));
    bool checked(WidgetTester t) => t.widget<Checkbox>(checkbox).value!;

    Future<void> open(WidgetTester t) async {
      a.attachClient('A', ca, endpoint: site);
      await mount(t, book);
      await plan(t, 'planned');
    }

    Future<DateTime> reserve(
      WidgetTester t, {
      int after = 140,
      bool viaBox = false,
    }) async {
      await tap(
        t,
        viaBox ? checkbox : find.byKey(const ValueKey('edit-schedule')),
      );
      await t.pumpAndSettle();
      final now = book.now();
      final opening = DateTime(
        now.year,
        now.month,
        now.day,
        now.hour,
        now.minute,
        now.second + after,
      );
      final fields = formatScheduleTime(opening).split(' ');
      await t.enterText(
        find.byKey(const ValueKey('schedule-date')),
        fields.first,
      );
      await t.enterText(
        find.byKey(const ValueKey('schedule-time')),
        fields.last,
      );
      await t.pump();
      await tap(t, find.text('保存定时'));
      await t.pump(const Duration(milliseconds: 350));
      return opening;
    }

    testWidgets('fires exactly once at T minus 60 even in a hidden account', (
      t,
    ) async {
      await open(t);
      ca.onSubmit = (_) async => success;
      expect(checked(t), isFalse);
      final opening = await reserve(t, viaBox: true);
      expect(a.scheduledOpening, opening);
      expect(checked(t), isTrue);
      expect(a.status, '已预约');
      final b = book.add()..attachClient('B', cb, endpoint: site);
      await t.pumpAndSettle();
      await plan(t, 'other');
      expect(checked(t), isFalse);
      await t.pump(
        autoStartAt(opening).difference(book.now()) -
            const Duration(milliseconds: 1),
      );
      expect(ca.queries, isEmpty);
      await t.pump(const Duration(milliseconds: 1));
      expect(ca.submitted, ['A-planned']);
      expect(a.scheduledOpening, isNull);
      expect(b.running, isFalse);
      expect(cb.queries, isEmpty);
      book.select(a);
      await t.pump(const Duration(minutes: 2));
      expect(checked(t), isFalse);
      expect(a.succeeded, 1);
      expect(ca.submitted, hasLength(1));
    });

    testWidgets(
      'early manual start and cancellation allow rechecking the saved time',
      (t) async {
        await open(t);
        ca.onSubmit = (id) async =>
            ca.submitted.length == 1 ? notOpen : success;
        final opening = await reserve(t);
        await tap(t, find.text('启动任务'));
        expect(a.running, isTrue);
        expect(checked(t), isFalse);
        expect(a.scheduledOpening, isNull);
        expect(a.savedOpening, opening);
        await tap(t, find.text('取消任务'));
        await t.pumpAndSettle();
        expect(a.running, isFalse);
        expect(find.text('未预约'), findsOneWidget);
        await tap(t, checkbox);
        expect(checked(t), isTrue);
        expect(find.text('保存定时'), findsNothing);
        expect(a.scheduledOpening, opening);
        await t.pump(autoStartAt(opening).difference(book.now()));
        await t.pumpAndSettle();
        expect(checked(t), isFalse);
        expect(a.succeeded, 1);
        expect(ca.submitted, ['A-planned', 'A-planned']);
      },
    );

    testWidgets('manual launch consumes the timer even if already finished', (
      t,
    ) async {
      await open(t);
      ca.onSubmit = (_) async => success;
      await reserve(t);
      await tap(t, find.text('启动任务'));
      await t.pump(const Duration(minutes: 3));
      expect(checked(t), isFalse);
      expect(ca.submitted, hasLength(1));
    });

    testWidgets('uncheck, cancel or stop-all disarms without losing the date', (
      t,
    ) async {
      await open(t);
      final opening = await reserve(t);
      await tap(t, checkbox);
      expect(checked(t), isFalse);
      expect(a.savedOpening, opening);
      await tap(t, find.text('预约启动'));
      expect(checked(t), isTrue);
      await tap(t, find.text('取消定时'));
      expect(checked(t), isFalse);
      await tap(t, checkbox);
      final b = book.add()..attachClient('B', cb, endpoint: site);
      await t.pumpAndSettle();
      await plan(t, 'other');
      await reserve(t);
      await tap(t, find.text('停止全部自动任务'));
      expect(checked(t), isFalse);
      expect(a.scheduledOpening, isNull);
      expect(b.scheduledOpening, isNull);
      expect(a.savedOpening, opening);
      await t.pump(const Duration(minutes: 3));
      expect(ca.queries, isEmpty);
      expect(cb.queries, isEmpty);
      await tap(t, checkbox);
      expect(find.text('保存定时'), findsOneWidget);
      await tap(t, find.text('取消'));
      await t.pumpAndSettle();
      expect(checked(t), isFalse);
    });

    testWidgets(
      'rescheduling replaces the previous timer while on the manual tab',
      (t) async {
        await open(t);
        ca.onSubmit = (_) async => success;
        final first = await reserve(t);
        final later = await reserve(t, after: 240);
        await tap(t, find.text('手动抢课'));
        await t.pumpAndSettle();
        await t.pump(autoStartAt(first).difference(book.now()));
        expect(ca.queries, isEmpty);
        await t.pump(autoStartAt(later).difference(book.now()));
        expect(ca.submitted, ['A-planned']);
        expect(a.scheduledOpening, isNull);
      },
    );

    testWidgets(
      'within the last minute starts now and retries unavailable data at opening',
      (t) async {
        await open(t);
        ca.onSubmit = (id) async =>
            ca.submitted.length == 1 ? notOpen : success;
        final opening = await reserve(t, after: 30);
        expect(a.running, isTrue);
        expect(checked(t), isFalse);
        expect(ca.submitted, hasLength(1));
        await t.pump(opening.difference(book.now()));
        await t.pumpAndSettle();
        expect(ca.submitted, hasLength(2));
        expect(a.running, isFalse);
        expect(a.succeeded, 1);
      },
    );

    testWidgets(
      'rechecking in the last minute starts once without another dialog',
      (t) async {
        await open(t);
        ca.onSubmit = (_) async => success;
        final opening = await reserve(t);
        await tap(t, checkbox);
        await t.pump(
          opening.difference(book.now()) - const Duration(seconds: 30),
        );
        expect(ca.queries, isEmpty);
        await tap(t, checkbox);
        expect(find.text('保存定时'), findsNothing);
        expect(checked(t), isFalse);
        expect(ca.submitted, ['A-planned']);
        await t.pump(const Duration(minutes: 1));
        expect(ca.submitted, hasLength(1));
      },
    );

    testWidgets(
      'a pending refresh defers the start and preserves the checkbox',
      (t) async {
        await open(t);
        ca.onSubmit = (_) async => success;
        final opening = await reserve(t);
        ca.gate = Completer<void>();
        final checking = a.refresh();
        await t.pump(autoStartAt(opening).difference(book.now()));
        expect(checked(t), isTrue);
        expect(ca.queries, isEmpty);
        ca.gate!.complete();
        await checking;
        await t.pump(const Duration(milliseconds: 250));
        expect(checked(t), isFalse);
        expect(ca.submitted, ['A-planned']);
        expect(a.succeeded, 1);
      },
    );

    testWidgets(
      'an empty pre-opening search does not stop the task or select a backup',
      (t) async {
        await open(t);
        ca.onSubmit = (_) async => success;
        ca.classes['planned'] = const [];
        await setBackups(t, 0, ['other']);
        final opening = await reserve(t);
        await t.pump(autoStartAt(opening).difference(book.now()));
        expect(a.running, isTrue);
        expect(ca.queries, ['planned']);
        expect(ca.submitted, isEmpty);
        ca.classes.clear();
        await t.pump(opening.difference(book.now()));
        await t.pumpAndSettle();
        expect(ca.queries, ['planned', 'planned']);
        expect(ca.submitted, ['A-planned']);
        expect(a.succeeded, 1);
      },
    );

    testWidgets(
      'removing the last target, expiration and removal clear pending starts',
      (t) async {
        await open(t);
        await reserve(t);
        await tap(t, find.byTooltip('移除'));
        expect(a.scheduledOpening, isNull);
        await tap(t, find.text('展开'));
        await t.pumpAndSettle();
        await plan(t, 'again');
        await tap(t, checkbox);
        expect(a.scheduledOpening, isNotNull);
        a.expire();
        expect(a.scheduledOpening, isNull);
        final b = book.add()..attachClient('B', cb, endpoint: site);
        await t.pumpAndSettle();
        await plan(t, 'other');
        await reserve(t);
        expect(book.remove(b), isTrue);
        await t.pump(const Duration(minutes: 3));
        expect(ca.queries, isEmpty);
        expect(cb.queries, isEmpty);
      },
    );
  });

  group('backup courses', () {
    const full = SelectCourseResponse(flag: '0', msg: '该教学班人数已满！');
    const success = SelectCourseResponse(flag: '1');

    Future<void> open(WidgetTester t) async {
      a.attachClient('A', ca, endpoint: site);
      await mount(t, book);
    }

    testWidgets(
      'one full primary switches immediately and counts just one choice',
      (t) async {
        await open(t);
        ca.onSubmit = (id) async => id == 'A-main' ? full : success;
        await plan(t, 'main');
        await setBackups(t, 0, ['second', 'third']);
        await plan(t, 'other');
        await setBackups(t, 1, ['unused']);
        await t.tap(find.text('启动任务'));
        await t.pump();
        expect(ca.submitted, ['A-main', 'A-other', 'A-second']);
        expect(a.targets, ['main', 'other']);
        expect(a.succeeded, 2);
        expect(a.failed, 0);
        expect(a.running, isFalse);
        expect(find.textContaining('备选课 1 · 教师'), findsOneWidget);
        expect(a.logs.exportAll(), contains('切换到备选课 1「second」'));
      },
    );

    testWidgets(
      'all full stops just that group and sequential mode continues',
      (t) async {
        await open(t);
        await tap(t, find.text('按顺序'));
        ca.onSubmit = (id) async => id == 'A-other' ? success : full;
        await plan(t, 'main');
        await setBackups(t, 0, ['second', 'third']);
        await plan(t, 'other');
        await tap(t, find.text('启动任务'));
        await t.pumpAndSettle();
        expect(ca.submitted, ['A-main', 'A-second', 'A-third', 'A-other']);
        expect(a.succeeded, 1);
        expect(a.failed, 1);
        expect(a.running, isFalse);
        expect(find.textContaining('全部已满'), findsOneWidget);
        expect(a.logs.exportAll(), contains('全部已满'));
        // An explicit new run starts at the primary, not the last backup.
        ca.onSubmit = (id) async => success;
        await tap(t, find.text('启动任务'));
        await t.pumpAndSettle();
        expect(ca.submitted.skip(4), ['A-main']);
        expect(a.succeeded, 2);
        expect(a.failed, 0);
        expect(find.text('已全部选中'), findsOneWidget);
      },
    );

    testWidgets(
      'a shared full backup lets each group try its own last choice',
      (t) async {
        await open(t);
        final pending = Completer<SelectCourseResponse>();
        final last = Completer<SelectCourseResponse>();
        ca.onSubmit = (id) async {
          if (id == 'A-common') return pending.future;
          if (id == 'A-last') return last.future;
          return full;
        };
        await plan(t, 'first');
        await setBackups(t, 0, ['common']);
        await plan(t, 'second');
        await setBackups(t, 1, ['common', 'last']);
        await tap(t, find.text('启动任务'));
        expect(ca.submitted, ['A-first', 'A-second', 'A-common']);
        pending.complete(full);
        await t.pump();
        expect(a.failed, 1);
        expect(a.running, isTrue);
        expect(find.textContaining('全部已满'), findsOneWidget);
        expect(ca.submitted, ['A-first', 'A-second', 'A-common', 'A-last']);
        last.complete(success);
        await t.pumpAndSettle();
        expect(a.succeeded, 1);
        expect(a.failed, 1);
        expect(a.running, isFalse);
      },
    );

    testWidgets(
      'parallel shared backup is submitted once and only one group counts it',
      (t) async {
        await open(t);
        final pending = Completer<SelectCourseResponse>();
        ca.onSubmit = (id) async {
          if (id == 'A-common') return pending.future;
          return id.endsWith('last') ? success : full;
        };
        await plan(t, 'first');
        await setBackups(t, 0, ['common', 'first-last']);
        await plan(t, 'second');
        await setBackups(t, 1, ['common', 'second-last']);
        await tap(t, find.text('启动任务'));
        expect(a.running, isTrue);
        expect(ca.submitted, ['A-first', 'A-second', 'A-common']);
        expect(a.succeeded, 0);
        pending.complete(success);
        await t.pumpAndSettle();
        expect(ca.submitted, hasLength(4));
        expect(ca.submitted.last, anyOf('A-first-last', 'A-second-last'));
        expect(a.succeeded, 2);
        expect(a.failed, 0);
        expect(a.logs.exportAll(), contains('已由另一组选中'));
      },
    );

    testWidgets('retry retains an earlier shared backup and skips that group', (
      t,
    ) async {
      await open(t);
      await tap(t, find.text('按顺序'));
      ca.onSubmit = (id) async => id == 'A-shared' ? success : full;
      await plan(t, 'first');
      await setBackups(t, 0, ['shared']);
      await plan(t, 'second');
      await setBackups(t, 1, ['shared', 'last']);
      await tap(t, find.text('启动任务'));
      await t.pumpAndSettle();
      expect(ca.submitted, ['A-first', 'A-shared', 'A-second', 'A-last']);
      expect(a.succeeded, 1);
      expect(a.failed, 1);
      ca.onSubmit = (id) async => id == 'A-second' ? full : success;
      await tap(t, find.text('启动任务'));
      await t.pumpAndSettle();
      expect(ca.submitted.skip(4), ['A-second', 'A-last']);
      expect(a.succeeded, 2);
      expect(a.failed, 0);
    });

    testWidgets('same course under different keywords cannot count twice', (
      t,
    ) async {
      await open(t);
      await tap(t, find.text('按顺序'));
      ca.courseIds.addAll({'code': 'x', 'alias': 'x'});
      ca.onSubmit = (id) async => id == 'A-code' ? success : full;
      await plan(t, 'first');
      await setBackups(t, 0, ['code']);
      await plan(t, 'second');
      await setBackups(t, 1, ['alias']);
      await tap(t, find.text('启动任务'));
      await t.pumpAndSettle();
      expect(ca.submitted, ['A-first', 'A-code', 'A-second']);
      expect(a.succeeded, 1);
      expect(a.failed, 1);
      expect(find.textContaining('其他组选中'), findsOneWidget);
      expect(find.textContaining('全部已满'), findsNothing);
    });

    testWidgets('a full class does not skip remaining classes of the primary', (
      t,
    ) async {
      await open(t);
      ca.classes['main'] = const [
        Jxb(jxbId: '1', doId: 'x', jsxx: '甲', sksj: '星期四'),
        Jxb(jxbId: '2', doId: 'y', jsxx: '乙', sksj: '星期五'),
      ];
      ca.onSubmit = (id) async => id == 'x' ? full : success;
      await plan(t, 'main');
      await setBackups(t, 0, ['unused']);
      await tap(t, find.text('启动任务'));
      await t.pumpAndSettle();
      expect(ca.submitted, ['x', 'y']);
      expect(a.succeeded, 1);
      expect(ca.queries, ['main']);
    });

    testWidgets('primary filters stay on the primary when falling back', (
      t,
    ) async {
      await open(t);
      ca.classes['main'] = const [
        Jxb(jxbId: '1', doId: 'x', jsxx: '甲', sksj: '星期四'),
        Jxb(jxbId: '2', doId: 'y', jsxx: '乙', sksj: '星期五'),
      ];
      ca.onSubmit = (id) async => id == 'x' ? full : success;
      await t.enterText(find.byType(TextField).at(1), '甲');
      await plan(t, 'main');
      await setBackups(t, 0, ['backup']);
      await tap(t, find.text('启动任务'));
      await t.pumpAndSettle();
      expect(ca.submitted, ['x', 'A-backup']);
      expect(a.succeeded, 1);
    });

    testWidgets('unopened registration and a plain full course keep retrying', (
      t,
    ) async {
      await open(t);
      ca.onSubmit = (id) async {
        if (ca.submitted.where((s) => s == id).length > 1) return success;
        return id == 'A-main'
            ? const SelectCourseResponse(flag: '0', msg: '未开放选课')
            : full;
      };
      await plan(t, 'main');
      await setBackups(t, 0, ['unused']);
      await plan(t, 'plain');
      await t.tap(find.text('启动任务'));
      await t.pump();
      expect(ca.submitted, ['A-main', 'A-plain']);
      expect(a.running, isTrue);
      await t.pump(const Duration(milliseconds: 101));
      await t.pumpAndSettle();
      expect(ca.submitted, ['A-main', 'A-plain', 'A-main', 'A-plain']);
      expect(a.succeeded, 2);
    });

    testWidgets(
      'cancelling while a response is pending never starts a backup',
      (t) async {
        await open(t);
        await plan(t, 'main');
        await setBackups(t, 0, ['backup']);
        await tap(t, find.text('启动任务'));
        await tap(t, find.text('取消任务'));
        ca.outcome.complete(full);
        await t.pumpAndSettle();
        expect(a.running, isFalse);
        expect(ca.queries, ['main']);
        expect(a.failed, 0);
      },
    );

    testWidgets('shared backup bookkeeping stays local to its account', (
      t,
    ) async {
      await open(t);
      final b = book.add()..attachClient('B', cb, endpoint: site);
      for (final client in [ca, cb]) {
        client.onSubmit = (id) async => id.endsWith('main') ? full : success;
        book.select(client == ca ? a : b);
        await t.pumpAndSettle();
        await plan(t, 'main');
        await setBackups(t, 0, ['common']);
        await tap(t, find.text('启动任务'));
        await t.pumpAndSettle();
      }
      expect(ca.submitted, ['A-main', 'A-common']);
      expect(cb.submitted, ['B-main', 'B-common']);
      expect(a.succeeded, 1);
      expect(b.succeeded, 1);
    });
  });

  testWidgets('removing an earlier account leaves a running job intact', (
    t,
  ) async {
    a.attachClient('A', ca, endpoint: site);
    final b = book.add()..attachClient('B', cb, endpoint: site);
    await mount(t, book);
    await run(t, 'kept');
    expect(book.remove(a), isTrue);
    await t.pump();
    expect(b.number, 1);
    expect(b.label, 'B');
    expect(b.client, same(cb));
    expect(b.running, isTrue);
    expect(b.stopAuto, isNotNull);
    cb.outcome.complete(const SelectCourseResponse(flag: '1'));
    await t.pumpAndSettle();
    expect(b.succeeded, 1);
    expect(b.running, isFalse);
    expect(find.text('kept'), findsOneWidget);
  });

  testWidgets('removing a pending login discards its late response', (t) async {
    ca.gate = Completer<void>();
    api.client = ca;
    await mount(t, book);
    await t.enterText(find.byKey(const ValueKey('username')), 'A');
    await t.enterText(find.byKey(const ValueKey('password')), 'mock-secret');
    await tap(t, find.text('登录'));
    expect(book.remove(a), isTrue);
    await t.pump();
    ca.gate!.complete();
    await t.pumpAndSettle();
    expect(ca.isDisposed, isTrue);
    expect(book.selected.client, isNull);
    expect(book.selected.awaitingConfirmation, isFalse);
    expect(book.selected.logs.totalCount, 0);
  });

  testWidgets(
    'stop all waits for existing requests and an expired tab preserves its plan',
    (t) async {
      a.attachClient('A', ca, endpoint: site);
      final b = book.add()..attachClient('B', cb, endpoint: site);
      book.select(a);
      await mount(t, book);
      await run(t, 'one');
      book.select(b);
      await t.pump();
      await run(t, 'two');
      await tap(t, find.text('停止全部自动任务'));
      expect(a.stopping && b.stopping, isTrue);
      ca.outcome.completeError(
        const FError(error: 'expired', kind: FErrorKind.loginFailed),
      );
      cb.outcome.complete(const SelectCourseResponse(flag: '1'));
      await t.pumpAndSettle();
      expect(a.expired, isTrue);
      expect(b.isLoggedIn, isTrue);
      expect(b.succeeded, 1);
      expect(b.running, isFalse);
      book.select(a);
      await t.pumpAndSettle();
      expect(find.text('重新登录'), findsOneWidget);
      a.attachClient('A', _MockClient('A'), endpoint: site);
      await t.pumpAndSettle();
      expect(find.text('one'), findsOneWidget);
      expect(a.running, isFalse);
    },
  );

  testWidgets(
    'refresh invalidates old teaching classes but keeps the search text',
    (t) async {
      a.attachClient('A', ca, endpoint: site);
      await mount(t, book);
      await tap(t, find.text('手动抢课'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField).first, 'manual');
      await tap(t, find.byIcon(Icons.search).last);
      expect(find.text('抢课'), findsOneWidget);
      await tap(t, find.byTooltip('刷新登录状态'));
      await t.pumpAndSettle();
      expect(ca.initializations, 2);
      expect(find.text('抢课'), findsNothing);
      expect(ca.submitted, isEmpty);
      await tap(t, find.byIcon(Icons.search).last);
      expect(ca.queries, ['manual', 'manual']);
      ca.outcome.complete(const SelectCourseResponse(flag: '1'));
      await tap(t, find.text('抢课'));
      expect(ca.submittedCourses.single, same(ca.fetchedCourses.last));
    },
  );

  testWidgets('manual results remain assigned to the submitting account', (
    t,
  ) async {
    a.attachClient('A', ca, endpoint: site);
    await mount(t, book);
    await tap(t, find.text('手动抢课'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField).first, 'manual');
    await tap(t, find.byIcon(Icons.search).last);
    expect(find.textContaining('(manual)测试课程 - 2 学分'), findsOneWidget);
    await tap(t, find.text('抢课'));
    expect(ca.submittedCourses.single, same(ca.fetchedCourses.single));
    expect(ca.submitted, ['A-manual']);
    final b = book.add();
    await t.pump();
    ca.outcome.complete(const SelectCourseResponse(flag: '6', msg: '系统已受理'));
    await t.pumpAndSettle();
    expect(a.manualResult, '系统已受理');
    expect(a.manualTarget, 'manual-01');
    expect(b.manualResult, isEmpty);
    expect(b.logs.totalCount, 0);
    expect(a.manualBusy, isFalse);
    expect(t.takeException(), isNull);
  });

  group('collapsible account sidebar', () {
    final accounts = find.byKey(const ValueKey('add-account'));
    final logs = find.byType(ImprovedLogPanel);
    final workspace = find.byType(AutoGrabTab);
    final divider = find.byKey(const ValueKey('log-resize'));

    testWidgets('switching sidebars keeps the active course request alive', (
      t,
    ) async {
      a.attachClient('A', ca, endpoint: site);
      await mount(t, book);
      expect(accounts, findsOneWidget);
      expect(logs, findsNothing);
      await run(t, 'in-flight');
      expect(ca.submitted, ['A-in-flight']);
      final state = t.state(workspace);
      await tap(t, find.byTooltip('收起账号栏'));
      expect(accounts, findsNothing);
      expect(logs, findsOneWidget);
      expect(
        t.getRect(logs).left,
        greaterThanOrEqualTo(t.getRect(workspace).right),
      );
      expect(t.state(workspace), same(state));
      expect(find.text('取消任务'), findsOneWidget);
      await tap(t, find.byTooltip('展开账号栏'));
      expect(accounts, findsOneWidget);
      expect(logs, findsNothing);
      expect(t.state(workspace), same(state));
      expect(a.running, isTrue);
      ca.outcome.complete(const SelectCourseResponse(flag: '1'));
      await t.pumpAndSettle();
      expect(a.succeeded, 1);
      expect(ca.submitted, ['A-in-flight']);
      expect(find.text('in-flight'), findsOneWidget);
    });

    testWidgets('docked logs follow only the selected account in real time', (
      t,
    ) async {
      a.attachClient('A', ca, endpoint: site);
      final b = book.add()..attachClient('B', cb, endpoint: site);
      book.select(a);
      await mount(t, book);
      await tap(t, find.byTooltip('收起账号栏'));
      a.logs.info('first-account-only');
      b.logs.info('second-account-only');
      await t.pumpAndSettle();
      expect(find.textContaining('first-account-only'), findsOneWidget);
      expect(find.textContaining('second-account-only'), findsNothing);
      book.select(b);
      await t.pumpAndSettle();
      expect(t.widget<ImprovedLogPanel>(logs).store, same(b.logs));
      expect(find.textContaining('first-account-only'), findsNothing);
      expect(find.textContaining('second-account-only'), findsOneWidget);
      a.logs.info('new-inactive-message');
      b.logs.info('new-current-message');
      await t.pumpAndSettle();
      expect(find.textContaining('new-inactive-message'), findsNothing);
      expect(find.textContaining('new-current-message'), findsOneWidget);
    });

    testWidgets(
      'resizing logs and crossing the desktop breakpoint keeps the plan',
      (t) async {
        a.attachClient('A', ca, endpoint: site);
        await mount(t, book);
        await plan(t, 'retained');
        await tap(t, find.byTooltip('收起账号栏'));
        final initialWidth = t.getSize(logs).width;
        await t.drag(divider, const Offset(-200, 0));
        await t.pumpAndSettle();
        expect(t.getSize(logs).width, greaterThan(initialWidth));
        t.view.physicalSize = const Size(868, 720);
        await t.pumpAndSettle();
        expect(logs, findsOneWidget);
        for (final dx in [-800.0, 800.0]) {
          await t.drag(divider, Offset(dx, 0));
          await t.pumpAndSettle();
          expect(t.getRect(logs).right, lessThanOrEqualTo(868));
          expect(
            t.getRect(workspace).right,
            lessThanOrEqualTo(t.getRect(logs).left),
          );
          expect(find.text('retained'), findsOneWidget);
          expect(t.takeException(), isNull);
        }
        t.view.physicalSize = const Size(360, 640);
        await t.pumpAndSettle();
        expect(divider, findsNothing);
        expect(find.byTooltip('切换账号'), findsOneWidget);
        await tap(t, find.byTooltip('当前账号日志'));
        await t.pumpAndSettle();
        expect(logs, findsOneWidget);
        await tap(t, find.byTooltip('关闭日志'));
        await t.pumpAndSettle();
        expect(logs, findsNothing);
        t.view.physicalSize = const Size(1280, 800);
        await t.pumpAndSettle();
        expect(logs, findsOneWidget);
        expect(divider, findsOneWidget);
        await tap(t, find.byTooltip('展开账号栏'));
        expect(find.text('retained'), findsOneWidget);
        expect(t.takeException(), isNull);
      },
    );
  });

  testWidgets('desktop to small window and back keeps each workspace', (
    t,
  ) async {
    a.attachClient('A', ca, endpoint: site);
    await mount(t, book);
    await plan(t, 'persistent');
    t.view.physicalSize = const Size(360, 640);
    await t.pumpAndSettle();
    await tap(t, find.byTooltip('切换账号'));
    await tap(t, find.byKey(const ValueKey('add-account')));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('username')), findsOneWidget);
    t.view.physicalSize = const Size(1280, 720);
    await t.pumpAndSettle();
    await tap(t, find.byKey(const ValueKey('select-1')));
    expect(find.text('persistent'), findsOneWidget);
    expect(t.takeException(), isNull);
  });
}
