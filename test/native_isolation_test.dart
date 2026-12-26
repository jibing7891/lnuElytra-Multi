import 'dart:convert';
import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:lnu_elytra/services/local_vault.dart';
import 'package:lnu_elytra/services/session.dart';
import 'package:lnu_elytra/src/rust/frb_generated.dart';
import 'package:lnu_elytra/src/rust/third_party/lnu_elytra/flutter.dart';

void main() {
  final library = Platform.environment['LNU_TEST_NATIVE_LIBRARY'];
  if (library != null) {
    setUpAll(
      () => RustLib.init(externalLibrary: ExternalLibrary.open(library)),
    );
    tearDownAll(RustLib.dispose);
  }
  final skipNative = library == null
      ? 'Set LNU_TEST_NATIVE_LIBRARY to the release DLL'
      : false;
  test(
    'the release DLL restores isolated sessions and submits complete JK courses on loopback',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final book = AccountBook();
      try {
        final seen = <String>[];
        final scoped = <String>[];
        final submissions = <String, Map<String, String>>{};
        server.listen((request) async {
          final user = request.cookies
              .where((c) => c.name == 'MOCK_USER')
              .firstOrNull
              ?.value;
          final response = request.response;
          if (user == null &&
              request.uri.path.endsWith('/xtgl/login_slogin.html')) {
            response.headers.contentType = ContentType.html;
            switch (request.uri.pathSegments.first) {
              case 'outage':
                // A server error remains inconclusive even when it contains a form.
                response.statusCode = HttpStatus.serviceUnavailable;
                response.write('<input id="csrftoken" value="test">');
              case 'wrong-page':
                response.write('<h1>Maintenance</h1>');
              case 'expired':
                response.write('<input id="csrftoken" value="test">');
              default:
                response.statusCode = HttpStatus.unauthorized;
            }
            await response.close();
            return;
          }
          if (user == null || (user != 'A' && user != 'B')) {
            response.statusCode = HttpStatus.unauthorized;
            await response.close();
            return;
          }
          final body = await utf8.decoder.bind(request).join();
          if (request.cookies.any((c) => c.name == 'COURSE_ONLY')) {
            scoped.add(request.uri.path);
          }
          response.headers.contentType = ContentType.html;
          switch ((request.method, request.uri.path)) {
            case ('GET', '/xtgl/login_slogin.html'):
              seen.add(user);
              response.write(
                '<input type="hidden" id="sessionUserKey" value="$user">',
              );
            case ('GET', '/xsxk/zzxkyzb_cxZzxkYzbIndex.html'):
              response.write(
                '<input type="hidden" name="firstXkkzId" value="round-$user">'
                '<input type="hidden" name="firstKklxdm" value="10">'
                '<input type="hidden" name="firstZyhId" value="major-$user">',
              );
            case ('POST', '/xsxk/zzxkyzb_cxZzxkYzbDisplay.html'):
              response.write(
                '<input type="hidden" name="rwlx" value="type-$user">',
              );
            case ('POST', '/xsxk/zzxkyzb_cxZzxkYzbPartDisplay.html'):
              final query = Uri.splitQueryString(body)['filter_list[0]'];
              response.headers.contentType = ContentType.json;
              response.write(
                jsonEncode({
                  'tmpList': [
                    {
                      'kch_id': 'course-$user',
                      'kch': query,
                      'kcmc': '测试课程',
                      'xf': '2',
                      'cxbj': user == 'A' ? '1' : '0',
                      'xxkbj': user == 'A' ? '0' : '1',
                      'fxbj': '0',
                    },
                  ],
                }),
              );
            case ('POST', '/xsxk/zzxkyzbjk_cxJxbWithKchZzxkYzb.html'):
              response.headers.contentType = ContentType.json;
              response.write(
                jsonEncode([
                  {
                    'jxb_id': 'class-$user',
                    'do_jxb_id': 'do-$user',
                    'jsxx': 'Mock Teacher',
                    'sksj': '星期四',
                  },
                ]),
              );
            case ('POST', '/xsxk/zzxkyzbjk_xkBcZyZzxkYzb.html'):
              submissions[user] = Uri.splitQueryString(body);
              response.headers.contentType = ContentType.json;
              response.write('{"flag":"1","msg":null}');
            default:
              response.statusCode = HttpStatus.notFound;
          }
          await response.close();
        });
        final endpoint = 'http://127.0.0.1:${server.port}/';
        for (final entry in {
          'outage': FErrorKind.reqwest,
          'wrong-page': FErrorKind.missing,
          'expired': FErrorKind.loginFailed,
        }.entries) {
          final probe = await FClient.newWithBase(
            backend: '$endpoint${entry.key}/',
          );
          try {
            await expectLater(
              probe.checkLogin(),
              throwsA(isA<FError>().having((e) => e.kind, 'kind', entry.value)),
            );
          } finally {
            probe.dispose();
          }
        }
        final invalidSession = throwsA(
          isA<FError>().having((e) => e.kind, 'kind', FErrorKind.cookieError),
        );
        final a = book.selected;
        final b = book.add();
        for (final slot in [a, b]) {
          final original = await FClient.newWithBase(backend: endpoint);
          final id = slot == a ? 'A' : 'B';
          late final String saved;
          try {
            expect(await original.saveSession(), isNull);
            await original.insertCookies(cookies: 'MOCK_USER=$id;');
            await original.insertCookie(
              cookie:
                  'COURSE_ONLY=1; Path=/xsxk; Max-Age=600; HttpOnly; Secure',
            );
            saved = (await original.saveSession())!;
            await expectLater(
              original.restoreSession(data: saved),
              invalidSession,
            );
          } finally {
            original.dispose();
          }
          final wrongSite = await FClient.newWithBase(
            backend: '${endpoint}other/',
          );
          try {
            await expectLater(
              wrongSite.restoreSession(data: saved),
              invalidSession,
            );
            expect(await wrongSite.saveSession(), isNull);
          } finally {
            wrongSite.dispose();
          }
          final client = await FClient.newWithBase(backend: endpoint);
          await expectLater(client.restoreSession(data: '{'), invalidSession);
          await client.restoreSession(data: saved);
          final recovered = (await client.saveSession())!;
          expect(recovered.contains('HttpOnly'), isTrue);
          expect(recovered.contains('Secure'), isTrue);
          slot.attachClient(id, client, endpoint: endpoint);
        }
        expect(await Future.wait([a.verifyLogin(), b.verifyLogin()]), [
          'A',
          'B',
        ]);
        await Future.wait(
          [a, b].map((slot) async {
            final id = slot == a ? 'A' : 'B';
            final course = await slot.fetchCourse('test-$id');
            expect(slot.inited, isTrue);
            expect(course.kcmc, '(test-$id)测试课程 - 2 学分');
            expect(course.cxbj, id == 'A' ? '1' : '0');
            expect(course.xxkbj, id == 'A' ? '0' : '1');
            final result = await slot.selectCourseJk(
              course: course,
              courseDoId: course.jxb.single.doId,
            );
            expect(result.flag, '1');
            final form = submissions[id]!;
            expect(form['xkkz_id'], 'round-$id');
            expect(form['zyh_id'], 'major-$id');
            expect(form['rwlx'], 'type-$id');
            expect(form['kch_id'], 'course-$id');
            expect(form['jxb_ids'], 'do-$id');
            expect(form['kcmc'], course.kcmc);
            expect(form['cxbj'], course.cxbj);
            expect(form['xxkbj'], course.xxkbj);
          }),
        );
        expect(book.remove(a), isTrue);
        expect(await b.verifyLogin(), 'B');
        expect(seen, unorderedEquals(['A', 'B', 'B']));
        expect(scoped, isNotEmpty);
        expect(scoped, everyElement(startsWith('/xsxk/')));

        final temporary = await FClient.newWithBase(backend: endpoint);
        try {
          await temporary.insertCookie(cookie: 'SHORT=1; Max-Age=1');
          final data = (await temporary.saveSession())!;
          await temporary.clearCookie();
          await Future<void>.delayed(const Duration(milliseconds: 1100));
          await temporary.restoreSession(data: data);
          expect(await temporary.saveSession(), isNull);
        } finally {
          temporary.dispose();
        }
      } finally {
        book.dispose();
        await server.close(force: true);
      }
    },
    skip: skipNative,
  );

  test(
    'Windows vault and release DLL reuse valid sessions and try one opted-in login per expiry',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final site = 'http://127.0.0.1:${server.port}/';
      final dir = Directory.systemTemp.createTempSync('lnuElytra-native-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = File('${dir.path}/state.bin');
      final attempts = <String>[];
      const form =
          '<input id="csrftoken" value="test">'
          '<input type="hidden" name="mmsfjm" value="0">';
      String signedIn(String user) =>
          '<input id="sessionUserKey" value="$user">';
      server.listen((request) async {
        final response = request.response;
        response.headers.contentType = ContentType.html;
        if (request.uri.path != '/xtgl/login_slogin.html') {
          response.statusCode = HttpStatus.notFound;
        } else if (request.method == 'POST') {
          final body = Uri.splitQueryString(
            await utf8.decoder.bind(request).join(),
          );
          final user = body['yhm']!;
          attempts.add(user);
          if (user == 'renew' && body['mm'] == 'mock-only') {
            response.cookies.add(Cookie('MOCK_USER', 'renewed')..path = '/');
            response.write(signedIn('renew'));
          } else {
            response.write(form);
          }
        } else {
          final user = request.cookies
              .where((c) => c.name == 'MOCK_USER')
              .firstOrNull
              ?.value;
          switch (user) {
            case 'valid':
              response.write(signedIn('valid'));
            case 'renewed':
              response.write(signedIn('renew'));
            case 'mismatch':
              response.write(signedIn('other'));
            case 'outage':
              response.statusCode = HttpStatus.serviceUnavailable;
              response.write(form);
            default:
              response.write(form);
          }
        }
        await response.close();
      });

      AccountBook open() => AccountBook(vault: LocalVault(file));
      final initial = open();
      try {
        for (final id in [
          'valid',
          'renew',
          'reject',
          'manual',
          'outage',
          'mismatch',
        ]) {
          final slot = id == 'valid' ? initial.selected : initial.add();
          final client = await FClient.newWithBase(backend: site);
          await client.insertCookie(cookie: 'MOCK_USER=$id');
          slot.attachClient(
            id,
            client,
            endpoint: site,
            passwordToRemember: id == 'manual' ? null : 'mock-only',
            sessionData: await slot.captureSession(client),
          );
        }
        expect(initial.storageWarning, isNull);
      } finally {
        initial.dispose();
      }
      // A second restart must reuse the newly issued session and must not
      // automatically retry the earlier failed login.
      for (var restart = 0; restart < 2; restart++) {
        final book = open();
        try {
          await book.restoreLogins();
          expect(book.storageWarning, isNull);
          final accounts = {
            for (final slot in book.entries) slot.username!: slot,
          };
          expect(accounts['valid']!.isLoggedIn, isTrue);
          expect(accounts['renew']!.isLoggedIn, isTrue);
          expect(accounts['renew']!.remembersPassword, isTrue);
          expect(accounts['outage']!.canRetryRestore, isTrue);
          expect(accounts['outage']!.remembersPassword, isTrue);
          for (final id in ['reject', 'manual', 'mismatch']) {
            expect(accounts[id]!.isLoggedIn, isFalse);
            expect(accounts[id]!.remembersPassword, isFalse);
            expect(accounts[id]!.canRetryRestore, isFalse);
          }
          expect(attempts, unorderedEquals(['renew', 'reject']));
        } finally {
          book.dispose();
        }
      }
    },
    skip: Platform.isWindows ? skipNative : 'DPAPI requires Windows',
  );
}
