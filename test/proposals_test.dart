import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:snapplan/items.dart';
import 'package:snapplan/proposals.dart';

Map<String, dynamic> item(
  String title, {
  String kind = 'event',
  String? clue,
  String? date,
  String? time,
}) => {
  'kind': kind,
  'title': title,
  'source_text': title,
  'date_text': clue,
  'due_date': date,
  'due_time': time,
  'time_hint': null,
};

Map<String, dynamic> response(List<Object?> items) => {
  'status': 'completed',
  'output': [
    {
      'type': 'function_call',
      'name': 'propose_items',
      'arguments': jsonEncode({'items': items}),
    },
  ],
};

Future<List<Proposal>> fromJson(Object? reply, {String text = '課程公告'}) =>
    ProposalService(
      post: (_, _, _) async => (status: 200, body: jsonEncode(reply)),
    ).propose(
      text: text,
      apiKey: 'test-only',
      baseDate: DateTime(2026, 11, 18),
    );

void main() {
  test(
    'Debug logs expose the request and parse outcome without authorization',
    () async {
      final originalPrint = debugPrint;
      final messages = <String>[];
      debugPrint = (message, {wrapWidth}) => messages.add(message ?? '');
      addTearDown(() => debugPrint = originalPrint);
      const key = 'test-private-key-snapplan';
      const text = '2026.11.26 23:59 交報告';
      var status = 200;
      final service = ProposalService(
        post: (_, _, _) async => (
          status: status,
          body: status == 200
              ? jsonEncode(
                  response([
                    item(
                      text,
                      clue: '2026.11.26 23:59',
                      date: '2026-11-26',
                      time: '23:59',
                    ),
                  ]),
                )
              : jsonEncode({
                  'error': {'message': 'Rejected $key'},
                }),
        ),
      );
      const context = 'test-batch 系統收圖';
      await service.propose(text: text, apiKey: key, logContext: context);
      status = 401;
      await expectLater(
        service.propose(text: text, apiKey: key, logContext: context),
        throwsA(isA<ProposalError>()),
      );
      final output = messages.join('\n');
      expect(messages, everyElement(startsWith('[SnapPlan][GPT][$context]')));
      expect(output, contains(text));
      expect(output, contains('"instructions"'));
      expect(output, contains('HTTP 200'));
      expect(output, contains('模型草稿（App 核對前）'));
      expect(output, contains('解析成功（1 筆）'));
      expect(output, contains('HTTP 401'));
      expect(output, contains('失敗'));
      expect(output, isNot(contains(key)));
      expect(output, isNot(contains('Authorization')));
    },
  );

  test(
    'empty OCR makes zero requests, nonempty OCR sends corrected text only',
    () async {
      var calls = 0;
      final service = ProposalService(
        post: (uri, key, payload) async {
          calls++;
          expect(uri.toString(), 'https://api.openai.com/v1/responses');
          expect(key, 'test-only');
          expect(payload['model'], 'gpt-6.2-sol');
          expect(payload['input'], '校對文字');
          expect(payload['parallel_tool_calls'], false);
          expect(payload['store'], false);
          expect(payload['tool_choice'], {
            'type': 'function',
            'name': 'propose_items',
          });
          final tool = (payload['tools'] as List).single;
          expect(tool['strict'], true);
          expect(
            jsonEncode(payload),
            isNot(
              anyOf(
                contains('input_image'),
                contains('base64'),
                contains('file:'),
              ),
            ),
          );
          return (status: 200, body: jsonEncode(response([])));
        },
      );
      Future<List<Proposal>> send(String text) => service.propose(
        text: text,
        apiKey: 'test-only',
        baseDate: DateTime(2026, 11, 18),
      );
      expect(await send('  \n'), isEmpty);
      expect(calls, 0);
      expect(await send('  校對文字  '), isEmpty);
      expect(calls, 1);
    },
  );

  test(
    'dates, unknown times and complete memo source survive parsing',
    () async {
      const text = '作業延到週五\n2026/11/23 考試 09:30\n下午兩點借書\n互斥、持有並等待、不可搶占、循環等待';
      final list = await fromJson(
        response([
          item('作業延到週五', clue: '週五', date: '2026-11-20'),
          item(
            '2026/11/23 考試 09:30',
            clue: '2026/11/23 考試 09:30',
            date: '2026-11-23',
            time: '09:30',
          ),
          item('下午兩點借書', time: '14:00'),
          {...item('參考資料', kind: 'memo'), 'source_text': '互斥、持有並等待、不可搶占、循環等待'},
        ]),
        text: text,
      );
      expect(list.map((p) => p.kind), [
        ItemKind.event,
        ItemKind.event,
        ItemKind.event,
        ItemKind.memo,
      ]);
      expect(list.first.dueDate, '2026-11-20');
      expect(list.first.dueTime, isNull);
      expect(list[1].dueTime, '09:30');
      expect(list[2].dueDate, isNull);
      expect(list[2].dateText, isNull);
      expect(list[2].dueTime, '14:00');
      expect(list.last.sourceText, '互斥、持有並等待、不可搶占、循環等待');
    },
  );

  test(
    'checks each event against its own OCR date evidence before scheduling',
    () async {
      const inputs = [
        '2026/12/18 交報告',
        '下週找助教討論，下午兩點',
        '下午兩點開會',
        '明天交作業',
        '12/18 報到',
        '2/30 報到',
        '2026/11/19 或 2026/11/20 交作業',
        '投影機轉接頭放在器材櫃',
      ];
      final results = await ProposalService(
        post: (_, _, _) async => (
          status: 200,
          body: jsonEncode(
            response([
              for (var i = 0; i < inputs.length; i++)
                item(
                  inputs[i],
                  kind: i == 7 ? 'memo' : 'event',
                  date: '2026-12-18',
                  time: [1, 2].contains(i) ? '14:00' : '00:00',
                  clue: switch (i) {
                    0 => '2026/12/18',
                    1 => inputs[1],
                    2 => '明天',
                    _ => null,
                  },
                ),
              item('2026/12/18 借書', date: '2026-12-18', clue: '2026/12/18'),
            ]),
          ),
        ),
      ).propose(text: inputs.join('\n'), apiKey: 'test-only');
      expect(results.first.dueDate, '2026-12-18');
      expect(results.first.dueTime, isNull);
      expect(results.skip(1).every((p) => p.dueDate == null), isTrue);
      expect(results[1].dateText, inputs[1]);
      expect(results[2].dateText, isNull);
      expect(results[2].dueTime, '14:00');
      expect(results.sublist(3, 7).every((p) => p.dateText != null), isTrue);
      expect(results[7].kind, ItemKind.memo);
      expect(results.last.dateText, isNull);
    },
  );

  test('only applicable heading or confirmed base supplies a year or publication date', () async {
    const text = '2026年課程公告\n12/18 繳交作業\n公告日期：2026/12/18\n明天下午開會';
    final results = await ProposalService(
      post: (_, _, _) async => (
        status: 200,
        body: jsonEncode(
          response([
            item('12/18 繳交作業', clue: '12/18', date: '2026-12-18'),
            item('明天下午開會', clue: '明天', date: '2026-12-19'),
          ]),
        ),
      ),
    ).propose(text: text, apiKey: 'test-only');
    expect(results.map((p) => p.dueDate), ['2026-12-18', '2026-12-19']);
  });

  test('a clock after a date stays separate, while ranges and alternatives require review', () async {
    const lines = [
      '2026/12/18 14:00 和助教討論',
      '2026/12/18-20 報到',
      '2026/12/18 或月底繳費',
      '開學那天交資料',
    ];
    final proposals = await fromJson(
      response([
        item(lines.first, clue: '2026/12/18 14:00', date: '2026-12-18'),
        for (final line in lines.skip(1)) item(line),
      ]),
      text: lines.join('\n'),
    );
    expect(proposals.first.dueDate, '2026-12-18');
    for (final proposal in proposals.skip(1)) {
      expect(proposal.dueDate, isNull);
      expect(proposal.dateText, isNotNull);
    }
  });

  test('the phone date resolves short and relative dates without requiring a clock', () async {
    final inputs = [
      item('11/20 讀深度學習', clue: '11/20', date: '2026-11-20'),
      item('下星期五要開會', clue: '下星期五', date: '2026-11-27'),
      item(
        '11/21 2:30 寫數學習題',
        clue: '11/21 2:30',
        date: '2026-11-21',
        time: '02:30',
      ),
      {
        ...item('|明天晚上洗車', clue: '明天晚上', date: '2026-11-21', time: '19:00'),
        'time_hint': '晚上',
      },
      item('100/10看國文考題', clue: '100/10'),
      item('等等寫期末考卷'),
      item('星期五開會', clue: '星期五', date: '2026-11-20'),
    ];
    var current = DateTime.utc(2026, 11, 20, 12, 20);
    final service = ProposalService(
      now: () => current,
      post: (_, _, payload) async {
        expect(
          payload['instructions'],
          contains('手機現在的本地時間為 ${dateKey(current)} 12:20:00（UTC+00:00，星期'),
        );
        return (status: 200, body: jsonEncode(response(inputs)));
      },
    );
    final text = [
      '12:20',
      ...inputs.map((item) => item['source_text']),
    ].join('\n');
    final friday = await service.propose(text: text, apiKey: 'test-only');
    expect(friday.map((p) => p.dueDate), [
      '2026-11-20',
      '2026-11-27',
      '2026-11-21',
      '2026-11-21',
      null,
      null,
      '2026-11-20',
    ]);
    expect(friday.map((p) => p.dueTime), [
      null,
      null,
      '02:30',
      null,
      null,
      null,
      null,
    ]);
    expect(friday[3].timeHint, '晚上');
    expect(friday[4].dateText, '100/10');
    expect(friday[5].dateText, isNull);
    current = DateTime.utc(2026, 11, 21, 12, 20);
    final saturday = await service.propose(text: text, apiKey: 'test-only');
    expect(saturday.last.dateText, '星期五');
    expect(saturday.last.dueDate, isNull);
    expect(saturday.first.dueDate, '2026-11-20');
  });

  test('selected evidence must support the dates and clocks without borrowing from another field', () async {
    const source = '開始時間 2026.11.11 13:00\n繳交期限 2026.11.26';
    final list = await fromJson(
      response([
        item(source, clue: '2026.11.26', date: '2026-11-26', time: '13:00'),
        item(source, clue: '2026.11.26', date: '2026-11-11'),
        item(source, clue: '2026.11.26 13:00', date: '2026-11-26'),
        item('另份作業', clue: '2026.11.26', date: '2026-11-26'),
        item(source, clue: '2026.11.26'),
      ]),
      text: '$source\n另份作業',
    );
    expect(list.first.dueDate, '2026-11-26');
    expect(list.first.dueTime, isNull);
    expect(list.skip(1).every((p) => p.dueDate == null), isTrue);
    expect(list[3].dateText, isNull);
  });

  test('a memo-only tool response preserves the complete note', () async {
    const source = '上課筆記：死結的四個必要條件是互斥、持有並等待、不可搶占、循環等待。';
    final proposals = await fromJson(
      response([
        {...item('死結的四個必要條件', kind: 'memo'), 'source_text': source},
      ]),
      text: source,
    );
    final memo = proposals.single;
    expect(memo.kind, ItemKind.memo);
    expect(memo.title, '死結的四個必要條件');
    expect(memo.sourceText, source);
    expect([memo.dueDate, memo.dueTime, memo.timeHint], [null, null, null]);
  });

  test('a rescheduled deadline in one tool item keeps the final date and both dates in its source', () async {
    const source = '11/18 交報告（已改到 11/20）';
    final proposals = await fromJson(
      response([
        {
          ...item('交報告', clue: '11/20', date: '2026-11-20'),
          'source_text': source,
        },
      ]),
      text: source,
    );
    final report = proposals.single;
    expect(report.kind, ItemKind.event);
    expect(report.dueDate, '2026-11-20');
    expect(report.sourceText, source);
  });

  test(
    'relative date uses the confirmed reference day and vague hours stay empty',
    () async {
      final result =
          await ProposalService(
            post: (_, _, _) async => (
              status: 200,
              body: jsonEncode(
                response([
                  {
                    ...item(
                      '明天下午交作業',
                      clue: '明天下午',
                      date: '2024-02-29',
                      time: '15:00',
                    ),
                    'time_hint': '明天下午',
                  },
                ]),
              ),
            ),
          ).propose(
            text: '明天下午交作業',
            apiKey: 'test-only',
            baseDate: DateTime(2024, 2, 28),
          );
      expect(result.single.dueDate, '2024-02-29');
      expect(result.single.dueTime, isNull);
      expect(result.single.timeHint, '明天下午');
    },
  );

  test('rejects truncated, refused and malformed responses ', () async {
    final duplicate = response([]);
    duplicate['output'] = [...duplicate['output'], ...duplicate['output']];
    final noTool = response([]);
    noTool['output'][0]['name'] = 'save_items';
    for (final malformed in [
      {'status': 'incomplete', 'output': []},
      {
        'status': 'completed',
        'output': [
          {
            'type': 'message',
            'content': [
              {'type': 'refusal'},
            ],
          },
        ],
      },
      {'status': 'completed', 'output': []},
      duplicate,
      noTool,
      response([item('錯時刻', time: '27:00')]),
      response([item('未知類別', kind: 'note')]),
      response([
        {...item('多餘欄位'), 'other': 1},
      ]),
      response([{}]),
    ]) {
      await expectLater(fromJson(malformed), throwsA(isA<ProposalError>()));
    }
  });

  test('network, timeout, invalid key and insufficient quota have distinct next steps', () async {
    final cases = <(ProposalPost, String)>[
      ((_, _, _) async => throw const SocketException('offline'), '確認網路'),
      ((_, _, _) async => throw TimeoutException('test timeout'), '逾時'),
      ((_, _, _) async => (status: 401, body: ''), '金鑰'),
      (
        (_, _, _) async =>
            (status: 429, body: '{"error":{"code":"insufficient_quota"}}'),
        '額度不足',
      ),
      ((_, _, _) async => (status: 429, body: ''), '稍後重試'),
    ];
    for (final (post, message) in cases) {
      await expectLater(
        ProposalService(
          post: post,
        ).propose(text: '課程公告', apiKey: 'test-only', baseDate: DateTime(2026)),
        throwsA(
          isA<ProposalError>().having(
            (e) => e.message,
            'message',
            contains(message),
          ),
        ),
      );
    }
  });
}
