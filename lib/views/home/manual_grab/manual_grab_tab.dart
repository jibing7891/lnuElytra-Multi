import 'package:flutter/material.dart';

import '../../../models/grab_outcome.dart';
import '../../../services/session.dart';
import '../../../services/toaster.dart';
import '../../../src/rust/third_party/lnu_elytra.dart';
import '../../../src/rust/third_party/lnu_elytra/flutter.dart';

/// Manual course-grabbing tab with search and course selection.
class ManualGrabTab extends StatefulWidget {
  const ManualGrabTab({super.key, required this.session});
  final AppSession session;

  @override
  State<ManualGrabTab> createState() => _ManualGrabTabState();
}

class _ManualGrabTabState extends State<ManualGrabTab>
    with AutomaticKeepAliveClientMixin {
  AppSession get session => widget.session;

  @override
  bool get wantKeepAlive => true;

  static const _kButtonShape = RoundedRectangleBorder(
    borderRadius: BorderRadius.all(Radius.circular(8)),
  );
  static final _kAddStyle = FilledButton.styleFrom(
    padding: EdgeInsets.zero,
    shape: _kButtonShape,
  );
  static final _kGrabStyle = FilledButton.styleFrom(shape: _kButtonShape);

  final _queryCtrl = TextEditingController();

  bool _searching = false;
  String? _error;
  Course? _course;
  int? _courseGeneration;
  String _lastQuery = '';
  String? _grabbingDoId;

  @override
  void didUpdateWidget(ManualGrabTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!session.isLoggedIn) {
      _course = null;
      _error = null;
    } else if (_course != null &&
        _courseGeneration != session.courseGeneration) {
      // A refresh can change the selection round without changing the user.
      _course = null;
      _error = '选课信息已更新，请重新查询教学班';
    }
  }

  @override
  void dispose() {
    _queryCtrl.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    if (session.refreshing ||
        _searching ||
        _grabbingDoId != null ||
        !session.isLoggedIn) {
      return;
    }
    final q = _queryCtrl.text.trim();
    if (MediaQuery.sizeOf(context).width < 520) {
      FocusScope.of(context).unfocus();
    }

    if (q.isEmpty) {
      setState(() {
        _course = null;
        _lastQuery = '';
        _error = '请输入课程关键字或教学班号';
      });
      return;
    }

    setState(() {
      _searching = true;
      _course = null;
      _error = null;
    });
    session.reportManual(busy: true, target: q, result: '查询中');

    try {
      final generation = session.courseGeneration;
      final course = await session.fetchCourse(q);
      if (!mounted) return;
      setState(() {
        _course = course;
        _courseGeneration = generation;
        _lastQuery = q;
      });
    } on FError catch (e) {
      if (!mounted) return;
      if (e.kind == FErrorKind.loginFailed) {
        session.logs.error('检测到登录失效，正在退出登录...');
        session.expire();
        return;
      }
      setState(() {
        _course = null;
        _error = switch (e.kind) {
          FErrorKind.notyetStarted => '选课尚未开放，请稍后重试',
          FErrorKind.jxbNotFound => '未找到教学班：$q',
          _ => '搜索失败：${e.error}',
        };
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _course = null;
        _error = '搜索失败：$e';
      });
    } finally {
      if (mounted && !session.isDisposed) {
        setState(() => _searching = false);
        final result = !session.isLoggedIn
            ? '登录失效'
            : _error ?? '找到 ${_course?.jxb.length ?? 0} 个教学班';
        session.reportManual(busy: false, target: q, result: result);
        session.logs.info('查询 $q · $result');
      }
    }
  }

  Future<void> _grab(Course course, Jxb jxb) async {
    if (session.refreshing ||
        _courseGeneration != session.courseGeneration ||
        !identical(course, _course) ||
        _searching ||
        _grabbingDoId != null ||
        !session.isLoggedIn) {
      return;
    }
    setState(() => _grabbingDoId = jxb.doId);
    session.reportManual(busy: true, target: jxb.jxbId, result: '提交中');
    try {
      final resp = await session.selectCourseJk(
        course: course,
        courseDoId: jxb.doId,
      );
      if (!mounted || session.isDisposed) return;
      _showResult(resp);
    } on FError catch (e) {
      if (!mounted || session.isDisposed) return;
      if (e.kind == FErrorKind.loginFailed) {
        session.logs.error('检测到登录失效，正在退出登录...');
        session.expire();
        return;
      }
      if (mounted) {
        _snack(
          e.kind == FErrorKind.notyetStarted
              ? '选课尚未开放（init 未就绪），请稍后重试'
              : '抢课失败：${e.error}',
          isError: true,
        );
      }
    } catch (e) {
      if (mounted) _snack('抢课失败：$e', isError: true);
    } finally {
      if (mounted && !session.isDisposed) {
        setState(() => _grabbingDoId = null);
        session.reportManual(
          busy: false,
          target: jxb.jxbId,
          result: session.isLoggedIn ? session.manualResult : '登录失效，请核对选课结果',
        );
      }
    }
  }

  void _showResult(SelectCourseResponse resp) {
    final outcome = classifyResponse(resp);
    final ok = outcome == GrabOutcome.success;
    final text = selectionMessage(resp);
    _snack(text, isError: !ok);
  }

  void _snack(String msg, {bool isError = false}) {
    if (session.isDisposed || !session.isLoggedIn) return;
    session.reportManual(busy: true, target: session.manualTarget, result: msg);
    session.logs.write(
      '${session.manualTarget} · $msg',
      level: isError ? 4 : 2,
    );
    if (isError) {
      toaster.error('${session.label} · $msg');
    } else {
      toaster.success('${session.label} · $msg');
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);

    final course = _course;
    return CustomScrollView(
      primary: false,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _queryCtrl,
                    textInputAction: TextInputAction.search,
                    enabled:
                        !_searching &&
                        _grabbingDoId == null &&
                        !session.refreshing,
                    decoration: const InputDecoration(
                      labelText: '请输入教学班',
                      hintText: '例：(2025-2026-2)-77101504-02',
                      border: OutlineInputBorder(),
                      prefixIcon: Icon(Icons.search),
                    ),
                    onSubmitted: (_) {
                      if (!_searching) _search();
                    },
                  ),
                ),
                const SizedBox(width: 8),
                // Square search button
                SizedBox(
                  height: 56,
                  width: 56,
                  child: FilledButton(
                    onPressed:
                        _searching ||
                            _grabbingDoId != null ||
                            session.refreshing
                        ? null
                        : _search,
                    style: _kAddStyle,
                    child: _searching
                        ? const SizedBox(
                            height: 18,
                            width: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.search),
                  ),
                ),
              ],
            ),
          ),
        ),
        if (_error != null)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            ),
          ),
        if (course == null || course.jxb.isEmpty)
          SliverFillRemaining(
            hasScrollBody: false,
            child: Center(
              child: Text(
                course == null ? '输入关键字后点击搜索' : '「$_lastQuery」没有可选教学班',
                style: const TextStyle(color: Colors.grey),
              ),
            ),
          )
        else ...[
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Text(
                '${course.kcmc}  ·  共 ${course.jxb.length} 个教学班',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          ),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            sliver: SliverList.separated(
              itemCount: course.jxb.length,
              separatorBuilder: (_, _) => const Divider(height: 1),
              itemBuilder: (context, i) => _buildJxbTile(course, course.jxb[i]),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildJxbTile(Course course, Jxb jxb) {
    final grabbing = _grabbingDoId == jxb.doId;
    final anyGrabbing = _grabbingDoId != null;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  jxb.jxbId,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 4),
                _buildMeta(Icons.person_outline, jxb.jsxx),
                const SizedBox(height: 2),
                _buildMeta(Icons.schedule, jxb.sksj),
              ],
            ),
          ),
          const SizedBox(width: 12),
          SizedBox(
            height: 40,
            child: FilledButton(
              onPressed: anyGrabbing || _searching || session.refreshing
                  ? null
                  : () => _grab(course, jxb),
              style: _kGrabStyle,
              child: grabbing
                  ? const SizedBox(
                      height: 18,
                      width: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('抢课'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMeta(IconData icon, String text) {
    final theme = Theme.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 14, color: theme.colorScheme.onSurfaceVariant),
        const SizedBox(width: 4),
        Expanded(
          child: Text(
            text.isEmpty ? '—' : text,
            style: TextStyle(
              fontSize: 13,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ],
    );
  }
}
