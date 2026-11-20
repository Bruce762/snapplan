import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:snapplan/device_services.dart';
import 'package:snapplan/image_text.dart';
import 'package:snapplan/import_flow.dart';
import 'package:snapplan/items.dart';
import 'package:snapplan/main.dart';
import 'package:snapplan/settings.dart';

class _TestDevice extends DeviceServices {
  String? key;
  final pickRequests = <bool>[];

  @override
  Future<String?> pickImage({required bool camera}) async {
    pickRequests.add(camera);
    if (camera) throw StateError('denied');
    return null;
  }

  @override
  Future<String?> readApiKey() async => key;
  @override
  Future<void> writeApiKey(String value) async {
    key = value;
  }

  @override
  Future<void> deleteApiKey() async {
    key = null;
  }

  @override
  Future<void> startSharing(
    void Function(String path) onImage, {
    void Function(String message)? onError,
  }) async {}
  @override
  void stopSharing() {}
  @override
  void watchReminders(ItemStore store) {}
  @override
  Future<bool> requestNotifications() async => true;
}

// Test the interaction independently of the platform database and its I/O queue.
class _MemoryItems extends ItemStore {
  final rows = <int, PlanItem>{};
  int _nextId = 1;

  @override
  Future<int> save(PlanItem item) async {
    final id = item.id ?? _nextId++;
    rows[id] = PlanItem(
      id: id,
      kind: item.kind,
      title: item.title,
      dueDate: item.dueDate,
      dueTime: item.dueTime,
      reminderAt: item.reminderAt,
      body: item.body,
      timeHint: item.timeHint,
      importItemKey: item.importItemKey,
      isCompleted: item.isCompleted,
    );
    notifyListeners();
    return id;
  }

  @override
  Future<int> deleteMany(Iterable<int> ids) async {
    var count = 0;
    for (final id in ids) {
      if (rows.remove(id) != null) count++;
    }
    if (count > 0) notifyListeners();
    return count;
  }

  @override
  Future<List<PlanItem>> onDate(String date) async =>
      rows.values.where((item) => item.dueDate == date).toList();

  @override
  Future<List<PlanItem>> upcoming(String today) async => rows.values
      .where(
        (item) => item.dueDate != null && item.dueDate!.compareTo(today) > 0,
      )
      .toList();

  @override
  Future<List<PlanItem>> memos() async =>
      rows.values.where((item) => item.kind == ItemKind.memo).toList();

  @override
  Future<List<PlanItem>> search(String query, {ItemKind? kind}) async => rows
      .values
      .where(
        (item) =>
            (kind == null || item.kind == kind) &&
            (item.title.contains(query) || item.body.contains(query)),
      )
      .toList();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ItemStore store;
  late AppPreferences prefs;
  late _TestDevice device;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = AppPreferences(await SharedPreferences.getInstance());
    store = _MemoryItems();
    device = _TestDevice();
    await store.memos();
  });
  tearDown(() async {
    await store.close();
    prefs.dispose();
  });

  Future<void> openApp(WidgetTester tester) async {
    await tester.pumpWidget(MyApp(store: store, prefs: prefs, device: device));
    await tester.pumpAndSettle();
  }

  Future<void> saveEditor(WidgetTester tester) async {
    final save = find.text('儲存');
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();
  }

  for (final kind in [ItemKind.event, ItemKind.memo]) {
    testWidgets('${kind.label}支援長按多選及確認刪除', (tester) async {
      final date = kind == ItemKind.event ? dateKey(DateTime.now()) : null;
      final ids = [
        for (final name in ['第一筆', '第二筆', '保留這筆'])
          await store.save(PlanItem(kind: kind, title: name, dueDate: date)),
      ];
      await openApp(tester);
      if (kind == ItemKind.memo) {
        await tester.tap(find.text('備忘'));
        await tester.pumpAndSettle();
      }
      await tester.longPress(find.text('第一筆'));
      await tester.pumpAndSettle();
      expect(find.text('已選 1 筆'), findsOneWidget);
      await tester.tap(find.text('第二筆'));
      await tester.pumpAndSettle();
      expect(find.text('已選 2 筆'), findsOneWidget);
      final remove = find.byTooltip('刪除所選事項');
      await tester.tap(remove);
      await tester.pumpAndSettle();
      expect(find.text('刪除這 2 筆事項？'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect((await store.search('')).length, 3);
      expect(find.text('已選 2 筆'), findsOneWidget);
      await tester.tap(remove);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, '刪除'));
      await tester.pumpAndSettle();
      expect((await store.search('')).single.id, ids.last);
      expect(find.text('第一筆'), findsNothing);
      expect(find.text('第二筆'), findsNothing);
      expect(find.text('保留這筆'), findsOneWidget);
      expect(find.byTooltip('取消選取'), findsNothing);
    });
  }

  testWidgets('行程首頁按日期顯示，未指定時刻標為時間未定，備忘在另一分頁', (tester) async {
    final today = dateKey(DateTime.now());
    await store.save(
      PlanItem(kind: ItemKind.event, title: '交作業', dueDate: today),
    );
    await store.save(
      PlanItem(kind: ItemKind.event, title: '課堂討論', dueDate: today),
    );
    await store.save(const PlanItem(kind: ItemKind.memo, title: '借充電線'));
    await openApp(tester);

    final nav = tester.widget<NavigationBar>(find.byType(NavigationBar));
    expect(nav.selectedIndex, 0);
    expect(
      nav.destinations.whereType<NavigationDestination>().map((d) => d.label),
      ['行程', '備忘', '拍照', '設定'],
    );
    expect(find.text('今日行程'), findsOneWidget);
    expect(find.text('交作業'), findsOneWidget);
    expect(find.text('課堂討論'), findsOneWidget);
    expect(find.text('借充電線'), findsNothing);
    expect(find.textContaining('時間未定'), findsNWidgets(2));
    expect(find.text('未排日期'), findsNothing);
    await tester.tap(find.text('備忘'));
    await tester.pumpAndSettle();
    expect(find.text('借充電線'), findsOneWidget);
    expect(find.text('課堂討論'), findsNothing);
    expect(find.byType(Checkbox), findsNothing);
  });

  testWidgets('新增行程、改期、切換日期並勾選完成', (tester) async {
    await openApp(tester);
    final today = DateUtils.dateOnly(DateTime.now());
    final day = DateTime(
      today.year,
      today.month,
      today.day + (today.weekday == DateTime.sunday ? -1 : 1),
    );
    await tester.tap(find.byTooltip('新增行程'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField).first, '交期末報告');
    await saveEditor(tester);
    expect(find.text('交期末報告'), findsOneWidget);

    await tester.tap(find.text('交期末報告'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(dateKey(today)));
    await tester.pumpAndSettle();
    tester
        .widget<CalendarDatePicker>(find.byType(CalendarDatePicker))
        .onDateChanged(day);
    await tester.pump();
    await tester.tap(find.text('確定'));
    await tester.pumpAndSettle();
    await saveEditor(tester);
    expect(await store.onDate(dateKey(today)), isEmpty);
    await tester.tap(find.byKey(ValueKey('day-${dateKey(day)}')));
    await tester.pumpAndSettle();
    expect(find.text('交期末報告'), findsOneWidget);
    await tester.tap(find.text('交期末報告'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('已完成'));
    await tester.tap(find.text('已完成'));
    await saveEditor(tester);
    expect((await store.onDate(dateKey(day))).single.isCompleted, isTrue);
    expect(find.text('交期末報告'), findsOneWidget);
  });

  testWidgets('清除行程日期，儲存時轉為同一筆備忘並保留原文與時刻', (tester) async {
    final today = dateKey(DateTime.now());
    final id = await store.save(
      PlanItem(
        kind: ItemKind.event,
        title: '找助教討論',
        body: '下週找助教討論，下午兩點',
        dueDate: today,
        dueTime: '14:00',
        timeHint: '下週',
        reminderAt: DateTime.parse('${today}T13:00'),
        importItemKey: 'original-discussion',
      ),
    );
    await openApp(tester);
    await tester.tap(find.text('找助教討論'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('清除日期'));
    await tester.pumpAndSettle();
    expect(find.text('將存為備忘'), findsOneWidget);
    await saveEditor(tester);
    expect(await store.onDate(today), isEmpty);
    final saved = (await store.memos()).single;
    expect(saved.id, id);
    expect(saved.importItemKey, 'original-discussion');
    expect(saved.body, contains('下週找助教討論，下午兩點'));
    expect(saved.body, contains('14:00'));
    expect(saved.dueTime, isNull);
    expect(saved.reminderAt, isNull);
    await tester.tap(find.text('備忘'));
    await tester.pumpAndSettle();
    expect(find.text('找助教討論'), findsOneWidget);
  });

  testWidgets('從兩個入口搜尋備忘內文並篩選，返回時保留原本分頁', (tester) async {
    await store.save(
      const PlanItem(
        kind: ItemKind.event,
        title: '向助教借轉接頭',
        dueDate: '2026-12-18',
      ),
    );
    await store.save(
      const PlanItem(kind: ItemKind.memo, title: '實驗室筆記', body: '轉接頭放在器材櫃'),
    );
    await openApp(tester);
    for (final tab in ['行程', '備忘']) {
      await tester.tap(
        find.descendant(
          of: find.byType(NavigationBar),
          matching: find.text(tab),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('搜尋事項'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '轉接頭');
      await tester.pumpAndSettle();
      expect(find.text('向助教借轉接頭'), findsOneWidget);
      expect(find.text('實驗室筆記'), findsOneWidget);
      await tester.tap(find.widgetWithText(ChoiceChip, '備忘'));
      await tester.pumpAndSettle();
      expect(find.text('向助教借轉接頭'), findsNothing);
      expect(find.textContaining('轉接頭放在器材櫃'), findsOneWidget);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(
        tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
        tab == '行程' ? 0 : 1,
      );
    }
  });

  testWidgets('金鑰遮罩、儲存與刪除，偏好可重新讀回', (tester) async {
    await openApp(tester);
    await tester.tap(find.text('設定'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ChoiceChip, '靛藍'));
    await tester.pumpAndSettle();
    expect(
      AppPreferences(await SharedPreferences.getInstance()).color,
      AppColor.blue,
    );
    await tester.tap(find.widgetWithText(ChoiceChip, '大'));
    await tester.pumpAndSettle();
    expect(
      AppPreferences(await SharedPreferences.getInstance()).font,
      AppFont.large,
    );
    expect(
      tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
      3,
    );
    await tester.ensureVisible(find.byType(TextField));
    await tester.enterText(find.byType(TextField), 'sample-key');
    expect(
      tester.widget<TextField>(find.byType(TextField)).obscureText,
      isTrue,
    );
    await tester.ensureVisible(find.text('儲存金鑰'));
    await tester.tap(find.text('儲存金鑰'));
    await tester.pumpAndSettle();
    expect(device.key, 'sample-key');
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      isEmpty,
    );
    await tester.ensureVisible(find.text('刪除金鑰'));
    await tester.tap(find.text('刪除金鑰'));
    await tester.pumpAndSettle();
    expect(device.key, isNull);
    expect((await SharedPreferences.getInstance()).getKeys(), {
      'color',
      'font',
    });
  });

  testWidgets('設定的前三小時提醒套用至新行程', (tester) async {
    await openApp(tester);
    await tester.tap(find.text('設定'));
    await tester.pumpAndSettle();
    final lead = find.byType(DropdownButtonFormField<ReminderLead>);
    await tester.ensureVisible(lead);
    await tester.tap(lead);
    await tester.pumpAndSettle();
    await tester.tap(find.text('前三小時').last);
    await tester.pumpAndSettle();
    expect(
      AppPreferences(await SharedPreferences.getInstance()).reminder,
      ReminderLead.threeHours,
    );

    // Start a fresh app with the saved preferences.
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    prefs.dispose();
    prefs = AppPreferences(await SharedPreferences.getInstance());
    await openApp(tester);
    final now = DateTime.now();
    final nextWeek = DateTime(now.year, now.month, now.day + 7);
    await tester.tap(find.byTooltip('下一週'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('新增行程'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField).first, '下週交作業');
    await tester.tap(find.text('指定時間'));
    await tester.pumpAndSettle();
    // Supply a fixed picker result independent of the test machine's clock.
    Navigator.of(tester.element(find.byType(TimePickerDialog)))
        .pop(const TimeOfDay(hour: 12, minute: 30));
    await tester.pumpAndSettle();
    final save = find.text('儲存');
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();
    final item = (await store.onDate(dateKey(nextWeek))).single;
    expect(item.title, '下週交作業');
    expect(item.dueTime, '12:30');
    expect(
      item.reminderAt,
      DateTime(nextWeek.year, nextWeek.month, nextWeek.day, 9, 30),
    );
  });

  testWidgets('手機大小搭配最大字級時可讀原文、修正確認卡並儲存', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(375, 667);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await prefs.changeFont(AppFont.large);
    await openApp(tester);

    final result = Navigator.of(tester.element(find.byType(NavigationBar)))
        .push<int>(
          MaterialPageRoute(
            builder: (_) => ImportFlowPage(
              imagePath: '/fake/image.png',
              recognize: (_) async => const OcrDocument('繳交課程作業'),
              readApiKey: device.readApiKey,
              onSettings: () async {},
              saveItems: (items) async {
                await store.save(items.single);
                return items.length;
              },
            ),
          ),
        );
    await tester.pumpAndSettle();
    final panel = find.byType(ImportFlowPage);
    final scroller = find
        .descendant(of: panel, matching: find.byType(Scrollable))
        .first;
    final manual = find.text('手動新增草稿');
    await tester.scrollUntilVisible(manual, 180, scrollable: scroller);
    await tester.tap(manual);
    await tester.pumpAndSettle();
    expect(
      MediaQuery.textScalerOf(tester.element(panel)).scale(16),
      closeTo(16 * AppFont.large.scale, 0.01),
    );
    final original = find.text('對應原文　繳交課程作業');
    await tester.ensureVisible(original);
    expect(original.hitTestable(), findsOneWidget);
    final title = find.widgetWithText(TextFormField, '標題');
    await tester.ensureVisible(title);
    await tester.enterText(title, '繳交 OS 課程作業');
    final confirm = find.text('確認加入（1）');
    await tester.scrollUntilVisible(confirm, 180, scrollable: scroller);
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(panel, findsNothing);
    expect(await result, 1);
    expect((await store.search('繳交 OS')).single.title, '繳交 OS 課程作業');
  });

  testWidgets('相機遭拒後仍可選取相簿，取消選圖會保留拍照分頁', (tester) async {
    await openApp(tester);
    await tester.tap(find.text('拍照'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('拍攝照片'));
    await tester.pumpAndSettle();
    expect(find.textContaining('請檢查相機權限'), findsOneWidget);
    await tester.tap(find.text('從相簿選圖'));
    await tester.pumpAndSettle();
    expect(device.pickRequests, [true, false]);
    expect(find.text('匯入一張圖片'), findsOneWidget);
    expect(await store.search(''), isEmpty);
  });
}
