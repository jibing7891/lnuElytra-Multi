import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lnu_elytra/services/android_vault.dart';
import 'package:lnu_elytra/services/local_vault.dart';
import 'package:lnu_elytra/services/session.dart';

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const codec = StandardMethodCodec();
  const channel = 'lnu_elytra/vault';
  tearDown(() => messenger.setMockMessageHandler(channel, null));

  test(
    'Android cold start restores both accounts from a read-only platform reply',
    () async {
      Uint8List? saved;
      messenger.setMockMessageHandler(channel, (message) async {
        final call = codec.decodeMethodCall(message);
        if (call.method == 'write') {
          saved = Uint8List.fromList(call.arguments as Uint8List);
          return codec.encodeSuccessEnvelope(null);
        }
        expect(call.method, 'read');
        return codec.encodeSuccessEnvelope(saved).asUnmodifiableView();
      });
      final vault = await AndroidVault.open();
      expect(vault.read(), isNull);
      await vault.write({
        'version': 1,
        'selected': 1,
        'accounts': [
          for (final id in ['A', 'B'])
            {
              'username': id,
              'endpoint': 'https://example.invalid/',
              'session': 'mock-$id',
              'plan': {
                'tasks': [
                  {'keyword': '课程-$id'},
                ],
              },
              'armed': false,
            },
        ],
      });
      final book = AccountBook(vault: await AndroidVault.open());
      addTearDown(book.dispose);
      expect(book.storageWarning, isNull);
      expect(book.entries.first.targets.single, '课程-A');
      expect(book.selected.username, 'B');
      expect(book.selected.targets.single, '课程-B');
      expect(book.entries.every((s) => s.canRetryRestore), isTrue);
    },
  );

  test(
    'a malformed Android reply never exposes or overwrites the document',
    () async {
      final methods = <String>[];
      messenger.setMockMessageHandler(channel, (message) async {
        methods.add(codec.decodeMethodCall(message).method);
        return codec.encodeSuccessEnvelope(utf8.encode('mock-private-text'));
      });
      await expectLater(
        AndroidVault.open(),
        throwsA(
          isA<LocalVaultException>().having(
            (e) => e.message,
            'message',
            isNot(contains('mock-private-text')),
          ),
        ),
      );
      expect(methods, ['read']);
    },
  );
}
