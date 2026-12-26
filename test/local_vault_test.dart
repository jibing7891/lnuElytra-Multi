import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lnu_elytra/services/local_vault.dart';

void main() {
  group('Windows encrypted state', () {
    late Directory dir;
    late File file;
    late LocalVault vault;
    const secret = 'fixture-password-with-unicode-🔒';
    const data = {
      'accounts': [
        {'name': '模拟账号', 'password': secret, 'session': 'fixture-session'},
        {
          'name': '示例',
          'tasks': ['高等数学', '备选课'],
        },
      ],
    };

    setUp(() {
      dir = Directory.systemTemp.createTempSync('lnuElytra-vault-');
      file = File('${dir.path}/模拟数据/state.bin');
      vault = LocalVault(file);
    });

    tearDown(() => dir.deleteSync(recursive: true));

    test('new instances restore encrypted Unicode data and replacements', () {
      expect(vault.read(), isNull);
      vault.write(data);
      final raw = file.readAsBytesSync();
      final text = utf8.decode(raw, allowMalformed: true);
      for (final value in ['fixture-password', 'fixture-session', '高等数学']) {
        expect(text, isNot(contains(value)));
      }
      expect(LocalVault(file).read(), data);
      vault.write({'accounts': []});
      expect(LocalVault(file).read(), {'accounts': []});
      expect(file.readAsBytesSync(), isNot(equals(raw)));
      expect(file.parent.listSync(), hasLength(1));
    });

    test('corrupt files cannot be silently overwritten', () {
      vault.write(data);
      final raw = file.readAsBytesSync();
      for (final damaged in [
        <int>[],
        raw.sublist(0, raw.length ~/ 2),
        raw..last ^= 1,
      ]) {
        file.writeAsBytesSync(damaged);
        expect(vault.read, throwsA(isA<LocalVaultException>()));
        expect(() => vault.write(data), throwsA(isA<LocalVaultException>()));
        expect(
          () => LocalVault(file).write(data),
          throwsA(isA<LocalVaultException>()),
        );
        expect(file.readAsBytesSync(), damaged);
      }
      expect(file.parent.listSync(), hasLength(1));
    });

    test('stale windows cannot replace newer snapshots', () {
      final other = LocalVault(file);
      expect(other.read(), isNull);
      vault.write(data);
      expect(() => other.write({}), throwsA(isA<LocalVaultException>()));
      expect(other.read(), data);
      other.write({'selected': 2});
      expect(() => vault.write(data), throwsA(isA<LocalVaultException>()));
      expect(vault.read(), {'selected': 2});
      expect(file.parent.listSync(), hasLength(1));
    });

    test('an active writer blocks simultaneous replacement and deletion', () {
      vault.write(data);
      final lock = File('${file.path}.lock').openSync(mode: FileMode.write);
      try {
        expect(() => vault.write({}), throwsA(isA<LocalVaultException>()));
        expect(vault.clear, throwsA(isA<LocalVaultException>()));
        expect(LocalVault(file).read(), data);
      } finally {
        lock.closeSync();
      }
      vault.write({});
      expect(LocalVault(file).read(), isEmpty);
      expect(file.parent.listSync(), hasLength(1));
    });

    test('a failed encode does not expose data or replace existing state', () {
      vault.write(data);
      expect(
        () => vault.write({secret: Object()}),
        throwsA(
          isA<LocalVaultException>().having(
            (error) => error.toString(),
            'message',
            isNot(contains(secret)),
          ),
        ),
      );
      expect(LocalVault(file).read(), data);
    });

    test('explicit clear also works on unreadable files', () {
      vault.clear();
      vault.write(data);
      file.writeAsBytesSync([1, 2, 3]);
      expect(vault.read, throwsA(isA<LocalVaultException>()));
      vault.clear();
      expect(file.existsSync(), isFalse);
      expect(LocalVault(file).read(), isNull);
      vault.write(data);
      expect(LocalVault(file).read(), data);
    });
  }, skip: !Platform.isWindows);
}
