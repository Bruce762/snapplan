import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart' show MethodCall, MethodChannel;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snapplan/image_text.dart';
import 'package:snapplan/import_flow.dart';
import 'package:snapplan/items.dart';
import 'package:snapplan/proposals.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

String toolResponse(List<Map<String, Object?>> items) => jsonEncode({
  'status': 'completed',
  'output': [
    {
      'type': 'function_call',
      'name': 'propose_items',
      'arguments': jsonEncode({'items': items}),
    },
  ],
});

void main() {
  testWidgets('作業原文有開放與截止時間時，可確認 GPT 選出的截止時間', (tester) async {
    const text =
        'Assignment #3\n開始時間\n公布成績時間\n結束時間\n'
        '2026.11.11 13:00\n馬上公布\n2026.11.26 23:59';
    const lines = <OcrBlock>[
      (text: 'Assignment #3', bounds: Rect.fromLTWH(5, 5, 140, 16)),
      (text: '開始時間', bounds: Rect.fromLTWH(5, 45, 70, 16)),
      (text: '公布成績時間', bounds: Rect.fromLTWH(5, 65, 80, 16)),
      (text: '結束時間', bounds: Rect.fromLTWH(5, 85, 70, 16)),
      (text: '2026.11.11 13:00', bounds: Rect.fromLTWH(120, 45, 155, 16)),
      (text: '馬上公布', bounds: Rect.fromLTWH(120, 65, 75, 16)),
      (text: '2026.11.26 23:59', bounds: Rect.fromLTWH(120, 85, 155, 16)),
    ];
    const source =
        'Assignment #3\n開始時間\n2026.11.11 13:00\n'
        '結束時間\n2026.11.26 23:59\n公布成績時間\n馬上公布';
    final saved = <PlanItem>[];
    const paddle = MethodChannel('snapplan/paddle_ocr');
    final requests = <MethodCall>[];
    final logs = <String>[];
    final originalDebugPrint = debugPrint;
    debugPrint = (message, {wrapWidth}) {
      if (message != null) logs.add(message);
    };
    addTearDown(() => debugPrint = originalDebugPrint);
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(paddle, (call) async {
      requests.add(call);
      return {
        'loadMs': 80,
        'ocrMs': 220,
        'cropMs': 3,
        'overheadMs': 2,
        'detection': {
          'totalMs': 150,
          'preprocessMs': 30,
          'inferenceMs': 110,
          'postprocessMs': 10,
        },
        'recognition': {
          'totalMs': 65,
          'preprocessMs': 15,
          'inferenceMs': 45,
          'postprocessMs': 5,
        },
        'detectorSize': '800×1600',
        'lines': [
          for (final line in lines)
            {
              'text': line.text,
              'bounds': [
                line.bounds.left.toInt(),
                line.bounds.top,
                line.bounds.right,
                line.bounds.bottom,
              ],
            },
        ],
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(paddle, null));
    await tester.pumpWidget(
      MaterialApp(
        home: ImportFlowPage(
          imagePath: '/fake/image.png',
          readApiKey: () async => 'test-only',
          onSettings: () async {},
          proposals: ProposalService(
            post: (_, _, payload) async {
              final input = jsonDecode(payload['input']! as String) as Map;
              expect(input['text'], text);
              expect(
                (input['lines'] as List).map((line) => line['text']),
                lines.map((line) => line.text),
              );
              expect(input['lines'][3]['top'], input['lines'][6]['top']);
              expect(payload['instructions'], contains('需要完成或交付的事項用其期限'));
              expect(jsonEncode(payload), isNot(contains('/fake/image.png')));
              return (
                status: 200,
                body: toolResponse([
                  {
                    'kind': 'event',
                    'title': 'Assignment #3',
                    'source_text': source,
                    'date_text': '2026.11.26 23:59',
                    'due_date': '2026-11-26',
                    'due_time': '23:59',
                    'time_hint': null,
                  },
                ]),
              );
            },
          ),
          saveItems: (items) async {
            saved.addAll(items);
            return items.length;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    debugPrint = originalDebugPrint;
    expect(requests.single.method, 'recognize');
    expect(requests.single.arguments, '/fake/image.png');
    expect(
      logs,
      containsAll([
        contains('模型載入 80 ms，原生 OCR 220 ms，其中文字裁切 3 ms，其他流程 2 ms'),
        contains(
          '找文字位置（輸入 800×1600 px） 150 ms（前處理 30 ms，ONNX 推論 110 ms，後處理 10 ms）',
        ),
        contains('文字辨識 65 ms（前處理 15 ms，ONNX 推論 45 ms，後處理 5 ms）'),
        contains('[PP-OCRv6 Small] 辨識全文\n$text'),
      ]),
    );
    expect(saved, isEmpty);
    final schedule = find.widgetWithText(Row, '將加入行程');
    final date = find.descendant(
      of: schedule,
      matching: find.text('2026-11-26'),
    );
    expect(date, findsOneWidget);
    expect(tester.widget<Text>(date).style?.fontWeight, FontWeight.bold);
    expect(
      find.descendant(of: schedule, matching: find.text('23:59')),
      findsOneWidget,
    );
    expect(find.text('補日期'), findsNothing);
    final confirm = find.text('確認加入（1）');
    await tester.scrollUntilVisible(
      confirm,
      280,
      scrollable: find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.ensureVisible(confirm);
    await tester.pumpAndSettle();
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(saved.single.kind, ItemKind.event);
    expect(saved.single.dueDate, '2026-11-26');
    expect(saved.single.dueTime, '23:59');
    expect(saved.single.body, contains('2026.11.11 13:00'));
  });

  for (final chooseDate in [false, true]) {
    testWidgets(chooseDate ? '在確認卡補日期後保留 14:00' : '直接確認時無日期的事項存為備忘', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(800, 1800);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      const source = [
        '2026/12/18 交報告',
        '下週找助教討論，下午兩點',
        '下午兩點借轉接頭',
        '器材室 2026/12/18 起改在二樓',
      ];
      List<PlanItem>? saved;
      await tester.pumpWidget(
        MaterialApp(
          home: ImportFlowPage(
            imagePath: '/fake/image.png',
            recognize: (_) async => OcrDocument(source.join('\n')),
            readApiKey: () async => 'test-only',
            onSettings: () async {},
            defaultReminderLead: const Duration(hours: 1),
            proposals: ProposalService(
              post: (_, _, _) async => (
                status: 200,
                body: toolResponse([
                  for (var i = 0; i < source.length; i++)
                    {
                      'kind': i == 3 ? 'memo' : 'event',
                      'title': source[i],
                      'source_text': source[i],
                      'date_text': i == 0
                          ? '2026/12/18'
                          : (i == 1 ? source[1] : null),
                      'due_date': i == 0 ? '2026-12-18' : null,
                      'due_time': i == 1 || i == 2 ? '14:00' : null,
                      'time_hint': null,
                    },
                ]),
              ),
            ),
            saveItems: (items) async {
              saved = items;
              return items.length;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('補日期'), findsOneWidget);
      expect(find.text('「${source[1]}」是指哪一天？'), findsOneWidget);
      expect(saved, isNull);
      if (chooseDate) {
        await tester.tap(find.text('補日期'));
        await tester.pumpAndSettle();
        tester
            .widget<CalendarDatePicker>(find.byType(CalendarDatePicker))
            .onDateChanged(DateTime(2026, 12, 21));
        await tester.pump();
        await tester.tap(find.text('OK'));
        await tester.pumpAndSettle();
        expect(find.text('2026-12-21'), findsOneWidget);
      }
      final confirm = find.text('確認加入（4）');
      await tester.scrollUntilVisible(
        confirm,
        320,
        scrollable: find
            .descendant(
              of: find.byType(ListView),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.ensureVisible(confirm);
      await tester.pumpAndSettle();
      await tester.tap(confirm);
      await tester.pumpAndSettle();
      final rows = saved!;
      expect(rows.first.dueDate, '2026-12-18');
      expect(rows.first.dueTime, isNull);
      final discussion = rows[1];
      expect(discussion.body, contains(source[1]));
      if (chooseDate) {
        expect(discussion.kind, ItemKind.event);
        expect(discussion.dueDate, '2026-12-21');
        expect(discussion.dueTime, '14:00');
        expect(discussion.reminderAt, DateTime(2026, 12, 21, 13));
      } else {
        expect(discussion.kind, ItemKind.memo);
        expect(discussion.dueDate, isNull);
        expect(discussion.body, contains('14:00'));
        expect(discussion.reminderAt, isNull);
      }
      expect(rows[2].kind, ItemKind.memo);
      expect(rows[2].body, contains('14:00'));
      expect(rows[3].kind, ItemKind.memo);
    });
  }

  testWidgets('missing key keeps OCR available for offline manual draft', (
    tester,
  ) async {
    List<PlanItem>? saved;
    await tester.pumpWidget(
      MaterialApp(
        home: ImportFlowPage(
          imagePath: '/fake/image.png',
          recognize: (_) async => const OcrDocument('借轉接頭'),
          readApiKey: () async => null,
          onSettings: () async {},
          saveItems: (items) async {
            saved = items;
            return items.length;
          },
          proposals: ProposalService(
            post: (_, _, _) async => fail('Unexpected HTTP call'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('借轉接頭'), findsOneWidget);
    expect(find.text('前往金鑰設定'), findsOneWidget);
    await tester.tap(find.text('手動新增草稿'));
    await tester.pumpAndSettle();
    expect(saved, isNull);
    final confirm = find.text('確認加入（1）');
    await tester.scrollUntilVisible(
      confirm,
      300,
      scrollable: find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(saved!.single.title, '借轉接頭');
    expect(saved!.single.kind, ItemKind.memo);
    expect(saved!.single.importItemKey, isNotEmpty);
  });

  testWidgets('only selected drafts are saved and retries keep stable keys', (
    tester,
  ) async {
    final attempts = <List<PlanItem>>[];
    await tester.pumpWidget(
      MaterialApp(
        home: ImportFlowPage(
          imagePath: '/fake/image.png',
          recognize: (_) async =>
              const OcrDocument('2026/12/18 含日期的作業\n下週找助教\n備忘內文'),
          readApiKey: () async => 'test-only',
          onSettings: () async {},
          proposals: ProposalService(
            post: (_, _, _) async => (
              status: 200,
              body: jsonEncode({
                'status': 'completed',
                'output': [
                  {
                    'type': 'function_call',
                    'name': 'propose_items',
                    'arguments': jsonEncode({
                      'items': [
                        for (final t in ['含日期的作業', '下週找助教', '備忘內文'])
                          {
                            'kind': t == '備忘內文' ? 'memo' : 'event',
                            'title': t,
                            'source_text': t == '含日期的作業'
                                ? '2026/12/18 含日期的作業'
                                : t,
                            'date_text': t == '含日期的作業'
                                ? '2026/12/18'
                                : (t == '下週找助教' ? '下週' : null),
                            'due_date': t == '含日期的作業' ? '2026-12-18' : null,
                            'due_time': null,
                            'time_hint': null,
                          },
                      ],
                    }),
                  },
                ],
              }),
            ),
          ),
          saveItems: (items) async {
            attempts.add(items);
            if (attempts.length == 1) throw StateError('write failed');
            return items.length;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    final second = find.text('加入第 2 筆');
    await tester.scrollUntilVisible(
      second,
      300,
      scrollable: find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.tap(second);
    await tester.pumpAndSettle();
    final confirm = find.text('確認加入（2）');
    await tester.scrollUntilVisible(
      confirm,
      300,
      scrollable: find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      confirm,
      300,
      scrollable: find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(attempts.length, 2);
    expect(attempts.last.map((i) => i.title), ['含日期的作業', '備忘內文']);
    expect(attempts.last.last.body, '備忘內文');
    expect(
      attempts.first.map((i) => i.importItemKey),
      attempts.last.map((i) => i.importItemKey),
    );
    expect(attempts.last.map((i) => i.importItemKey).toSet(), hasLength(2));
  });
  testWidgets('解析失敗保留輸入，修正後重試得到零筆仍可手動新增', (tester) async {
    final requests = <String>[];
    final saved = <PlanItem>[];
    await tester.pumpWidget(
      MaterialApp(
        home: ImportFlowPage(
          imagePath: '/fake/image.png',
          recognize: (_) async => const OcrDocument(
            '器才放在 301',
            lines: [(text: '器才放在 301', bounds: Rect.fromLTWH(5, 5, 80, 12))],
          ),
          readApiKey: () async => 'test-only',
          onSettings: () async {},
          proposals: ProposalService(
            post: (_, _, payload) async {
              requests.add(payload['input']! as String);
              return (
                status: 200,
                body: requests.length < 3 ? '{}' : toolResponse([]),
              );
            },
          ),
          saveItems: (items) async {
            saved.addAll(items);
            return items.length;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('回應格式'), findsOneWidget);
    expect(find.text('器才放在 301'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '器材放在 301');
    final retry = find.text('用 GPT 整理文字');
    await tester.ensureVisible(retry);
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(find.textContaining('回應格式'), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '器材放在 301',
    );
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(jsonDecode(requests.first), {
      'text': '器才放在 301',
      'lines': [
        {'text': '器才放在 301', 'left': 5, 'top': 5, 'right': 85, 'bottom': 17},
      ],
    });
    expect(requests.skip(1), ['器材放在 301', '器材放在 301']);
    expect(find.text('沒有辨識到事項，可手動新增。'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '確認加入（0）'))
          .onPressed,
      isNull,
    );
    await tester.tap(find.text('手動新增草稿'));
    await tester.pumpAndSettle();
    expect(saved, isEmpty);
    final confirm = find.text('確認加入（1）');
    await tester.scrollUntilVisible(
      confirm,
      300,
      scrollable: find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(saved.single.title, '器材放在 301');
  });

  testWidgets('對照原圖並拆分，第二筆改為備忘後依各自的識別碼儲存', (tester) async {
    await tester.binding.setSurfaceSize(const Size(720, 1650));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    sqfliteFfiInit();
    final store = ItemStore(
      factory: databaseFactoryFfiNoIsolate,
      path: inMemoryDatabasePath,
    );
    addTearDown(() async {
      await store.close();
      store.dispose();
    });
    late Future<List<PlanItem>?> committed;
    const source = '2026/12/18 交報告；草稿在課程平台';
    final imagePath = File('web/icons/Icon-192.png').absolute.path;
    expect(File(imagePath).existsSync(), isTrue);
    await tester.pumpWidget(
      MaterialApp(
        home: ImportFlowPage(
          imagePath: imagePath,
          recognize: (_) async => const OcrDocument(source),
          readApiKey: () async => 'test-only',
          onSettings: () async {},
          proposals: ProposalService(
            post: (_, _, _) async => (
              status: 200,
              body: toolResponse([
                {
                  'kind': 'event',
                  'date_text': '2026/12/18',
                  'title': '交報告',
                  'source_text': source,
                  'due_date': '2026-12-18',
                  'due_time': null,
                  'time_hint': null,
                },
              ]),
            ),
          ),
          saveItems: (items) async {
            committed = tester.runAsync(() => store.saveImported(items));
            return (await committed)!.length;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('查看原圖'));
    await tester.pumpAndSettle();
    final original = tester.widget<Image>(
      find.descendant(
        of: find.byType(InteractiveViewer),
        matching: find.byType(Image),
      ),
    );
    expect((original.image as FileImage).file.path, imagePath);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('對應原文　$source'), findsOneWidget);
    await tester.tap(find.text('拆成兩筆'));
    await tester.pumpAndSettle();
    final second = find.ancestor(
      of: find.text('加入第 2 筆'),
      matching: find.byType(Card),
    );
    final category = find.descendant(
      of: second,
      matching: find.byType(DropdownButtonFormField<ItemKind>),
    );
    await tester.tap(category);
    await tester.pumpAndSettle();
    await tester.tap(find.text('備忘').last);
    await tester.pumpAndSettle();
    final body = find.descendant(
      of: second,
      matching: find.widgetWithText(TextFormField, '備忘內文'),
    );
    expect(tester.widget<TextFormField>(body).initialValue, source);
    await tester.enterText(body, '報告草稿放在課程平台第二週');
    await tester.enterText(
      find.descendant(
        of: second,
        matching: find.widgetWithText(TextFormField, '標題'),
      ),
      '草稿位置',
    );
    expect(await tester.runAsync(() => store.search('')), isEmpty);
    await tester.tap(find.text('確認加入（2）'));
    await committed;
    await tester.pumpAndSettle();
    final todo = (await tester.runAsync(() => store.onDate('2026-12-18')))!
        .single;
    final memo = (await tester.runAsync(store.memos))!.single;
    expect(todo.title, '交報告');
    expect(memo.title, '草稿位置');
    expect(memo.body, '報告草稿放在課程平台第二週');
    expect(memo.dueDate, isNull);
    expect(todo.importItemKey, isNotEmpty);
    expect(memo.importItemKey, isNotEmpty);
    expect(todo.importItemKey, isNot(memo.importItemKey));
  });
}
