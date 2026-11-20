import 'package:material_ui/material_ui.dart';

import 'items.dart';
import 'settings.dart';

String _clock(TimeOfDay time) =>
    '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}';

TimeOfDay _parseClock(String value) => TimeOfDay(
  hour: int.parse(value.substring(0, 2)),
  minute: int.parse(value.substring(3)),
);

Future<DateTime?> pickCalendarDate(BuildContext context, DateTime initial) =>
    showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(initial.year < 1900 ? initial.year : 1900),
      lastDate: DateTime(initial.year > 2199 ? initial.year : 2199, 12, 31),
    );

class ItemEditor extends StatefulWidget {
  const ItemEditor({
    super.key,
    required this.store,
    required this.item,
    required this.defaultReminder,
    required this.requestNotifications,
  });

  final ItemStore store;
  final PlanItem item;
  final ReminderLead defaultReminder;
  final Future<bool> Function() requestNotifications;

  @override
  State<ItemEditor> createState() => _ItemEditorState();
}

class _ItemEditorState extends State<ItemEditor> {
  final _form = GlobalKey<FormState>();
  late final _title = TextEditingController(text: widget.item.title);
  late final _body = TextEditingController(text: widget.item.body);
  late final _hint = TextEditingController(text: widget.item.timeHint);
  late var _kind = widget.item.kind;
  late bool _completed = widget.item.isCompleted;
  late String? _date = widget.item.dueDate;
  late String? _time = widget.item.dueTime;
  late ReminderLead _lead;
  String? _dateOnlyReminder;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    final item = widget.item;
    _lead = item.id == null ? widget.defaultReminder : ReminderLead.off;
    final reminder = item.reminderAt;
    if (reminder != null && _date != null) {
      if (_time == null) {
        _dateOnlyReminder = _clock(TimeOfDay.fromDateTime(reminder));
      } else {
        final scheduled = DateTime.parse('${_date}T$_time');
        _lead = ReminderLead.values.firstWhere(
          (lead) => lead.duration == scheduled.difference(reminder),
          orElse: () => widget.defaultReminder,
        );
      }
    }
  }

  @override
  void dispose() {
    _title.dispose();
    _body.dispose();
    _hint.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final value = await pickCalendarDate(
      context,
      _date == null ? DateTime.now() : DateTime.parse(_date!),
    );
    if (value != null && mounted) setState(() => _date = dateKey(value));
  }

  Future<void> _pickTime({required bool reminder}) async {
    final current = reminder ? _dateOnlyReminder : _time;
    final value = await showTimePicker(
      context: context,
      initialTime: current == null ? TimeOfDay.now() : _parseClock(current),
    );
    if (value == null || !mounted) return;
    setState(() {
      if (reminder) {
        _dateOnlyReminder = _clock(value);
      } else {
        _time = _clock(value);
      }
    });
  }

  Future<void> _save() async {
    if (_busy || !_form.currentState!.validate()) return;
    final original = widget.item;
    final dated = _kind == ItemKind.event && _date != null;
    final remind =
        dated &&
            (_time == null ? _dateOnlyReminder != null : _lead.duration != null)
        ? reminderFor(
            dueDate: _date,
            dueTime: _time,
            advance: _lead.duration ?? Duration.zero,
            dateOnlyReminderTime: _dateOnlyReminder,
          )
        : null;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.store.save(
        PlanItem(
          id: original.id,
          kind: dated ? ItemKind.event : ItemKind.memo,
          title: _title.text.trim(),
          body: !dated && _kind == ItemKind.event
              ? memoBodyWithHints(_body.text, [_hint.text, _time])
              : _body.text,
          dueDate: dated ? _date : null,
          dueTime: dated ? _time : null,
          timeHint: dated ? _hint.text.trim() : null,
          isCompleted: dated && _completed,
          importItemKey: original.importItemKey,
          reminderAt: remind,
        ),
      );
      if (!_completed &&
          remind != null &&
          remind.isAfter(DateTime.now()) &&
          (original.reminderAt != remind || original.isCompleted)) {
        try {
          await widget.requestNotifications();
        } catch (_) {}
      }
      if (mounted) Navigator.pop(context);
    } catch (_) {
      if (mounted) {
        setState(() {
          _error = '儲存失敗，請再試一次。';
          _busy = false;
        });
      }
    }
  }

  Future<void> _delete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('刪除這筆事項？'),
        content: Text(widget.item.title),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('刪除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.store.delete(widget.item.id!);
      if (mounted) Navigator.pop(context);
    } catch (_) {
      if (mounted) {
        setState(() {
          _error = '刪除失敗，請再試一次。';
          _busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final editing = widget.item.id != null;
    return PopScope(
      canPop: !_busy,
      child: Scaffold(
        appBar: AppBar(
          title: Text(editing ? '編輯事項' : '新增事項'),
          actions: [
            if (editing)
              IconButton(
                icon: const Icon(Icons.delete_outline),
                tooltip: '刪除事項',
                onPressed: _busy ? null : _delete,
              ),
          ],
        ),
        body: AbsorbPointer(
          absorbing: _busy,
          child: SafeArea(
            child: Form(
              key: _form,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 36),
                children: [
                  Wrap(
                    spacing: 8,
                    children: [
                      for (final kind in ItemKind.values)
                        ChoiceChip(
                          label: Text(kind.label),
                          selected: kind == _kind,
                          onSelected: _busy
                              ? null
                              : (_) => setState(() {
                                  if (_kind == ItemKind.event &&
                                      kind == ItemKind.memo) {
                                    _body.text = memoBodyWithHints(_body.text, [
                                      if (editing) _date,
                                      _hint.text,
                                      _time,
                                    ]);
                                  }
                                  _kind = kind;
                                }),
                        ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  TextFormField(
                    controller: _title,
                    decoration: const InputDecoration(
                      labelText: '標題',
                      border: OutlineInputBorder(),
                    ),
                    validator: (v) =>
                        v == null || v.trim().isEmpty ? '請輸入標題' : null,
                  ),
                  const SizedBox(height: 16),
                  if (_kind == ItemKind.memo)
                    TextFormField(
                      controller: _body,
                      minLines: 5,
                      maxLines: null,
                      decoration: const InputDecoration(
                        labelText: '備忘內文',
                        border: OutlineInputBorder(),
                      ),
                    )
                  else ...[
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.calendar_month_outlined),
                      title: Text(_date ?? '選擇日期'),
                      subtitle: Text(_date == null ? '將存為備忘' : '日期'),
                      onTap: _pickDate,
                      trailing: _date == null
                          ? null
                          : IconButton(
                              icon: const Icon(Icons.close),
                              tooltip: '清除日期',
                              onPressed: () => setState(() {
                                _date = null;
                                _dateOnlyReminder = null;
                              }),
                            ),
                    ),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.access_time),
                      title: Text(_time ?? '指定時間'),
                      onTap: () => _pickTime(reminder: false),
                      trailing: _time == null
                          ? null
                          : IconButton(
                              icon: const Icon(Icons.close),
                              tooltip: '清除時間',
                              onPressed: () => setState(() => _time = null),
                            ),
                    ),
                    if (_date != null) ...[
                      if (_time != null)
                        DropdownButtonFormField<ReminderLead>(
                          decoration: const InputDecoration(labelText: '提醒'),
                          initialValue: _lead,
                          items: [
                            for (final lead in ReminderLead.values)
                              DropdownMenuItem(
                                value: lead,
                                child: Text(lead.label),
                              ),
                          ],
                          onChanged: (v) {
                            if (v != null) setState(() => _lead = v);
                          },
                        )
                      else
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.notifications_outlined),
                          title: Text(
                            _dateOnlyReminder == null
                                ? '指定當日提醒時間'
                                : '當日提醒 $_dateOnlyReminder',
                          ),
                          onTap: () => _pickTime(reminder: true),
                          trailing: _dateOnlyReminder == null
                              ? null
                              : IconButton(
                                  icon: const Icon(Icons.close),
                                  tooltip: '清除提醒時間',
                                  onPressed: () =>
                                      setState(() => _dateOnlyReminder = null),
                                ),
                        ),
                    ],
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: _hint,
                      decoration: const InputDecoration(
                        labelText: '原始時間描述（選填）',
                        hintText: '例如：下次上課、下午',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    if (widget.item.body.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      TextFormField(
                        controller: _body,
                        maxLines: null,
                        decoration: const InputDecoration(
                          labelText: '行程內文',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ],
                    if (_date != null && editing)
                      CheckboxListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('已完成'),
                        value: _completed,
                        onChanged: (value) =>
                            setState(() => _completed = value == true),
                      ),
                  ],
                  const SizedBox(height: 22),
                  if (_error != null)
                    Text(
                      _error!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  FilledButton.icon(
                    onPressed: _busy ? null : _save,
                    icon: const Icon(Icons.check),
                    label: const Text('儲存'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
