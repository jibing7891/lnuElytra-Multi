import 'package:flutter/material.dart';

/// Cancel returns null. Saving with both fields empty removes all backups.
Future<List<String>?> showBackupEditor(
  BuildContext context, {
  required String primary,
  required List<String> backups,
}) => showDialog<List<String>>(
  context: context,
  builder: (_) => _BackupEditor(primary: primary, backups: backups),
);

class _BackupEditor extends StatefulWidget {
  const _BackupEditor({required this.primary, required this.backups});

  final String primary;
  final List<String> backups;

  @override
  State<_BackupEditor> createState() => _BackupEditorState();
}

class _BackupEditorState extends State<_BackupEditor> {
  late final _fields = List.generate(
    2,
    (i) => TextEditingController(
      text: i < widget.backups.length ? widget.backups[i] : '',
    ),
  );

  @override
  void dispose() {
    for (final field in _fields) {
      field.dispose();
    }
    super.dispose();
  }

  String? _error(int index) {
    final value = _fields[index].text.trim();
    if (value.isEmpty) return null;
    if (value == widget.primary.trim()) return '请填写与主选课不同的课程';
    if (index == 1 && value == _fields.first.text.trim()) return '两门备选课不能相同';
    return null;
  }

  bool get _valid => _error(0) == null && _error(1) == null;

  void _save() {
    if (!_valid) return;
    final choices = _fields.map((field) => field.text.trim());
    Navigator.pop(context, choices.where((v) => v.isNotEmpty).toList());
  }

  Widget _input(int index) {
    final field = _fields[index];
    final number = index + 1;
    return TextField(
      key: ValueKey('backup-$number'),
      controller: field,
      autofocus: index == 0,
      textInputAction: index == 0 ? TextInputAction.next : TextInputAction.done,
      onSubmitted: index == 0 ? null : (_) => _save(),
      onChanged: (_) => setState(() {}),
      decoration: InputDecoration(
        labelText: '备选课 $number（可选）',
        hintText: '课程号或精确教学班号',
        border: const OutlineInputBorder(),
        errorText: _error(index),
        errorMaxLines: 2,
        suffixIcon: field.text.isEmpty
            ? null
            : IconButton(
                tooltip: '清空备选课 $number',
                icon: const Icon(Icons.clear, size: 18),
                onPressed: () => setState(field.clear),
              ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      scrollable: true,
      insetPadding: const EdgeInsets.all(16),
      title: const Text('设置备选课'),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '主选课 · ${widget.primary}',
              style: theme.textTheme.titleSmall?.copyWith(
                color: theme.colorScheme.primary,
              ),
            ),
            const SizedBox(height: 8),
            const Text('主选课满员后，依次尝试备选课。每组只选一门，全部满员时停止本组。不同组可共用备选课。'),
            const SizedBox(height: 20),
            _input(0),
            const SizedBox(height: 16),
            _input(1),
            const SizedBox(height: 12),
            Text(
              '备选课不沿用主选课的教师和时间筛选条件，建议填写精确教学班号。',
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
        FilledButton(onPressed: _valid ? _save : null, child: const Text('保存')),
      ],
    );
  }
}
