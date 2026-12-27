import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart' show debugPrint, kReleaseMode;
import 'package:material_ui/material_ui.dart';

import 'image_text.dart';
import 'items.dart';
import 'proposals.dart';

class ImportFlowPage extends StatefulWidget {
  const ImportFlowPage({
    super.key,
    required this.imagePath,
    required this.readApiKey,
    required this.readApiDomain,
    required this.readApiModel,
    required this.onSettings,
    required this.saveItems,
    this.defaultReminderLead,
    this.recognize = recognizePaddleImage,
    this.proposals = const ProposalService(),
    this.source = '匯入圖片',
  });

  final String imagePath;
  final Future<String?> Function() readApiKey;
  final Future<void> Function() onSettings;
  final Future<int> Function(List<PlanItem>) saveItems;
  final Duration? defaultReminderLead;
  final Future<OcrDocument> Function(String) recognize;
  final ProposalService proposals;
  final String source;
  final String? Function() readApiDomain;
  final String? Function() readApiModel;
  @override
  State<ImportFlowPage> createState() => _ImportFlowPageState();
}

class _Draft {
  _Draft(Proposal p, this.key)
    : kind = p.kind,
      dateText = p.dateText,
      title = p.title,
      source = p.sourceText,
      date = p.dueDate ?? '',
      time = p.dueTime ?? '',
      hint = p.timeHint ?? '';

  final String key;
  final String source;
  final String? dateText;
  ItemKind kind;
  bool selected = true;
  String title, date, time, hint;
  String? editedBody;
  String get body => editedBody ?? memoBodyWithHints(source, [hint, time]);
  bool get savesAsMemo => kind == ItemKind.memo || date.isEmpty;
  String reminderTime = '';

  _Draft split(String newKey) =>
      _Draft(
          Proposal(
            title: title,
            kind: kind,
            sourceText: source,
            dueDate: date,
            dateText: dateText,
            dueTime: time,
            timeHint: hint,
          ),
          newKey,
        )
        ..editedBody = editedBody
        ..reminderTime = reminderTime;

  PlanItem toItem(Duration? lead) {
    final d = date.trim();
    final t = time.trim();
    final alarm = reminderTime.trim();
    final memo = savesAsMemo;
    if (title.trim().isEmpty) throw const FormatException('請填寫標題。');
    if (!memo && d.isNotEmpty && !isValidDate(d)) {
      throw const FormatException('請輸入有效日期，格式為 YYYY-MM-DD。');
    }
    if (kind == ItemKind.event && t.isNotEmpty && !isValidTime(t)) {
      throw const FormatException('請以 HH:mm 輸入時刻。');
    }
    if (!memo &&
        d.isNotEmpty &&
        t.isEmpty &&
        alarm.isNotEmpty &&
        !isValidTime(alarm)) {
      throw const FormatException('提醒時間請使用 HH:mm 格式。');
    }
    final dueDate = !memo && d.isNotEmpty ? d : null;
    final dueTime = !memo && t.isNotEmpty ? t : null;
    final explicitTime = dueDate != null && dueTime == null && alarm.isNotEmpty;
    return PlanItem(
      kind: memo ? ItemKind.memo : ItemKind.event,
      title: title.trim(),
      body: memo ? body.trim() : (editedBody ?? source).trim(),
      dueDate: dueDate,
      dueTime: dueTime,
      timeHint: memo || hint.trim().isEmpty ? null : hint.trim(),
      importItemKey: key,
      reminderAt: lead == null && !explicitTime
          ? null
          : reminderFor(
              dueDate: dueDate,
              dueTime: dueTime,
              advance: lead ?? Duration.zero,
              dateOnlyReminderTime: explicitTime ? alarm : null,
            ),
    );
  }
}

enum _Stage { received, recognizing, editing, proposing, review, saving }

class _ImportFlowPageState extends State<ImportFlowPage> {
  final _text = TextEditingController();
  final _drafts = <_Draft>[];
  final _batch = List.generate(
    4,
    (_) => Random.secure().nextInt(1 << 30).toRadixString(36),
  ).join('-');
  var _next = 0;
  var _stage = _Stage.received;
  DateTime? _base;
  OcrDocument? _recognized;
  String? _notice;
  bool _needsKey = false;
  Duration? _ocrTime, _apiTime;

  String _newKey() => '$_batch-${_next++}';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _recognize());
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _recognize() async {
    if (!mounted) return;
    setState(() => _stage = _Stage.recognizing);
    final stopwatch = Stopwatch()..start();
    final prefix = '[SnapPlan][OCR][$_batch][PP-OCRv6 Small]';
    debugPrint('$prefix ${widget.source}，開始辨識');
    try {
      final result = await widget.recognize(widget.imagePath);
      stopwatch.stop();
      final hasText = result.text.trim().isNotEmpty;
      final elapsed = stopwatch.elapsedMilliseconds;
      final timing = result.nativeTiming;
      final details = timing == null
          ? ''
          : '，模型載入 ${timing.loadMs} ms，原生 OCR ${timing.ocrMs} ms'
                '，其中文字裁切 ${timing.cropMs} ms，其他流程 ${timing.overheadMs} ms';
      debugPrint(
        hasText
            ? '$prefix 辨識成功，${result.lines.length} 行（總耗時 $elapsed ms$details）'
            : '$prefix 沒有辨識到文字（總耗時 $elapsed ms$details），略過 GPT',
      );
      if (timing != null) {
        for (final (label, stage) in [
          ('找文字位置（輸入 ${timing.detectorSize} px）', timing.detection),
          ('文字辨識', timing.recognition),
        ]) {
          debugPrint(
            '$prefix $label ${stage.totalMs} ms'
            '（前處理 ${stage.preprocessMs} ms，ONNX 推論 ${stage.inferenceMs} ms，'
            '後處理 ${stage.postprocessMs} ms）',
          );
        }
      }
      if (hasText && (!kReleaseMode || logImportDetails)) {
        debugPrint('$prefix 辨識全文\n${result.text}');
      }
      if (!mounted) return;
      _recognized = result;
      _text.text = result.text;
      setState(() {
        _ocrTime = stopwatch.elapsed;
        _stage = _Stage.editing;
        _notice = hasText ? null : '沒有辨識到文字。請返回重拍，或輸入文字後手動整理。';
      });
      if (hasText) await _propose();
    } catch (error) {
      stopwatch.stop();
      debugPrint(
        '$prefix 辨識失敗（${stopwatch.elapsedMilliseconds} ms），略過 GPT（$error）',
      );
      if (!mounted) return;
      setState(() {
        _stage = _Stage.editing;
        _notice = '無法辨識這張圖片。請返回重新拍攝或選圖，也可手動輸入。';
      });
    }
  }

  Future<void> _propose() async {
    if (_text.text.trim().isEmpty || _stage != _Stage.editing) return;
    setState(() {
      _stage = _Stage.proposing;
      _notice = null;
      _needsKey = false;
    });
    final logContext = '$_batch ${widget.source}';
    try {
      final key = await widget.readApiKey();
      if (!mounted) return;
      if (key == null || key.trim().isEmpty) {
        if (logImportDetails) {
          debugPrint('[SnapPlan][GPT][$logContext] 略過，尚未設定個人金鑰');
        }
        setState(() {
          _stage = _Stage.editing;
          _needsKey = true;
          _notice = '設定個人金鑰後即可用 GPT 整理，也可在手機上手動新增草稿。';
        });
        return;
      }
      debugPrint(widget.readApiModel());
      final stopwatch = Stopwatch()..start();
      final result = await widget.proposals.propose(
        text: _text.text,
        lines: _recognized?.lines ?? const [],
        model: widget.readApiModel()!,
        apiDomain: widget.readApiDomain(),
        apiKey: key,
        baseDate: _base,
        logContext: logContext,
      );
      if (!mounted) return;
      setState(() {
        _apiTime = stopwatch.elapsed;
        _drafts.clear();
        _drafts.addAll(result.map((p) => _Draft(p, _newKey())));
        _stage = _Stage.review;
        _notice = _drafts.isEmpty ? '沒有辨識到事項，可手動新增。' : null;
      });
    } catch (error) {
      if (!mounted) return;
      if (logImportDetails && error is! ProposalError) {
        debugPrint('[SnapPlan][GPT][$logContext] 無法完成整理（${error.runtimeType}）');
      }
      setState(() {
        _stage = _Stage.editing;
        _notice = error is ProposalError
            ? error.message
            : '無法完成整理，請檢查設定後重試，或手動新增草稿。';
        _needsKey = true;
      });
    }
  }

  Future<void> _save() async {
    if (_stage != _Stage.review) return;
    final items = <PlanItem>[];
    for (final draft in _drafts.where((d) => d.selected)) {
      try {
        items.add(draft.toItem(widget.defaultReminderLead));
      } on FormatException catch (e) {
        setState(
          () => _notice = '第 ${_drafts.indexOf(draft) + 1} 筆：${e.message}',
        );
        return;
      }
    }
    if (items.isEmpty) return;
    setState(() {
      _stage = _Stage.saving;
      _notice = null;
    });
    try {
      final count = await widget.saveItems(items);
      if (mounted) Navigator.of(context).pop(count);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _stage = _Stage.review;
        _notice = '儲存失敗，已保留草稿，請重試。';
      });
    }
  }

  void _manual() {
    final source = _text.text.trim();
    setState(() {
      _drafts.add(
        _Draft(
          Proposal(
            kind: ItemKind.memo,
            title: source.split('\n').first,
            sourceText: source,
          ),
          _newKey(),
        ),
      );
      _stage = _Stage.review;
      _notice = null;
    });
  }

  Future<void> _changeBase() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _base ?? DateTime.now(),
      firstDate: DateTime(1900),
      lastDate: DateTime(2200),
    );
    if (picked != null && mounted) setState(() => _base = picked);
  }

  Future<void> _pickDate(_Draft draft) async {
    final date = DateTime.tryParse(draft.date) ?? _base ?? DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: date,
      firstDate: DateTime(min(1900, date.year)),
      lastDate: DateTime(max(2200, date.year), 12, 31),
    );
    if (mounted && picked != null) {
      setState(() {
        draft.kind = ItemKind.event;
        draft.date = dateKey(picked);
      });
    }
  }

  Future<void> _editText() async {
    if (_drafts.isNotEmpty) {
      final edit = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('重新整理原文？'),
          content: const Text('現有草稿的編修將會清除。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('保留草稿'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('重新整理'),
            ),
          ],
        ),
      );
      if (edit != true || !mounted) return;
    }
    setState(() {
      _drafts.clear();
      _stage = _Stage.editing;
      _notice = null;
    });
  }

  Widget _picture() => InkWell(
    onTap: () => showDialog<void>(
      context: context,
      builder: (context) => Dialog.fullscreen(
        child: Scaffold(
          appBar: AppBar(title: const Text('原圖')),
          body: Center(child: InteractiveViewer(maxScale: 6, child: _image())),
        ),
      ),
    ),
    child: Semantics(
      label: '查看原圖',
      button: true,
      child: SizedBox(height: 132, child: _image(preview: true)),
    ),
  );

  Widget _image({bool preview = false}) => Image.file(
    File(widget.imagePath),
    fit: BoxFit.contain,
    cacheWidth: preview ? 600 : null,
    errorBuilder: (_, _, _) => const Center(child: Text('無法預覽圖片')),
  );

  @override
  Widget build(BuildContext context) {
    final busy = switch (_stage) {
      _Stage.received => '已收到圖片',
      _Stage.recognizing => '正在辨識文字',
      _Stage.proposing => '正在整理事項',
      _Stage.saving => '正在儲存',
      _ => null,
    };
    final count = _drafts.where((d) => d.selected).length;
    return PopScope(
      canPop: _stage != _Stage.saving,
      child: Scaffold(
        appBar: AppBar(title: Text(_stage == _Stage.review ? '核對事項' : '匯入圖片')),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              _picture(),
              const Center(child: Text('已收到圖片 · 點選查看原圖')),
              const SizedBox(height: 16),
              if (busy != null) ...[
                const LinearProgressIndicator(),
                const SizedBox(height: 12),
                Text(busy),
              ],
              if (_notice case final notice?)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Semantics(liveRegion: true, child: Text(notice)),
                ),
              if (_stage == _Stage.editing) ...[
                TextField(
                  controller: _text,
                  onChanged: (_) => _recognized = null,
                  minLines: 3,
                  maxLines: 12,
                  decoration: const InputDecoration(
                    labelText: '辨識文字',
                    border: OutlineInputBorder(),
                  ),
                ),
                TextButton(
                  onPressed: _changeBase,
                  child: Text(
                    _base == null
                        ? '指定公告基準日期（選填）'
                        : '公告基準日期　${dateKey(_base!)}',
                  ),
                ),
                if (_needsKey)
                  OutlinedButton(
                    onPressed: () async {
                      await widget.onSettings();
                      if (mounted && _stage == _Stage.editing) await _propose();
                    },
                    child: const Text('前往金鑰設定'),
                  ),
                FilledButton(
                  onPressed: _propose,
                  child: const Text('用 GPT 整理文字'),
                ),
                TextButton(onPressed: _manual, child: const Text('手動新增草稿')),
              ],
              if (_stage == _Stage.review) ...[
                if (_base != null) Text('公告基準日期　${dateKey(_base!)}'),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    onPressed: _editText,
                    child: const Text('校正原文或基準日期'),
                  ),
                ),
                for (var i = 0; i < _drafts.length; i++) _card(_drafts[i], i),
                OutlinedButton(onPressed: _manual, child: const Text('手動新增草稿')),
                const SizedBox(height: 10),
                FilledButton(
                  onPressed: count > 0 ? _save : null,
                  child: Text('確認加入（$count）'),
                ),
              ],
              if (_ocrTime != null)
                Padding(
                  padding: const EdgeInsets.only(top: 16),
                  child: Text(
                    [
                      'OCR ${_ocrTime!.inMilliseconds} ms',
                      if (_apiTime != null)
                        'GPT ${_apiTime!.inMilliseconds} ms',
                    ].join(' · '),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _card(_Draft draft, int index) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    Widget field(
      String label,
      String value,
      ValueChanged<String> changed, {
      int lines = 1,
    }) => TextFormField(
      initialValue: value,
      onChanged: changed,
      maxLines: lines,
      decoration: InputDecoration(labelText: label),
    );

    return Card(
      key: ValueKey(draft.key),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              title: Text('加入第 ${index + 1} 筆'),
              value: draft.selected,
              onChanged: (v) => setState(() => draft.selected = v ?? false),
            ),
            if (draft.source.isNotEmpty) SelectableText('對應原文　${draft.source}'),
            field('標題', draft.title, (v) => draft.title = v),
            DropdownButtonFormField<ItemKind>(
              key: ValueKey(draft.kind),
              initialValue: draft.kind,
              isExpanded: true,
              decoration: const InputDecoration(labelText: '草稿類別'),
              items: [
                for (final kind in ItemKind.values)
                  DropdownMenuItem(value: kind, child: Text(kind.label)),
              ],
              onChanged: (v) {
                if (v != null) setState(() => draft.kind = v);
              },
            ),
            if (draft.selected && draft.savesAsMemo)
              const Text('將存為備忘')
            else if (draft.selected)
              Container(
                margin: const EdgeInsets.only(top: 12),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: colors.primaryContainer,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.event_available,
                      color: colors.onPrimaryContainer,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: DefaultTextStyle.merge(
                        style: TextStyle(color: colors.onPrimaryContainer),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text('將加入行程'),
                            Text(
                              draft.date,
                              style: theme.textTheme.headlineSmall?.copyWith(
                                color: colors.onPrimaryContainer,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            Text(
                              draft.time.trim().isEmpty ? '時間未定' : draft.time,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            if (draft.kind == ItemKind.event) ...[
              if (draft.selected &&
                  draft.date.isEmpty &&
                  draft.dateText != null) ...[
                Text('「${draft.dateText}」是指哪一天？'),
                Wrap(
                  children: [
                    TextButton(
                      onPressed: () => _pickDate(draft),
                      child: const Text('補日期'),
                    ),
                    TextButton(
                      onPressed: () =>
                          setState(() => draft.kind = ItemKind.memo),
                      child: const Text('存為備忘'),
                    ),
                  ],
                ),
              ] else if (draft.selected)
                Wrap(
                  children: [
                    TextButton(
                      onPressed: () => _pickDate(draft),
                      child: Text(draft.date.isEmpty ? '選擇日期（選填）' : '更改日期'),
                    ),
                    if (draft.date.isNotEmpty)
                      TextButton(
                        onPressed: () => setState(() => draft.date = ''),
                        child: const Text('清除日期'),
                      ),
                  ],
                ),
              field(
                '時刻（選填，HH:mm）',
                draft.time,
                (v) => setState(() => draft.time = v),
              ),
              if (draft.hint.isNotEmpty) Text('原始時間描述　${draft.hint}'),
              if (draft.date.isNotEmpty && draft.time.trim().isEmpty)
                field(
                  '當日提醒時間（選填，HH:mm）',
                  draft.reminderTime,
                  (v) => draft.reminderTime = v,
                ),
            ],
            if (draft.savesAsMemo)
              KeyedSubtree(
                key: ValueKey('body-${draft.time}'),
                child: field(
                  '備忘內文',
                  draft.body,
                  (v) => draft.editedBody = v,
                  lines: 3,
                ),
              ),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: () => setState(
                  () => _drafts.insert(index + 1, draft.split(_newKey())),
                ),
                icon: const Icon(Icons.call_split),
                label: const Text('拆成兩筆'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
