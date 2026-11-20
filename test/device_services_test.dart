import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:snapplan/device_services.dart';
import 'package:snapplan/settings.dart';
import 'package:snapplan/items.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  test(
    'personal key can be read, replaced and removed across service instances',
    () async {
      final original = DeviceServices();
      final reopened = DeviceServices();
      expect(await original.readApiKey(), isNull);
      await original.writeApiKey('  test-first  ');
      expect(await reopened.readApiKey(), 'test-first');

      await reopened.writeApiKey('test-replacement');
      expect(await original.readApiKey(), 'test-replacement');
      expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);
      await original.deleteApiKey();
      expect(await reopened.readApiKey(), isNull);
    },
  );

  test(
    'preferences reload independently with defaults for unknown saved values',
    () async {
      SharedPreferences.setMockInitialValues({
        'flutter.color': 'unknown',
        'flutter.font': 'large',
      });
      final storage = await SharedPreferences.getInstance();
      final prefs = AppPreferences(storage);
      expect(prefs.color, AppColor.teal);
      expect(prefs.font, AppFont.large);
      expect(prefs.reminder, ReminderLead.off);
      await prefs.changeColor(AppColor.blue);
      await prefs.changeFont(AppFont.small);
      await prefs.changeReminder(ReminderLead.threeHours);

      await storage.reload();
      final reopened = AppPreferences(storage);
      expect(reopened.color, AppColor.blue);
      expect(reopened.font, AppFont.small);
      expect(reopened.reminder.duration, const Duration(hours: 3));
      expect(await DeviceServices().readApiKey(), isNull);
      prefs.dispose();
      reopened.dispose();
    },
  );

  testWidgets(
    'settings only displays key status and clears the input after saving',
    (tester) async {
      final prefs = AppPreferences(await SharedPreferences.getInstance());
      final device = DeviceServices();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SettingsPanel(prefs: prefs, device: device),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('尚未設定金鑰'), findsOneWidget);
      final input = find.byType(TextField);
      await tester.ensureVisible(input);
      expect(tester.widget<TextField>(input).obscureText, isTrue);
      await tester.enterText(input, 'test-device-only');
      final save = find.text('儲存金鑰');
      await tester.ensureVisible(save);
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(input).controller!.text, isEmpty);
      expect(find.text('已設定金鑰'), findsOneWidget);
      expect(await device.readApiKey(), 'test-device-only');

      final remove = find.text('刪除金鑰');
      await tester.ensureVisible(remove);
      await tester.tap(remove);
      await tester.pumpAndSettle();
      expect(find.text('尚未設定金鑰'), findsOneWidget);
      expect(await device.readApiKey(), isNull);
      await tester.pumpWidget(const SizedBox());
      prefs.dispose();
    },
  );

  group('iOS platform channels', () {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const share = MethodChannel('snapplan/shared_images');

    setUp(() {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
    });

    test(
      'delivers a cold launch image and new warm images only once',
      () async {
        final queue = <Map<String, String>>[
          {'path': '/cold.png'},
        ];
        final images = <String>[];
        final errors = <String>[];
        messenger.setMockMethodCallHandler(share, (call) async {
          expect(call.method, 'takePending');
          final pending = List.of(queue);
          queue.clear();
          return pending;
        });
        final device = DeviceServices();
        addTearDown(device.stopSharing);
        await device.startSharing(images.add, onError: errors.add);
        expect(images, ['/cold.png']);

        queue.addAll([
          {'path': '/warm.jpg'},
          {'error': '讀取失敗'},
        ]);
        Future<void> announce() async {
          await messenger.handlePlatformMessage(
            share.name,
            share.codec.encodeMethodCall(const MethodCall('available')),
            null,
          );
        }

        await announce();
        await announce();
        expect(images, ['/cold.png', '/warm.jpg']);
        expect(errors, ['讀取失敗']);
      },
    );

    test(
      'committed reminder changes replace or cancel the matching OS request',
      () async {
        IOSFlutterLocalNotificationsPlugin.registerWith();
        const notifications = MethodChannel(
          'dexterous.com/flutter/local_notifications',
        );
        const zone = MethodChannel('flutter_timezone');
        messenger.setMockMethodCallHandler(zone, (call) async => 'Asia/Taipei');
        final pending = <int, Map<Object?, Object?>>{};
        final changes = StreamController<MethodCall>.broadcast();
        addTearDown(changes.close);
        messenger.setMockMethodCallHandler(notifications, (call) async {
          switch (call.method) {
            case 'initialize':
              return true;
            case 'pendingNotificationRequests':
              return pending.values.toList();
            case 'zonedSchedule':
              final args = call.arguments as Map<Object?, Object?>;
              pending[args['id'] as int] = args;
            case 'cancel':
              pending.remove(call.arguments as int);
            default:
              fail('Unexpected notification method: ${call.method}');
          }
          changes.add(call);
          return null;
        });
        sqfliteFfiInit();
        final store = ItemStore(
          factory: databaseFactoryFfiNoIsolate,
          path: inMemoryDatabasePath,
        );
        final device = DeviceServices();
        addTearDown(() async {
          device.stopSharing();
          await store.close();
          store.dispose();
        });
        final at = DateTime.now().add(const Duration(days: 2));
        PlanItem task(DateTime time, {int? id}) => PlanItem(
          id: id,
          kind: ItemKind.event,
          title: '交報告',
          dueDate: dateKey(time),
          reminderAt: time,
        );
        final id = await store.save(task(at));
        await store.save(task(at.subtract(const Duration(days: 3))));
        Future<MethodCall> nextChange() =>
            changes.stream.first.timeout(const Duration(seconds: 3));
        final first = nextChange();
        device.watchReminders(store);
        expect((await first).method, 'zonedSchedule');
        expect(pending.keys, [id]);
        expect(pending[id]!['payload'], at.millisecondsSinceEpoch.toString());

        final later = at.add(const Duration(hours: 2));
        final replace = nextChange();
        await store.save(task(later, id: id));
        expect((await replace).method, 'zonedSchedule');
        expect(pending.keys, [id]);
        expect(
          pending[id]!['payload'],
          later.millisecondsSinceEpoch.toString(),
        );

        final cancel = nextChange();
        await store.setCompleted(id, true);
        expect((await cancel).method, 'cancel');
        expect(pending, isEmpty);

        final reschedule = nextChange();
        await store.save(task(later, id: id));
        expect((await reschedule).method, 'zonedSchedule');
        final convert = nextChange();
        await store.save(
          PlanItem(id: id, kind: ItemKind.memo, title: '交報告', body: '日期另訂'),
        );
        expect((await convert).method, 'cancel');
        expect(pending, isEmpty);
        expect((await store.memos()).single.id, id);
      },
    );
  });
}
