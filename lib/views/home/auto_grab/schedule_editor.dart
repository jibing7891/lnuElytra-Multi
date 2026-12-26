import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../../models/start_schedule.dart';

/// The user enters the opening time, not the earlier task start time.
Future<DateTime?> showScheduleEditor(
  BuildContext context, {
  required DateTime? initial,
  required DateTime Function() now,
}) => showDialog<DateTime>(
  context: context,
  builder: (_) => _ScheduleEditor(initial: initial, now: now),
);

class _ScheduleEditor extends StatefulWidget {
  const _ScheduleEditor({required this.initial, required this.now});

  final DateTime? initial;
  final DateTime Function() now;

  @override
  State<_ScheduleEditor> createState() => _ScheduleEditorState();
}

class _ScheduleEditorState extends State<_ScheduleEditor> {
  final _date = TextEditingController();
  final _time = TextEditingController();
  Timer? _refresh;

  @override
  void initState() {
    super.initState();
    // Default to the next whole hour with at least a minute to prepare.
    final soon = widget.now().add(const Duration(minutes: 1));
    final initial =
        widget.initial?.toLocal() ??
        DateTime(soon.year, soon.month, soon.day, soon.hour + 1);
    final fields = formatScheduleTime(initial).split(' ');
    _date.text = fields.first;
    _time.text = fields.last;
    _refreshPreview();
  }

  @override
  void dispose() {
    _refresh?.cancel();
    _date.dispose();
    _time.dispose();
    super.dispose();
  }

  DateTime? get _day {
    final match = RegExp(
      r'^(\d{4})([-/])(\d{1,2})\2(\d{1,2})$',
    ).firstMatch(_date.text.trim());
    if (match == null) return null;
    final year = int.parse(match[1]!);
    final month = int.parse(match[3]!);
    final day = int.parse(match[4]!);
    // DateTime would silently normalize invalid dates such as February 30.
    if (month < 1 ||
        month > 12 ||
        day < 1 ||
        day > DateUtils.getDaysInMonth(year, month)) {
      return null;
    }
    return DateTime(year, month, day);
  }

  DateTime? get _opening {
    final date = _day;
    final match = RegExp(
      r'^([01]?\d|2[0-3]):([0-5]\d)(?::([0-5]\d))?$',
    ).firstMatch(_time.text.trim().replaceAll('：', ':'));
    if (date == null || match == null) return null;
    final hour = int.parse(match[1]!);
    final result = DateTime(
      date.year,
      date.month,
      date.day,
      hour,
      int.parse(match[2]!),
      int.parse(match[3] ?? '0'),
    );
    return result.hour == hour ? result : null;
  }

  // Rebuild when the preview changes from scheduled to immediate or expired.
  void _refreshPreview() {
    _refresh?.cancel();
    final opening = _opening;
    if (opening == null) return;
    final now = widget.now();
    if (!opening.isAfter(now)) return;
    final start = autoStartAt(opening);
    final next = start.isAfter(now) ? start : opening;
    _refresh = Timer(next.difference(now), _changed);
  }

  void _changed() {
    setState(_refreshPreview);
  }

  void _save() {
    final opening = _opening;
    if (opening == null || !opening.isAfter(widget.now())) {
      _changed();
      return;
    }
    Navigator.pop(context, opening);
  }

  void _setDate(DateTime date) {
    _date.text = formatScheduleTime(date).split(' ').first;
    _changed();
  }

  Future<void> _pickDate() async {
    final today = DateUtils.dateOnly(widget.now());
    final current = _day ?? today;
    final picked = await showDatePicker(
      context: context,
      initialDate: current.isBefore(today) ? today : current,
      firstDate: today,
      lastDate: DateTime(9999, 12, 31),
      currentDate: today,
      initialEntryMode: DatePickerEntryMode.calendarOnly,
      helpText: '选择选课日期',
      cancelText: '取消',
      confirmText: '确定',
      builder: (context, child) => Localizations.override(
        context: context,
        delegates: const [_CalendarDelegate()],
        child: child!,
      ),
    );
    if (mounted && picked != null) _setDate(picked);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final now = widget.now();
    final date = _day;
    final opening = _opening;
    final valid = opening != null && opening.isAfter(now);
    final dateError = date == null
        ? '请填写有效日期，如 2028-02-29'
        : date.isBefore(DateUtils.dateOnly(now))
        ? '日期不能早于今天'
        : null;
    final timeError = dateError != null
        ? null
        : opening == null
        ? '请填写 24 小时时间，如 09:30 或 09:30:15'
        : !valid
        ? '选课开始时间必须晚于当前时间'
        : null;
    return AlertDialog(
      scrollable: true,
      insetPadding: const EdgeInsets.all(16),
      title: const Text('设置选课开始时间'),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('按设备本地时间，提前 1 分钟自动启动本账号的抢课任务。'),
            const SizedBox(height: 20),
            TextField(
              key: const ValueKey('schedule-date'),
              controller: _date,
              textInputAction: TextInputAction.next,
              onChanged: (_) => _changed(),
              decoration: InputDecoration(
                labelText: '选课日期',
                hintText: 'YYYY-MM-DD',
                errorText: dateError,
                errorMaxLines: 2,
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(
                  tooltip: '选择日期',
                  onPressed: _pickDate,
                  icon: const Icon(Icons.calendar_month_outlined),
                ),
              ),
            ),
            Wrap(
              children: [
                TextButton(
                  onPressed: () => _setDate(widget.now()),
                  child: const Text('今天'),
                ),
                TextButton(
                  onPressed: () =>
                      _setDate(DateUtils.addDaysToDate(widget.now(), 1)),
                  child: const Text('明天'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            TextField(
              key: const ValueKey('schedule-time'),
              controller: _time,
              textInputAction: TextInputAction.done,
              onChanged: (_) => _changed(),
              onSubmitted: (_) => _save(),
              decoration: InputDecoration(
                labelText: '开始时间（24 小时制，秒可省略）',
                hintText: '09:30 或 09:30:15',
                errorText: timeError,
                errorMaxLines: 3,
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 16),
            if (valid) ...[
              Text(
                autoStartAt(opening).isAfter(now)
                    ? '自动启动 · ${formatScheduleTime(autoStartAt(opening))}'
                    : '距选课开始不超过 1 分钟，保存后立即启动',
                style: theme.textTheme.titleSmall?.copyWith(
                  color: theme.colorScheme.primary,
                ),
              ),
              const SizedBox(height: 8),
            ],
            Text(
              defaultTargetPlatform == TargetPlatform.android
                  ? '预约和运行期间会保持亮屏。请保持应用在前台，锁屏或切到后台可能延误任务。'
                  : '请保持账号登录和客户端运行，确保设备不会休眠。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: valid ? _save : null,
          child: const Text('保存定时'),
        ),
      ],
    );
  }
}

// Keep the standard calendar localized without changing the app's locale.
class _CalendarDelegate extends LocalizationsDelegate<MaterialLocalizations> {
  const _CalendarDelegate();

  @override
  bool isSupported(Locale locale) => true;

  @override
  Future<MaterialLocalizations> load(Locale locale) =>
      SynchronousFuture(const _CalendarLabels());

  @override
  bool shouldReload(_CalendarDelegate old) => false;
}

class _CalendarLabels extends DefaultMaterialLocalizations {
  const _CalendarLabels();

  @override
  List<String> get narrowWeekdays => const ['日', '一', '二', '三', '四', '五', '六'];

  @override
  String formatMonthYear(DateTime date) => '${date.year}年${date.month}月';

  @override
  String formatMediumDate(DateTime date) => '${date.month}月${date.day}日';
}
