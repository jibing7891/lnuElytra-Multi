import 'dart:convert';

import 'package:flutter/services.dart';

import 'local_vault.dart';

/// Open before building the first workspace so it cannot overwrite a pending read.
class AndroidVault implements AccountVault {
  AndroidVault._(this._initial);
  static const _channel = MethodChannel('lnu_elytra/vault');
  Map<String, dynamic>? _initial;

  static Future<AndroidVault> open() async {
    try {
      final bytes = await _channel.invokeMethod<Uint8List>('read');
      if (bytes == null) return AndroidVault._(null);
      // The engine owns this read-only reply. Only wipe buffers we own.
      return AndroidVault._(
        jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>,
      );
    } catch (_) {
      throw const LocalVaultException('无法读取本机加密数据，已保留原文件。请重新打开应用。');
    }
  }

  @override
  Map<String, dynamic>? read() {
    final data = _initial;
    _initial = null;
    return data;
  }

  @override
  Future<void> write(Map<String, dynamic> data) async {
    try {
      final bytes = utf8.encode(jsonEncode(data));
      try {
        await _channel.invokeMethod<void>('write', bytes);
      } finally {
        bytes.fillRange(0, bytes.length, 0);
      }
    } catch (_) {
      throw const LocalVaultException('无法更新本机加密数据，请检查剩余空间并重新打开应用。');
    }
  }
}
