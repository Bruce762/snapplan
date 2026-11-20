import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:snapplan/items.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  late Directory directory;
  late String path;
  late ItemStore store;

  setUpAll(sqfliteFfiInit);
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('snapplan_test_');
    path = '${directory.path}/items.db';
    store = ItemStore(factory: databaseFactoryFfi, path: path);
  });
  tearDown(() async {
    await store.close();
    store.dispose();
    await directory.delete(recursive: true);
  });

  test('reopens every manual item by ID without an import key', () async {
    const entries = [
      PlanItem(kind: ItemKind.event, title: '交報告', dueDate: '2026-12-18'),
      PlanItem(kind: ItemKind.event, title: '交報告', dueDate: '2026-12-18'),
      PlanItem(kind: ItemKind.event, title: '期末考', dueDate: '2026-12-20'),
      PlanItem(kind: ItemKind.memo, title: '器材位置', body: '放在器材櫃'),
    ];
    final ids = <int>[];
    for (final item in entries) {
      ids.add(await store.save(item));
    }
    expect(ids.toSet(), hasLength(entries.length));
    await store.close();
    for (var i = 0; i < entries.length; i++) {
      final saved = (await store.find(ids[i]))!;
      expect(saved.id, ids[i]);
      expect(saved.kind, entries[i].kind);
      expect(saved.title, entries[i].title);
      expect(saved.dueDate, entries[i].dueDate);
      expect(saved.body, entries[i].body);
      expect(saved.importItemKey, isNull);
    }
  });

  test(
    'bulk deletion removes only the selected IDs and refreshes once',
    () async {
      final first = await store.save(
        PlanItem(
          kind: ItemKind.event,
          title: '同名事項',
          dueDate: '2026-12-18',
          reminderAt: DateTime(2026, 12, 18, 16),
        ),
      );
      final memo = await store.save(
        const PlanItem(kind: ItemKind.memo, title: '同名事項'),
      );
      final kept = await store.save(
        const PlanItem(kind: ItemKind.memo, title: '同名事項'),
      );
      var updates = 0;
      store.addListener(() => updates++);
      expect(await store.deleteMany([first, memo, first]), 2);
      expect(updates, 1);
      expect(await store.reminders(), isEmpty);
      expect((await store.search('同名事項')).single.id, kept);
      expect(await store.deleteMany([first, memo]), 0);
      expect(updates, 1);
    },
  );

  test(
    'same-title events survive restart and move independently by ID',
    () async {
      const report = PlanItem(
        kind: ItemKind.event,
        title: '  交報告  ',
        dueDate: '2026-12-18',
      );
      final first = await store.save(report);
      final second = await store.save(report);
      await store.setCompleted(first, true);
      await store.close();

      expect((await store.find(first))!.isCompleted, isTrue);
      expect((await store.find(second))!.isCompleted, isFalse);
      await store.setCompleted(first, false);
      expect((await store.find(first))!.isCompleted, isFalse);
      await store.save(
        PlanItem(
          id: first,
          kind: ItemKind.event,
          title: '交報告',
          dueDate: '2026-12-19',
        ),
      );
      expect((await store.onDate('2026-12-18')).map((i) => i.id), [second]);
      expect((await store.onDate('2026-12-19')).single.id, first);
      await store.delete(first);
      expect(await store.find(first), isNull);
      expect((await store.find(second))!.title, '交報告');
      expect((await store.find(second))!.dueTime, isNull);
    },
  );

  test(
    'memos have no schedule and hints can be incorporated into their text',
    () async {
      final body = memoBodyWithHints('下週找助教討論，下午兩點', ['下週', '14:00', '14:00']);
      expect(body, '下週找助教討論，下午兩點\n14:00');
      final id = await store.save(
        PlanItem(
          kind: ItemKind.memo,
          title: '找助教',
          body: body,
          dueDate: '2026-12-18',
          dueTime: '14:00',
          isCompleted: true,
          reminderAt: DateTime(2026, 12, 17),
        ),
      );
      await store.setCompleted(id, true);
      await store.close();
      final memo = (await store.memos()).single;
      expect(memo.body, body);
      expect(memo.isCompleted, isFalse);
      expect(memo.dueDate, isNull);
      expect(memo.dueTime, isNull);
      expect(memo.reminderAt, isNull);
      expect(await store.onDate('2026-12-18'), isEmpty);
      expect(await store.reminders(), isEmpty);
    },
  );

  test(
    'upcoming includes tomorrow through day three across year-end',
    () async {
      for (final date in [
        '2026-12-30',
        '2026-12-31',
        '2027-01-02',
        '2027-01-03',
      ]) {
        await store.save(
          PlanItem(kind: ItemKind.event, title: date, dueDate: date),
        );
      }
      final done = await store.save(
        const PlanItem(
          kind: ItemKind.event,
          title: '已完成',
          dueDate: '2027-01-01',
        ),
      );
      await store.setCompleted(done, true);
      expect((await store.upcoming('2026-12-30')).map((i) => i.title), [
        '2026-12-31',
        '2027-01-02',
      ]);
    },
  );

  test(
    'search matches titles and memo bodies literally and filters by kind',
    () async {
      await store.save(
        const PlanItem(
          kind: ItemKind.event,
          title: '向助教借轉接頭',
          dueDate: '2026-12-18',
        ),
      );
      await store.save(
        const PlanItem(
          kind: ItemKind.memo,
          title: '器材',
          body: '轉接頭放在器材櫃，數量 10%',
        ),
      );
      await store.save(
        const PlanItem(
          kind: ItemKind.event,
          title: '上課',
          body: '轉接頭',
          dueDate: '2026-12-19',
        ),
      );
      expect(await store.search('轉接頭'), hasLength(2));
      expect(
        (await store.search('轉接頭', kind: ItemKind.memo)).single.title,
        '器材',
      );
      expect(await store.search(' % '), hasLength(1));
      expect(
        (await store.search(
          '',
          kind: ItemKind.event,
        )).map((item) => item.title),
        ['上課', '向助教借轉接頭'],
      );
    },
  );

  test('failed confirmation rolls back the batch and concurrent retries insert it once', () async {
    const first = PlanItem(
      kind: ItemKind.event,
      title: '交報告',
      dueDate: '2026-12-18',
      importItemKey: 'batch-a/1',
    );
    const second = PlanItem(
      kind: ItemKind.event,
      title: '交報告',
      dueDate: '2026-12-18',
      importItemKey: 'batch-a/2',
    );
    const batch = [first, second];
    var notifications = 0;
    store.addListener(() => notifications++);
    expect(await store.search(''), isEmpty);
    final db = await databaseFactoryFfi.openDatabase(path);
    await db.execute('''
      CREATE TRIGGER reject_second BEFORE INSERT ON items
      WHEN NEW.import_item_key = 'batch-a/2'
      BEGIN SELECT RAISE(ABORT, 'simulated write failure'); END
    ''');
    await expectLater(
      store.saveImported(batch),
      throwsA(isA<DatabaseException>()),
    );
    expect(await store.search(''), isEmpty);
    expect(notifications, 0);
    await db.execute('DROP TRIGGER reject_second');

    final results = await Future.wait([
      store.saveImported(batch),
      store.saveImported(batch),
    ]);
    expect(results.map((list) => list.length), unorderedEquals([2, 0]));
    expect(notifications, 1);
    final saved = (await store.search('')).first;
    await store.save(PlanItem(id: saved.id, kind: ItemKind.memo, title: '已編修'));
    expect(await store.saveImported(batch), isEmpty);
    expect(await store.search(''), hasLength(2));
    expect((await store.find(saved.id!))!.importItemKey, saved.importItemKey);
  });

  test('empty and invalid inputs never create items', () async {
    expect(await store.saveImported([]), isEmpty);
    await expectLater(
      store.save(const PlanItem(kind: ItemKind.memo, title: '　 ')),
      throwsFormatException,
    );
    await expectLater(
      store.saveImported([const PlanItem(kind: ItemKind.event, title: '草稿')]),
      throwsFormatException,
    );
    await expectLater(
      store.save(
        const PlanItem(
          kind: ItemKind.event,
          title: '錯誤日期',
          dueDate: '2026-02-29',
        ),
      ),
      throwsFormatException,
    );
    await expectLater(
      store.save(
        const PlanItem(
          kind: ItemKind.event,
          title: '錯誤時間',
          dueDate: '2026-03-01',
          dueTime: '24:00',
        ),
      ),
      throwsFormatException,
    );
    await expectLater(
      store.save(const PlanItem(kind: ItemKind.event, title: '沒有日期')),
      throwsFormatException,
    );
    expect(await store.search(''), isEmpty);
  });

  Future<Database> legacy(int version) => databaseFactoryFfi.openDatabase(
    path,
    options: OpenDatabaseOptions(
      version: version,
      onCreate: (db, _) async {
        await db.execute('''
          CREATE TABLE items (
            id INTEGER PRIMARY KEY AUTOINCREMENT, kind TEXT, title TEXT, body TEXT,
            due_date TEXT, due_time TEXT, time_hint TEXT, is_completed INTEGER,
            import_item_key TEXT UNIQUE
          )
        ''');
        await db.execute(
          'CREATE INDEX items_by_date ON items(due_date, is_completed)',
        );
        if (version >= 2) {
          await db.execute('ALTER TABLE items ADD COLUMN reminder_at INTEGER');
        }
      },
    ),
  );

  for (final version in [1, 2]) {
    test(
      'opening version $version migrates without losing identities, text or timing',
      () async {
        final old = await legacy(version);
        final at = DateTime(2026, 12, 18, 11);
        final scheduled = await old.insert('items', {
          'kind': 'todo',
          'title': '交報告',
          'body': '原文',
          'due_date': '2026-12-18',
          'due_time': '12:00',
          'time_hint': '中午',
          'is_completed': 1,
          'import_item_key': 'old/1',
          if (version == 2) 'reminder_at': at.millisecondsSinceEpoch,
        });
        final datedEvent = await old.insert('items', {
          'kind': 'event',
          'title': '交報告',
          'due_date': '2026-12-18',
          'is_completed': 0,
        });
        final undated = await old.insert('items', {
          'kind': 'todo',
          'title': '交報告',
          'time_hint': '下午',
          'body': '原筆記',
          'due_time': '14:00',
          'is_completed': 1,
          'import_item_key': 'old/2',
          if (version == 2) 'reminder_at': at.millisecondsSinceEpoch,
        });
        final invalid = await old.insert('items', {
          'kind': 'event',
          'title': '討論',
          'due_date': '2026-02-30',
          'time_hint': '下週',
        });
        final unscheduled = await old.insert('items', {
          'kind': 'event',
          'title': '另約時間',
        });
        final note = await old.insert('items', {
          'kind': 'memo',
          'title': '備忘',
          'body': '12/18 的筆記',
        });
        final deleted = await old.insert('items', {
          'kind': 'todo',
          'title': '已刪除',
        });
        await old.delete('items', where: 'id = ?', whereArgs: [deleted]);
        await old.close();

        expect((await store.onDate('2026-12-18')).map((item) => item.id), [
          datedEvent,
          scheduled,
        ]);
        final event = (await store.find(scheduled))!;
        expect(event.kind, ItemKind.event);
        expect(event.title, '交報告');
        expect(event.body, '原文');
        expect(event.dueTime, '12:00');
        expect(event.timeHint, '中午');
        expect(event.isCompleted, isTrue);
        expect(event.importItemKey, 'old/1');
        expect(event.reminderAt, version == 2 ? at : isNull);
        expect(await store.reminders(), isEmpty);
        await store.setCompleted(scheduled, false);
        if (version == 2) {
          expect((await store.reminders()).single.id, scheduled);
        }
        final memo = (await store.find(undated))!;
        expect(memo.kind, ItemKind.memo);
        expect(memo.importItemKey, 'old/2');
        expect(memo.body, contains('原筆記'));
        expect(memo.body, contains('下午'));
        expect(memo.body, contains('14:00'));
        expect(memo.body, contains('已完成'));
        expect(memo.reminderAt, isNull);
        expect((await store.find(invalid))!.body, contains('2026-02-30'));
        expect((await store.find(invalid))!.body, contains('下週'));
        expect((await store.find(note))!.body, '12/18 的筆記');
        expect(
          (await store.memos()).map((item) => item.id),
          unorderedEquals([note, undated, invalid, unscheduled]),
        );
        await store.close();
        expect(await store.search(''), hasLength(6));
        expect(
          await store.saveImported([
            const PlanItem(
              kind: ItemKind.memo,
              title: '重試',
              importItemKey: 'old/1',
            ),
          ]),
          isEmpty,
        );
        final next = await store.save(
          const PlanItem(kind: ItemKind.memo, title: '新備忘'),
        );
        expect(next, greaterThan(deleted));
      },
    );
  }

  test(
    'failed upgrade rolls back rows, version and table rename before retry',
    () async {
      final old = await legacy(2);
      await old.insert('items', {'kind': 'todo', 'title': '保留'});
      final bad = await old.insert('items', {'kind': 'todo', 'title': ''});
      await old.close();
      await expectLater(store.search(''), throwsA(isA<DatabaseException>()));
      final retry = await databaseFactoryFfi.openDatabase(path);
      expect(await retry.getVersion(), 2);
      expect((await retry.query('items')).map((row) => row['kind']), [
        'todo',
        'todo',
      ]);
      await retry.update(
        'items',
        {'title': '已修復'},
        where: 'id = ?',
        whereArgs: [bad],
      );
      await retry.close();
      expect(await store.memos(), hasLength(2));
    },
  );

  test(
    'v3 SQLite constraints reject rows which bypass Dart validation',
    () async {
      await store.memos();
      final db = await databaseFactoryFfi.openDatabase(path);
      for (final row in [
        {'kind': 'todo'},
        {'kind': 'event'},
        {'kind': 'event', 'due_date': '2026-02-30'},
        {'kind': 'event', 'due_date': '2026-12-18', 'due_time': '24:00'},
        {'kind': 'memo', 'due_date': '2026-12-18'},
        {'kind': 'memo', 'due_time': '14:00'},
        {'kind': 'memo', 'reminder_at': 1},
      ]) {
        await expectLater(
          db.insert('items', {'title': '資料庫驗證', ...row}),
          throwsA(isA<DatabaseException>()),
        );
      }
      expect(await store.search(''), isEmpty);
    },
  );

  test('reminder timing handles timed, date-only and undated items', () {
    const advance = Duration(hours: 3);
    expect(
      reminderFor(dueDate: '2026-12-18', dueTime: '01:30', advance: advance),
      DateTime(2026, 12, 17, 22, 30),
    );
    expect(
      reminderFor(dueDate: '2026-12-18', dueTime: null, advance: advance),
      isNull,
    );
    expect(
      reminderFor(
        dueDate: '2026-12-18',
        dueTime: null,
        advance: advance,
        dateOnlyReminderTime: '08:15',
      ),
      DateTime(2026, 12, 18, 8, 15),
    );
    expect(
      reminderFor(dueDate: null, dueTime: '10:00', advance: advance),
      isNull,
    );
    expect(isValidDate('2028-02-29'), isTrue);
    expect(isValidDate('2026-02-29'), isFalse);
    expect(isValidTime('23:59'), isTrue);
    expect(isValidTime('24:00'), isFalse);
  });
}
