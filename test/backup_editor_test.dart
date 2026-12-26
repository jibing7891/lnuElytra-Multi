import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lnu_elytra/views/home/auto_grab/backup_editor.dart';

void main() {
  final first = find.byKey(const ValueKey('backup-1'));
  final second = find.byKey(const ValueKey('backup-2'));
  late Future<List<String>?> result;

  Future<void> open(WidgetTester t, {List<String> backups = const []}) async {
    await t.pumpWidget(const MaterialApp(home: Scaffold()));
    result = showBackupEditor(
      t.element(find.byType(Scaffold)),
      primary: 'A',
      backups: backups,
    );
    await t.pumpAndSettle();
    expect(find.byType(TextField), findsNWidgets(2));
  }

  testWidgets(
    'backup choices are distinct, trimmed and saved in priority order',
    (t) async {
      await open(t);
      await t.enterText(first, ' A ');
      await t.pump();
      expect(find.text('请填写与主选课不同的课程'), findsOneWidget);
      expect(
        t.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull,
      );
      await t.enterText(first, ' C ');
      await t.enterText(second, 'C');
      await t.pump();
      expect(find.text('两门备选课不能相同'), findsOneWidget);
      expect(
        t.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull,
      );
      await t.enterText(second, ' B ');
      await t.pumpAndSettle();
      await t.tap(find.text('保存'));
      await t.pumpAndSettle();
      expect(await result, ['C', 'B']);
    },
  );

  testWidgets('existing choices can be removed individually or cleared', (
    t,
  ) async {
    await open(t, backups: const ['B', 'C']);
    await t.tap(find.byTooltip('清空备选课 1'));
    await t.pumpAndSettle();
    await t.tap(find.text('保存'));
    await t.pumpAndSettle();
    expect(await result, ['C']);
    await open(t, backups: const ['C']);
    await t.enterText(first, '  ');
    await t.pumpAndSettle();
    await t.tap(find.text('保存'));
    await t.pumpAndSettle();
    expect(await result, isEmpty);
  });

  testWidgets(
    'cancel leaves the original list intact on a short narrow window',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(320, 330);
      addTearDown(t.view.resetDevicePixelRatio);
      addTearDown(t.view.resetPhysicalSize);
      final original = ['B'];
      await open(t, backups: original);
      await t.ensureVisible(second);
      await t.enterText(second, 'C');
      await t.pumpAndSettle();
      await t.tap(find.text('取消'));
      await t.pumpAndSettle();
      expect(await result, isNull);
      expect(original, ['B']);
      expect(t.takeException(), isNull);
    },
  );
}
