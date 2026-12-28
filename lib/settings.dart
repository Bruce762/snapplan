import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:snapplan/proposals.dart';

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
    apiDomain = _readRaw('api_domain');
    apiModel = _readRaw('api_model');
  }

  final SharedPreferences _storage;
  late AppColor color;
  late AppFont font;
  late ReminderLead reminder;
  late String? apiDomain, apiModel;

  T _read<T extends Enum>(List<T> values, String key, T fallback) =>
      values.firstWhere(
        (v) => v.name == _storage.getString(key),
        orElse: () => fallback,
      );

  String? _readRaw(String key, { String? fallback }) =>
      _storage.getString(key) ?? fallback;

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

  Future<void> changeApiDomain(String? value) async {
    if (value == null) {
      _storage.remove('api_domain');
    }
    else {
      await _storage.setString('api_domain', value);
    }
    apiDomain = value;
    notifyListeners();
  }

  Future<void> changeApiModel(String? value) async {
    if (value == null) {
      _storage.remove('api_model');
    }
    else {
      await _storage.setString('api_model', value);
    }
    apiModel = value;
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
  final _inputAIApiKey = TextEditingController();
  final _inputAIApiDomain = TextEditingController();

  bool _stateVerifyingKey = false;
  bool _stateHasKey = false;
  final List<String> _models = [];

  @override
  void initState() {
    super.initState();

    () async {
      String? apiKey = await widget.device.readApiKey();
      if (!mounted) return;
      String? apiDomain = widget.prefs.apiDomain;
      setState(() => _stateHasKey = apiKey != null && apiDomain != null);
      if (_stateHasKey) {
        await _getAvailModels(apiDomain: apiDomain!, apiKey: apiKey!);
      }
    }();
  }

  @override
  void dispose() {
    _inputAIApiKey.dispose();
    _inputAIApiDomain.dispose();
    super.dispose();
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

  Future<bool> _getAvailModels({
    required String apiDomain,
    required String apiKey,
  }) async {
    try {
      setState(() => _stateVerifyingKey = true);

      List<String> models = await const ProposalService().getModels(
        apiKey: apiKey.trim(),
        apiDomain: apiDomain,
      );
      _models.clear();
      _models.addAll(models);
      if (_models.isNotEmpty && !_models.contains(widget.prefs.apiModel)) {
        await widget.prefs.changeApiModel(_models.first);
      }
      return true;
    } catch (e) {
      final message = switch (e) {
        ProposalError() => e.message,
        TimeoutException() => '驗證逾時，請檢查網路後重試。',
        SocketException() => '無法連上 API 伺服器，請檢查網路與網域。',
        HandshakeException() => '無法建立安全連線，請檢查伺服器憑證。',
        FormatException() => '請檢查 API 網域及模型清單格式。',
        _ => '無法驗證 API 金鑰。',
      };
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
      }
      return false;
    } finally {
      if (mounted) setState(() => _stateVerifyingKey = false);
    }
  }

  Future<void> _confirmDelete() async {
    bool? deleteOk = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Text('刪除金鑰？'),
          content: const Text('刪除後需要重新輸入才能使用。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('取消'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: Theme.of(dialogContext).colorScheme.error,
                foregroundColor: Theme.of(dialogContext).colorScheme.onError,
              ),
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('刪除'),
            ),
          ],
        );
      }
    );
    if (deleteOk == true) {
      widget.device.deleteApiKey();
      widget.prefs.changeApiDomain(null);
      widget.prefs.changeApiModel(null);
      setState(() => _stateHasKey = false);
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
          if (_stateVerifyingKey != true && _stateHasKey != true) Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 16),
              TextField(
                controller: _inputAIApiDomain,
                enabled: !_stateVerifyingKey,
                decoration: InputDecoration(
                  labelText: 'API 網域',
                  border: const OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _inputAIApiKey,
                enabled: !_stateVerifyingKey,
                obscureText: true,
                enableSuggestions: false,
                autocorrect: false,
                decoration: InputDecoration(
                  labelText: 'API 金鑰',
                  border: const OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 16),
              FilledButton.tonal(
                onPressed: () async {
                  final domain = _inputAIApiDomain.text.trim();
                  final apiDomain = domain.isEmpty ? 'api.openai.com' : domain;
                  final apiKey = _inputAIApiKey.text.trim();
                  if (await _getAvailModels(apiDomain: apiDomain, apiKey: apiKey) && mounted) {
                    widget.prefs.changeApiDomain(apiDomain);
                    widget.device.writeApiKey(apiKey);
                    setState(() => _stateHasKey = true);
                  }
                },
                child: Text('儲存金鑰'),
              ),
            ],
          ),
          if (_stateVerifyingKey != true && _stateHasKey == true) Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 16),
              DropdownMenu(
                expandedInsets: EdgeInsets.zero,
                dropdownMenuEntries: _models.map<DropdownMenuEntry<String>>((String item) {
                  return DropdownMenuEntry<String>(
                    value: item,
                    label: item,
                  );
                }).toList(),
                onSelected: (value) => widget.prefs.changeApiModel(value!),
                initialSelection: prefs.apiModel,
              ),
              const SizedBox(height: 8),
              OutlinedButton(
                style: OutlinedButton.styleFrom(
                  foregroundColor: Theme.of(context).colorScheme.error,
                  side: BorderSide(color: Theme.of(context).colorScheme.error),
                ),
                onPressed: _confirmDelete,
                child: const Text('刪除金鑰'),
              ),
            ],
          ),
          if (_stateVerifyingKey) Center(
            child: CircularProgressIndicator(),
          )
        ],
      ),
    );
  }
}
