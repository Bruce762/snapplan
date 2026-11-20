import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'device_services.dart';

enum AppColor {
  teal('青綠', Color(0xff12695b)),
  blue('靛藍', Color(0xff465da2)),
  orange('暖橙', Color(0xff98561d));

  const AppColor(this.label, this.seed);
  final String label;
  final Color seed;
}

enum AppFont {
  small('小', 0.9),
  medium('中', 1),
  large('大', 1.2);

  const AppFont(this.label, this.scale);
  final String label;
  final double scale;
}

enum ReminderLead {
  off('關閉', null),
  atTime('準時', Duration.zero),
  threeHours('前三小時', Duration(hours: 3)),
  oneDay('前一天', Duration(days: 1));

  const ReminderLead(this.label, this.duration);
  final String label;
  final Duration? duration;
}

class AppPreferences extends ChangeNotifier {
  AppPreferences(this._storage) {
    color = _read(AppColor.values, 'color', AppColor.teal);
    font = _read(AppFont.values, 'font', AppFont.medium);
    reminder = _read(ReminderLead.values, 'reminder', ReminderLead.off);
  }

  final SharedPreferences _storage;
  late AppColor color;
  late AppFont font;
  late ReminderLead reminder;

  T _read<T extends Enum>(List<T> values, String key, T fallback) =>
      values.firstWhere(
        (v) => v.name == _storage.getString(key),
        orElse: () => fallback,
      );

  Future<void> changeColor(AppColor value) async {
    await _storage.setString('color', value.name);
    color = value;
    notifyListeners();
  }

  Future<void> changeFont(AppFont value) async {
    await _storage.setString('font', value.name);
    font = value;
    notifyListeners();
  }

  Future<void> changeReminder(ReminderLead value) async {
    await _storage.setString('reminder', value.name);
    reminder = value;
    notifyListeners();
  }
}

class SettingsPanel extends StatefulWidget {
  const SettingsPanel({super.key, required this.prefs, required this.device});

  final AppPreferences prefs;
  final DeviceServices device;
  @override
  State<SettingsPanel> createState() => _SettingsPanelState();
}

class _SettingsPanelState extends State<SettingsPanel> {
  final _input = TextEditingController();
  bool? _hasKey;
  bool _busy = false;
  String? _status;

  @override
  void initState() {
    super.initState();
    _loadKeyStatus();
  }

  Future<void> _loadKeyStatus() async {
    try {
      final key = await widget.device.readApiKey();
      if (mounted) setState(() => _hasKey = key?.isNotEmpty == true);
    } catch (_) {
      if (mounted) setState(() => _status = '無法讀取金鑰，請再試一次。');
    }
  }

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  Future<void> _keyAction(
    Future<void> Function() action,
    String success,
  ) async {
    if (_busy) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _status = null;
    });
    try {
      await action();
      if (!mounted) return;
      _input.clear();
      await _loadKeyStatus();
      if (mounted) setState(() => _status = success);
    } catch (error) {
      // Only show fixed user-facing messages from the connection service.
      if (mounted) {
        setState(
          () => _status = error is FormatException
              ? error.message
              : '操作失敗，請確認網路、個人金鑰與專案額度後再試。',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _changeReminder(ReminderLead? value) async {
    if (value == null) return;
    await widget.prefs.changeReminder(value);
    if (!mounted || value.duration == null) return;
    try {
      final allowed = await widget.device.requestNotifications();
      if (!allowed && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('通知權限已關閉。你仍可儲存事項，稍後可到手機設定開啟通知。')),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('無法啟用通知，請稍後到手機設定確認。')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final prefs = widget.prefs;
    final titleStyle = Theme.of(context).textTheme.titleMedium;
    return ListenableBuilder(
      listenable: prefs,
      builder: (context, _) => ListView(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 36),
        children: [
          Text('外觀', style: titleStyle),
          const SizedBox(height: 12),
          const Text('顏色主題'),
          Wrap(
            spacing: 8,
            children: [
              for (final color in AppColor.values)
                ChoiceChip(
                  label: Text(color.label),
                  avatar: CircleAvatar(backgroundColor: color.seed),
                  selected: prefs.color == color,
                  onSelected: (_) => prefs.changeColor(color),
                ),
            ],
          ),
          const SizedBox(height: 12),
          const Text('字級'),
          Wrap(
            spacing: 8,
            children: [
              for (final font in AppFont.values)
                ChoiceChip(
                  label: Text(font.label),
                  selected: prefs.font == font,
                  onSelected: (_) => prefs.changeFont(font),
                ),
            ],
          ),
          const Divider(height: 32),
          DropdownButtonFormField<ReminderLead>(
            initialValue: prefs.reminder,
            decoration: const InputDecoration(labelText: '新事項預設提醒'),
            items: [
              for (final lead in ReminderLead.values)
                DropdownMenuItem(value: lead, child: Text(lead.label)),
            ],
            onChanged: _changeReminder,
          ),
          const Divider(height: 32),
          Text('個人 OpenAI API 金鑰', style: titleStyle),
          const SizedBox(height: 8),
          const Text('整理圖片時會將辨識或校正後的文字送往 OpenAI，並使用你的專案額度。圖片留在手機上。'),
          const SizedBox(height: 12),
          if (_hasKey != null) Text(_hasKey! ? '已設定金鑰' : '尚未設定金鑰'),
          const SizedBox(height: 8),
          TextField(
            controller: _input,
            enabled: !_busy,
            obscureText: true,
            enableSuggestions: false,
            autocorrect: false,
            decoration: InputDecoration(
              labelText: _hasKey == true ? '輸入新金鑰以替換' : '輸入 API 金鑰',
              border: const OutlineInputBorder(),
            ),
          ),
          Wrap(
            spacing: 8,
            children: [
              FilledButton.tonal(
                onPressed: _busy
                    ? null
                    : () {
                        final key = _input.text.trim();
                        if (key.isEmpty) {
                          setState(() => _status = '請先輸入金鑰。');
                          return;
                        }
                        _keyAction(
                          () => widget.device.writeApiKey(key),
                          '已儲存金鑰。',
                        );
                      },
                child: Text(_hasKey == true ? '替換金鑰' : '儲存金鑰'),
              ),
              TextButton(
                onPressed: _hasKey == true && !_busy
                    ? () => _keyAction(widget.device.testApiKey, '連線成功。')
                    : null,
                child: const Text('測試連線'),
              ),
              TextButton(
                onPressed: _hasKey == true && !_busy
                    ? () => _keyAction(widget.device.deleteApiKey, '已刪除金鑰。')
                    : null,
                child: const Text('刪除金鑰'),
              ),
            ],
          ),
          if (_busy) const LinearProgressIndicator(),
          if (_status != null)
            Semantics(liveRegion: true, child: Text(_status!)),
        ],
      ),
    );
  }
}
