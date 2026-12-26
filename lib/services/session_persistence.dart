part of 'session.dart';

/// Only a confirmed identity has a persistent record. The vault encrypts the
/// entire document, including session data, plans and any opted-in password.
extension AccountPersistence on AccountBook {
  void _load() {
    try {
      final data = _vault!.read();
      if (data == null) return;
      if (data['version'] != 1) throw const FormatException();
      final profiles = (data['accounts'] as List).cast<Map<String, dynamic>>();
      for (final profile in profiles) {
        final user = profile['username'] as String;
        final site = profile['endpoint'] as String;
        if (user.trim().isEmpty ||
            user != user.trim() ||
            AppSession.canonicalEndpoint(site) != site ||
            _entries.any((s) => s.username == user && s.endpoint == site)) {
          throw const FormatException();
        }
        final slot = _newSlot()
          ..username = user
          ..endpoint = site
          .._sessionData = profile['session'] as String?
          .._rememberedPassword = profile['password'] as String?
          ..savedPlan = profile['plan'] as Map<String, dynamic>;
        final tasks = (slot.savedPlan['tasks'] as List? ?? const [])
            .cast<Map>();
        slot.targets = List.unmodifiable(
          tasks.map((t) => t['keyword'] as String),
        );
        slot.succeeded = tasks.where((t) => t['status'] == 'success').length;
        slot.failed = tasks.where((t) => t['status'] == 'giveUp').length;
        if (profile['opening'] case final String value) {
          slot._savedOpening = DateTime.parse(value).toLocal();
        }
        slot._resumeSchedule =
            profile['armed'] == true &&
            slot.savedPlan['running'] != true &&
            slot.targets.length > slot.succeeded &&
            slot._sessionData != null &&
            slot._savedOpening?.isAfter(now()) == true;
        if (profile['armed'] == true && !slot._resumeSchedule) {
          slot.logs.warn('上次预约未恢复，请核对选课开始时间。');
        }
      }
      if (_entries.isNotEmpty) {
        _lastSelected = data['selected'] as int;
        _selected = _entries[_lastSelected];
      }
      _lastProfiles = profiles;
    } catch (error) {
      for (final entry in _entries) {
        entry.dispose();
      }
      _entries.clear();
      _readFailed = true;
      storageWarning = error is LocalVaultException
          ? error.message
          : '本地数据格式无法识别，已保留原文件。本次更改不会保存。';
    }
  }

  void _save() {
    final slots = _entries.where((s) => s.username != null).toList();
    final selectedIndex = slots.indexOf(_selected);
    final selected = selectedIndex < 0 ? 0 : selectedIndex;
    final profiles = [
      for (final s in slots)
        <String, dynamic>{
          'username': s.username,
          'endpoint': s.endpoint,
          if (s._sessionData != null) 'session': s._sessionData,
          if (s.remembersPassword) 'password': s._rememberedPassword,
          'plan': s.savedPlan,
          if (s.savedOpening != null)
            'opening': s.savedOpening!.toUtc().toIso8601String(),
          'armed': s.hasReservation && s._starting == null,
        },
    ];
    // Plans are replaced as a whole on edits. Skip disk writes for transient
    // state changes (spinners, manual searches, background progress).
    if (storageWarning == null &&
        selected == _lastSelected &&
        profiles.length == _lastProfiles.length &&
        profiles.indexed.every((p) => mapEquals(p.$2, _lastProfiles[p.$1]))) {
      return;
    }
    try {
      final state = {'version': 1, 'selected': selected, 'accounts': profiles};
      final previous = _pendingSave;
      final result = previous == null
          ? _vault!.write(state)
          : previous.then((_) => _vault!.write(state));
      _lastProfiles = profiles;
      _lastSelected = selected;
      if (result is Future<void>) {
        _pendingSave = _finishSave(result);
      } else {
        storageWarning = null;
      }
    } on LocalVaultException catch (error) {
      storageWarning = error.message;
    }
  }

  Future<void> _finishSave(Future<void> writing) async {
    String? warning;
    try {
      await writing;
    } on LocalVaultException catch (error) {
      warning = error.message;
    }
    // An earlier queued write may have changed the warning while we waited.
    if (storageWarning != warning) {
      storageWarning = warning;
      _storageChanged();
    }
  }

  Future<void> restoreLogins() async {
    await Future.wait([
      for (final slot in entries)
        if (slot.canRetryRestore) slot.restoreLogin(),
    ]);
  }
}

extension SessionPersistence on AppSession {
  Future<String?> captureSession(FClient client) async {
    if (!canPersist || _disposed) return null;
    try {
      return await client.saveSession();
    } catch (_) {
      // Never include a raw bridge error or a serialized session in logs.
      return null;
    }
  }

  Future<void> _refreshSessionData(FClient client, int generation) async {
    final next = await _trackRequest(() => captureSession(client));
    if (_disposed || _generation != generation || !identical(_client, client)) {
      return;
    }
    if (next != null && next != _sessionData) {
      _sessionData = next;
      _publish();
    }
  }

  void forgetPassword() {
    if (_disposed || !remembersPassword) return;
    _rememberedPassword = null;
    _publish();
  }

  void _restoreSchedule() {
    if (!_resumeSchedule || _disposed) return;
    final opening = _savedOpening;
    _resumeSchedule = false;
    if (opening == null ||
        !opening.isAfter(now()) ||
        onScheduledStart == null ||
        _storageHealthy?.call() == false ||
        !scheduleStart(opening, () => onScheduledStart?.call(opening))) {
      logs.warn('上次预约未恢复，请重新核对时间并勾选预约启动。');
      _publish();
    }
  }

  Future<void> restoreLogin() => _recover(confirmedExpiry: false);

  void _requireManualLogin(String message) {
    _sessionData = null;
    _rememberedPassword = null;
    _clearSchedule();
    recoveryMessage = message;
    logs.warn(message);
  }

  Future<void> _recover({required bool confirmedExpiry}) async {
    final user = username;
    final site = endpoint;
    final data = _sessionData;
    if (_disposed ||
        isLoggedIn ||
        restoring ||
        signingIn ||
        awaitingConfirmation ||
        user == null ||
        site == null ||
        (data == null && !confirmedExpiry)) {
      return;
    }

    restoring = true;
    recoveryMessage = null;
    _publish();
    FClient? pending;
    bool attempted = false;
    const mismatch = '登录身份与原账号不符，请手动登录原账号。';
    try {
      await waitForIdle();
      if (_disposed || isLoggedIn) return;
      if (data != null) {
        pending = await FClient.newWithBase(backend: site);
        if (_disposed) return;
        await pending.restoreSession(data: data);
        if (_disposed) return;
        try {
          final identity = (await pending.checkLogin()).trim();
          if (_disposed) return;
          if (identity != user) {
            _requireManualLogin(mismatch);
            return;
          }
        } on FError catch (error) {
          // Only the explicit login-expired response authorizes a password
          // attempt. Connection errors and unknown pages remain retryable.
          if (error.kind != FErrorKind.loginFailed) rethrow;
          pending.dispose();
          pending = null;
        }
      }
      if (_disposed) return;

      final password = _rememberedPassword;
      if (pending == null) {
        if (password == null || password.isEmpty) {
          _requireManualLogin('登录已过期，请手动登录。原课程计划已保留。');
          return;
        }
        // Consume the one attempt before sending it, even if the process is
        // closed mid-login. Restore consent only on verified success.
        _sessionData = null;
        _rememberedPassword = null;
        _publish();
        final saving = _pendingSave?.call();
        if (saving != null) await saving;
        if (_disposed || isLoggedIn) return;
        if (_storageHealthy?.call() == false) {
          _requireManualLogin('本地保存失败，已暂停自动登录。请检查存储提示。');
          return;
        }
        attempted = true;
        pending = await FClient.newWithBase(backend: site);
        if (_disposed) return;
        final identity = await pending.login(
          username: user,
          password: password,
        );
        if (_disposed) return;
        if (identity.trim() != user ||
            (await pending.checkLogin()).trim() != user) {
          if (!_disposed) _requireManualLogin(mismatch);
          return;
        }
      }
      if (_disposed) return;
      final snapshot = await captureSession(pending);
      if (_disposed) return;
      attachClient(
        user,
        pending,
        endpoint: site,
        passwordToRemember: attempted ? password : _rememberedPassword,
        sessionData: snapshot ?? (attempted ? null : data),
      );
      pending = null;
      logs.info(attempted ? '登录已过期，已自动重新登录。' : '上次登录仍有效，已恢复登录。');
    } catch (error) {
      if (_disposed) return;
      if (attempted) {
        _requireManualLogin('自动重登未成功，已停止重试。请手动登录并按需重新勾选记住密码。');
      } else if (error is FError && error.kind == FErrorKind.cookieError) {
        _requireManualLogin('无法恢复原登录信息，请手动登录。');
      } else {
        recoveryMessage = '暂时无法验证登录，已保留原登录状态。请检查网络后重试验证。';
        logs.warn(recoveryMessage!);
      }
    } finally {
      pending?.dispose();
      restoring = false;
      _publish();
    }
  }
}
