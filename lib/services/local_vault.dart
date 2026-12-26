import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:win32/win32.dart' as win;

class LocalVaultException implements Exception {
  const LocalVaultException(this.message);
  final String message;

  @override
  String toString() => message;
}

abstract interface class AccountVault {
  Map<String, dynamic>? read();
  FutureOr<void> write(Map<String, dynamic> data);
}

/// Stores the complete account and task snapshot under the current Windows
/// user's DPAPI key. There is no plaintext fallback, even for temporary files.
class LocalVault implements AccountVault {
  LocalVault(this._file);

  factory LocalVault.windows() {
    final root = Platform.environment['LOCALAPPDATA'];
    if (!Platform.isWindows || root == null || root.isEmpty) {
      throw const LocalVaultException('当前环境无法使用 Windows 本地加密存储。');
    }
    return LocalVault(File('$root\\lnuElytra-Multi\\state.bin'));
  }

  final File _file;
  bool _loaded = false;
  Uint8List? _snapshot;

  Uint8List? _readBytes() {
    try {
      return _file.readAsBytesSync();
    } on PathNotFoundException {
      return null;
    }
  }

  @override
  Map<String, dynamic>? read() {
    _loaded = false;
    try {
      final bytes = _readBytes();
      Map<String, dynamic>? data;
      if (bytes != null) {
        final plain = _dpapi(bytes, encrypt: false);
        try {
          data = jsonDecode(utf8.decode(plain)) as Map<String, dynamic>;
        } finally {
          plain.fillRange(0, plain.length, 0);
        }
      }
      _snapshot = bytes;
      _loaded = true;
      return data;
    } catch (_) {
      // Decoding exceptions can contain parts of the decrypted document.
      throw const LocalVaultException('无法读取本地加密数据，已保留原文件。请使用原 Windows 用户重试。');
    }
  }

  @override
  void write(Map<String, dynamic> data) {
    if (!_loaded) read();
    try {
      final plain = utf8.encode(jsonEncode(data));
      final Uint8List bytes;
      try {
        bytes = _dpapi(plain, encrypt: true);
      } finally {
        plain.fillRange(0, plain.length, 0);
      }
      _file.parent.createSync(recursive: true);
      final nonce = Random.secure().nextInt(1 << 32);
      final temp = File('${_file.path}.$nonce.tmp');
      temp.createSync(exclusive: true);
      try {
        temp.writeAsBytesSync(bytes, flush: true);
        _withWriteLock((arena) {
          if (!listEquals(_snapshot, _readBytes())) {
            throw const LocalVaultException('本地数据已被其他窗口修改，请关闭并重新打开客户端。');
          }
          // A same-volume Windows rename replaces the old snapshot atomically.
          final moved = win.MoveFileEx(
            win.PCWSTR(temp.path.toNativeUtf16(allocator: arena)),
            win.PCWSTR(_file.path.toNativeUtf16(allocator: arena)),
            win.MOVEFILE_REPLACE_EXISTING | win.MOVEFILE_WRITE_THROUGH,
          );
          if (!moved.value) throw const LocalVaultException('无法替换本地加密文件。');
          _snapshot = bytes;
        });
      } finally {
        if (temp.existsSync()) temp.deleteSync();
      }
    } on LocalVaultException {
      rethrow;
    } catch (_) {
      throw const LocalVaultException('无法保存本地加密数据，请检查磁盘空间和写入权限。');
    }
  }

  // Serialize the comparison and replacement across processes. Windows
  // releases the handle and removes the lock even when the client crashes.
  void _withWriteLock(void Function(Arena) action) {
    using((arena) {
      final path = '${_file.path}.lock'.toNativeUtf16(allocator: arena);
      final lock = win.CreateFile(
        win.PCWSTR(path),
        win.GENERIC_WRITE,
        win.FILE_SHARE_NONE,
        null,
        win.OPEN_ALWAYS,
        win.FILE_ATTRIBUTE_TEMPORARY | win.FILE_FLAG_DELETE_ON_CLOSE,
        null,
      ).value;
      if (lock == win.INVALID_HANDLE_VALUE) {
        throw const LocalVaultException('本地加密文件正被占用或不可写，请稍后重试。');
      }
      try {
        action(arena);
      } finally {
        win.CloseHandle(lock);
      }
    });
  }

  void clear() {
    try {
      if (_file.parent.existsSync()) _withWriteLock((_) => _file.deleteSync());
    } on PathNotFoundException {
      // Already clear.
    } on LocalVaultException {
      rethrow;
    } catch (_) {
      throw const LocalVaultException('无法删除本地加密数据，请检查文件权限。');
    }
    _snapshot = null;
    _loaded = true;
  }
}

Uint8List _dpapi(Uint8List bytes, {required bool encrypt}) {
  if (!Platform.isWindows || bytes.isEmpty) {
    throw const LocalVaultException('无法使用 Windows 加密存储。');
  }
  // CRYPTPROTECT_UI_FORBIDDEN, no CRYPTPROTECT_LOCAL_MACHINE.
  const flags = 0x1;
  return using((arena) {
    final input = arena<win.CRYPT_INTEGER_BLOB>();
    final output = arena<win.CRYPT_INTEGER_BLOB>();
    final buffer = arena<Uint8>(bytes.length);
    input.ref
      ..cbData = bytes.length
      ..pbData = buffer;
    final src = buffer.asTypedList(bytes.length)..setAll(0, bytes);
    try {
      final result = encrypt
          ? win.CryptProtectData(input, null, null, null, flags, output)
          : win.CryptUnprotectData(input, null, null, null, flags, output);
      if (!result.value) throw const LocalVaultException('Windows 加解密失败。');
      final ptr = output.ref.pbData;
      final view = ptr.asTypedList(output.ref.cbData);
      try {
        return Uint8List.fromList(view);
      } finally {
        view.fillRange(0, view.length, 0);
        win.LocalFree(win.HLOCAL(ptr));
      }
    } finally {
      src.fillRange(0, src.length, 0);
    }
  });
}
