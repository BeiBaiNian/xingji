import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:timezone/timezone.dart' as tz;

import '../core/app_controller.dart';
import '../core/models.dart';
import '../core/sync_engine.dart';
import '../platform/desktop_service.dart';
import '../platform/device_services.dart';
import 'markdown_view.dart';
import 'memo_images.dart';
import 'memo_options.dart';
import 'theme.dart';

enum _BodyMode { edit, split, preview }

class MemoEditor extends StatefulWidget {
  const MemoEditor({
    super.key,
    required this.app,
    required this.memo,
    required this.onSaved,
    this.isNew = false,
  });
  final AppController app;
  final Memo memo;
  final VoidCallback onSaved;
  final bool isNew;
  @override
  State<MemoEditor> createState() => _MemoEditorState();
}

class _MemoEditorState extends State<MemoEditor> {
  late Memo draft;
  final imagesKey = GlobalKey<MemoImagesState>();
  final reminderCardKey = GlobalKey();
  late final TextEditingController title;
  late final MarkdownEditingController body;
  Timer? timer;
  Future<void>? inFlight;
  bool dirty = false, saving = false;
  bool addingImage = false;
  bool _dismissedReminderPrompt = false;
  _BodyMode _bodyMode = _BodyMode.edit;
  int revision = 0;
  String? error, baseline;
  late final Future<void> Function() flush;
  AppController get app => widget.app;

  @override
  void initState() {
    super.initState();
    draft = widget.memo;
    title = TextEditingController(text: draft.title);
    body = MarkdownEditingController(
      text: draft.body,
      markdownEnabled: app.markdownEnabled,
    );
    title.selection = TextSelection(
      baseOffset: 0,
      extentOffset: title.text.length,
    );
    baseline = app.store.get(draft.id)?.packet.operationId;
    flush = save;
    app.flushEditor = flush;
    app.submitEditor = submit;
  }

  @override
  void didUpdateWidget(covariant MemoEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!dirty && !saving && widget.memo.updatedAt != draft.updatedAt) {
      draft = widget.memo;
      title.text = draft.title;
      body.text = draft.body;
      baseline = app.store.get(draft.id)?.packet.operationId;
    }
  }

  @override
  void dispose() {
    timer?.cancel();
    if (app.flushEditor == flush) {
      app.flushEditor = null;
      app.submitEditor = null;
    }
    title.dispose();
    body.dispose();
    super.dispose();
  }

  void changed() {
    setState(() {
      dirty = true;
      revision++;
    });
    timer?.cancel();
    timer = Timer(const Duration(milliseconds: 650), () {
      unawaited(save().catchError((Object _) {}));
    });
  }

  void edit(Json fields) {
    draft = draft.edit(fields);
    changed();
  }

  Future<void> save() async {
    timer?.cancel();
    if (inFlight != null) await inFlight;
    if (!mounted || !dirty || !app.unlocked) return;
    final future = persist();
    inFlight = future;
    try {
      await future;
    } finally {
      inFlight = null;
    }
    if (mounted && dirty) await save();
  }

  Future<void> persist() async {
    setState(() {
      saving = true;
      error = null;
    });
    final savedRevision = revision;
    var memo = draft.edit({
      'title': title.text.trim().isEmpty ? '未命名备忘录' : title.text.trim(),
      'body': body.text,
    });
    if (app.store.get(draft.id)?.packet.operationId != baseline) {
      memo = memo.edit({
        'id': uuid.v4(),
        'title': '${memo.title}（本地编辑副本）',
        'conflict_of': draft.id,
      });
    }
    try {
      await app.save(
        memo,
        copyImagesFrom: memo.id == draft.id ? null : draft.id,
      );
      if (mounted) {
        setState(() {
          baseline = app.store.get(memo.id)?.packet.operationId;
          if (memo.id != draft.id) {
            // The edit was forked into a local copy. Follow the copy right away,
            // even if the user typed during the save, so later autosaves update
            // this one copy instead of forking again from the original.
            final shown = title.text.trim().isEmpty
                ? '未命名备忘录'
                : title.text.trim();
            draft = draft.edit({'id': memo.id, 'conflict_of': memo.conflictOf});
            // Show the copy's title unless the user already changed it.
            if (memo.title == '$shown（本地编辑副本）') title.text = memo.title;
          }
          if (revision == savedRevision) {
            draft = memo;
            dirty = false;
          }
        });
      }
    } catch (e) {
      if (mounted) setState(() => error = safeError(e));
      rethrow;
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Future<void> submit() async {
    if (addingImage) return;
    if (widget.isNew &&
        draft.dueAt == null &&
        app.promptReminderOnNewSave &&
        !_dismissedReminderPrompt) {
      final proceed = await _promptForReminderBeforeSave();
      if (!proceed || !mounted) return;
    }
    try {
      await save();
      if (!mounted || !app.unlocked) return;
      app.saveVersion(draft.id);
      if (mounted) widget.onSaved();
    } catch (e) {
      if (mounted) setState(() => error = safeError(e));
    }
  }

  tz.TZDateTime _defaultInitialTime() {
    final location = tz.getLocation(draft.timezone);
    final now = tz.TZDateTime.from(DateTime.now().toUtc(), location);
    return tz.TZDateTime(
      location,
      now.year,
      now.month,
      now.day,
      now.hour + 1,
    );
  }

  tz.TZDateTime get displayedTime => draft.dueAt == null
      ? _defaultInitialTime()
      : tz.TZDateTime.from(draft.dueAt!, tz.getLocation(draft.timezone));

  void setDue(int year, int month, int day, int hour, int minute) => edit({
    'due_at_utc': tz.TZDateTime(
      tz.getLocation(draft.timezone),
      year,
      month,
      day,
      hour,
      minute,
    ).toUtc().toIso8601String(),
    'snoozed_until': null,
  });

  Future<void> chooseDate() async {
    final wasUnset = draft.dueAt == null;
    final initial = displayedTime;
    final date = await showDatePicker(
      context: context,
      initialDate: DateTime(initial.year, initial.month, initial.day),
      firstDate: DateTime(1900),
      lastDate: DateTime(2200),
      initialEntryMode: DatePickerEntryMode.calendarOnly,
    );
    if (date != null && mounted) {
      setDue(date.year, date.month, date.day, initial.hour, initial.minute);
      if (wasUnset && mounted) {
        await chooseTime();
      }
    }
  }

  Future<void> chooseTime() async {
    final initial = displayedTime;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: initial.hour, minute: initial.minute),
      initialEntryMode: TimePickerEntryMode.dialOnly,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true),
        child: child!,
      ),
    );
    if (time != null && mounted) {
      setDue(initial.year, initial.month, initial.day, time.hour, time.minute);
    }
  }

  Future<bool> _chooseDateAndTime() async {
    final initial = displayedTime;
    final date = await showDatePicker(
      context: context,
      initialDate: DateTime(initial.year, initial.month, initial.day),
      firstDate: DateTime(1900),
      lastDate: DateTime(2200),
      initialEntryMode: DatePickerEntryMode.calendarOnly,
    );
    if (date == null || !mounted) return false;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: initial.hour, minute: initial.minute),
      initialEntryMode: TimePickerEntryMode.dialOnly,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true),
        child: child!,
      ),
    );
    if (time == null || !mounted) return false;
    setDue(date.year, date.month, date.day, time.hour, time.minute);
    return true;
  }

  Future<bool> _promptForReminderBeforeSave() async {
    final location = tz.getLocation(draft.timezone);
    final nowLocal = tz.TZDateTime.from(DateTime.now().toUtc(), location);
    final showTonight = nowLocal.hour < 20;
    var dontAskAgain = false;

    final presets = <({Key key, String label, DateTime targetUtc})>[
      (
        key: const Key('prompt-preset-30m'),
        label: '30 分钟后',
        targetUtc: DateTime.now().toUtc().add(const Duration(minutes: 30)),
      ),
      (
        key: const Key('prompt-preset-1h'),
        label: '1 小时后',
        targetUtc: DateTime.now().toUtc().add(const Duration(hours: 1)),
      ),
      if (showTonight)
        (
          key: const Key('prompt-preset-tonight'),
          label: '今晚 20:00',
          targetUtc: tz.TZDateTime(
            location,
            nowLocal.year,
            nowLocal.month,
            nowLocal.day,
            20,
          ).toUtc(),
        )
      else
        (
          key: const Key('prompt-preset-2h'),
          label: '2 小时后',
          targetUtc: DateTime.now().toUtc().add(const Duration(hours: 2)),
        ),
      (
        key: const Key('prompt-preset-tomorrow'),
        label: '明早 09:00',
        targetUtc: tz.TZDateTime(
          location,
          nowLocal.year,
          nowLocal.month,
          nowLocal.day + 1,
          9,
        ).toUtc(),
      ),
    ];

    final decision = await showDialog<({String action, DateTime? dueUtc})>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          key: const Key('new-memo-reminder-dialog'),
          scrollable: true,
          title: const Text('尚未设置提醒时间'),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('这条新建备忘录还没有提醒时间，是否现在安排？'),
                const SizedBox(height: 14),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final preset in presets)
                      ActionChip(
                        key: preset.key,
                        label: Text(preset.label),
                        onPressed: () => Navigator.pop(dialogContext, (
                          action: 'preset',
                          dueUtc: preset.targetUtc,
                        )),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                CheckboxListTile(
                  key: const Key('prompt-dont-ask-again'),
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  dense: true,
                  value: dontAskAgain,
                  onChanged: (v) =>
                      setDialogState(() => dontAskAgain = v ?? false),
                  title: const Text(
                    '以后不再提示（可在设置中重新开启）',
                    style: TextStyle(fontSize: 12),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              key: const Key('prompt-save-without-reminder'),
              onPressed: () => Navigator.pop(dialogContext, (
                action: 'skip',
                dueUtc: null,
              )),
              child: const Text('不设提醒，直接保存'),
            ),
            FilledButton(
              key: const Key('prompt-pick-datetime'),
              onPressed: () => Navigator.pop(dialogContext, (
                action: 'pick',
                dueUtc: null,
              )),
              child: const Text('选择日期和时间'),
            ),
          ],
        ),
      ),
    );
    if (decision == null || !mounted) return false;
    if (dontAskAgain) {
      await app.setting('prompt_reminder_on_new_save', false);
    }
    switch (decision.action) {
      case 'preset':
        edit({
          'due_at_utc': decision.dueUtc!.toIso8601String(),
          'snoozed_until': null,
        });
        return true;
      case 'skip':
        _dismissedReminderPrompt = true;
        return true;
      case 'pick':
        return _chooseDateAndTime();
      default:
        return false;
    }
  }

  void _wrapSelection(String before, String after, {String placeholder = ''}) {
    final text = body.text;
    final sel = body.selection;
    final start = sel.isValid ? sel.start : text.length;
    final end = sel.isValid ? sel.end : text.length;
    final selected = start < end ? text.substring(start, end) : placeholder;
    final replacement = '$before$selected$after';
    final nextText = text.replaceRange(start, end, replacement);
    body.value = TextEditingValue(
      text: nextText,
      selection: TextSelection(
        baseOffset: start + before.length,
        extentOffset: start + before.length + selected.length,
      ),
    );
    changed();
  }

  void _prefixCurrentLine(String prefix) {
    final text = body.text;
    final sel = body.selection;
    final cursor = sel.isValid ? sel.start : text.length;
    final lineStart = cursor == 0 ? 0 : text.lastIndexOf('\n', cursor - 1) + 1;
    final nextText = text.replaceRange(lineStart, lineStart, prefix);
    body.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: cursor + prefix.length),
    );
    changed();
  }

  void _scrollToReminderCard() {
    final target = reminderCardKey.currentContext;
    if (target != null) {
      Scrollable.ensureVisible(
        target,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
      );
    }
  }

  Future<void> moreOptions() async {
    final result = await memoOptionsDialog(context, draft);
    if (result != null && mounted) {
      draft = result;
      changed();
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = colorsOf(context);
    final time = displayedTime;
    final compact = MediaQuery.sizeOf(context).width < 600;
    final pending = app.store.hasPending(draft.id) && app.sync.config != null;
    body.markdownEnabled = app.markdownEnabled;
    final bodyField = TextField(
      key: const Key('memo-body'),
      controller: body,
      minLines: 5,
      maxLines: 12,
      style: const TextStyle(fontSize: 15, height: 1.7),
      decoration: const InputDecoration(
        labelText: '内容',
        hintText: '补充需要记住的内容…（支持 Markdown）',
        alignLabelWithHint: true,
      ),
      onChanged: (_) => changed(),
    );
    Widget buildPreviewBox() => Container(
      key: const Key('memo-body-preview'),
      width: double.infinity,
      constraints: const BoxConstraints(minHeight: 148),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Theme.of(context).brightness == Brightness.dark
            ? c.raised.withValues(alpha: .4)
            : Colors.white.withValues(alpha: .72),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: c.line.withValues(alpha: .82)),
      ),
      child: body.text.trim().isEmpty
          ? Text('暂无正文预览', style: TextStyle(color: c.muted, fontSize: 14))
          : XingjiMarkdownView(data: body.text, baseFontSize: 15),
    );
    return ColoredBox(
      color: c.panel,
      child: Column(
        children: [
          Expanded(
            child: SingleChildScrollView(
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 16 : 30,
                vertical: 24,
              ),
              child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 900),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '编辑备忘录',
                        style: TextStyle(color: c.muted, fontSize: 13),
                      ),
                      const SizedBox(height: 18),
                      Actions(
                        actions: {
                          if (Theme.of(context).platform ==
                              TargetPlatform.windows)
                            PasteTextIntent: _MemoPasteAction(
                              app.desktop,
                              imagesKey,
                            ),
                        },
                        child: Column(
                          children: [
                            TextField(
                              key: const Key('memo-title'),
                              controller: title,
                              autofocus: true,
                              maxLines: 2,
                              minLines: 1,
                              maxLength: 200,
                              style: const TextStyle(
                                fontSize: 26,
                                fontWeight: FontWeight.w600,
                              ),
                              decoration: const InputDecoration(
                                labelText: '标题',
                                hintText: '要记下什么？',
                                counterText: '',
                              ),
                              onChanged: (_) => changed(),
                            ),
                            const SizedBox(height: 18),
                            if (app.markdownEnabled)
                              LayoutBuilder(
                                builder: (context, constraints) {
                                  final wide = constraints.maxWidth >= 720;
                                  final effectiveMode =
                                      !wide && _bodyMode == _BodyMode.split
                                      ? _BodyMode.edit
                                      : _bodyMode;
                                  Widget modeButton(
                                    _BodyMode target,
                                    String label,
                                    Key key,
                                  ) {
                                    final active = effectiveMode == target;
                                    return InkWell(
                                      key: key,
                                      borderRadius: BorderRadius.circular(8),
                                      onTap: () =>
                                          setState(() => _bodyMode = target),
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 10,
                                          vertical: 4,
                                        ),
                                        decoration: BoxDecoration(
                                          color: active
                                              ? c.cyan.withValues(alpha: .14)
                                              : Colors.transparent,
                                          borderRadius: BorderRadius.circular(
                                            8,
                                          ),
                                        ),
                                        child: Text(
                                          label,
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: active
                                                ? FontWeight.w600
                                                : FontWeight.w400,
                                            color: active ? c.cyan : c.muted,
                                          ),
                                        ),
                                      ),
                                    );
                                  }

                                  Widget fmtBtn(
                                    String tooltip,
                                    IconData icon,
                                    VoidCallback onTap,
                                  ) => IconButton(
                                    tooltip: tooltip,
                                    visualDensity: VisualDensity.compact,
                                    constraints: const BoxConstraints(
                                      minWidth: 30,
                                      minHeight: 30,
                                    ),
                                    padding: EdgeInsets.zero,
                                    iconSize: 17,
                                    color: c.muted,
                                    onPressed: onTap,
                                    icon: Icon(icon),
                                  );

                                  return Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Padding(
                                        padding: const EdgeInsets.only(
                                          bottom: 8,
                                        ),
                                        child: Row(
                                          children: [
                                            if (effectiveMode !=
                                                _BodyMode.preview) ...[
                                              fmtBtn(
                                                '粗体',
                                                Icons.format_bold,
                                                () => _wrapSelection(
                                                  '**',
                                                  '**',
                                                  placeholder: '加粗内容',
                                                ),
                                              ),
                                              fmtBtn(
                                                '行内代码',
                                                Icons.code_rounded,
                                                () => _wrapSelection(
                                                  '`',
                                                  '`',
                                                  placeholder: 'code',
                                                ),
                                              ),
                                              fmtBtn(
                                                '无序列表',
                                                Icons.format_list_bulleted,
                                                () => _prefixCurrentLine('- '),
                                              ),
                                              fmtBtn(
                                                '标题',
                                                Icons.title_rounded,
                                                () => _prefixCurrentLine('## '),
                                              ),
                                            ],
                                            const Spacer(),
                                            Container(
                                              padding: const EdgeInsets.all(2),
                                              decoration: BoxDecoration(
                                                color: c.raised.withValues(
                                                  alpha: .7,
                                                ),
                                                borderRadius:
                                                    BorderRadius.circular(10),
                                              ),
                                              child: Row(
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  modeButton(
                                                    _BodyMode.edit,
                                                    '编辑',
                                                    const Key(
                                                      'editor-mode-edit',
                                                    ),
                                                  ),
                                                  if (wide)
                                                    modeButton(
                                                      _BodyMode.split,
                                                      '分栏',
                                                      const Key(
                                                        'editor-mode-split',
                                                      ),
                                                    ),
                                                  modeButton(
                                                    _BodyMode.preview,
                                                    '预览',
                                                    const Key(
                                                      'editor-mode-preview',
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      if (effectiveMode == _BodyMode.edit)
                                        bodyField
                                      else if (effectiveMode == _BodyMode.split)
                                        Row(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Expanded(child: bodyField),
                                            const SizedBox(width: 14),
                                            Expanded(child: buildPreviewBox()),
                                          ],
                                        )
                                      else
                                        buildPreviewBox(),
                                    ],
                                  );
                                },
                              )
                            else
                              bodyField,
                          ],
                        ),
                      ),
                      MemoImages(
                        key: imagesKey,
                        app: app,
                        memoId: draft.id,
                        onBusyChanged: (value) =>
                            setState(() => addingImage = value),
                      ),
                      const SizedBox(height: 22),
                      Container(
                        key: reminderCardKey,
                        padding: const EdgeInsets.all(20),
                        decoration: BoxDecoration(
                          color: c.cyan.withValues(alpha: .06),
                          border: Border.all(
                            color: c.cyan.withValues(alpha: .35),
                          ),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(
                                  Icons.notifications_active_outlined,
                                  color: c.cyan,
                                  size: 25,
                                ),
                                const SizedBox(width: 10),
                                const Expanded(
                                  child: Text(
                                    '提醒时间',
                                    style: TextStyle(
                                      fontSize: 18,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                                if (draft.dueAt != null)
                                  TextButton(
                                    onPressed: () {
                                      _dismissedReminderPrompt = true;
                                      edit({
                                        'due_at_utc': null,
                                        'snoozed_until': null,
                                        'recurrence': 'none',
                                      });
                                    },
                                    child: const Text('取消提醒'),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 14),
                            LayoutBuilder(
                              builder: (context, constraints) => Wrap(
                                spacing: 12,
                                runSpacing: 12,
                                children: [
                                  SizedBox(
                                    width: constraints.maxWidth < 420
                                        ? constraints.maxWidth
                                        : (constraints.maxWidth - 12) / 2,
                                    child: _TimeButton(
                                      label: '日期',
                                      value: draft.dueAt == null
                                          ? '选择日期'
                                          : '${time.year}/${time.month.toString().padLeft(2, '0')}/${time.day.toString().padLeft(2, '0')}',
                                      icon: Icons.calendar_today_outlined,
                                      onPressed: chooseDate,
                                    ),
                                  ),
                                  SizedBox(
                                    width: constraints.maxWidth < 420
                                        ? constraints.maxWidth
                                        : (constraints.maxWidth - 12) / 2,
                                    child: _TimeButton(
                                      label: '时间',
                                      value: draft.dueAt == null
                                          ? '选择时间'
                                          : '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}',
                                      icon: Icons.schedule,
                                      onPressed: chooseTime,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 12),
                            Wrap(
                              spacing: 8,
                              runSpacing: 4,
                              children: [
                                for (final minutes in [5, 10, 30, 60])
                                  ActionChip(
                                    label: Text('$minutes 分钟后'),
                                    onPressed: () => edit({
                                      'due_at_utc': DateTime.now()
                                          .toUtc()
                                          .add(Duration(minutes: minutes))
                                          .toIso8601String(),
                                      'snoozed_until': null,
                                    }),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            Text(
                              '时区：${draft.timezone} · 日期和时间均可单独调整',
                              style: TextStyle(fontSize: 12, color: c.muted),
                            ),
                            if (DeviceServices.mobile &&
                                app.quiet &&
                                !draft.forceAlarm &&
                                draft.dueAt != null &&
                                (draft.snoozedUntil != null
                                        ? [draft.snoozedUntil!]
                                        : draft.reminderOffsets
                                              .toSet()
                                              .map(
                                                (offset) => draft.dueAt!
                                                    .subtract(
                                                      Duration(minutes: offset),
                                                    ),
                                              ))
                                    .any((t) {
                                      final local = t.toLocal();
                                      return local.hour >= 22 || local.hour < 8;
                                    }))
                              Padding(
                                key: const Key('memo-quiet-hours-notice'),
                                padding: const EdgeInsets.only(top: 10),
                                child: Container(
                                  width: double.infinity,
                                  padding: const EdgeInsets.all(10),
                                  decoration: BoxDecoration(
                                    color: const Color(0x18D97706),
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(
                                      color: const Color(0x66D97706),
                                    ),
                                  ),
                                  child: Text(
                                    '当前已开启「夜间勿扰（22:00—08:00）」，此提醒将顺延至 08:00；如需夜间按时响闹钟，可开启下方「不受夜间勿扰顺延」或在设置中关闭夜间勿扰。',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: c.ink,
                                    ),
                                  ),
                                ),
                              ),
                            if (DeviceServices.mobile)
                              Material(
                                type: MaterialType.transparency,
                                child: SwitchListTile.adaptive(
                                  key: const Key('memo-force-alarm'),
                                  contentPadding: EdgeInsets.zero,
                                  title: const Text('不受夜间勿扰顺延'),
                                  subtitle: Text(
                                    draft.dueAt == null
                                        ? '先选择提醒日期和时间，再按需开启夜间强提醒（仅 Android 生效）'
                                        : '开启后即使在 22:00—08:00 夜间勿扰时段也按设定时间响闹钟；关闭全局闹钟时此条仍响闹钟',
                                  ),
                                  value: draft.forceAlarm,
                                  onChanged: draft.dueAt == null
                                      ? null
                                      : (v) => edit({'force_alarm': v}),
                                ),
                              ),
                            if (!app.desktop.ready ||
                                (DeviceServices.mobile
                                    ? (!app.desktop.notificationsAllowed ||
                                          !app.desktop.exact ||
                                          ((app.desktop.alarmMode ||
                                                  draft.forceAlarm)
                                              ? (!app.desktop.alarmChannelAllowed ||
                                                    !app.desktop.alarmChannelHighPriority)
                                              : !app.desktop.allowed))
                                    : !app.desktop.allowed))
                              Padding(
                                padding: const EdgeInsets.only(top: 8),
                                child: Text(
                                  DeviceServices.mobile &&
                                          (app.desktop.alarmMode ||
                                              draft.forceAlarm) &&
                                          (!app.desktop.alarmChannelAllowed ||
                                              !app.desktop.alarmChannelHighPriority)
                                      ? '闹铃通知渠道已关闭或非高优先级，请在设置 → 系统提醒中检查'
                                      : app.desktop.status,
                                  style: TextStyle(
                                    color: c.danger,
                                    fontSize: 12,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 14),
                      OutlinedButton.icon(
                        onPressed: moreOptions,
                        icon: const Icon(Icons.tune, size: 18),
                        label: const Text('更多设置 · 标签、时区、重要程度'),
                      ),
                      if (draft.tags.isNotEmpty ||
                          draft.priority != 1 ||
                          draft.recurrence != 'none')
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Text(
                            '已应用可选设置，可随时修改',
                            style: TextStyle(color: c.muted, fontSize: 12),
                          ),
                        ),
                      if (draft.conflictOf != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 12),
                          child: Text(
                            '这是一份冲突副本，原备忘录也已保留。',
                            style: TextStyle(color: c.violet),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          const Divider(),
          Padding(
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 16 : 30,
              vertical: 12,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (error != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Text(error!, style: TextStyle(color: c.danger)),
                  ),
                Builder(
                  builder: (context) {
                    final statusDot = StatusDot(
                      dirty || saving
                          ? '正在自动保存…'
                          : pending
                          ? '已自动保存 · 等待同步'
                          : '已自动保存',
                      compact: true,
                    );
                    final reminderPill = Tooltip(
                      message: draft.dueAt == null ? '跳转到提醒时间设置' : '查看或调整提醒时间',
                      child: InkWell(
                        key: const Key('editor-reminder-pill'),
                        borderRadius: BorderRadius.circular(10),
                        onTap: _scrollToReminderCard,
                        child: Container(
                          padding: EdgeInsets.symmetric(
                            horizontal: compact ? 8 : 10,
                            vertical: compact ? 4 : 6,
                          ),
                          decoration: BoxDecoration(
                            color: draft.dueAt == null
                                ? c.raised.withValues(alpha: .75)
                                : c.cyan.withValues(alpha: .10),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: draft.dueAt == null
                                  ? c.cyan.withValues(alpha: .42)
                                  : c.cyan.withValues(alpha: .32),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                draft.dueAt == null
                                    ? Icons.notifications_none_rounded
                                    : Icons.notifications_active_outlined,
                                size: 14,
                                color: c.cyan,
                              ),
                              const SizedBox(width: 4),
                              Flexible(
                                child: Text(
                                  draft.dueAt == null
                                      ? '未设提醒'
                                      : dateLabel(draft.reminderAt),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w500,
                                    color: draft.dueAt == null
                                        ? c.muted
                                        : c.cyan,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                    final saveButton = Pressable(
                      child: FilledButton.icon(
                        key: const Key('save-and-return'),
                        onPressed: saving || addingImage ? null : submit,
                        icon: const Icon(Icons.check, size: 19),
                        label: const Text('保存并返回'),
                      ),
                    );
                    if (compact) {
                      return Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                statusDot,
                                const SizedBox(height: 5),
                                reminderPill,
                              ],
                            ),
                          ),
                          const SizedBox(width: 10),
                          saveButton,
                        ],
                      );
                    }
                    return Row(
                      children: [
                        Expanded(child: statusDot),
                        const SizedBox(width: 8),
                        reminderPill,
                        const SizedBox(width: 10),
                        saveButton,
                      ],
                    );
                  },
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _MemoPasteAction extends Action<PasteTextIntent> {
  _MemoPasteAction(this.desktop, this.imagesKey);

  final DesktopService desktop;
  final GlobalKey<MemoImagesState> imagesKey;

  @override
  Future<void> invoke(PasteTextIntent intent) async {
    // EditableText supplies its default action only for this invocation.
    final textAction = callingAction;
    final images = imagesKey.currentState;
    if (intent.cause != SelectionChangedCause.keyboard ||
        !HardwareKeyboard.instance.isControlPressed ||
        images == null) {
      textAction?.invoke(intent);
      return;
    }
    final field = FocusManager.instance.primaryFocus;
    bool stillEditing() => images.mounted && field?.hasPrimaryFocus == true;
    void pasteText() {
      if (stillEditing()) textAction?.invoke(intent);
    }

    if (await desktop.hasClipboardImage()) {
      if (stillEditing()) await images.pasteFromClipboard(onEmpty: pasteText);
    } else {
      pasteText();
    }
  }
}

class _TimeButton extends StatelessWidget {
  const _TimeButton({
    required this.label,
    required this.value,
    required this.icon,
    required this.onPressed,
  });
  final String label, value;
  final IconData icon;
  final VoidCallback onPressed;
  @override
  Widget build(BuildContext context) => Pressable(
    child: OutlinedButton(
      style: OutlinedButton.styleFrom(
        padding: const EdgeInsets.all(16),
        backgroundColor: colorsOf(context).panel,
      ),
      onPressed: onPressed,
      child: Row(
        children: [
          Icon(icon, size: 24),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    color: colorsOf(context).muted,
                    fontSize: 12,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  value,
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}
