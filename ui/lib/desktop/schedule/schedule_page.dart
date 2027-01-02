import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:ui/desktop/desktop_controller.dart';
import 'package:ui/desktop/desktop_models.dart';
import 'package:ui/desktop/dispatch/worktree_service.dart';
import 'package:ui/desktop/desktop_window_chrome.dart';
import 'package:ui/desktop/schedule/desktop_schedule.dart';
import 'package:ui/desktop/shell/workbench_sheet.dart';
import 'package:ui/desktop/shell/desktop_detail.dart';
import 'package:ui/theme/theme_context.dart';
import 'package:ui/widgets/agent_brand_icon.dart';
import 'package:ui/widgets/provider_vendor_icon.dart';
import 'package:ui/widgets/settings_ui.dart';

class DesktopSchedulePage extends StatefulWidget {
  const DesktopSchedulePage({
    super.key,
    required this.controller,
    required this.onOpenConversation,
    required this.onBack,
    this.onShowSidebar,
  });
  final DesktopWorkbenchController controller;
  final ValueChanged<String> onOpenConversation;
  final VoidCallback onBack;
  final VoidCallback? onShowSidebar;
  @override
  State<DesktopSchedulePage> createState() => DesktopSchedulePageState();
}

class DesktopSchedulePageState extends State<DesktopSchedulePage> {
  final _scroll = ScrollController();
  final _editorKey = GlobalKey<_ScheduleEditorState>();
  bool _editing = false;
  DesktopSchedule? _original;
  String? _source;
  String? _prompt;
  String? _title;
  DesktopTiming? _time;
  Completer<bool>? _pending;

  bool get hasProposal => _pending != null;
  bool get editing => _editing;
  @override
  void dispose() {
    _pending?.complete(false);
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _edit({
    DesktopSchedule? task,
    String? sourceId,
    String? title,
    String? prompt,
    DesktopTiming? time,
  }) async {
    if (_editing) return;
    setState(() {
      error = null;
      _original = task;
      _editing = true;
      _source = sourceId;
      _prompt = prompt;
      _time = time;
      _title = title;
    });
  }

  Future<bool> propose(
    String sourceId,
    String prompt, {
    String? title,
    DesktopTiming? timing,
  }) {
    if (_editing) {
      return Future.value(false);
    }
    _edit(sourceId: sourceId, title: title, prompt: prompt, time: timing);
    _pending = Completer<bool>();
    return _pending!.future;
  }

  void finish(bool saved) {
    if (_editorKey.currentState?.saving == true && !saved) return;
    final pending = _pending;
    _pending = null;
    setState(() {
      _editing = false;
      _original = null;
    });
    pending?.complete(saved);
    if (pending != null) widget.onBack();
  }

  void back() {
    if (_editing) {
      finish(false);
    } else {
      widget.onBack();
    }
  }

  DesktopWorkbenchController get c => widget.controller;
  String? error;
  String? expanded;

  Future<void> _perform(Future<void> Function() task) async {
    setState(() => error = null);
    try {
      await task();
    } catch (e) {
      if (mounted) setState(() => error = workbenchError(e));
    }
  }

  Future<void> _delete(DesktopSchedule job) async {
    if (!await confirmWorkbenchAction(
      context,
      title: '删除「${job.title}」？',
      message: '定时计划将被移除，已有会话和工作树保留。',
      action: '删除',
      destructive: true,
    )) {
      return;
    }
    await c.deleteSchedule(job.id);
  }

  Widget _job(DesktopSchedule job) {
    final last = job.latest;
    final open = expanded == job.id;
    final palette = context.omniPalette;
    final target = c.recordById(job.threadId);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        OmniSettingsTile(
          tileKey: ValueKey('schedule-${job.id}'),
          title: job.title,
          translateText: false,
          icon: job.enabled ? LucideIcons.clock3 : LucideIcons.alarmClockOff,
          subtitle:
              '${job.timing.label} · ${target?.title ?? (job.cwd.isEmpty ? '无项目' : desktopProjectDisplayName(job.cwd))}',
          bottomNote: [
            if (job.enabled && job.next != null)
              '下次 ${desktopDate(job.next!)}'
            else if (!job.pending)
              '已停用',
            if (last != null)
              '${last.status.label} · ${desktopDate(last.started)}',
          ].join('    '),
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 14),
          onTap: () => setState(() => expanded = open ? null : job.id),
          showChevron: false,
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              DesktopToolbarIconButton(
                icon: job.pending ? LucideIcons.square : LucideIcons.play,
                tooltip: job.pending ? '停止本次运行' : '立即运行',
                onPressed: () => _perform(() async {
                  if (job.pending) {
                    await c.stopScheduleRun(job.id);
                  } else {
                    setState(() => expanded = job.id);
                    await c.runSchedule(job.id);
                  }
                }),
              ),
              DesktopToolbarIconButton(
                icon: LucideIcons.pencil,
                tooltip: '编辑任务',
                onPressed: job.pending ? null : () => _edit(task: job),
              ),
              DesktopToolbarIconButton(
                icon: LucideIcons.trash2,
                tooltip: '删除任务',
                onPressed: job.pending
                    ? null
                    : () => _perform(() => _delete(job)),
              ),
              const SizedBox(width: 8),
              OmniSettingsSwitch(
                compact: true,
                value: job.enabled,
                onToggle: (v) => _perform(() => c.enableSchedule(job.id, v)),
              ),
            ],
          ),
        ),
        if (open)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SelectableText(
                  job.prompt,
                  style: TextStyle(
                    fontSize: 13,
                    color: palette.textPrimary,
                    height: 1.45,
                  ),
                ),
                const SizedBox(height: 5),
                Row(
                  children: [
                    if (job.modelId case final id?)
                      ProviderVendorIcon.model(
                        id,
                        fallbackAgentId: job.presetId,
                        size: 14,
                      )
                    else
                      AgentBrandIcon(agentId: job.presetId, size: 14),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        [
                          job.destination.label,
                          if (job.worktree) '独立工作树',
                          if (job.modelId != null) job.modelId!,
                          job.cwd.isEmpty || target?.projectless == true
                              ? '无项目'
                              : job.cwd,
                        ].join(' · '),
                        style: TextStyle(
                          fontSize: 12,
                          color: palette.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
                for (final run in job.runs)
                  OmniSettingsTile(
                    title: '${desktopDate(run.started)} · ${run.status.label}',
                    translateText: false,
                    subtitle:
                        run.detail ?? c.recordById(run.conversationId)?.title,
                    padding: const EdgeInsets.symmetric(vertical: 7),
                    onTap: c.recordById(run.conversationId) == null
                        ? null
                        : () => widget.onOpenConversation(run.conversationId!),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: c,
    builder: (context, _) {
      final tasks = c.schedules.toList()
        ..sort((a, b) {
          if (a.pending != b.pending) return a.pending ? -1 : 1;
          if (a.enabled != b.enabled) return a.enabled ? -1 : 1;
          return (a.next?.millisecondsSinceEpoch ?? 0).compareTo(
            b.next?.millisecondsSinceEpoch ?? 0,
          );
        });
      final upcoming = tasks.where((e) => e.enabled || e.pending).toList();
      final stopped = tasks.where((e) => !e.enabled && !e.pending).toList();
      final palette = context.omniPalette;
      final leading = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (widget.onShowSidebar != null)
            DesktopToolbarIconButton(
              icon: LucideIcons.panelLeft,
              tooltip: '展开侧栏',
              onPressed: widget.onShowSidebar,
            ),
          DesktopBackButton(label: _editing ? '定时任务' : '返回会话', onTap: back),
        ],
      );
      if (_editing) {
        return _ScheduleEditor(
          key: _editorKey,
          controller: c,
          job: _original,
          initialPrompt: _prompt,
          initialTitle: _title,
          initialTime: _time,
          sourceId: _source,
          leading: leading,
          insetTrafficLights: widget.onShowSidebar != null,
          onFinish: finish,
        );
      }
      return DesktopDetailPane(
        key: const ValueKey('schedules-page'),
        title: '定时任务',
        error: error,
        subtitle: '按这台 Mac 的本地时间执行。休眠或退出期间错过的任务，恢复后合并执行一次。',
        leading: leading,
        insetTrafficLights: widget.onShowSidebar != null,
        actions: [
          FilledButton.icon(
            key: const ValueKey('new-schedule'),
            onPressed: () => _edit(),
            icon: const Icon(LucideIcons.plus, size: 15),
            label: const Text('新建任务'),
          ),
        ],
        child: ListView(
          key: const PageStorageKey('schedules-scroll'),
          controller: _scroll,
          children: [
            if (tasks.isEmpty) ...[
              if (c.projects.isEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 20),
                  child: Text(
                    '未选择项目时，每次新建会话都会使用独立目录。',
                    style: TextStyle(
                      fontSize: 13,
                      color: palette.textSecondary,
                    ),
                  ),
                ),
              DesktopDetailSection(
                title: '开始使用',
                children: [
                  for (final template in const [
                    (
                      LucideIcons.gitPullRequest,
                      '每日项目进展',
                      '每个工作日早晨汇总项目的最新变更',
                      '请汇总上一个工作日以来的 Git 提交与本地变更，列出完成事项、风险和今天的建议。',
                      DesktopRepeat.weekdays,
                    ),
                    (
                      LucideIcons.listChecks,
                      '每周待办整理',
                      '每周一检查项目中尚未完成的工作',
                      '请检查项目中的待办和最近提交，整理这一周的优先事项，附上对应文件路径。',
                      DesktopRepeat.weekly,
                    ),
                  ])
                    OmniSettingsTile(
                      title: template.$2,
                      subtitle: template.$3,
                      translateText: false,
                      padding: const EdgeInsets.symmetric(
                        vertical: 15,
                        horizontal: 2,
                      ),
                      icon: template.$1,
                      onTap: () {
                        final now = c.now();
                        final morning = DateTime(
                          now.year,
                          now.month,
                          now.day + 1,
                          9,
                        );
                        _edit(
                          title: template.$2,
                          prompt: template.$4,
                          time: DesktopTiming(
                            start: morning,
                            repeat: template.$5,
                            weekdays: {1},
                          ),
                        );
                      },
                    ),
                ],
              ),
            ] else ...[
              if (upcoming.isNotEmpty)
                DesktopDetailSection(
                  title: '运行中与即将执行',
                  children: [for (final job in upcoming) _job(job)],
                ),
              if (stopped.isNotEmpty)
                DesktopDetailSection(
                  title: '已暂停或结束',
                  children: [for (final job in stopped) _job(job)],
                ),
            ],
            DesktopDetailSection(
              title: '运行方式',
              children: [
                OmniSettingsTile(
                  title: '关闭窗口后继续运行',
                  translateText: false,
                  padding: const EdgeInsets.symmetric(
                    vertical: 16,
                    horizontal: 2,
                  ),
                  subtitle: '关闭窗口或按 ⌘W 时仅隐藏窗口，按 ⌘Q 退出后将暂停调度。需要审批时请重新打开窗口。',
                  showChevron: false,
                  trailing: OmniSettingsSwitch(
                    compact: true,
                    value: c.backgroundSchedules,
                    onToggle: (v) =>
                        _perform(() => c.setBackgroundSchedules(v)),
                  ),
                ),
              ],
            ),
            if (tasks.isEmpty)
              Text(
                '也可以在会话中输入 /schedule 和任务内容。',
                style: TextStyle(fontSize: 12.5, color: palette.textSecondary),
              ),
            const SizedBox(height: 32),
          ],
        ),
      );
    },
  );
}

class _ScheduleEditor extends StatefulWidget {
  const _ScheduleEditor({
    super.key,
    required this.controller,
    required this.leading,
    required this.onFinish,
    required this.insetTrafficLights,
    this.job,
    this.initialPrompt,
    this.initialTitle,
    this.sourceId,
    this.initialTime,
  });
  final Widget leading;
  final ValueChanged<bool> onFinish;
  final bool insetTrafficLights;
  final String? initialTitle;
  final DesktopWorkbenchController controller;
  final DesktopSchedule? job;
  final String? initialPrompt;
  final String? sourceId;
  final DesktopTiming? initialTime;
  @override
  State<_ScheduleEditor> createState() => _ScheduleEditorState();
}

class _ScheduleEditorState extends State<_ScheduleEditor> {
  DesktopWorkbenchController get c => widget.controller;
  DesktopSchedule? get original => widget.job;
  DesktopConversationRecord? get source =>
      c.recordById(widget.sourceId) ?? c.selectedConversation;
  late final initial = original?.timing ?? widget.initialTime;
  late final name = TextEditingController(
    text:
        original?.title ??
        widget.initialTitle ??
        (widget.initialPrompt == null
            ? ''
            : conversationTitleFromPrompt(widget.initialPrompt!)),
  );
  late final prompt = TextEditingController(
    text: original?.prompt ?? widget.initialPrompt ?? '',
  );
  late final interval = TextEditingController(
    text: '${initial?.minutes ?? 60}',
  );
  late final time = TextEditingController(
    text: desktopDate(
      initial?.start ?? c.now().add(const Duration(minutes: 10)),
    ),
  );
  late final days = initial?.weekdays.isNotEmpty == true
      ? initial!.weekdays.toSet()
      : {c.now().weekday};
  late DesktopRepeat repeat = initial?.repeat ?? DesktopRepeat.daily;
  late DesktopDestination destination =
      original?.destination ?? DesktopDestination.separate;
  late String cwd = original?.destination == DesktopDestination.separate
      ? original!.cwd
      : source?.projectless == false
      ? source!.cwd
      : c.newChatCwd ?? '';
  late String presetId =
      original?.presetId ?? source?.presetId ?? c.defaultPresetId;
  late String? threadId = original?.threadId ?? source?.id;
  late final model = TextEditingController(
    text:
        original?.modelId ??
        (source?.presetId == presetId ? source?.modelId : null),
  );
  late bool tree = original?.worktree ?? false;
  bool saving = false;
  String? error;

  @override
  void dispose() {
    for (final field in [name, prompt, interval, time, model]) {
      field.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    setState(() {
      saving = true;
      error = null;
    });
    try {
      final date = DateTime.tryParse(time.text.trim());
      if (date == null || desktopDate(date) != time.text.trim()) {
        throw const FormatException('时间格式应为 YYYY-MM-DD HH:mm');
      }
      final attached = destination == DesktopDestination.separate
          ? null
          : c.recordById(threadId);
      final preset = attached?.presetId ?? presetId;
      if (attached == null && destination != DesktopDestination.separate) {
        throw StateError('请选择目标会话');
      }
      final modelId = attached == null ? model.text.trim() : null;
      final provider = c.providerFor(preset);
      if (provider != null &&
          modelId != null &&
          modelId.isNotEmpty &&
          !provider.models.contains(modelId)) {
        throw StateError('提供商没有该模型，请重新选择');
      }
      final job = DesktopSchedule(
        id: original?.id ?? 'schedule-${DateTime.now().microsecondsSinceEpoch}',
        title: name.text.trim(),
        prompt: prompt.text.trim(),
        cwd: attached?.cwd ?? cwd,
        presetId: preset,
        destination: destination,
        threadId: attached?.id,
        timing: DesktopTiming(
          repeat: repeat,
          start: date,
          minutes: int.tryParse(interval.text) ?? 0,
          weekdays: days.toSet(),
        ),
        worktree: attached == null && tree,
        modelId: modelId?.isNotEmpty == true ? modelId : null,
        createdFrom: original?.createdFrom ?? widget.sourceId,
      );
      if (job.worktree) {
        const service = DispatchWorktreeService();
        final repo = await service.inspect(job.cwd);
        if (!repo.canUseWorktree) {
          throw StateError(repo.message ?? '该目录无法创建工作树');
        }
      }
      if (destination == DesktopDestination.fresh && mounted) {
        if (!await confirmWorkbenchAction(
          context,
          title: '每次运行前都重置上下文？',
          message: '「${attached!.title}」的本地消息仍会保留，模型会从空白上下文开始。',
          action: '继续',
        )) {
          if (mounted) setState(() => saving = false);
          return;
        }
      }
      if (!mounted) return;
      await c.saveSchedule(job);
      if (mounted) widget.onFinish(true);
    } catch (e) {
      if (mounted) {
        setState(() {
          error = workbenchError(e);
          saving = false;
        });
      }
    }
  }

  Widget _pick<T extends Object>(
    String label,
    T? value,
    Map<T, String> values,
    ValueChanged<T> set, {
    Widget? Function(T)? leading,
    String? searchHint,
  }) {
    final selected = values.containsKey(value) ? value : null;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          SizedBox(
            width: 82,
            child: Text(
              label,
              style: TextStyle(
                fontSize: 13,
                color: context.omniPalette.textSecondary,
              ),
            ),
          ),
          Expanded(
            child: OmniSettingsDropdown<T?>(
              value: selected,
              hint: '请选择',
              maxWidth: double.infinity,
              compact: true,
              menuMaxWidth: 430,
              showSelectedLeading: leading != null,
              searchHint: searchHint,
              options: [
                for (final entry in values.entries)
                  OmniSettingsOption(
                    value: entry.key,
                    label: entry.value,
                    leading: leading?.call(entry.key),
                  ),
              ],
              onChanged: (v) {
                if (v != null) setState(() => set(v));
              },
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final current = c.recordById(threadId);
    final models = c.modelsFor(
      presetId,
      conversationId: current?.presetId == presetId ? current?.id : null,
    );
    return DesktopDetailPane(
      title: original == null ? '新建定时任务' : '编辑定时任务',
      error: error,
      busy: saving,
      leading: widget.leading,
      insetTrafficLights: widget.insetTrafficLights,
      subtitle: '${c.now().timeZoneName} · 新会话默认逐次审批，继续会话沿用其模型与权限。',
      actions: [
        FilledButton(
          key: const ValueKey('schedule-save'),
          onPressed: saving ? null : _save,
          child: Text(original == null ? '创建任务' : '保存并启用'),
        ),
        TextButton(
          onPressed: saving ? null : () => widget.onFinish(false),
          child: const Text('取消'),
        ),
      ],
      child: ListView(
        padding: const EdgeInsets.only(bottom: 40),
        children: [
          WorkbenchField(
            name,
            '任务名称',
            key: const ValueKey('schedule-title'),
            autofocus: true,
          ),
          WorkbenchField(
            prompt,
            '提示词',
            key: const ValueKey('schedule-prompt'),
            lines: 5,
          ),
          _pick('重复', repeat, {
            for (final r in DesktopRepeat.values) r: r.label,
          }, (v) => repeat = v),
          if (repeat == DesktopRepeat.weekly)
            Wrap(
              spacing: 4,
              children: [
                for (int i = 1; i <= 7; i++)
                  FilterChip(
                    label: Text('周${desktopWeekdays[i - 1]}'),
                    selected: days.contains(i),
                    onSelected: (v) => setState(() {
                      if (v) {
                        days.add(i);
                      } else {
                        days.remove(i);
                      }
                    }),
                  ),
              ],
            ),
          Row(
            children: [
              Expanded(
                flex: 2,
                child: WorkbenchField(
                  time,
                  '首次时间（YYYY-MM-DD HH:mm）',
                  key: const ValueKey('schedule-time'),
                ),
              ),
              if (repeat == DesktopRepeat.interval) ...[
                const SizedBox(width: 10),
                Expanded(child: WorkbenchField(interval, '间隔分钟数')),
              ],
            ],
          ),
          _pick('发送到', destination, {
            for (final v in DesktopDestination.values) v: v.label,
          }, (v) => destination = v),
          if (destination != DesktopDestination.separate)
            _pick('会话', threadId, {
              for (final t in c.conversations.where((t) => !t.archived))
                t.id:
                    '${t.projectless ? '无项目' : desktopProjectDisplayName(t.cwd)} · ${t.title}',
            }, (v) => threadId = v)
          else ...[
            Row(
              children: [
                Expanded(
                  child: _pick(
                    '项目',
                    cwd,
                    {
                      '': '无项目 · 每个会话使用独立目录',
                      if (cwd.isNotEmpty) cwd: cwd,
                      for (final p in c.projects) p.cwd: '${p.name} · ${p.cwd}',
                    },
                    (v) {
                      cwd = v;
                      if (v.isEmpty) tree = false;
                    },
                  ),
                ),
                IconButton(
                  tooltip: '选择其他项目目录',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(LucideIcons.folderPlus, size: 16),
                  onPressed: saving
                      ? null
                      : () async {
                          try {
                            final directory = await c.openDirectoryFlow();
                            if (mounted && directory != null) {
                              setState(() {
                                cwd = directory;
                                error = null;
                              });
                            }
                          } catch (e) {
                            if (mounted) {
                              setState(() => error = workbenchError(e));
                            }
                          }
                        },
                ),
              ],
            ),
            _pick(
              '提供商',
              presetId,
              {for (final p in c.presetsOrderedByAvailability) p.id: p.name},
              (v) {
                presetId = v;
                model.text = c.newChatModel(v) ?? '';
              },
              leading: (id) => AgentBrandIcon(agentId: id, size: 16),
              searchHint: '搜索提供商',
            ),
            if (models.isEmpty)
              WorkbenchField(model, '模型 ID（留空跟随默认模型）')
            else
              _pick(
                '模型',
                model.text,
                {
                  '': '跟随默认模型',
                  if (model.text.isNotEmpty) model.text: model.text,
                  for (final m in models) m.id: m.id,
                },
                (v) => model.text = v,
                leading: (id) => id.isEmpty
                    ? null
                    : ProviderVendorIcon.model(id, fallbackAgentId: presetId),
                searchHint: '搜索模型 ID',
              ),
            if (cwd.isNotEmpty)
              OmniSettingsTile(
                title: '每次新建独立工作树',
                padding: const EdgeInsets.symmetric(
                  horizontal: 2,
                  vertical: 12,
                ),
                subtitle: '基于已提交的 HEAD，新分支与目录会保留',
                translateText: false,
                trailing: OmniSettingsSwitch(
                  compact: true,
                  value: tree,
                  onToggle: (v) => setState(() => tree = v),
                ),
                showChevron: false,
              ),
          ],
        ],
      ),
    );
  }
}
