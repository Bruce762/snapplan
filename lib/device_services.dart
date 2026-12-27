import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:image_picker/image_picker.dart';
import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

import 'items.dart';

class DeviceServices with WidgetsBindingObserver {
  bool get _isIOS => defaultTargetPlatform == TargetPlatform.iOS;
  bool get _isAndroid => defaultTargetPlatform == TargetPlatform.android;

  static const _keyName = 'personal_openai_key';
  static const _domainName = 'personal_openai_domain';
  static const _storage = FlutterSecureStorage(
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.unlocked_this_device,
    ),
    aOptions: AndroidOptions.biometric(
      enforceBiometrics: false,
      biometricType: AndroidBiometricType.biometricOrDeviceCredential,
    ),
  );
  static const _share = MethodChannel('snapplan/shared_images');
  final _picker = ImagePicker();
  final _notifications = FlutterLocalNotificationsPlugin();
  Future<void>? _initializing;
  ItemStore? _store;
  bool _syncing = false;
  bool _dirty = false;
  void Function(String message)? _report;
  void Function(String path)? _receive;

  Future<String?> readApiKey() => _storage.read(key: _keyName);
  Future<void> writeApiKey(String key) =>
      _storage.write(key: _keyName, value: key.trim());
  Future<void> deleteApiKey() => _storage.delete(key: _keyName);

  Future<String?> readApiDomain() => _storage.read(key: _domainName);
  Future<void> writeApiDomain(String key) =>
      _storage.write(key: _domainName, value: key.trim());
  Future<void> deleteApiDomain() => _storage.delete(key: _domainName);

  Future<String?> pickImage({required bool camera}) async {
    final image = await _picker.pickImage(
      source: camera ? ImageSource.camera : ImageSource.gallery,
      requestFullMetadata: false,
    );
    return image?.path;
  }

  Future<void> startSharing(
    void Function(String path) onImage, {
    void Function(String message)? onError,
  }) async {
    _receive = onImage;
    _report = onError;
    WidgetsBinding.instance.addObserver(this);
    _share.setMethodCallHandler((call) async {
      if (call.method == 'available') await _takeImages();
    });
    await _takeImages();
    if (_isAndroid) {
      try {
        final lost = await _picker.retrieveLostData();
        if (lost.exception != null) onError?.call('無法還原上次選取的圖片，請重新選取。');
        for (final image in lost.files ?? <XFile>[]) {
          _receive?.call(image.path);
        }
      } on PlatformException {
        onError?.call('無法還原上次選取的圖片，請重新選取。');
      }
    }
  }

  Future<void> _takeImages() async {
    if (!_isIOS && !_isAndroid) return;
    try {
      final entries = await _share.invokeListMethod<Object?>('takePending');
      for (final entry in entries ?? const []) {
        if (entry case {'path': final String path}) _receive?.call(path);
        if (entry case {'error': final String error}) _report?.call(error);
      }
    } on PlatformException {
      _report?.call('無法讀取分享的圖片，請從相簿選取。');
    }
  }

  void stopSharing() {
    WidgetsBinding.instance.removeObserver(this);
    _share.setMethodCallHandler(null);
    _receive = null;
    _report = null;
    _store?.removeListener(_queueSync);
    _store = null;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_takeImages());
      _queueSync();
    }
  }

  void watchReminders(ItemStore store) {
    _store?.removeListener(_queueSync);
    _store = store;
    store.addListener(_queueSync);
    _queueSync();
  }

  Future<void> _initNotifications() => _initializing ??= _initialize();

  Future<void> _initialize() async {
    try {
      tzdata.initializeTimeZones();
      final zone = await FlutterTimezone.getLocalTimezone();
      tz.setLocalLocation(tz.getLocation(zone.identifier));
      await _notifications.initialize(
        settings: const InitializationSettings(
          android: AndroidInitializationSettings('ic_reminder'),
          iOS: DarwinInitializationSettings(
            requestAlertPermission: false,
            requestSoundPermission: false,
            requestBadgePermission: false,
          ),
        ),
      );
    } catch (_) {
      _initializing = null;
      rethrow;
    }
  }

  Future<bool> requestNotifications() async {
    await _initNotifications();
    final allowed = _isIOS
        ? await _notifications
              .resolvePlatformSpecificImplementation<
                IOSFlutterLocalNotificationsPlugin
              >()
              ?.requestPermissions(alert: true, sound: true)
        : await _notifications
              .resolvePlatformSpecificImplementation<
                AndroidFlutterLocalNotificationsPlugin
              >()
              ?.requestNotificationsPermission();
    _queueSync();
    return allowed ?? false;
  }

  void _queueSync() {
    if (_store == null || (!_isAndroid && !_isIOS)) return;
    _dirty = true;
    if (!_syncing) unawaited(_sync());
  }

  Future<void> _sync() async {
    _syncing = true;
    try {
      while (_dirty && _store != null) {
        _dirty = false;
        await _initNotifications();
        final store = _store;
        if (store == null) break;
        final items = await store.reminders();
        final pending = await _notifications.pendingNotificationRequests();
        final clock = DateTime.now();
        final future = items.where((i) => i.reminderAt!.isAfter(clock)).toList()
          ..sort((a, b) => a.reminderAt!.compareTo(b.reminderAt!));
        // iOS keeps at most 64 pending notifications. Refill on the next launch or change.
        final desired = {
          for (final item in future.take(_isIOS ? 64 : future.length))
            item.id!: item,
        };
        final scheduled = {for (final entry in pending) entry.id: entry};
        for (final id in scheduled.keys.where(
          (id) => !desired.containsKey(id),
        )) {
          await _notifications.cancel(id: id);
        }
        final android = _notifications
            .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin
            >();
        final exact =
            _isAndroid &&
            desired.isNotEmpty &&
            await android?.canScheduleExactNotifications() == true;
        for (final item in desired.values) {
          final id = item.id!;
          final at = item.reminderAt!;
          final fingerprint = at.millisecondsSinceEpoch.toString();
          if (scheduled[id]?.payload == fingerprint &&
              scheduled[id]?.title == item.title) {
            continue;
          }
          if (!at.isAfter(DateTime.now())) continue;
          await _notifications.zonedSchedule(
            id: id,
            title: item.title,
            body: 'SnapPlan 事項提醒',
            payload: fingerprint,
            scheduledDate: tz.TZDateTime.from(at, tz.local),
            notificationDetails: const NotificationDetails(
              android: AndroidNotificationDetails(
                'reminders',
                '事項提醒',
                importance: Importance.high,
                priority: Priority.high,
              ),
              iOS: DarwinNotificationDetails(),
            ),
            androidScheduleMode: exact
                ? AndroidScheduleMode.exactAllowWhileIdle
                : AndroidScheduleMode.inexactAllowWhileIdle,
          );
        }
      }
    } catch (_) {
      _report?.call('無法更新提醒，請確認手機通知權限；已儲存的事項仍可查看。');
    } finally {
      _syncing = false;
      if (_dirty && _store != null) _queueSync();
    }
  }
}
