import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';

enum ItemKind {
  event('行程'),
  memo('備忘');

  const ItemKind(this.label);
  final String label;
}

String dateKey(DateTime date) =>
    '${date.year.toString().padLeft(4, '0')}-'
    '${date.month.toString().padLeft(2, '0')}-'
    '${date.day.toString().padLeft(2, '0')}';

bool isValidDate(String value) {
  if (value.length != 10) return false;
  final date = DateTime.tryParse(value);
  return date != null && dateKey(date) == value;
}

DateTime _parseDate(String value) {
  if (!isValidDate(value)) {
    throw FormatException('請輸入有效日期（YYYY-MM-DD）', value);
  }
  return DateTime.parse(value);
}

final _clockPattern = RegExp(r'^([01]\d|2[0-3]):[0-5]\d$');

bool isValidTime(String value) => _clockPattern.hasMatch(value);

void _checkTime(String value) {
  if (!isValidTime(value)) {
    throw FormatException('請輸入有效時間（HH:mm）', value);
  }
}

String memoBodyWithHints(String body, Iterable<String?> hints) {
  var result = body;
  for (final hint in hints) {
    final text = hint?.trim();
    if (text != null && text.isNotEmpty && !result.contains(text)) {
      result = result.isEmpty ? text : '$result\n$text';
    }
  }
  return result;
}

DateTime? reminderFor({
  required String? dueDate,
  required String? dueTime,
  required Duration advance,
  String? dateOnlyReminderTime,
}) {
  final clock = dueTime ?? dateOnlyReminderTime;
  if (dueDate == null || clock == null) return null;
  final day = _parseDate(dueDate);
  _checkTime(clock);
  final at = DateTime(
    day.year,
    day.month,
    day.day,
    int.parse(clock.substring(0, 2)),
    int.parse(clock.substring(3)),
  );
  return dueTime == null ? at : at.subtract(advance);
}

class PlanItem {
  const PlanItem({
    this.id,
    required this.kind,
    required this.title,
    this.body = '',
    this.dueDate,
    this.dueTime,
    this.timeHint,
    this.isCompleted = false,
    this.importItemKey,
    this.reminderAt,
  });

  final int? id;
  final ItemKind kind;
  final String title;
  final String body;
  final String? dueDate;
  final String? dueTime;
  final String? timeHint;
  final bool isCompleted;
  final String? importItemKey;
  final DateTime? reminderAt;

  factory PlanItem._fromRow(Map<String, Object?> row) {
    final reminder = row['reminder_at'] as int?;
    return PlanItem(
      id: row['id'] as int,
      kind: ItemKind.values.byName(row['kind'] as String),
      title: row['title'] as String,
      body: row['body'] as String? ?? '',
      dueDate: row['due_date'] as String?,
      dueTime: row['due_time'] as String?,
      timeHint: row['time_hint'] as String?,
      isCompleted: row['is_completed'] == 1,
      importItemKey: row['import_item_key'] as String?,
      reminderAt: reminder == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(reminder),
    );
  }

  Map<String, Object?> _toRow() {
    if (title.trim().isEmpty) throw const FormatException('請輸入標題');
    if (importItemKey != null && importItemKey!.trim().isEmpty) {
      throw const FormatException('匯入識別碼不可空白');
    }
    final date = kind == ItemKind.memo ? null : dueDate;
    if (kind == ItemKind.event && date == null) {
      throw const FormatException('行程必須有日期');
    }
    final time = kind == ItemKind.event ? dueTime : null;
    if (date != null) _parseDate(date);
    if (time != null) _checkTime(time);
    return {
      'kind': kind.name,
      'title': title.trim(),
      'body': body,
      'due_date': date,
      'due_time': time,
      'time_hint': kind == ItemKind.event ? timeHint : null,
      'is_completed': kind == ItemKind.event && isCompleted ? 1 : 0,
      'import_item_key': importItemKey,
      'reminder_at': date == null ? null : reminderAt?.millisecondsSinceEpoch,
    };
  }
}

class ItemStore extends ChangeNotifier {
  ItemStore({this._factory, String? path}) : _path = path ?? 'snapplan.db';

  final DatabaseFactory? _factory;
  final String _path;
  Future<Database>? _opening;
  Future<Database> get _database => _opening ??= _open();

  Future<Database> _open() async {
    try {
      return await (_factory ?? databaseFactory).openDatabase(
        _path,
        options: OpenDatabaseOptions(
          version: 3,
          onCreate: (db, _) async {
            await _createTable(db);
            await _createIndex(db);
          },
          onUpgrade: (db, from, _) => _upgradeToV3(db),
        ),
      );
    } catch (_) {
      _opening = null;
      rethrow;
    }
  }

  static Future<void> _createTable(Database db) => db.execute('''
    CREATE TABLE items (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      kind TEXT NOT NULL CHECK (kind IN ('event', 'memo')),
      title TEXT NOT NULL CHECK (length(trim(title)) > 0),
      body TEXT NOT NULL DEFAULT '',
      due_date TEXT,
      due_time TEXT CHECK (due_time IS NULL OR
        (due_time GLOB '[0-2][0-9]:[0-5][0-9]' AND due_time <= '23:59')),
      time_hint TEXT,
      is_completed INTEGER NOT NULL DEFAULT 0 CHECK (is_completed IN (0, 1)),
      import_item_key TEXT UNIQUE,
      reminder_at INTEGER,
      CHECK (
        (kind = 'event' AND due_date IS NOT NULL AND length(due_date) = 10
          AND date(due_date, '+0 days') IS due_date)
        OR (kind = 'memo' AND due_date IS NULL AND due_time IS NULL
          AND time_hint IS NULL AND reminder_at IS NULL AND is_completed = 0)
      )
    )
  ''');

  static Future<void> _createIndex(Database db) =>
      db.execute('CREATE INDEX items_by_date ON items(due_date, is_completed)');

  static Future<void> _upgradeToV3(Database db) async {
    // sqflite opens the upgrade callback inside one transaction.
    await db.execute('ALTER TABLE items RENAME TO legacy_items');
    await _createTable(db);
    int? lastId;
    while (true) {
      final rows = await db.query(
        'legacy_items',
        where: lastId == null ? null : 'id > ?',
        whereArgs: lastId == null ? null : [lastId],
        orderBy: 'id',
        limit: 250,
      );
      if (rows.isEmpty) break;
      final batch = db.batch();
      for (final row in rows) {
        batch.insert('items', _migrateRow(row));
      }
      await batch.commit(noResult: true);
      lastId = rows.last['id'] as int;
    }
    // Preserve the ID high-water mark even if the last item had been deleted.
    final sequence = await db.query(
      'sqlite_sequence',
      columns: ['seq'],
      where: 'name = ?',
      whereArgs: ['legacy_items'],
    );
    if (sequence.isNotEmpty) {
      await db.delete(
        'sqlite_sequence',
        where: 'name = ?',
        whereArgs: ['items'],
      );
      await db.insert('sqlite_sequence', {
        'name': 'items',
        'seq': sequence.single['seq'],
      });
    }
    await db.execute('DROP TABLE legacy_items');
    await _createIndex(db);
  }

  static Map<String, Object?> _migrateRow(Map<String, Object?> row) {
    final date = row['due_date'] as String?;
    final time = row['due_time'] as String?;
    final hint = row['time_hint'] as String?;
    final completed = row['is_completed'] == 1;
    final event = row['kind'] != 'memo' && date != null && isValidDate(date);
    final validTime = time != null && isValidTime(time);
    final body = row['body'] as String? ?? '';
    return {
      'id': row['id'],
      'kind': event ? 'event' : 'memo',
      'title': row['title'],
      'body': event
          ? body
          : memoBodyWithHints(body, [
              date,
              hint,
              time,
              if (completed) '原事項已完成',
            ]),
      'due_date': event ? date : null,
      'due_time': event && validTime ? time : null,
      'time_hint': event && time != null && !validTime
          ? memoBodyWithHints(hint ?? '', [time])
          : (event ? hint : null),
      'is_completed': event && completed ? 1 : 0,
      'import_item_key': row['import_item_key'],
      'reminder_at': event ? row['reminder_at'] : null,
    };
  }

  Future<int> save(PlanItem item) async {
    final values = item._toRow();
    final db = await _database;
    var id = item.id;
    if (id == null) {
      id = await db.insert('items', values);
    } else {
      // Preserve the draft's identity when editing its saved contents.
      values.remove('import_item_key');
      final changed = await db.update(
        'items',
        values,
        where: 'id = ?',
        whereArgs: [id],
      );
      if (changed == 0) throw StateError('這筆事項已刪除');
    }
    notifyListeners();
    return id;
  }

  /// Returns only rows inserted by this confirmation. A replay is a no-op.
  Future<List<PlanItem>> saveImported(List<PlanItem> selected) async {
    if (selected.isEmpty) return [];
    final db = await _database;
    final added = await db.transaction((tx) async {
      final inserted = <PlanItem>[];
      for (final item in selected) {
        final key = item.importItemKey;
        if (key == null || key.trim().isEmpty) {
          throw const FormatException('匯入的草稿需要固定識別碼');
        }
        final existing = await tx.query(
          'items',
          columns: ['id'],
          where: 'import_item_key = ?',
          whereArgs: [key],
          limit: 1,
        );
        if (existing.isNotEmpty) continue;
        final values = item._toRow();
        final id = await tx.insert('items', values);
        inserted.add(PlanItem._fromRow({...values, 'id': id}));
      }
      return inserted;
    });
    if (added.isNotEmpty) notifyListeners();
    return added;
  }

  Future<void> setCompleted(int id, bool completed) async {
    final db = await _database;
    final changed = await db.update(
      'items',
      {'is_completed': completed ? 1 : 0},
      where: "id = ? AND kind = 'event'",
      whereArgs: [id],
    );
    if (changed != 0) notifyListeners();
  }

  Future<void> delete(int id) async {
    await deleteMany([id]);
  }

  Future<int> deleteMany(Iterable<int> itemIds) async {
    final ids = itemIds.toSet();
    if (ids.isEmpty) return 0;
    final db = await _database;
    final deleted = await db.transaction((tx) async {
      var count = 0;
      for (final id in ids) {
        count += await tx.delete('items', where: 'id = ?', whereArgs: [id]);
      }
      return count;
    });
    if (deleted != 0) notifyListeners();
    return deleted;
  }

  Future<PlanItem?> find(int id) async {
    final items = await _query('id = ?', [id]);
    return items.firstOrNull;
  }

  Future<List<PlanItem>> _query(
    String where,
    List<Object?> args, {
    String orderBy = 'id DESC',
  }) async {
    final db = await _database;
    final rows = await db.query(
      'items',
      where: where,
      whereArgs: args,
      orderBy: orderBy,
    );
    return rows.map(PlanItem._fromRow).toList();
  }

  Future<List<PlanItem>> onDate(String date) => _query(
    "due_date = ? AND kind = 'event'",
    [date],
    orderBy: 'is_completed, due_time IS NULL, due_time, id',
  );

  Future<List<PlanItem>> upcoming(String today) {
    final start = _parseDate(today);
    final last = DateTime(start.year, start.month, start.day + 3);
    return _query(
      "due_date > ? AND due_date <= ? AND is_completed = 0 AND kind = 'event'",
      [today, dateKey(last)],
      orderBy: 'due_date, due_time IS NULL, due_time, id',
    );
  }

  Future<List<PlanItem>> memos() => _query("kind = 'memo'", []);

  Future<List<PlanItem>> search(String query, {ItemKind? kind}) {
    final text = query.trim();
    final where = <String>[];
    final args = <Object?>[];
    if (kind != null) {
      where.add('kind = ?');
      args.add(kind.name);
    }
    if (text.isNotEmpty) {
      // instr matches literal characters, including '%' and '_' entered in the UI.
      where.add(
        "(instr(lower(title), lower(?)) > 0 OR "
        "(kind = 'memo' AND instr(lower(body), lower(?)) > 0))",
      );
      args.addAll([text, text]);
    }
    return _query(where.isEmpty ? '1 = 1' : where.join(' AND '), args);
  }

  Future<List<PlanItem>> reminders() => _query(
    "reminder_at IS NOT NULL AND is_completed = 0 AND due_date IS NOT NULL AND kind = 'event'",
    [],
    orderBy: 'reminder_at, id',
  );

  Future<void> close() async {
    final opening = _opening;
    if (opening != null) await (await opening).close();
    _opening = null;
  }
}
