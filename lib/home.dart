import 'dart:async';
import 'dart:collection';

import 'package:material_ui/material_ui.dart';

import 'device_services.dart';
import 'import_flow.dart';
import 'item_editor.dart';
import 'items.dart';
import 'settings.dart';

const _tabs = ['行程', '備忘', '拍照', '設定'];
const _weekdays = ['一', '二', '三', '四', '五', '六', '日'];

DateTime _offset(DateTime day, int days) =>
    DateTime(day.year, day.month, day.day + days);

class SnapHome extends StatefulWidget {
  const SnapHome({
    super.key,
    required this.store,
    required this.prefs,
    required this.device,
  });
  final ItemStore store;
  final AppPreferences prefs;
  final DeviceServices device;
  @override
  State<SnapHome> createState() => _SnapHomeState();
}

class _SnapHomeState extends State<SnapHome> with WidgetsBindingObserver {
  int _tab = 0;
  DateTime _selected = DateUtils.dateOnly(DateTime.now());
  String _today = dateKey(DateTime.now());
  bool _picking = false;
  bool _importing = false;
  bool _deleting = false;
  final _selectedIds = <int>{};
  final _images = Queue<({String path, String source})>();
  late Future<List<List<PlanItem>>> _results;
  Timer? _midnight;

  @override
  void initState() {
    super.initState();
    widget.store.addListener(_refresh);
    widget.device.watchReminders(widget.store);
    WidgetsBinding.instance.addObserver(this);
    _results = _load();
    _nextDayTimer();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      try {
        await widget.device.startSharing(_receive, onError: _message);
      } catch (_) {
        _message('無法接收分享圖片，仍可從「拍照」選取圖片。');
      }
    });
  }

  void _nextDayTimer() {
    _midnight?.cancel();
    final now = DateTime.now();
    _midnight = Timer(_offset(now, 1).difference(now), _checkDay);
  }

  void _checkDay() {
    final now = DateTime.now();
    if (_today != dateKey(now)) {
      if (dateKey(_selected) == _today) {
        _selected = DateUtils.dateOnly(now);
        if (_tab == 0) _selectedIds.clear();
      }
      _today = dateKey(now);
      _refresh();
    }
    _nextDayTimer();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _checkDay();
  }

  @override
  void dispose() {
    _midnight?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    widget.store.removeListener(_refresh);
    widget.device.stopSharing();
    super.dispose();
  }

  Future<List<List<PlanItem>>> _load() {
    final store = widget.store;
    if (_tab == 1) return Future.wait([store.memos()]);
    if (_tab != 0) return Future.value([]);
    final day = dateKey(_selected);
    return Future.wait([
      store.onDate(day),
      if (day == _today) store.upcoming(_today),
    ]);
  }

  void _refresh() {
    if (mounted) {
      setState(() {
        _results = _load();
      });
    }
  }

  void _message(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  void _receive(String path, {String source = '系統收圖'}) {
    if (!mounted) return;
    _images.add((path: path, source: source));
    if (!_importing) unawaited(_showImports());
  }

  Future<void> _showImports() async {
    _importing = true;
    try {
      while (mounted && _images.isNotEmpty) {
        final image = _images.removeFirst();
        final count = await Navigator.of(context).push<int>(
          MaterialPageRoute(
            builder: (context) => ListenableBuilder(
              listenable: widget.prefs,
              builder: (context, _) => ImportFlowPage(
                imagePath: image.path,
                source: image.source,
                readApiKey: widget.device.readApiKey,
                readApiDomain: () => widget.prefs.apiDomain,
                readApiModel: () => widget.prefs.apiModel,
                onSettings: () => Navigator.of(context).push<void>(
                  MaterialPageRoute(
                    builder: (_) => Scaffold(
                      appBar: AppBar(title: const Text('設定')),
                      body: SettingsPanel(
                        prefs: widget.prefs,
                        device: widget.device,
                      ),
                    ),
                  ),
                ),
                defaultReminderLead: widget.prefs.reminder.duration,
                saveItems: (items) async {
                  final added = await widget.store.saveImported(items);
                  if (added.any(
                    (item) => item.reminderAt?.isAfter(DateTime.now()) == true,
                  )) {
                    try {
                      await widget.device.requestNotifications();
                    } catch (_) {}
                  }
                  return added.length;
                },
              ),
            ),
          ),
        );
        if (count != null) _message('已加入 $count 筆');
      }
    } finally {
      _importing = false;
    }
  }

  Future<void> _pick(bool camera) async {
    if (_picking) return;
    setState(() => _picking = true);
    try {
      final path = await widget.device.pickImage(camera: camera);
      if (path != null) _receive(path, source: camera ? '拍照' : '相簿選圖');
    } catch (_) {
      _message(camera ? '無法開啟相機，請檢查相機權限，或從相簿選圖。' : '無法讀取圖片，請重新選取。');
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<void> _edit(PlanItem item) => Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => ItemEditor(
        item: item,
        store: widget.store,
        defaultReminder: widget.prefs.reminder,
        requestNotifications: widget.device.requestNotifications,
      ),
    ),
  );

  void _selectDate(DateTime date) {
    if (dateKey(_selected) != dateKey(date)) _selectedIds.clear();
    _selected = date;
    _refresh();
  }

  void _toggleSelection(int id) {
    if (_deleting) return;
    setState(() {
      if (!_selectedIds.remove(id)) _selectedIds.add(id);
    });
  }

  Future<void> _deleteSelection() async {
    if (_selectedIds.isEmpty || _deleting) return;
    final ids = _selectedIds.toSet();
    setState(() => _deleting = true);
    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('刪除這 ${ids.length} 筆事項？'),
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
      if (confirmed != true || !mounted) return;
      final count = await widget.store.deleteMany(ids);
      if (!mounted) return;
      setState(() => _selectedIds.removeAll(ids));
      _message(count == 0 ? '所選事項已移除' : '已刪除 $count 筆');
    } catch (_) {
      _message('刪除失敗，請再試一次。');
    } finally {
      if (mounted) setState(() => _deleting = false);
    }
  }

  Widget _dateHeader() {
    final start = _offset(_selected, 1 - _selected.weekday);
    final theme = Theme.of(context);
    return Card(
      margin: const EdgeInsets.only(bottom: 8, top: 4),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 8, 14, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: TextButton.icon(
                    icon: Icon(Icons.calendar_month_rounded,
                        color: theme.colorScheme.primary),
                    label: Text(
                      '${_selected.year} 年 ${_selected.month} 月',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    onPressed: () async {
                      final day = await pickCalendarDate(context, _selected);
                      if (mounted && day != null) _selectDate(day);
                    },
                  ),
                ),
                IconButton(
                  tooltip: '上一週',
                  icon: const Icon(Icons.chevron_left),
                  onPressed: () => _selectDate(_offset(_selected, -7)),
                ),
                IconButton(
                  tooltip: '下一週',
                  icon: const Icon(Icons.chevron_right),
                  onPressed: () => _selectDate(_offset(_selected, 7)),
                ),
              ],
            ),
            GestureDetector(
              onHorizontalDragEnd: (drag) {
                final speed = drag.primaryVelocity ?? 0;
                if (speed.abs() > 80) {
                  _selectDate(_offset(_selected, speed < 0 ? 7 : -7));
                }
              },
              child: Row(
                children: [
                  for (var i = 0; i < 7; i++)
                    Expanded(
                      child: Builder(
                        builder: (context) {
                          final day = _offset(start, i);
                          final active = day == _selected;
                          final color = active
                              ? theme.colorScheme.onPrimaryContainer
                              : theme.colorScheme.onSurface;
                          return Semantics(
                            button: true,
                            selected: active,
                            label: dateKey(day),
                            onTap: () => _selectDate(day),
                            excludeSemantics: true,
                            child: Material(
                              color: active
                                  ? theme.colorScheme.primaryContainer
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(16),
                              child: InkWell(
                                key: ValueKey('day-${dateKey(day)}'),
                                borderRadius: BorderRadius.circular(16),
                                onTap: () => _selectDate(day),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                      vertical: 10),
                                  child: Column(
                                    children: [
                                      Text(
                                        _weekdays[i],
                                        style: theme.textTheme.labelMedium
                                            ?.copyWith(color: color),
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        '${day.day}',
                                        style: theme.textTheme.titleMedium
                                            ?.copyWith(
                                              color: color,
                                              fontWeight: FontWeight.w700,
                                            ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 10),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: ActionChip(
                avatar: const Icon(Icons.today_rounded, size: 17),
                label: const Text('回到今天'),
                onPressed: () => _selectDate(DateTime.parse(_today)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _section(
    String title,
    List<PlanItem> items,
    String empty, {
    bool showDate = false,
  }) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: const EdgeInsets.only(top: 16, bottom: 9, left: 2, right: 2),
        child: Row(children: [
          Expanded(child: Text(title, style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800))),
          if (items.isNotEmpty)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.primaryContainer,
                borderRadius: BorderRadius.circular(20),
              ),
              child: Text('${items.length}', style: Theme.of(context).textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w700)),
            ),
        ]),
      ),
      if (items.isEmpty)
        Card(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 19),
            child: Row(children: [
              Icon(Icons.check_circle_outline_rounded, color: Theme.of(context).colorScheme.primary),
              const SizedBox(width: 12),
              Expanded(child: Text(empty, style: Theme.of(context).textTheme.bodyMedium)),
            ]),
          ),
        ),
      for (final item in items)
        _ItemTile(
          item: item,
          showDate: showDate,
          checked: _selectedIds.isEmpty ? null : _selectedIds.contains(item.id),
          onTap: _deleting
              ? null
              : _selectedIds.isEmpty
              ? () => _edit(item)
              : () => _toggleSelection(item.id!),
          onLongPress: _deleting ? null : () => _toggleSelection(item.id!),
        ),
    ],
  );

  Widget _list() => ListView(
    padding: const EdgeInsets.fromLTRB(16, 4, 16, 92),
    children: [
      if (_tab == 0) _dateHeader(),
      FutureBuilder<List<List<PlanItem>>>(
        future: _results,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return TextButton(
              onPressed: _refresh,
              child: const Text('無法載入事項，點此重試'),
            );
          }
          if (snapshot.connectionState != ConnectionState.done) {
            return const LinearProgressIndicator();
          }
          final lists = snapshot.requireData;
          if (_tab == 1) return _section('我的備忘', lists.first, '還沒有備忘。');
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _section(
                dateKey(_selected) == _today
                    ? '今日行程'
                    : '${_selected.month}/${_selected.day} 行程',
                lists.first,
                '這天沒有行程。',
              ),
              if (lists.length > 1)
                _section(
                  '即將到期 · 未來三天',
                  lists[1],
                  '未來三天沒有即將到期的行程。',
                  showDate: true,
                ),
            ],
          );
        },
      ),
    ],
  );

  Widget _camera() => ListView(
    padding: const EdgeInsets.fromLTRB(20, 20, 20, 32),
    children: [
      Text('匯入一張圖片', style: Theme.of(context).textTheme.headlineSmall),
      const SizedBox(height: 6),
      const Text('選取課程公告、對話或筆記，辨識文字後即可核對要儲存的事項。'),
      const SizedBox(height: 20),
      FilledButton.icon(
        onPressed: _picking ? null : () => _pick(true),
        icon: const Icon(Icons.photo_camera_outlined),
        label: const Text('拍攝照片'),
      ),
      const SizedBox(height: 8),
      OutlinedButton.icon(
        onPressed: _picking ? null : () => _pick(false),
        icon: const Icon(Icons.photo_library_outlined),
        label: const Text('從相簿選圖'),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: _selectedIds.isEmpty,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop && !_deleting && _selectedIds.isNotEmpty) {
        setState(_selectedIds.clear);
      }
    },
    child: Scaffold(
      appBar: AppBar(
        leading: _selectedIds.isEmpty
            ? null
            : IconButton(
                tooltip: '取消選取',
                icon: const Icon(Icons.close),
                onPressed: _deleting
                    ? null
                    : () => setState(_selectedIds.clear),
              ),
        title: Text(
          _selectedIds.isEmpty ? _tabs[_tab] : '已選 ${_selectedIds.length} 筆',
          style: const TextStyle(fontWeight: FontWeight.w800, letterSpacing: .2),
        ),
        actions: [
          if (_selectedIds.isNotEmpty)
            IconButton(
              tooltip: '刪除所選事項',
              icon: const Icon(Icons.delete_outline),
              onPressed: _deleting ? null : _deleteSelection,
            )
          else if (_tab < 2)
            IconButton(
              tooltip: '搜尋事項',
              icon: const Icon(Icons.search),
              onPressed: () => Navigator.of(context).push<void>(
                MaterialPageRoute(
                  builder: (_) => _SearchPage(store: widget.store, edit: _edit),
                ),
              ),
            ),
        ],
      ),
      body: SafeArea(
        child: switch (_tab) {
          2 => _camera(),
          3 => SettingsPanel(prefs: widget.prefs, device: widget.device),
          _ => _list(),
        },
      ),
      floatingActionButton: _tab < 2 && _selectedIds.isEmpty
          ? FloatingActionButton(
              tooltip: _tab == 0 ? '新增行程' : '新增備忘',
              child: const Icon(Icons.add),
              onPressed: () => _edit(
                PlanItem(
                  kind: _tab == 1 ? ItemKind.memo : ItemKind.event,
                  title: '',
                  dueDate: _tab == 0 ? dateKey(_selected) : null,
                ),
              ),
            )
          : null,
      bottomNavigationBar: NavigationBar(
        backgroundColor: Colors.white,
        indicatorColor: Theme.of(context).colorScheme.primaryContainer,
        elevation: 0,
        selectedIndex: _tab,
        onDestinationSelected: (index) {
          if (index != _tab) _selectedIds.clear();
          _tab = index;
          _refresh();
        },
        destinations: const [
          NavigationDestination(icon: Icon(Icons.event_outlined), label: '行程'),
          NavigationDestination(icon: Icon(Icons.notes), label: '備忘'),
          NavigationDestination(
            icon: Icon(Icons.photo_camera_outlined),
            label: '拍照',
          ),
          NavigationDestination(
            icon: Icon(Icons.settings_outlined),
            label: '設定',
          ),
        ],
      ),
    ),
  );
}

class _ItemTile extends StatelessWidget {
  const _ItemTile({
    required this.item,
    required this.onTap,
    this.showDate = false,
    this.match = '',
    this.checked,
    this.onLongPress,
  });
  final PlanItem item;
  final VoidCallback? onTap;
  final bool showDate;
  final String match;
  final bool? checked;
  final VoidCallback? onLongPress;

  String get _detail {
    if (item.kind == ItemKind.memo) {
      final body = item.body.trim();
      final found = match.isEmpty
          ? -1
          : body.toLowerCase().indexOf(match.toLowerCase());
      if (found > 20) return '…${body.substring(found - 12)}';
      return body;
    }
    return [
      if (showDate && item.dueDate != null) item.dueDate!,
      item.dueTime ?? '時間未定',
      if (item.timeHint?.isNotEmpty == true) item.timeHint!,
    ].join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final detail = _detail;
    final isChecked = checked;
    final tap = onTap;
    final colors = Theme.of(context).colorScheme;
    return Card(
      color: checked == true ? colors.primaryContainer.withValues(alpha: .55) : null,
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 5),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        leading: isChecked != null
            ? Checkbox(
                semanticLabel: '選取 ${item.title}',
                value: isChecked,
                onChanged: tap == null ? null : (_) => tap(),
              )
            : Container(
                width: 43,
                height: 43,
                decoration: BoxDecoration(
                  color: item.kind == ItemKind.memo
                      ? colors.secondaryContainer
                      : colors.primaryContainer,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(
                  switch (item.kind) {
                    ItemKind.memo => Icons.sticky_note_2_rounded,
                    ItemKind.event => item.isCompleted
                        ? Icons.task_alt_rounded
                        : Icons.event_note_rounded,
                  },
                  color: item.kind == ItemKind.memo
                      ? colors.onSecondaryContainer
                      : colors.primary,
                  size: 21,
                ),
              ),
        title: Text(
          item.title,
          style: Theme.of(context).textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w700,
            decoration: item.isCompleted ? TextDecoration.lineThrough : null,
          ),
        ),
        subtitle: Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(
            [item.kind.label, if (detail.isNotEmpty) detail].join('  ·  '),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: colors.onSurfaceVariant,
              height: 1.4,
            ),
          ),
        ),
        trailing: const Icon(Icons.chevron_right_rounded, size: 20),
        onTap: onTap,
        onLongPress: onLongPress,
      ),
    );
  }
}

class _SearchPage extends StatefulWidget {
  const _SearchPage({required this.store, required this.edit});
  final ItemStore store;
  final Future<void> Function(PlanItem) edit;
  @override
  State<_SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<_SearchPage> {
  String _query = '';
  ItemKind? _kind;
  late Future<List<PlanItem>> _matches;

  @override
  void initState() {
    super.initState();
    _matches = widget.store.search('');
    widget.store.addListener(_refresh);
  }

  @override
  void dispose() {
    widget.store.removeListener(_refresh);
    super.dispose();
  }

  void _refresh() => setState(() {
    _matches = widget.store.search(_query, kind: _kind);
  });

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('搜尋事項')),
    body: SafeArea(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              autofocus: true,
              decoration: const InputDecoration(
                prefixIcon: Icon(Icons.search),
                hintText: '搜尋標題或備忘內文',
                border: OutlineInputBorder(),
              ),
              onChanged: (value) {
                _query = value.trim();
                _refresh();
              },
            ),
            Wrap(
              spacing: 6,
              children: [
                for (final kind in <ItemKind?>[null, ...ItemKind.values])
                  ChoiceChip(
                    label: Text(kind?.label ?? '全部'),
                    selected: _kind == kind,
                    onSelected: (_) {
                      _kind = kind;
                      _refresh();
                    },
                  ),
              ],
            ),
            Expanded(
              child: FutureBuilder<List<PlanItem>>(
                future: _matches,
                builder: (context, snapshot) {
                  if (snapshot.hasError) {
                    return TextButton(
                      onPressed: _refresh,
                      child: const Text('搜尋失敗，點此重試'),
                    );
                  }
                  if (snapshot.connectionState != ConnectionState.done) {
                    return const LinearProgressIndicator();
                  }
                  final items = snapshot.requireData;
                  if (items.isEmpty) {
                    return const Padding(
                      padding: EdgeInsets.all(12),
                      child: Text('找不到符合的事項。'),
                    );
                  }
                  return ListView.builder(
                    itemCount: items.length,
                    itemBuilder: (context, index) => _ItemTile(
                      item: items[index],
                      showDate: true,
                      match: _query,
                      onTap: () => widget.edit(items[index]),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
