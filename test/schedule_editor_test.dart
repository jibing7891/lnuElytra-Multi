import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lnu_elytra/views/home/auto_grab/schedule_editor.dart';

void main() {
  final date = find.byKey(const ValueKey('schedule-date'));
  final time = find.byKey(const ValueKey('schedule-time'));
  final save = find.widgetWithText(FilledButton, '保存定时');
  late DateTime now;
  late Future<DateTime?> result;

  setUp(() => now = DateTime(2026, 12, 24, 12, 30));

  Future<void> open(WidgetTester t, {DateTime? initial}) async {
    await t.pumpWidget(const MaterialApp(home: Scaffold()));
    result = showScheduleEditor(
      t.element(find.byType(Scaffold)),
      initial: initial,
      now: () => now,
    );
    await t.pumpAndSettle();
  }

  testWidgets(
    'manual entry previews the previous day and saves the local opening time',
    (t) async {
      await open(t);
      await t.enterText(date, '2028-03-01');
      await t.enterText(time, '00:00:30');
      await t.pumpAndSettle();
      expect(find.textContaining('2028-02-29 23:59:30'), findsOneWidget);
      await t.tap(save);
      await t.pumpAndSettle();
      expect(await result, DateTime(2028, 3, 1, 0, 0, 30));
    },
  );

  testWidgets(
    'rejects invalid dates, times and past values, accepts leap day without seconds',
    (t) async {
      await open(t);
      for (final text in [
        '2027-02-29',
        '2028-02-30',
        '2027-13-01',
        '2026-12-23',
        '',
      ]) {
        await t.enterText(date, text);
        await t.pump();
        expect(t.widget<FilledButton>(save).onPressed, isNull, reason: text);
      }
      await t.enterText(date, '2026-12-24');
      for (final text in [
        '24:00',
        '15:60',
        '13:00:60',
        '12:30:00',
        '12:20',
        '1',
        '',
      ]) {
        await t.enterText(time, text);
        await t.pump();
        expect(t.widget<FilledButton>(save).onPressed, isNull, reason: text);
      }
      await t.enterText(date, '2028-02-29');
      await t.enterText(time, '09:05');
      await t.pumpAndSettle();
      await t.tap(save);
      await t.pumpAndSettle();
      expect(await result, DateTime(2028, 2, 29, 9, 5));
    },
  );

  testWidgets(
    'preview automatically changes to immediate start and expires if left open',
    (t) async {
      await open(t, initial: now.add(const Duration(seconds: 64)));
      expect(find.textContaining('12:30:04'), findsOneWidget);
      now = now.add(const Duration(seconds: 5));
      await t.pump(const Duration(seconds: 5));
      expect(find.textContaining('保存后立即启动'), findsOneWidget);
      now = now.add(const Duration(minutes: 1));
      await t.pump(const Duration(minutes: 1));
      expect(t.widget<FilledButton>(save).onPressed, isNull);
      await t.tap(find.text('取消'));
      await t.pumpAndSettle();
      expect(await result, isNull);
    },
  );

  testWidgets('today, tomorrow and calendar shortcuts update only the date', (
    t,
  ) async {
    await open(t, initial: now.add(const Duration(seconds: 15)));
    await t.tap(find.text('明天'));
    await t.pumpAndSettle();
    expect(find.text('2026-12-25'), findsOneWidget);
    await t.tap(find.text('今天'));
    await t.pumpAndSettle();
    expect(find.textContaining('保存后立即启动'), findsOneWidget);
    await t.tap(find.byTooltip('选择日期'));
    await t.pumpAndSettle();
    expect(find.text('2026年12月'), findsOneWidget);
    await t.tap(find.text('26'));
    await t.pumpAndSettle();
    await t.tap(find.text('确定'));
    await t.pumpAndSettle();
    expect(find.text('2026-12-26'), findsOneWidget);
    await t.tap(save);
    await t.pumpAndSettle();
    expect(await result, DateTime(2026, 12, 26, 12, 30, 15));
  });

  testWidgets('small windows can scroll to edit and save an immediate start', (
    t,
  ) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(320, 330);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetPhysicalSize);
    await open(t);
    await t.ensureVisible(find.byTooltip('选择日期'));
    await t.tap(find.byTooltip('选择日期'));
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    await t.tap(find.text('取消').last);
    await t.pumpAndSettle();
    await t.ensureVisible(time);
    await t.enterText(time, '12:30:15');
    await t.pumpAndSettle();
    expect(find.textContaining('保存后立即启动'), findsOneWidget);
    await t.tap(save);
    await t.pumpAndSettle();
    expect(await result, DateTime(2026, 12, 24, 12, 30, 15));
    expect(t.takeException(), isNull);
  });
}
