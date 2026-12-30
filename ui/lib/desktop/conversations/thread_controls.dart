import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:ui/desktop/conversations/thread_context.dart';
import 'package:ui/desktop/desktop_controller.dart';
import 'package:ui/desktop/desktop_models.dart';
import 'package:ui/desktop/desktop_window_chrome.dart';
import 'package:ui/desktop/shell/workbench_sheet.dart';
import 'package:ui/theme/theme_context.dart';
import 'package:ui/widgets/agent_brand_icon.dart';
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
    final limit = session?.contextLimit;
    final used = session?.contextUsed;
    final ratio = limit != null && limit > 0 && used != null
        ? (used / limit).clamp(0.0, 1.0)
        : null;
    final working =
        controller.isCompacting(record.id) ||
        controller.isConnecting(record.id);
    final palette = context.omniPalette;
    final chatOnly = controller.providerFor(record.presetId)?.tools == false;
    final detail = chatOnly ? '纯对话' : record.permissionPolicy.label;
    final hint = controller.isCompacting(record.id)
        ? '正在压缩上下文'
        : working
        ? '正在连接 Agent'
        : ratio != null
        ? '上下文 $used / $limit tokens · $detail'
        : chatOnly
        ? '上下文 · 纯对话'
        : '上下文与审批 · $detail';
    return IconButton(
      key: ValueKey('context-${record.id}'),
      tooltip: hint,
      onPressed: open,
      style: IconButton.styleFrom(
        minimumSize: const Size.square(30),
        padding: EdgeInsets.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      icon: working || ratio != null
          ? SizedBox.square(
              dimension: 17,
              child: CircularProgressIndicator(
                value: working ? null : ratio,
                backgroundColor: palette.borderStrong,
                strokeWidth: 2.5,
                color: (ratio ?? 0) > .85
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
      final limit = session?.contextLimit;
      final used = session?.contextUsed;
      final preview = thread.pendingContext.isNotEmpty
          ? thread.pendingContext
          : thread.summary;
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
                OmniSettingsTile(
                  title: '自动压缩',
                  translateText: false,
                  subtitle: '当 Agent 报告使用率达到 85% 时，在空闲轮次生成摘要',
                  trailing: OmniSettingsSwitch(
                    compact: true,
                    value: thread.autoCompact,
                    onToggle: (v) => c.setAutoCompact(id, v),
                  ),
                ),
                OmniSettingsTile(
                  title: '立即压缩',
                  translateText: false,
                  icon: LucideIcons.foldVertical,
                  subtitle: '用当前模型生成摘要，会消耗一次模型请求',
                  onTap:
                      blocked ||
                          c.messagesFor(id).isEmpty ||
                          thread.pendingContext.isNotEmpty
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

class DesktopQueueStrip extends StatelessWidget {
  const DesktopQueueStrip({
    super.key,
    required this.controller,
    required this.id,
  });
  final DesktopWorkbenchController controller;
  final String id;
  @override
  Widget build(BuildContext context) {
    final c = controller;
    final queue = c.queuedFor(id);
    if (queue.isEmpty) return const SizedBox.shrink();
    final paused = c.queuePaused(id);
    final palette = context.omniPalette;
    return Center(
      child: Container(
        constraints: const BoxConstraints(maxWidth: 820),
        margin: const EdgeInsets.fromLTRB(16, 2, 16, 2),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: palette.surfaceSecondary,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Icon(
                  LucideIcons.listOrdered,
                  size: 14,
                  color: palette.textSecondary,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    '${paused ? '已暂停' : '待发送'} · ${queue.length}',
                    style: TextStyle(
                      color: palette.textSecondary,
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                DesktopToolbarIconButton(
                  icon: paused ? LucideIcons.play : LucideIcons.pause,
                  tooltip: paused ? '继续队列' : '暂停队列',
                  size: 24,
                  iconSize: 14,
                  onPressed: () =>
                      paused ? c.resumeOutbox(id) : c.pauseOutbox(id),
                ),
              ],
            ),
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(context).height < 620 ? 36 : 88,
              ),
              child: ListView.builder(
                shrinkWrap: true,
                primary: false,
                padding: EdgeInsets.zero,
                itemCount: queue.length,
                itemBuilder: (context, i) {
                  final prompt = queue[i];
                  final label = prompt.text.isEmpty
                      ? '${prompt.attachments.length} 个附件'
                      : prompt.text;
                  Future<void> edit() async {
                    await c.editQueue(id, () async {
                      final text = await editWorkbenchText(
                        context,
                        title: '修改待发消息',
                        initial: prompt.text,
                        lines: 6,
                      );
                      if (text != null) {
                        await c.changeQueued(id, prompt.id, text: text);
                      }
                    });
                  }

                  return Row(
                    key: ValueKey(prompt.id),
                    children: [
                      Expanded(
                        child: Tooltip(
                          message: label,
                          child: InkWell(
                            onTap: edit,
                            child: Text(
                              '${i + 1}. $label',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: palette.textPrimary,
                                fontSize: 12.5,
                              ),
                            ),
                          ),
                        ),
                      ),
                      if (i != 0)
                        DesktopToolbarIconButton(
                          icon: LucideIcons.arrowUp,
                          tooltip: '上移一位',
                          size: 24,
                          iconSize: 14,
                          onPressed: () =>
                              c.changeQueued(id, prompt.id, position: i - 1),
                        ),
                      DesktopToolbarIconButton(
                        icon: LucideIcons.pencil,
                        tooltip: '编辑待发消息',
                        size: 24,
                        iconSize: 13,
                        onPressed: edit,
                      ),
                      DesktopToolbarIconButton(
                        icon: LucideIcons.cornerDownLeft,
                        tooltip: '取回到草稿',
                        size: 24,
                        iconSize: 14,
                        onPressed: () => c.returnQueuedToDraft(id, prompt.id),
                      ),
                      DesktopToolbarIconButton(
                        icon: LucideIcons.fastForward,
                        tooltip: '停止当前任务并立即发送',
                        size: 24,
                        iconSize: 14,
                        onPressed: () => c.prioritizeQueued(id, prompt.id),
                      ),
                      DesktopToolbarIconButton(
                        icon: LucideIcons.x,
                        tooltip: '移除待发消息',
                        size: 24,
                        iconSize: 14,
                        onPressed: () =>
                            c.changeQueued(id, prompt.id, remove: true),
                      ),
                    ],
                  );
                },
              ),
            ),
          ],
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
  });
  final DesktopWorkbenchController controller;
  final DesktopConversationRecord record;
  final ValueChanged<String> reveal;
  final ValueChanged<String> select;
  @override
  Widget build(BuildContext context) {
    final parent = controller.recordById(record.thread.parentId);
    final children = controller.childrenOf(record.id);
    if (parent == null && children.isEmpty) return const SizedBox.shrink();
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
          for (final child in children)
            Padding(
              padding: const EdgeInsets.only(right: 5),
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
                    : child.thread.kind == DesktopThreadKind.delegated
                    ? AgentBrandIcon(agentId: child.presetId, size: 14)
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
        ],
      ),
    );
  }
}
