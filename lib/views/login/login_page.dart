import 'dart:io';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../models/endpoint.dart';
import '../../services/session.dart';
import '../../services/toaster.dart';
import '../../src/rust/third_party/lnu_elytra/flutter.dart';

/// Login page with an endpoint selector.
///
/// Collects credentials, builds a new client for the selected endpoint and
/// logs in, then attaches it to this account slot upon confirmation.
/// Only a confirmed login may be saved, with the password opt-in per account.
class LoginPage extends StatefulWidget {
  const LoginPage({super.key, required this.session, required this.isActive});

  final AppSession session;
  final bool isActive;

  @override
  State<LoginPage> createState() => _LoginPageState();
}

enum _LoginMode { password, cookie }

typedef _PendingLogin = ({
  FClient client,
  String account,
  String endpoint,
  String? sessionData,
  String? passwordToRemember,
});

class _LoginPageState extends State<LoginPage> {
  _LoginMode _mode = _LoginMode.password;

  final _userCtrl = TextEditingController();
  final _passCtrl = TextEditingController();
  final _cookieCtrl = TextEditingController();

  bool _passwordVisible = !Platform.isAndroid;
  bool _rememberPassword = false;
  bool _busy = false;
  String? _error;
  _PendingLogin? _pending;

  late Endpoint _selectedEndpoint;

  @override
  void initState() {
    super.initState();
    _restoreIdentity();
  }

  void _restoreIdentity() {
    final endpoint = widget.session.endpoint;
    _userCtrl.text = widget.session.username ?? '';
    _selectedEndpoint = endpoint == null || endpoint.isEmpty
        ? kPresetEndpoints.first
        : Endpoint('教务系统', endpoint);
  }

  bool _owns(AppSession session) =>
      mounted && identical(widget.session, session) && !session.isDisposed;

  void _clearSecrets() {
    _passCtrl.clear();
    _cookieCtrl.clear();
  }

  @override
  void didUpdateWidget(LoginPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.session, widget.session)) {
      _pending?.client.dispose();
      _pending = null;
      _passwordVisible = !Platform.isAndroid;
      _rememberPassword = false;
      _busy = false;
      _error = null;
      _clearSecrets();
      _restoreIdentity();
    }
  }

  @override
  void dispose() {
    _pending?.client.dispose();
    _userCtrl.dispose();
    _passCtrl.dispose();
    _cookieCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final session = widget.session;
    if (!widget.isActive ||
        _busy ||
        _pending != null ||
        session.restoring ||
        session.isDisposed ||
        session.isLoggedIn) {
      return;
    }
    final isPassword = _mode == _LoginMode.password;
    final username = _userCtrl.text.trim();
    final secret = isPassword ? _passCtrl.text : _cookieCtrl.text.trim();
    final String endpoint;
    try {
      endpoint = AppSession.canonicalEndpoint(_selectedEndpoint.url);
    } on StateError catch (e) {
      setState(() => _error = e.message);
      return;
    }
    if (session.endpoint != null && session.endpoint != endpoint) {
      setState(() => _error = '请使用原教务地址重新登录。要切换地址，请添加账号。');
      return;
    }
    if (isPassword && username.isEmpty) {
      setState(() => _error = '请输入账号');
      return;
    }
    if (isPassword &&
        session.username != null &&
        username != session.username) {
      setState(() => _error = '请使用原账号登录。要切换身份，请添加账号。');
      return;
    }
    if (secret.isEmpty) {
      setState(() => _error = isPassword ? '请输入密码' : '请输入 Cookie');
      return;
    }

    FocusScope.of(context).unfocus();
    _clearSecrets();
    setState(() {
      _busy = true;
      _error = null;
    });
    session.setSigningIn(true);
    FClient? client;
    try {
      client = await FClient.newWithBase(backend: endpoint);
      if (!_owns(session)) return;
      String? loginAccount;
      if (isPassword) {
        loginAccount = (await client.login(
          username: username,
          password: secret,
        )).trim();
      } else {
        await client.insertCookies(cookies: secret);
      }
      if (!_owns(session)) return;
      final account = (await client.checkLogin()).trim();
      if (!_owns(session)) return;
      if (account.isEmpty ||
          (session.username != null && session.username != account) ||
          (isPassword && username != account) ||
          (loginAccount != null && loginAccount != account)) {
        setState(() => _error = '教务系统返回的账号与登录信息不符，请核对后重试');
        return;
      }
      final sessionData = await session.captureSession(client);
      await session.waitForIdle();
      if (!_owns(session) || session.isLoggedIn) return;
      // Keep confirmation inside this page, even if a different account is
      // now visible. Never open a modal over the newly selected account.
      _pending = (
        client: client,
        account: account,
        endpoint: endpoint,
        sessionData: sessionData,
        passwordToRemember:
            isPassword && session.canPersist && _rememberPassword
            ? secret
            : null,
      );
      client = null;
      session.setAwaitingConfirmation(true);
    } on FError catch (e) {
      if (_owns(session)) setState(() => _error = _describe(e));
    } catch (_) {
      if (_owns(session)) setState(() => _error = '登录失败，请检查登录信息后重试');
    } finally {
      client?.dispose();
      if (!session.isDisposed) session.setSigningIn(false);
      if (_owns(session)) setState(() => _busy = false);
    }
  }

  void _finishLogin(bool confirm) {
    final session = widget.session;
    final pending = _pending;
    if (!widget.isActive || !_owns(session) || pending == null) return;
    _pending = null;
    _rememberPassword = false;
    session.setAwaitingConfirmation(false);
    if (!confirm) {
      pending.client.dispose();
      setState(() => _error = null);
      return;
    }
    try {
      session.attachClient(
        pending.account,
        pending.client,
        endpoint: pending.endpoint,
        sessionData: pending.sessionData,
        passwordToRemember: pending.passwordToRemember,
      );
    } on StateError catch (e) {
      pending.client.dispose();
      setState(() => _error = e.message);
    }
  }

  Widget _confirmation(_PendingLogin pending) {
    final theme = Theme.of(context);
    return Card.outlined(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('确认登录账号', style: theme.textTheme.titleMedium),
            const SizedBox(height: 12),
            Text(pending.account, style: theme.textTheme.headlineSmall),
            const SizedBox(height: 4),
            Text(
              _endpointLabel(pending.endpoint),
              style: theme.textTheme.bodySmall,
            ),
            if (pending.passwordToRemember != null) ...[
              const SizedBox(height: 8),
              const Text('确认后将在本机加密保存密码，登录过期后自动重登一次。'),
            ],
            const SizedBox(height: 20),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              children: [
                TextButton(
                  onPressed: () => _finishLogin(false),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: () => _finishLogin(true),
                  child: const Text('确认'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  String _describe(FError e) {
    // Raw bridge errors can contain the submitted endpoint or cookie text.
    return switch (e.kind) {
      FErrorKind.loginFailed => '登录失败，请核对账号和密码，或重新获取 Cookie',
      FErrorKind.cookieError => 'Cookie 格式有误，请检查后重试',
      FErrorKind.reqwest => '连接失败，请检查网络和教务系统地址',
      FErrorKind.urlParseError => '教务系统地址无效，请重新选择',
      _ => '无法验证账号，请检查教务系统地址和登录方式',
    };
  }

  void _changeEndpoint(Endpoint endpoint) {
    if (!widget.isActive || _busy || _selectedEndpoint.url == endpoint.url) {
      return;
    }
    _clearSecrets();
    setState(() {
      _selectedEndpoint = endpoint;
      _rememberPassword = false;
      _error = null;
    });
  }

  Future<void> _launch(String url) async {
    try {
      if (!await launchUrl(Uri.parse(url))) {
        toaster.error('无法打开链接');
      }
    } catch (_) {
      toaster.error('无法打开链接');
    }
  }

  @override
  Widget build(BuildContext context) {
    final pending = _pending;
    return ExcludeFocus(
      excluding: !widget.isActive,
      child: Center(
        child: SingleChildScrollView(
          primary: false,
          padding: EdgeInsets.symmetric(
            horizontal: MediaQuery.sizeOf(context).width < 360 ? 16 : 24,
            vertical: 16,
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: pending == null ? _form(context) : _confirmation(pending),
          ),
        ),
      ),
    );
  }

  Widget _form(BuildContext context) {
    final phone = MediaQuery.sizeOf(context).width < 520;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (phone) ...[
          const Row(
            children: [
              Icon(Icons.near_me_rounded, color: Color(0xff1561bc), size: 21),
              SizedBox(width: 6),
              Text(
                'lnuElytra · 多账号版',
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  color: Color(0xff1561bc),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
        ],
        Text(
          widget.session.expired ? '重新登录' : '登录教务系统',
          style: const TextStyle(
            fontSize: 23,
            fontWeight: FontWeight.w700,
            color: Color(0xff172e49),
          ),
        ),
        const SizedBox(height: 6),
        Text(
          widget.session.recoveryMessage ??
              (widget.session.expired
                  ? '请确认原账号。登录后可查看原有课程，任务需手动重启。'
                  : phone
                  ? '核对教务地址后登录。点左上角可添加或切换账号。'
                  : '请核对学校地址。登录后可在账号列表中继续添加其他账号。'),
          style: const TextStyle(fontSize: 13, color: Color(0xff586e86)),
        ),
        if (widget.session.canRetryRestore)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: _busy || !widget.isActive
                  ? null
                  : () => widget.session.restoreLogin(),
              icon: const Icon(Icons.refresh, size: 18),
              label: const Text('重试验证'),
            ),
          ),
        const SizedBox(height: 16),
        // Endpoint selector
        Align(
          alignment: Alignment.centerLeft,
          child: _EndpointSelector(
            selectedEndpoint: _selectedEndpoint,
            onChanged: _changeEndpoint,
            busy: _busy || widget.session.endpoint != null,
          ),
        ),
        if (!_selectedEndpoint.isSecure)
          Text(
            '当前连接未加密，学校支持时请使用 HTTPS。',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        const SizedBox(height: 12),

        // Login mode selector
        SegmentedButton<_LoginMode>(
          showSelectedIcon: !phone,
          style: phone
              ? SegmentedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                )
              : null,
          segments: const [
            ButtonSegment(
              value: _LoginMode.password,
              label: Text('账密登录'),
              icon: Icon(Icons.password),
            ),
            ButtonSegment(
              value: _LoginMode.cookie,
              label: Text('Cookie 登录'),
              icon: Icon(Icons.cookie),
            ),
          ],
          selected: {_mode},
          onSelectionChanged: _busy
              ? null
              : (s) {
                  if (_mode == s.first) return;
                  _clearSecrets();
                  setState(() {
                    _mode = s.first;
                    _rememberPassword = false;
                    _error = null;
                  });
                },
        ),
        const SizedBox(height: 16),

        // Input fields
        if (_mode == _LoginMode.password) ...[
          TextField(
            key: const ValueKey('username'),
            controller: _userCtrl,
            enabled: !_busy,
            readOnly: widget.session.username != null,
            onChanged: (_) {
              if (_rememberPassword) setState(() => _rememberPassword = false);
            },
            maxLines: 1,
            decoration: const InputDecoration(
              labelText: '学号 / 账号',
              border: OutlineInputBorder(),
            ),
            textInputAction: TextInputAction.next,
          ),
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey('password'),
            controller: _passCtrl,
            enabled: !_busy,
            maxLines: 1,
            obscureText: !_passwordVisible,
            keyboardType: TextInputType.visiblePassword,
            autocorrect: false,
            enableSuggestions: false,
            enableIMEPersonalizedLearning: false,
            smartDashesType: SmartDashesType.disabled,
            smartQuotesType: SmartQuotesType.disabled,
            decoration: InputDecoration(
              labelText: '密码',
              border: const OutlineInputBorder(),
              suffixIcon: IconButton(
                tooltip: _passwordVisible ? '隐藏密码' : '显示密码',
                icon: Icon(
                  _passwordVisible
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                ),
                onPressed: _busy
                    ? null
                    : () =>
                          setState(() => _passwordVisible = !_passwordVisible),
              ),
            ),
            onSubmitted: (_) {
              if (!_busy) _submit();
            },
          ),
          CheckboxListTile(
            key: const ValueKey('remember-password'),
            dense: true,
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: _rememberPassword,
            onChanged: _busy || !widget.session.canPersist
                ? null
                : (value) => setState(() => _rememberPassword = value ?? false),
            title: const Text('记住密码'),
            subtitle: Text(
              widget.session.canPersist
                  ? '仅在本机加密保存，登录过期后自动重登一次'
                  : '本机加密存储不可用，无法记住密码',
            ),
          ),
        ] else ...[
          TextField(
            key: const ValueKey('cookie'),
            controller: _cookieCtrl,
            enabled: !_busy,
            maxLines: 1,
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            decoration: const InputDecoration(
              labelText: 'Cookie',
              hintText: 'JSESSIONID=...; X-LB=...',
              border: OutlineInputBorder(),
            ),
            onSubmitted: (_) {
              if (!_busy) _submit();
            },
          ),
        ],
        const SizedBox(height: 12),

        // Error message
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),

        // Login button
        FilledButton(
          onPressed: _busy ? null : _submit,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: _busy
                ? const SizedBox(
                    height: 20,
                    width: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Text('登录'),
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 8,
          children: [
            TextButton.icon(
              onPressed: _busy
                  ? null
                  : () => _launch('https://lnu-elytra.mcitem.net/'),
              icon: const Icon(Icons.help_outline, size: 18),
              label: const Text('帮助'),
            ),
            TextButton.icon(
              onPressed: _busy
                  ? null
                  : () => _launch('https://github.com/mcitem/lnuElytra'),
              icon: const Icon(Icons.code, size: 18),
              label: const Text('GitHub'),
            ),
          ],
        ),
      ],
    );
  }
}

// A pasted login URL can include query parameters meant only for the browser.
String _endpointLabel(String url) => url.split(RegExp('[?#]')).first;

/// Endpoint selector: tapping opens a preset list with a custom entry, showing the actual URL.
class _EndpointSelector extends StatelessWidget {
  const _EndpointSelector({
    required this.selectedEndpoint,
    required this.onChanged,
    required this.busy,
  });

  final Endpoint selectedEndpoint;
  final ValueChanged<Endpoint> onChanged;
  final bool busy;

  static const _custom = Endpoint('自定义', '');

  Future<void> _pick(BuildContext context) async {
    final selected = await showMenu<Endpoint>(
      context: context,
      position: _menuPosition(context),
      items: [
        for (final ep in kPresetEndpoints)
          PopupMenuItem<Endpoint>(
            value: ep,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: _PresetRow(
              label: ep.label,
              url: ep.url,
              selected: ep.url == selectedEndpoint.url,
            ),
          ),
        const PopupMenuDivider(),
        const PopupMenuItem<Endpoint>(
          value: _custom,
          padding: EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          child: Row(
            children: [
              Icon(Icons.edit_outlined, size: 18),
              SizedBox(width: 12),
              Text('自定义…'),
            ],
          ),
        ),
      ],
    );

    if (!context.mounted || selected == null) return;

    if (selected != _custom) {
      onChanged(selected);
    } else {
      final custom = await _showCustomDialog(context);
      if (context.mounted && custom != null) onChanged(custom);
    }
  }

  RelativeRect _menuPosition(BuildContext context) {
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final box = context.findRenderObject() as RenderBox;
    final topLeft = box.localToGlobal(Offset.zero, ancestor: overlay);
    return RelativeRect.fromLTRB(
      topLeft.dx,
      topLeft.dy + box.size.height,
      overlay.size.width - topLeft.dx - box.size.width,
      0,
    );
  }

  Future<Endpoint?> _showCustomDialog(BuildContext context) async {
    final url = await showDialog<String>(
      context: context,
      builder: (ctx) => _CustomEndpointDialog(initialUrl: selectedEndpoint.url),
    );

    if (url == null || url.isEmpty) return null;
    return Endpoint('自定义', _endpointLabel(url));
  }

  static String? _validateEndpoint(String? value) {
    final text = value?.trim() ?? '';
    if (text.isEmpty) return '请输入服务器地址';

    final uri = Uri.tryParse(text);
    final scheme = uri?.scheme.toLowerCase();
    if (uri == null ||
        uri.host.isEmpty ||
        (scheme != 'http' && scheme != 'https')) {
      return '请输入完整的 HTTP 或 HTTPS 地址';
    }
    if (uri.userInfo.isNotEmpty) return '请勿在地址中包含账号或密码';
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return TextButton.icon(
      onPressed: busy ? null : () => _pick(context),
      icon: const Icon(Icons.dns_outlined, size: 16),
      label: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              '正在访问：${_endpointLabel(selectedEndpoint.url)}',
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall,
            ),
          ),
          const Icon(Icons.arrow_drop_down, size: 18),
        ],
      ),
    );
  }
}

class _CustomEndpointDialog extends StatefulWidget {
  const _CustomEndpointDialog({required this.initialUrl});

  final String initialUrl;

  @override
  State<_CustomEndpointDialog> createState() => _CustomEndpointDialogState();
}

class _CustomEndpointDialogState extends State<_CustomEndpointDialog> {
  late final TextEditingController _controller;
  final _formKey = GlobalKey<FormState>();

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialUrl);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    if (_formKey.currentState?.validate() ?? false) {
      Navigator.pop(context, _controller.text.trim());
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      scrollable: true,
      insetPadding: const EdgeInsets.all(16),
      title: const Text('自定义地址'),
      content: Form(
        key: _formKey,
        child: TextFormField(
          controller: _controller,
          autofocus: true,
          keyboardType: TextInputType.url,
          decoration: const InputDecoration(
            labelText: '服务器地址',
            hintText: 'http://jw.lingnan.edu.cn',
            border: OutlineInputBorder(),
          ),
          validator: _EndpointSelector._validateEndpoint,
          onFieldSubmitted: (_) => _submit(),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _submit, child: const Text('确认')),
      ],
    );
  }
}

/// Preset row: displays the label and actual URL.
class _PresetRow extends StatelessWidget {
  const _PresetRow({
    required this.label,
    required this.url,
    required this.selected,
  });

  final String label;
  final String url;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: [
        Icon(
          selected ? Icons.check_circle : Icons.circle_outlined,
          size: 18,
          color: selected ? theme.colorScheme.primary : null,
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(label),
              Text(
                url,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
