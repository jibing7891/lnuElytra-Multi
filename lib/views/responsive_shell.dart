import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../components/log_panel.dart';
import '../models/start_schedule.dart';
import '../services/local_vault.dart';
import '../services/session.dart';
import '../services/toaster.dart';
import '../src/rust/third_party/lnu_elytra/flutter.dart';
import 'home/grab_workspace.dart';
import 'login/login_page.dart';

const _ink = Color(0xff172e49);
const _muted = Color(0xff586e86);
const _line = Color(0xffdce5ef);
const _blue = Color(0xff1561bc);
const _green = Color(0xff087657);

class ResponsiveShell extends StatefulWidget {
  const ResponsiveShell({
    super.key,
    this.accounts,
    this.vault,
    this.storageWarning,
  });

  final AccountBook? accounts;
  final AccountVault? vault;
  final String? storageWarning;

  @override
  State<ResponsiveShell> createState() => _ResponsiveShellState();
}

class _ResponsiveShellState extends State<ResponsiveShell> {
  static const _accountWidth = 296.0;
  static const _workspaceMinWidth = 572.0;
  bool _accountsCollapsed = false;
  late final AccountBook book;
  final _scaffold = GlobalKey<ScaffoldState>();
  final _scroll = ScrollController();
  static const _display = MethodChannel('lnu_elytra/display');
  bool _keepAwake = false;

  void _syncDisplay() {
    final enabled = book.entries.any(
      (s) => s.running || s.scheduledOpening != null,
    );
    if (_keepAwake == enabled) return;
    _keepAwake = enabled;
    unawaited(_setDisplay(enabled));
  }

  Future<void> _setDisplay(bool enabled) async {
    try {
      await _display.invokeMethod<void>('keepScreenOn', enabled);
    } on PlatformException {
      if (mounted && enabled) toaster.info('无法保持亮屏，请注意手机休眠设置。');
    }
  }

  @override
  void initState() {
    super.initState();
    book = widget.accounts ?? AccountBook(vault: widget.vault);
    book.storageWarning ??= widget.storageWarning;
    if (Platform.isAndroid) {
      book.addListener(_syncDisplay);
      _syncDisplay();
    }
    // Offstage workspaces register their schedule callbacks on mount.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(book.restoreLogins());
    });
  }

  @override
  void dispose() {
    if (Platform.isAndroid) book.removeListener(_syncDisplay);
    if (_keepAwake) unawaited(_setDisplay(false));
    if (widget.accounts == null) book.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _select(AppSession? account) {
    FocusManager.instance.primaryFocus?.unfocus();
    _scaffold.currentState?.closeDrawer();
    if (account != null) {
      book.select(account);
    } else {
      book.add();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _scroll.hasClients && _scroll.positions.length == 1) {
          _scroll.jumpTo(_scroll.position.maxScrollExtent);
        }
      });
    }
  }

  Future<void> _remove(AppSession slot) async {
    if (slot.busy) {
      toaster.info('请先停止此账号的任务，等待已发送的请求结束');
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('移除账号'),
        content: Text(
          '移除「${slot.label}」将清除本机保存的登录状态、密码、任务和日志。已提交的选课不会撤销。'
          '${book.entries.length == 1 ? '\n\n移除后会显示空白的「账号 1」登录页。' : ''}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('确认移除'),
          ),
        ],
      ),
    );
    if (ok == true && mounted && !book.remove(slot)) {
      toaster.info('此账号仍有任务运行，请稍后再试');
    }
  }

  Future<void> _refresh(AppSession slot) async {
    String message;
    try {
      await slot.refresh();
      if (!mounted || slot.isDisposed) return;
      toaster.success('${slot.label} · 登录有效，已更新选课信息');
      return;
    } on FError catch (error) {
      message = switch (error.kind) {
        FErrorKind.loginFailed =>
          slot.restoring ? '登录已过期，正在自动重登' : '登录失效，请重新登录',
        FErrorKind.notyetStarted => '登录有效，选课尚未开放',
        _ => '刷新失败，请检查网络和教务地址',
      };
    } catch (_) {
      message = slot.expired ? '登录身份已变化，请重新登录' : '刷新失败，请稍后重试';
    }
    if (!mounted || slot.isDisposed) return;
    slot.logs.warn(message);
    toaster.info('${slot.label} · $message');
  }

  Future<void> _open(String url) async {
    try {
      if (await launchUrl(Uri.parse(url))) return;
    } catch (_) {}
    toaster.error('无法打开链接');
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: book,
      builder: (context, _) {
        final width = MediaQuery.sizeOf(context).width;
        final wide = width >= _accountWidth + _workspaceMinWidth;
        final dockLogs = wide && _accountsCollapsed;
        final entries = book.entries;
        final current = book.selected;
        final sidebar = _AccountsPanel(
          book: book,
          scroll: _scroll,
          onSelect: _select,
          onCollapse: wide
              ? () => setState(() => _accountsCollapsed = true)
              : null,
        );
        return Scaffold(
          key: _scaffold,
          backgroundColor: Colors.white,
          drawer: wide ? null : Drawer(width: _accountWidth, child: sidebar),
          endDrawer: dockLogs
              ? null
              : Drawer(
                  width: width.clamp(0.0, 460.0),
                  child: SafeArea(
                    child: Column(
                      children: [
                        ListTile(
                          title: Text(
                            current.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: IconButton(
                            tooltip: '关闭日志',
                            icon: const Icon(Icons.close),
                            onPressed: () =>
                                _scaffold.currentState?.closeEndDrawer(),
                          ),
                        ),
                        Expanded(
                          child: ImprovedLogPanel(
                            key: ObjectKey(current.logs),
                            store: current.logs,
                            showDivider: false,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
          body: SafeArea(
            child: Row(
              children: [
                if (wide && !dockLogs)
                  SizedBox(width: _accountWidth, child: sidebar),
                Expanded(
                  key: const ValueKey('workspaces'),
                  child: Column(
                    children: [
                      _header(current, wide, dockLogs),
                      if (book.storageWarning case final message?)
                        Container(
                          width: double.infinity,
                          color: const Color(0xfffff2df),
                          padding: const EdgeInsets.all(10),
                          child: Text(
                            '未能保存更改。$message',
                            style: const TextStyle(color: Color(0xff8e461d)),
                          ),
                        ),
                      Expanded(
                        // Keep keys on direct children. IndexedStack inserts
                        // unkeyed wrappers and loses state on sibling removal.
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            for (final slot in entries)
                              Offstage(
                                key: ObjectKey(slot),
                                offstage: slot != current,
                                child: _AccountPage(
                                  slot: slot,
                                  active: slot == current,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                if (dockLogs)
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: width - _workspaceMinWidth,
                    ),
                    child: ImprovedLogPanel(
                      key: ObjectKey(current.logs),
                      store: current.logs,
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _header(AppSession slot, bool wide, bool dockLogs) {
    return Container(
      constraints: BoxConstraints(minHeight: wide ? 68 : 60),
      padding: EdgeInsets.symmetric(horizontal: wide ? 20 : 4),
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: _line)),
      ),
      child: Row(
        children: [
          if (!wide)
            IconButton(
              tooltip: '切换账号',
              onPressed: () {
                FocusManager.instance.primaryFocus?.unfocus();
                _scaffold.currentState?.openDrawer();
              },
              icon: ExcludeSemantics(
                child: Badge.count(
                  count: book.entries.length,
                  isLabelVisible: book.entries.length > 1,
                  backgroundColor: _blue,
                  child: const Icon(Icons.people_alt_outlined, color: _blue),
                ),
              ),
            ),
          if (dockLogs) ...[
            Tooltip(
              message: '展开账号栏',
              child: TextButton.icon(
                onPressed: () => setState(() => _accountsCollapsed = false),
                icon: const Icon(
                  Icons.keyboard_double_arrow_right_rounded,
                  size: 20,
                ),
                label: const Text('账号管理'),
              ),
            ),
            const SizedBox(
              height: 28,
              child: VerticalDivider(width: 28, color: _line),
            ),
          ],
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  slot.label,
                  style: const TextStyle(
                    color: _ink,
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  [
                    slot.status,
                    if (slot.remembersPassword) '已记住密码',
                    if (slot.endpoint != null) Uri.parse(slot.endpoint!).host,
                  ].join('  ·  '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12, color: _muted),
                ),
              ],
            ),
          ),
          if (slot.isLoggedIn && MediaQuery.sizeOf(context).width >= 420)
            IconButton(
              tooltip: '刷新登录状态',
              onPressed: slot.busy ? null : () => _refresh(slot),
              icon: const Icon(Icons.refresh),
            ),
          if (!dockLogs)
            IconButton(
              tooltip: '当前账号日志',
              onPressed: () {
                FocusManager.instance.primaryFocus?.unfocus();
                _scaffold.currentState?.openEndDrawer();
              },
              icon: const Icon(Icons.terminal_rounded),
            ),
          PopupMenuButton<String>(
            tooltip: '账号操作',
            onSelected: (action) async {
              switch (action) {
                case 'refresh':
                  await _refresh(slot);
                case 'help':
                  await _open('https://lnu-elytra.mcitem.net/');
                case 'code':
                  await _open('https://github.com/mcitem/lnu_elytra');
                case 'forget':
                  slot.forgetPassword();
                  await book.saved;
                  if (mounted && book.storageWarning == null) {
                    toaster.info('已清除此账号保存的密码');
                  }
                case 'remove':
                  await _remove(slot);
              }
            },
            itemBuilder: (_) => [
              const PopupMenuItem(
                enabled: false,
                child: Text('选课核心 1.0.0', style: TextStyle(color: _muted)),
              ),
              const PopupMenuDivider(),
              if (slot.isLoggedIn && MediaQuery.sizeOf(context).width < 420)
                PopupMenuItem(
                  value: 'refresh',
                  enabled: !slot.busy,
                  child: const Text('刷新登录状态'),
                ),
              const PopupMenuItem(value: 'help', child: Text('使用帮助')),
              const PopupMenuItem(value: 'code', child: Text('原版 GitHub')),
              const PopupMenuDivider(),
              if (slot.remembersPassword)
                const PopupMenuItem(value: 'forget', child: Text('忘记已保存的密码')),
              const PopupMenuItem(
                value: 'remove',
                child: Text(
                  '退出并移除账号',
                  style: TextStyle(color: Color(0xffba3535)),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Each session owns a stable subtree even when hidden or moved in the list.
class _AccountPage extends StatelessWidget {
  const _AccountPage({required this.slot, required this.active});
  final AppSession slot;
  final bool active;

  @override
  Widget build(BuildContext context) {
    return ExcludeFocus(
      excluding: !active,
      child: TickerMode(
        enabled: active,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (slot.username != null)
              Offstage(
                offstage: !slot.isLoggedIn,
                child: ExcludeFocus(
                  excluding: !slot.isLoggedIn,
                  child: GrabWorkspace(session: slot),
                ),
              ),
            if (slot.restoring && !slot.isLoggedIn)
              const Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CircularProgressIndicator(strokeWidth: 2),
                    SizedBox(height: 14),
                    Text('正在验证登录状态…'),
                  ],
                ),
              )
            else if (!slot.isLoggedIn)
              LoginPage(key: ObjectKey(slot), session: slot, isActive: active),
          ],
        ),
      ),
    );
  }
}

class _AccountsPanel extends StatelessWidget {
  const _AccountsPanel({
    required this.book,
    required this.onSelect,
    required this.scroll,
    required this.onCollapse,
  });
  final AccountBook book;
  final ValueChanged<AppSession?> onSelect;
  final ScrollController scroll;
  final VoidCallback? onCollapse;

  @override
  Widget build(BuildContext context) {
    final entries = book.entries;
    final active = entries.where((e) => e.running).length;
    final scheduled = entries.any((e) => e.hasReservation);
    final online = entries.where((e) => e.isLoggedIn).length;
    return DecoratedBox(
      decoration: const BoxDecoration(
        color: Color(0xfff3f7fc),
        border: Border(right: BorderSide(color: _line)),
      ),
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 10, 10, 10),
              child: Row(
                children: [
                  const Icon(Icons.near_me_rounded, size: 25, color: _blue),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Text(
                      'lnuElytra',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 20,
                        letterSpacing: -.3,
                        fontWeight: FontWeight.w800,
                        color: _ink,
                      ),
                    ),
                  ),
                  const Text(
                    '多账号版',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: _blue,
                    ),
                  ),
                  const SizedBox(width: 6),
                  IconButton(
                    tooltip: onCollapse != null ? '收起账号栏' : '关闭账号栏',
                    onPressed:
                        onCollapse ?? () => Scaffold.of(context).closeDrawer(),
                    icon: const Icon(
                      Icons.keyboard_double_arrow_left_rounded,
                      color: _blue,
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: FilledButton.icon(
                key: const ValueKey('add-account'),
                onPressed: () => onSelect(null),
                icon: const Icon(Icons.person_add_alt_1_outlined, size: 19),
                label: const Text('添加账号'),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 16, 10),
              child: Text(
                '已登录 $online / ${entries.length}     ·     $active 个账号运行中',
                style: const TextStyle(
                  color: _muted,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            Expanded(
              child: ListView.separated(
                controller: scroll,
                padding: const EdgeInsets.fromLTRB(12, 2, 12, 14),
                itemCount: entries.length,
                separatorBuilder: (_, _) => const SizedBox(height: 8),
                itemBuilder: (_, i) {
                  final slot = entries[i];
                  return _AccountTile(
                    key: ValueKey('select-${slot.number}'),
                    slot: slot,
                    selected: book.selected == slot,
                    onTap: () => onSelect(slot),
                  );
                },
              ),
            ),
            if (active > 0 || scheduled)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 6,
                ),
                child: OutlinedButton.icon(
                  icon: const Icon(Icons.stop_circle_outlined),
                  onPressed:
                      scheduled || entries.any((e) => e.running && !e.stopping)
                      ? book.stopAll
                      : null,
                  label: const Text('停止全部自动任务'),
                ),
              ),
            const Divider(height: 1, color: _line),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 14, 12, 14),
              child: Row(
                children: [
                  const Icon(Icons.lock_outline, size: 15, color: _muted),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      book.storageWarning != null || !book.canPersist
                          ? '本次更改可能无法保存'
                          : '登录状态和课程计划在本机加密保存',
                      style: const TextStyle(fontSize: 12, color: _muted),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AccountTile extends StatelessWidget {
  const _AccountTile({
    super.key,
    required this.slot,
    required this.selected,
    required this.onTap,
  });
  final AppSession slot;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = slot.expired
        ? const Color(0xffb4411d)
        : slot.busy ||
              slot.awaitingConfirmation ||
              slot.scheduledOpening != null
        ? _blue
        : slot.isLoggedIn
        ? _green
        : _muted;
    final targets = slot.targets.join('、');
    return Semantics(
      selected: selected,
      child: Material(
        color: selected ? Colors.white : Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: selected ? const Color(0xff8ab5e7) : _line),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(13),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    CircleAvatar(
                      radius: 14,
                      backgroundColor: selected
                          ? _blue
                          : const Color(0xffe0e9f5),
                      foregroundColor: selected ? Colors.white : _muted,
                      child: Text(
                        '${slot.number}',
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    const SizedBox(width: 9),
                    Expanded(
                      child: Text(
                        slot.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 15,
                          color: _ink,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    Icon(Icons.circle, size: 7, color: color),
                    const SizedBox(width: 5),
                    Text(
                      slot.status,
                      style: TextStyle(color: color, fontSize: 12),
                    ),
                  ],
                ),
                if (slot.endpoint != null)
                  _lineText(Uri.parse(slot.endpoint!).host),
                if (slot.scheduledOpening case final opening?)
                  _lineText(
                    '自动启动  ${formatScheduleTime(autoStartAt(opening))}',
                  ),
                if (slot.targets.isNotEmpty) ...[
                  Tooltip(message: targets, child: _lineText('目标  $targets')),
                  _lineText(
                    '共 ${slot.targets.length} 门  ·  成功 ${slot.succeeded}  ·  未选中 ${slot.failed}',
                  ),
                ],
                if (slot.manualTarget.isNotEmpty) ...[
                  _lineText('手动  ${slot.manualTarget}'),
                  _lineText(slot.manualResult),
                ],
                if (slot.isLoggedIn &&
                    slot.targets.isEmpty &&
                    slot.manualTarget.isEmpty)
                  _lineText('尚未添加课程'),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _lineText(String value) => Padding(
    padding: const EdgeInsets.only(top: 6),
    child: Text(
      value,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(fontSize: 12, color: _muted),
    ),
  );
}
