import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:ui/desktop/conversations/thread_context.dart';
import 'package:ui/desktop/desktop_controller.dart';
import 'package:ui/desktop/desktop_models.dart';
import 'package:ui/desktop/desktop_window_chrome.dart';
import 'package:ui/desktop/shell/workbench_sheet.dart';
import 'package:ui/theme/theme_context.dart';
import 'package:ui/widgets/flclash/popup.dart';
import 'package:ui/widgets/glass_popup.dart';
import 'package:ui/widgets/omni_menu.dart';
import 'package:ui/widgets/settings_ui.dart';

Future<bool> confirmDesktopToolPolicy(
  BuildContext context,
  DesktopPermissionPolicy policy,
) {
  if (policy != DesktopPermissionPolicy.allow) return Future.value(true);
  return confirmWorkbenchAction(
    context,
    title: '允许自动批准工具？',
    message: '该会话的 Agent 可以执行命令、修改文件并调用外部工具。只在信任当前项目和 Agent 时开启。',
    action: '允许',
  );
}

class DesktopContextButton extends StatelessWidget {
  const DesktopContextButton({
    super.key,
    required this.controller,
    required this.record,
    required this.open,
  });
  final DesktopWorkbenchController controller;
  final DesktopConversationRecord record;
  final VoidCallback open;

  @override
  Widget build(BuildContext context) {
    final session = controller.runtime.lookup(record.id);
    final limit = session?.contextLimit ?? record.thread.usage.size;
    final used = session?.contextUsed ?? record.thread.usage.used;
    final ratio = limit != null && limit > 0 && used != null
        ? (used / limit).clamp(0.0, 1.0)
        : null;
    final working = controller.isCompacting(record.id);
    final palette = context.omniPalette;
    final chatOnly = controller.providerFor(record.presetId)?.tools == false;
    final detail = chatOnly ? '纯对话' : record.permissionPolicy.label;
    final hint = working
        ? '正在压缩上下文'
        : ratio != null
        ? '上下文 $used / $limit tokens · $detail'
        : chatOnly
        ? '上下文 · 纯对话'
        : '上下文与审批 · $detail';
    final button = IconButton(
      key: ValueKey('context-${record.id}'),
      tooltip: hint,
      onPressed: open,
      style: IconButton.styleFrom(
        minimumSize: const Size.square(30),
        padding: EdgeInsets.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      icon: ratio != null
          ? SizedBox.square(
              dimension: 17,
              child: CircularProgressIndicator(
                value: ratio,
                backgroundColor: palette.borderStrong,
                strokeWidth: 2.5,
                color: ratio > .85
                    ? Theme.of(context).colorScheme.error
                    : palette.accentPrimary,
              ),
            )
          : Icon(
              chatOnly || record.permissionPolicy == DesktopPermissionPolicy.ask
                  ? LucideIcons.settings2
                  : LucideIcons.shieldAlert,
              size: 16,
              color:
                  chatOnly ||
                      record.permissionPolicy == DesktopPermissionPolicy.ask
                  ? palette.textSecondary
                  : palette.accentPrimary,
            ),
    );
    final deadline = controller.resumeCompactionDeadline(record.id);
    if (deadline == null) return button;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _ResumeChoice(
          key: ValueKey((record.id, deadline)),
          controller: controller,
          id: record.id,
          deadline: deadline,
        ),
        button,
      ],
    );
  }
}

class _ResumeChoice extends StatefulWidget {
  const _ResumeChoice({
    super.key,
    required this.controller,
    required this.id,
    required this.deadline,
  });
  final DesktopWorkbenchController controller;
  final String id;
  final int deadline;

  @override
  State<_ResumeChoice> createState() => _ResumeChoiceState();
}

class _ResumeChoiceState extends State<_ResumeChoice> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    final remaining =
        widget.deadline - widget.controller.now().millisecondsSinceEpoch;
    if (remaining > 0) {
      _timer = Timer(Duration(milliseconds: remaining), () => setState(() {}));
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    if (!controller.offerResumeCompaction(widget.id)) {
      return const SizedBox.shrink();
    }
    final keep = controller.keepOnResume(widget.id);
    return Tooltip(
      message: keep ? '下次发送时保留完整上下文，点击改为先压缩' : '缓存已过期，下次发送前将压缩上下文，点击改为保留',
      child: TextButton(
        key: ValueKey('resume-compact-${widget.id}'),
        style: TextButton.styleFrom(
          minimumSize: const Size(40, 28),
          padding: const EdgeInsets.symmetric(horizontal: 6),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        onPressed: () => controller.toggleResumeCompaction(widget.id),
        child: Text(keep ? '保留' : '压缩', style: const TextStyle(fontSize: 12)),
      ),
    );
  }
}

Future<void> showDesktopContext(
  BuildContext context,
  DesktopWorkbenchController controller,
  String id,
) => showWorkbenchSheet<void>(
  context,
  (_) => _ContextSheet(controller: controller, id: id),
);

class _ContextSheet extends StatelessWidget {
  const _ContextSheet({required this.controller, required this.id});
  final DesktopWorkbenchController controller;
  final String id;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final c = controller;
      final record = c.recordById(id);
      if (record == null) return const SizedBox.shrink();
      final session = c.runtime.lookup(id);
      final thread = record.thread;
      final chatOnly = c.providerFor(record.presetId)?.tools == false;
      final blocked = c.isThreadOccupied(id) || c.queuedFor(id).isNotEmpty;
      final limit = session?.contextLimit ?? thread.usage.size;
      final used = session?.contextUsed ?? thread.usage.used;
      final lastSummary = thread.lastCompactionId == null
          ? thread.summary
          : c
                    .messagesFor(id)
                    .where((m) => m.id == thread.lastCompactionId)
                    .firstOrNull
                    ?.cardData?['summary']
                    ?.toString() ??
                '';
      final preview = thread.pendingContext.isNotEmpty
          ? thread.pendingContext
          : lastSummary;
      Future<void> reset(bool carry) async {
        final label = carry ? '交接到新会话' : '清空模型上下文';
        if (!await confirmWorkbenchAction(
          context,
          title: label,
          message: carry
              ? '保留完整本地记录。下次发送时，用最近的对话和已有摘要在新 ACP 会话中继续。'
              : '保留完整本地记录。下次发送时，模型将从空白上下文开始。',
          action: '继续',
        )) {
          return;
        }
        if (context.mounted) Navigator.pop(context);
        try {
          await c.resetContext(id, carryHistory: carry);
        } catch (error) {
          c.onNotice?.call(workbenchError(error));
        }
      }

      return WorkbenchSheet(
        title: chatOnly ? '上下文 · 纯对话' : '上下文与审批',
        height: 505,
        subtitle: session?.sessionId == null
            ? '下次发送时连接 Agent'
            : '当前会话 · ${session!.currentModelId ?? record.presetId}',
        child: ListView(
          children: [
            OmniSettingsGroup(
              title: '上下文',
              translateTitle: false,
              children: [
                OmniSettingsTile(
                  title: used == null || limit == null
                      ? 'Agent 尚未报告上下文用量'
                      : '已使用 $used / $limit tokens',
                  subtitle: thread.inputTokens + thread.outputTokens > 0
                      ? '累计输入 ${thread.inputTokens} · 输出 ${thread.outputTokens} tokens'
                      : '本机保留 ${c.messagesFor(id).length} 条消息',
                  translateText: false,
                  icon: LucideIcons.chartPie,
                ),
                if (c.supportsBackgroundCompaction(id))
                  OmniSettingsTile(
                    title: '后台压缩',
                    translateText: false,
                    subtitle: c.backgroundCompactionOnConnect(id)
                        ? '下一轮生效，准备摘要会额外占用模型用量'
                        : '按 Agent 的上下文阈值提前准备摘要',
                    trailing: OmniSettingsSwitch(
                      compact: true,
                      enabled:
                          !blocked &&
                          session?.permission == null &&
                          !c.hasActiveSubagents(id),
                      value: c.backgroundCompactionEnabled(id),
                      onToggle: (v) => unawaited(c.setAutoCompact(id, v)),
                    ),
                  ),
                OmniSettingsTile(
                  title: '立即压缩',
                  translateText: false,
                  icon: LucideIcons.foldVertical,
                  subtitle: '/compact · 使用 Agent 原生压缩',
                  onTap:
                      blocked ||
                          thread.linked ||
                          session?.permission != null ||
                          c.hasActiveSubagents(id) ||
                          DesktopHandoff.visibleSinceClear(
                            c.messagesFor(id),
                            thread,
                          ).isEmpty
                      ? null
                      : () {
                          Navigator.pop(context);
                          unawaited(c.compactContext(id));
                        },
                ),
                if (preview.isNotEmpty)
                  OmniSettingsTile(
                    title: thread.pendingContext.isNotEmpty
                        ? '查看待交接内容'
                        : '查看上次压缩摘要',
                    icon: LucideIcons.notebookText,
                    translateText: false,
                    onTap: () => showWorkbenchSheet<void>(
                      context,
                      (_) => WorkbenchSheet(
                        title: '上下文交接',
                        child: SingleChildScrollView(
                          child: SelectableText(
                            preview,
                            style: const TextStyle(fontSize: 13, height: 1.55),
                          ),
                        ),
                      ),
                    ),
                  ),
                OmniSettingsTile(
                  title: '交接到新会话',
                  translateText: false,
                  icon: LucideIcons.rotateCw,
                  subtitle: '原会话无法恢复时，可携带历史重新连接',
                  onTap: blocked ? null : () => reset(true),
                ),
                OmniSettingsTile(
                  title: '清空模型上下文',
                  translateText: false,
                  icon: LucideIcons.eraser,
                  subtitle: '保留本地记录',
                  onTap: blocked ? null : () => reset(false),
                ),
              ],
            ),
            if (!chatOnly) ...[
              const SizedBox(height: 16),
              OmniSettingsGroup(
                title: '工具审批',
                translateTitle: false,
                subtitle: '仅控制发送到应用的 ACP 请求。Agent 自身的权限由其运行模式决定。',
                children: [
                  for (final policy in DesktopPermissionPolicy.values)
                    OmniSettingsTile(
                      title: policy.label,
                      translateText: false,
                      showChevron: false,
                      trailing: policy == record.permissionPolicy
                          ? Icon(
                              LucideIcons.check,
                              color: context.omniPalette.accentPrimary,
                              size: 17,
                            )
                          : null,
                      onTap: () async {
                        if (policy == record.permissionPolicy ||
                            !await confirmDesktopToolPolicy(context, policy) ||
                            !context.mounted ||
                            c.recordById(id)?.presetId != record.presetId ||
                            c.recordById(id)?.cwd != record.cwd) {
                          return;
                        }
                        c.setPermissionPolicy(id, policy);
                      },
                    ),
                ],
              ),
            ],
          ],
        ),
      );
    },
  );
}

Future<void> showNativeSessions(
  BuildContext context,
  DesktopWorkbenchController c,
  String id,
) async {
  final future = c.nativeSessions(id);
  final result = await showWorkbenchSheet<Map<String, dynamic>>(
    context,
    (context) => WorkbenchSheet(
      title: '导入 Agent 会话',
      subtitle: c.recordById(id)?.cwd,
      child: FutureBuilder<List<Map<String, dynamic>>>(
        future: future,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return Center(
              child: SelectableText(workbenchError(snapshot.error!)),
            );
          }
          final rows = snapshot.data;
          if (rows == null) {
            return const Center(child: CircularProgressIndicator());
          }
          if (rows.isEmpty) return const Center(child: Text('当前项目下没有其他可导入的会话'));
          return ListView.builder(
            itemCount: rows.length,
            itemBuilder: (context, i) {
              final item = rows[i];
              return OmniSettingsTile(
                title: (item['title'] ?? item['sessionId']).toString(),
                translateText: false,
                subtitle: (item['updatedAt'] ?? item['sessionId']).toString(),
                icon: LucideIcons.history,
                onTap: () => Navigator.pop(context, item),
              );
            },
          );
        },
      ),
    ),
  );
  if (result != null && context.mounted) {
    try {
      await c.importSession(id, result);
    } catch (e) {
      c.onNotice?.call(workbenchError(e));
    }
  }
}

class DesktopQueueStrip extends StatefulWidget implements PreferredSizeWidget {
  const DesktopQueueStrip({
    super.key,
    required this.controller,
    required this.id,
    required this.onEdit,
    this.onOpenInSideChat,
  });

  final DesktopWorkbenchController controller;
  final String id;
  final ValueChanged<String> onEdit;
  final ValueChanged<String>? onOpenInSideChat;
  static const _rowHeight = 36.0;

  @override
  Size get preferredSize =>
      Size.fromHeight(_rowHeight * controller.queuedFor(id).length.clamp(1, 3));

  Future<void> _openRowMenu(
    BuildContext anchorContext, {
    required String promptId,
    required int index,
    required bool paused,
  }) async {
    final anchor = glassPopupAnchorFromContext(anchorContext);
    if (anchor == null) return;
    final preferSteer = controller.preferSteer;
    final selected = await showOmniMenu<String>(
      context: anchorContext,
      sourceContext: anchorContext,
      anchor: anchor,
      width: 210,
      preferBelow: false,
      requestFocus: true,
      items: [
        OmniPopupMenuItem<String>(
          key: ValueKey('edit-queued-$promptId'),
          value: 'edit',
          child: const _QueueMenuRow(icon: LucideIcons.pencil, label: '编辑消息'),
        ),
        if (onOpenInSideChat != null)
          OmniPopupMenuItem<String>(
            key: ValueKey('side-chat-queued-$promptId'),
            value: 'side_chat',
            child: const _QueueMenuRow(
              icon: LucideIcons.messageCirclePlus,
              label: '在侧聊中打开',
            ),
          ),
        if (index > 0)
          const OmniPopupMenuItem<String>(
            value: 'up',
            child: _QueueMenuRow(icon: LucideIcons.arrowUp, label: '上移一位'),
          ),
        OmniPopupMenuItem<String>(
          key: ValueKey('toggle-queue-mode-$promptId'),
          value: 'toggle_queueing',
          child: _QueueMenuRow(
            icon: LucideIcons.listEnd,
            label: preferSteer ? '开启排队模式' : '关闭排队模式',
          ),
        ),
        if (paused)
          OmniPopupMenuItem<String>(
            key: ValueKey('toggle-queue-$id'),
            value: 'resume',
            child: const _QueueMenuRow(icon: LucideIcons.play, label: '继续队列'),
          )
        else
          OmniPopupMenuItem<String>(
            key: ValueKey('toggle-queue-$id'),
            value: 'pause',
            child: const _QueueMenuRow(icon: LucideIcons.pause, label: '暂停队列'),
          ),
      ],
    );
    if (!anchorContext.mounted || selected == null) return;
    switch (selected) {
      case 'edit':
        onEdit(promptId);
      case 'side_chat':
        onOpenInSideChat?.call(promptId);
      case 'up':
        unawaited(controller.changeQueued(id, promptId, position: index - 1));
      case 'toggle_queueing':
        controller.setPreferSteer(!controller.preferSteer);
      case 'resume':
        controller.resumeOutbox(id);
      case 'pause':
        controller.pauseOutbox(id);
    }
  }

  @override
  State<DesktopQueueStrip> createState() => _DesktopQueueStripState();
}

class _DesktopQueueStripState extends State<DesktopQueueStrip> {
  final _listKey = GlobalKey<ReorderableListState>();

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final id = widget.id;
    final queue = controller.queuedFor(id);
    final paused = controller.queuePaused(id);
    final session = controller.runtime.lookup(id);
    final palette = context.omniPalette;
    final steeringBusy = controller.isSteering(id);
    return LayoutBuilder(
      builder: (context, box) {
        final compact = box.maxWidth < 360;
        final reorderable = queue.length > 1;
        return ReorderableList(
          key: _listKey,
          primary: false,
          padding: EdgeInsets.zero,
          itemExtent: DesktopQueueStrip._rowHeight,
          autoScrollerVelocityScalar: 18,
          dragBoundaryProvider: (_) {
            final strip = context.findRenderObject()! as RenderBox;
            final rect = strip.localToGlobal(Offset.zero) & strip.size;
            // Allow a small overhang to drive edge scrolling for long queues.
            return _QueueDragBounds(rect.inflate(queue.length > 3 ? 14 : 0));
          },
          proxyDecorator: (child, index, animation) => _QueueDragProxy(
            key: ValueKey('dragging-queued-${queue[index].id}'),
            controller: controller,
            id: id,
            animation: animation,
            onCancel: () => _listKey.currentState?.cancelReorder(),
            child: child,
          ),
          onReorderItem: (from, to) {
            final current = controller.queuedFor(id);
            if (current.length != queue.length ||
                current[from].id != queue[from].id) {
              return;
            }
            unawaited(
              controller.changeQueued(id, queue[from].id, position: to),
            );
          },
          itemCount: queue.length,
          itemBuilder: (context, i) {
            final prompt = queue[i];
            final label = prompt.text.trim().isEmpty
                ? '${prompt.attachments.length} 个附件'
                : prompt.text.trim().replaceAll(RegExp(r'\s+'), ' ');
            final canSteerInTurn =
                session != null &&
                session.busy &&
                session.supportsSteering &&
                prompt.text.trim().isNotEmpty &&
                prompt.attachments.isEmpty &&
                !prompt.text.trimLeft().startsWith('/');
            void edit() => widget.onEdit(prompt.id);
            return Padding(
              key: ValueKey(prompt.id),
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  if (reorderable)
                    ReorderableDragStartListener(
                      key: ValueKey('drag-queued-${prompt.id}'),
                      index: i,
                      child: Tooltip(
                        message: '拖动排序',
                        child: MouseRegion(
                          cursor: SystemMouseCursors.grab,
                          child: SizedBox(
                            width: 24,
                            height: DesktopQueueStrip._rowHeight,
                            child: Icon(
                              LucideIcons.gripVertical,
                              size: 16,
                              color: palette.textSecondary,
                            ),
                          ),
                        ),
                      ),
                    )
                  else
                    SizedBox(
                      width: 24,
                      child: Icon(
                        LucideIcons.listEnd,
                        size: 15,
                        color: palette.textTertiary,
                      ),
                    ),
                  Expanded(
                    child: ReorderableDragStartListener(
                      enabled: reorderable,
                      index: i,
                      child: InkWell(
                        onTap: edit,
                        borderRadius: BorderRadius.circular(7),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 4,
                            vertical: 6,
                          ),
                          child: Row(
                            children: [
                              Flexible(
                                child: Text(
                                  label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: palette.textPrimary,
                                    fontSize: 13.5,
                                    height: 1.25,
                                    leadingDistribution:
                                        TextLeadingDistribution.even,
                                  ),
                                ),
                              ),
                              if (prompt.attachments.isNotEmpty &&
                                  prompt.text.trim().isNotEmpty) ...[
                                const SizedBox(width: 6),
                                Icon(
                                  LucideIcons.paperclip,
                                  size: 13,
                                  color: palette.textTertiary,
                                ),
                              ],
                              if (paused && i == 0 && !compact) ...[
                                const SizedBox(width: 8),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: palette.textPrimary.withValues(
                                      alpha: context.isDarkTheme ? 0.08 : 0.06,
                                    ),
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Text(
                                    '已暂停',
                                    style: TextStyle(
                                      color: palette.textSecondary,
                                      fontSize: 11,
                                      fontWeight: FontWeight.w500,
                                      height: 1.1,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  _QueueSteerButton(
                    key: ValueKey('steer-queued-${prompt.id}'),
                    label: canSteerInTurn ? '引导' : '立即发送',
                    compact: compact,
                    tooltip: canSteerInTurn ? '立即补充到当前任务' : '停止当前任务并发送这条消息',
                    onPressed: steeringBusy
                        ? null
                        : () =>
                              unawaited(controller.steerQueued(id, prompt.id)),
                  ),
                  const SizedBox(width: 2),
                  DesktopToolbarIconButton(
                    key: ValueKey('remove-queued-${prompt.id}'),
                    icon: LucideIcons.trash2,
                    tooltip: '删除待发消息',
                    size: 28,
                    iconSize: 15,
                    borderRadius: 14,
                    onPressed: () =>
                        controller.changeQueued(id, prompt.id, remove: true),
                  ),
                  const SizedBox(width: 2),
                  FlClashPopupSource(
                    glass: false,
                    color: Colors.transparent,
                    shape: const CircleBorder(),
                    builder: (anchorContext) => _QueueMoreButton(
                      key: ValueKey('more-queued-${prompt.id}'),
                      onPressed: () => unawaited(
                        widget._openRowMenu(
                          anchorContext,
                          promptId: prompt.id,
                          index: i,
                          paused: paused,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }
}

class _QueueDragBounds implements DragBoundaryDelegate<Rect> {
  const _QueueDragBounds(this.bounds);

  final Rect bounds;

  @override
  bool isWithinBoundary(Rect rect) =>
      rect.top >= bounds.top && rect.bottom <= bounds.bottom;

  @override
  Rect nearestPositionWithinBoundary(Rect rect) {
    final top = rect.top.clamp(bounds.top, bounds.bottom - rect.height);
    return rect.shift(Offset(0, top - rect.top));
  }
}

class _QueueDragProxy extends StatefulWidget {
  const _QueueDragProxy({
    super.key,
    required this.controller,
    required this.id,
    required this.animation,
    required this.onCancel,
    required this.child,
  });

  final DesktopWorkbenchController controller;
  final String id;
  final Animation<double> animation;
  final VoidCallback onCancel;
  final Widget child;

  @override
  State<_QueueDragProxy> createState() => _QueueDragProxyState();
}

class _QueueDragProxyState extends State<_QueueDragProxy> {
  VoidCallback? _release;

  @override
  void initState() {
    super.initState();
    _release = widget.controller.beginQueueEdit(widget.id);
    FocusManager.instance.addEarlyKeyEventHandler(_handleEscape);
  }

  // Keep composer focus, but let Escape cancel the drag before it can stop
  // the active agent turn.
  KeyEventResult _handleEscape(KeyEvent event) {
    if (event.logicalKey != LogicalKeyboardKey.escape) {
      return KeyEventResult.ignored;
    }
    if (event is KeyDownEvent) widget.onCancel();
    return KeyEventResult.handled;
  }

  @override
  void dispose() {
    FocusManager.instance.removeEarlyKeyEventHandler(_handleEscape);
    // The proxy outlives the drop animation and is also removed on cancel,
    // queue length changes and navigation. Resume outside the build phase.
    final release = _release;
    if (release != null) scheduleMicrotask(release);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    return MouseRegion(
      cursor: SystemMouseCursors.grabbing,
      child: IgnorePointer(
        child: AnimatedBuilder(
          animation: widget.animation,
          child: widget.child,
          builder: (context, child) {
            final lift = reduceMotion
                ? 1.0
                : Curves.easeOut.transform(widget.animation.value);
            return DecoratedBox(
              decoration: BoxDecoration(
                color: palette.surfacePrimary,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: palette.brandPrimary.withValues(alpha: 0.28 * lift),
                ),
                boxShadow: [
                  BoxShadow(
                    color: palette.shadowColor.withValues(alpha: 0.16 * lift),
                    blurRadius: 12,
                    offset: const Offset(0, 3),
                  ),
                ],
              ),
              child: Material(type: MaterialType.transparency, child: child),
            );
          },
        ),
      ),
    );
  }
}

class _QueueMenuRow extends StatelessWidget {
  const _QueueMenuRow({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(icon, size: 16),
        const SizedBox(width: OmniMenuStyle.iconGap),
        Expanded(child: Text(label)),
      ],
    );
  }
}

class _QueueSteerButton extends StatefulWidget {
  const _QueueSteerButton({
    super.key,
    required this.label,
    required this.tooltip,
    required this.compact,
    required this.onPressed,
  });

  final String label;
  final String tooltip;
  final bool compact;
  final VoidCallback? onPressed;

  @override
  State<_QueueSteerButton> createState() => _QueueSteerButtonState();
}

class _QueueSteerButtonState extends State<_QueueSteerButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final isDark = context.isDarkTheme;
    final enabled = widget.onPressed != null;
    final fg = !enabled
        ? palette.textTertiary.withValues(alpha: 0.45)
        : _hovered
        ? palette.textPrimary
        : palette.textSecondary;
    final bg = _hovered && enabled
        ? palette.textPrimary.withValues(alpha: isDark ? 0.08 : 0.055)
        : Colors.transparent;
    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onPressed,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            height: 28,
            padding: EdgeInsets.symmetric(horizontal: widget.compact ? 6 : 8),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Icon(LucideIcons.cornerDownRight, size: 14, color: fg),
                if (!widget.compact) ...[
                  const SizedBox(width: 4),
                  Text(
                    widget.label,
                    style: TextStyle(
                      color: fg,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w500,
                      height: 1.15,
                      leadingDistribution: TextLeadingDistribution.even,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _QueueMoreButton extends StatefulWidget {
  const _QueueMoreButton({super.key, required this.onPressed});

  final VoidCallback onPressed;

  @override
  State<_QueueMoreButton> createState() => _QueueMoreButtonState();
}

class _QueueMoreButtonState extends State<_QueueMoreButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final isDark = context.isDarkTheme;
    final bg = palette.textPrimary.withValues(
      alpha: _hovered ? (isDark ? 0.14 : 0.10) : (isDark ? 0.07 : 0.05),
    );
    return Tooltip(
      message: '更多操作',
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onPressed,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            width: 28,
            height: 28,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: bg, shape: BoxShape.circle),
            child: Icon(
              LucideIcons.ellipsis,
              size: 15,
              color: _hovered ? palette.textPrimary : palette.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}

String desktopThreadLabel(DesktopThreadKind kind) => switch (kind) {
  DesktopThreadKind.side => '侧聊',
  DesktopThreadKind.delegated => '子智能体',
  DesktopThreadKind.fork => '会话分支',
  DesktopThreadKind.scheduled => '定时任务',
  _ => '会话',
};

class RelatedThreadBar extends StatelessWidget {
  const RelatedThreadBar({
    super.key,
    required this.controller,
    required this.record,
    required this.reveal,
    required this.select,
    this.agents,
  });
  final DesktopWorkbenchController controller;
  final DesktopConversationRecord record;
  final ValueChanged<String> reveal;
  final ValueChanged<String> select;
  final Widget? agents;
  @override
  Widget build(BuildContext context) {
    final parent = controller.recordById(record.thread.parentId);
    final children = controller
        .childrenOf(record.id)
        .where(
          (c) =>
              c.thread.kind != DesktopThreadKind.delegated &&
              c.thread.kind != DesktopThreadKind.side,
        );
    if (parent == null && children.isEmpty && agents == null) {
      return const SizedBox.shrink();
    }
    final palette = context.omniPalette;
    return SizedBox(
      height: 34,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
        children: [
          if (parent != null)
            TextButton.icon(
              onPressed: () => select(parent.id),
              icon: const Icon(LucideIcons.cornerLeftUp, size: 13),
              label: const Text('回到父会话', style: TextStyle(fontSize: 12)),
            ),
          ?agents,
          for (final child in children)
            Padding(
              padding: const EdgeInsets.only(right: 5),
              child: GestureDetector(
                onTertiaryTapUp: (_) => select(child.id),
                child: TextButton.icon(
                  key: ValueKey('related-${child.id}'),
                  onPressed: () => reveal(child.id),
                  style: TextButton.styleFrom(
                    backgroundColor:
                        controller.sideConversation?.id == child.id &&
                            controller.workspacePanelOpen
                        ? palette.accentPrimary.withValues(alpha: .10)
                        : palette.surfaceSecondary,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(9),
                    ),
                    minimumSize: Size.zero,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    foregroundColor: palette.textSecondary,
                  ),
                  icon: controller.hasPendingPermission(child.id)
                      ? const Icon(LucideIcons.shieldAlert, size: 14)
                      : controller.isThreadOccupied(child.id)
                      ? const SizedBox.square(
                          dimension: 12,
                          child: CircularProgressIndicator(strokeWidth: 1.5),
                        )
                      : const Icon(LucideIcons.messagesSquare, size: 14),
                  label: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 158),
                    child: Text(
                      child.title,
                      style: const TextStyle(fontSize: 12),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
