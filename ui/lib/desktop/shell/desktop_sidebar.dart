import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:ui/desktop/desktop_models.dart';
import 'package:ui/desktop/conversations/thread_context.dart';
import 'package:ui/desktop/shell/desktop_navigation.dart';
import 'package:ui/desktop/shell/desktop_file_drop.dart';
import 'package:ui/desktop/desktop_window_chrome.dart';
import 'package:ui/widgets/conversations/conversation_context_menu.dart';
import 'package:ui/widgets/conversations/home_conversation_avatar_colors.dart';
import 'package:ui/widgets/conversations/home_conversation_tile_content.dart';
import 'package:ui/models/conversation_model.dart';
import 'package:ui/theme/omni_theme_palette.dart';
import 'package:ui/theme/theme_context.dart';
import 'package:ui/widgets/agent_brand_icon.dart';
import 'package:ui/widgets/app_icon.dart';
import 'package:ui/widgets/glass_popup.dart';
import 'package:ui/widgets/omni_circle_button.dart';
import 'package:ui/widgets/omni_menu.dart';

/// Sidebar surface shared with the desktop shell.
Color desktopSidebarColor(
  BuildContext context, {
  bool translucent = false,
  bool backgroundActive = false,
}) {
  if (translucent) return Colors.transparent;
  final palette = context.omniPalette;
  final base = context.isDarkTheme
      ? const Color(0xFF1B1B1B)
      : palette.surfaceSecondary;
  if (backgroundActive) {
    return base.withValues(alpha: context.isDarkTheme ? 0.74 : 0.72);
  }
  return base;
}

class _ConversationMenuActionSpec {
  final String value;
  final IconData icon;
  final String label;
  final bool destructive;
  final bool dividerBefore;

  const _ConversationMenuActionSpec({
    required this.value,
    required this.icon,
    required this.label,
    this.destructive = false,
    this.dividerBefore = false,
  });
}

List<_ConversationMenuActionSpec> _conversationActionSpecs(
  DesktopConversationRecord record, {
  required bool sessionActive,
}) {
  return <_ConversationMenuActionSpec>[
    const _ConversationMenuActionSpec(
      value: 'rename',
      icon: LucideIcons.pencil,
      label: '重命名',
    ),
    _ConversationMenuActionSpec(
      value: 'pin',
      icon: record.pinned ? LucideIcons.pinOff : LucideIcons.pin,
      label: record.pinned ? '取消置顶' : '置顶会话',
    ),
    _ConversationMenuActionSpec(
      value: 'archive',
      icon: record.archived ? LucideIcons.archiveRestore : LucideIcons.archive,
      label: record.archived ? '取消归档' : '归档会话',
    ),
    if (sessionActive)
      const _ConversationMenuActionSpec(
        value: 'close_session',
        icon: LucideIcons.plug,
        label: '断开 Agent 连接',
      ),
    const _ConversationMenuActionSpec(
      value: 'delete',
      icon: LucideIcons.trash2,
      label: '删除本地记录',
      destructive: true,
      dividerBefore: true,
    ),
  ];
}

Widget _menuRowContent(IconData icon, String label) {
  return Row(
    children: [
      Icon(icon),
      const SizedBox(width: OmniMenuStyle.iconGap),
      Expanded(
        child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
    ],
  );
}

List<PopupMenuEntry<String>> buildConversationMenuItems(
  DesktopConversationRecord record, {
  bool sessionActive = false,
}) {
  return <PopupMenuEntry<String>>[
    for (final action in _conversationActionSpecs(
      record,
      sessionActive: sessionActive,
    )) ...[
      if (action.dividerBefore) const PopupMenuDivider(height: 6),
      OmniPopupMenuItem<String>(
        value: action.value,
        destructive: action.destructive,
        child: _menuRowContent(action.icon, action.label),
      ),
    ],
  ];
}

Future<void> _handleConversationMenuAction(
  String value,
  DesktopConversationRecord record,
  DesktopSidebarCallbacks callbacks,
  VoidCallback onStartRename,
) async {
  switch (value) {
    case 'rename':
      onStartRename();
      break;
    case 'pin':
      callbacks.onTogglePin(record.id);
      break;
    case 'archive':
      callbacks.onSetArchived(record.id, !record.archived);
      break;
    case 'close_session':
      callbacks.onCloseSession(record.id);
      break;
    case 'delete':
      callbacks.onDeleteConversation(record.id);
      break;
  }
}

class DesktopSidebarCallbacks {
  final VoidCallback onNewConversation;
  final void Function(AgentCliPreset preset) onNewConversationWithPreset;
  final void Function(String cwd) onNewConversationInProject;
  final VoidCallback onOpenDirectory;
  final VoidCallback onOpenSearch;
  final ValueChanged<String> onSelectConversation;
  final void Function(String id, String title) onRenameConversation;
  final void Function(String id) onTogglePin;
  final void Function(String id, bool archived) onSetArchived;
  final void Function(String id) onDeleteConversation;
  final void Function(String id) onCloseSession;
  final void Function(String cwd) onToggleProjectCollapsed;
  final void Function(String cwd, String newName) onRenameProject;
  final void Function(String cwd) onOpenProjectInFinder;
  final void Function(String cwd) onCopyProjectPath;
  final void Function(String cwd) onRemoveProject;
  final VoidCallback onToggleSidebar;
  final VoidCallback onOpenSettings;
  final void Function(String id, List<String> paths)? onDropFiles;
  final VoidCallback? onSchedules;
  final VoidCallback? onPhoneBridge;
  final ValueChanged<ThemeMode> onThemeModeChanged;

  const DesktopSidebarCallbacks({
    required this.onNewConversation,
    required this.onNewConversationWithPreset,
    required this.onNewConversationInProject,
    required this.onOpenDirectory,
    required this.onOpenSearch,
    required this.onSelectConversation,
    required this.onRenameConversation,
    required this.onTogglePin,
    required this.onSetArchived,
    required this.onDeleteConversation,
    required this.onCloseSession,
    required this.onToggleProjectCollapsed,
    required this.onRenameProject,
    required this.onOpenProjectInFinder,
    required this.onCopyProjectPath,
    required this.onRemoveProject,
    required this.onToggleSidebar,
    required this.onOpenSettings,
    this.onDropFiles,
    this.onSchedules,
    this.onPhoneBridge,
    required this.onThemeModeChanged,
  });
}

enum _ConversationScope {
  all('全部会话', LucideIcons.messagesSquare),
  working('运行中', LucideIcons.activity),
  waiting('等待确认', LucideIcons.shield),
  queue('有待发消息', LucideIcons.listChecks),
  unread('有新回复', LucideIcons.messageCircle),
  errors('出现错误', LucideIcons.circleAlert),
  pinned('已置顶', LucideIcons.pin);

  const _ConversationScope(this.label, this.icon);
  final String label;
  final IconData icon;
}

class DesktopSidebar extends StatefulWidget {
  final List<DesktopProjectGroup> projects;
  final List<DesktopConversationRecord> conversations;
  final List<AgentCliPreset> presets;
  final String? selectedConversationId;
  final Set<String> busyIds;
  final Set<String> queuedIds;
  final Set<String> attentionIds;
  final Set<String> errorIds;
  final Set<String> permissionIds;
  final Set<String> activeSessionIds;
  final ThemeMode themeMode;
  final int runningCount;
  final bool phoneBridgeRunning;
  final bool showingSchedules;
  final int scheduleCount;
  final bool translucent;
  final bool backgroundActive;
  final DesktopSidebarCallbacks callbacks;

  const DesktopSidebar({
    super.key,
    required this.projects,
    required this.conversations,
    required this.presets,
    required this.selectedConversationId,
    required this.busyIds,
    this.queuedIds = const {},
    required this.attentionIds,
    required this.errorIds,
    required this.permissionIds,
    required this.activeSessionIds,
    required this.themeMode,
    required this.runningCount,
    required this.phoneBridgeRunning,
    this.showingSchedules = false,
    this.scheduleCount = 0,
    this.translucent = false,
    this.backgroundActive = false,
    required this.callbacks,
  });

  @override
  State<DesktopSidebar> createState() => DesktopSidebarState();
}

class DesktopSidebarState extends State<DesktopSidebar> {
  bool _archivedExpanded = false;
  bool _projectlessCollapsed = false;
  _ConversationScope _scope = _ConversationScope.all;
  bool get _filtering => _scope != _ConversationScope.all;

  bool _inScope(_ConversationScope scope, DesktopConversationRecord record) =>
      switch (scope) {
        _ConversationScope.all => true,
        _ConversationScope.working => widget.busyIds.contains(record.id),
        _ConversationScope.waiting => widget.permissionIds.contains(record.id),
        _ConversationScope.queue => widget.queuedIds.contains(record.id),
        _ConversationScope.unread => widget.attentionIds.contains(record.id),
        _ConversationScope.errors => widget.errorIds.contains(record.id),
        _ConversationScope.pinned => record.pinned,
      };

  Future<void> _showScope(BuildContext context) async {
    final anchor = glassPopupAnchorFromContext(context);
    if (anchor == null) return;
    final records = widget.conversations.where((item) => !item.archived);
    final result = await showOmniMenu<_ConversationScope>(
      context: context,
      sourceContext: context,
      anchor: anchor,
      width: 208,
      items: [
        for (final scope in _ConversationScope.values)
          OmniPopupMenuItem<_ConversationScope>(
            value: scope,
            key: ValueKey('scope-${scope.name}'),
            selected: scope == _scope,
            child: Row(
              children: [
                Expanded(child: _menuRowContent(scope.icon, scope.label)),
                if (scope == _scope)
                  const Icon(LucideIcons.check, size: 14)
                else if (scope != _ConversationScope.all)
                  Text(
                    '${records.where((r) => _inScope(scope, r)).length}',
                    style: TextStyle(
                      fontSize: 12,
                      color: context.omniPalette.textTertiary,
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
    if (mounted && result != null) setState(() => _scope = result);
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final cb = widget.callbacks;
    final primaryIds = {
      for (final c in widget.conversations)
        if (!c.archived) c.id,
    };
    // Children stay reachable through the parent, search, pinning, direct
    // selection and alerts without crowding out top-level conversations.
    final activeConversations = widget.conversations
        .where(
          (c) =>
              !c.archived &&
              _inScope(_scope, c) &&
              (_filtering ||
                  (c.thread.kind != DesktopThreadKind.side &&
                      c.thread.kind != DesktopThreadKind.delegated) ||
                  !primaryIds.contains(c.thread.parentId) ||
                  c.pinned ||
                  c.id == widget.selectedConversationId ||
                  widget.attentionIds.contains(c.id) ||
                  widget.permissionIds.contains(c.id) ||
                  widget.errorIds.contains(c.id)),
        )
        .toList(growable: false);
    final archivedConversations = widget.conversations
        .where((c) => !_filtering && c.archived)
        .toList(growable: false);

    final standalone = activeConversations.where((r) => r.projectless).toList();
    final projects = <DesktopProjectGroup>[...widget.projects];
    final knownCwds = projects.map((p) => p.cwd).toSet();
    for (final conversation in activeConversations) {
      if (!conversation.projectless && knownCwds.add(conversation.cwd)) {
        projects.add(
          DesktopProjectGroup(
            cwd: conversation.cwd,
            name: desktopProjectDisplayName(conversation.cwd),
            createdAt: conversation.createdAt,
          ),
        );
      }
    }

    final avatarColorIndices = HomeConversationAvatarColors.assign(<String>[
      for (final record in standalone) record.id,
      for (final project in projects)
        for (final record in activeConversations)
          if (record.cwd == project.cwd) record.id,
      for (final record in archivedConversations) record.id,
    ]);

    return LayoutBuilder(
      builder: (context, constraints) {
        final listPadding = constraints.maxWidth < 230 ? 6.0 : 9.0;
        final sidebarBg = desktopSidebarColor(
          context,
          translucent: widget.translucent,
          backgroundActive: widget.backgroundActive,
        );
        return Material(
          type: widget.translucent
              ? MaterialType.transparency
              : MaterialType.canvas,
          color: sidebarBg,
          child: SizedBox.expand(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildHeader(context, palette),
                const SizedBox(height: 4),
                Padding(
                  padding: EdgeInsets.symmetric(horizontal: listPadding),
                  child: Column(
                    children: [
                      _NewConversationSplitButton(
                        selected:
                            widget.selectedConversationId == null &&
                            !widget.showingSchedules,
                        onPressed: cb.onNewConversation,
                        presets: widget.presets,
                        onSelectPreset: cb.onNewConversationWithPreset,
                      ),
                      if (cb.onSchedules != null)
                        DesktopNavigationRow(
                          actionKey: const ValueKey('sidebar-schedules'),
                          icon: LucideIcons.calendarClock,
                          label: '定时任务',
                          selected: widget.showingSchedules,
                          onTap: cb.onSchedules!,
                          shortcut: widget.scheduleCount == 0
                              ? null
                              : widget.scheduleCount.toString(),
                        ),
                      DesktopNavigationSection(
                        _filtering ? '项目 · ${_scope.label}' : '项目',
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (_filtering)
                              DesktopToolbarIconButton(
                                key: const ValueKey('clear-sidebar-filter'),
                                icon: LucideIcons.x,
                                tooltip: '清除筛选',
                                onPressed: () => setState(
                                  () => _scope = _ConversationScope.all,
                                ),
                                size: 26,
                                iconSize: 14,
                              ),
                            OmniCircleButton.popup(
                              key: const ValueKey('sidebar-filter'),
                              icon: LucideIcons.listFilter,
                              tooltip: '筛选会话',
                              size: 26,
                              iconSize: 15,
                              foregroundColor: _filtering
                                  ? palette.accentPrimary
                                  : palette.textSecondary,
                              surfaceOpacity: 0,
                              onOpen: (ctx) => unawaited(_showScope(ctx)),
                            ),
                            DesktopToolbarIconButton(
                              key: const ValueKey('open-directory-button'),
                              icon: LucideIcons.folderPlus,
                              tooltip: '打开目录 (⌘O)',
                              onPressed: cb.onOpenDirectory,
                              size: 26,
                              iconSize: 15,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: ListView(
                    key: const ValueKey('sidebar-scroll-list'),
                    padding: EdgeInsets.fromLTRB(
                      listPadding,
                      0,
                      listPadding,
                      16,
                    ),
                    children: [
                      if (widget.conversations.isNotEmpty &&
                          _filtering &&
                          activeConversations.isEmpty &&
                          archivedConversations.isEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 8,
                          ),
                          child: Text(
                            '暂无符合条件的会话',
                            style: TextStyle(
                              color: palette.textTertiary,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      if (projects.isEmpty && widget.conversations.isEmpty)
                        _buildEmptyProjects(
                          context,
                          palette,
                          cb.onOpenDirectory,
                        ),
                      if (standalone.isNotEmpty)
                        _buildProjectGroup(
                          context,
                          null,
                          standalone,
                          avatarColorIndices,
                        ),
                      for (final project in projects)
                        _buildProjectGroup(
                          context,
                          project,
                          activeConversations
                              .where(
                                (c) => !c.projectless && c.cwd == project.cwd,
                              )
                              .toList(growable: false),
                          avatarColorIndices,
                        ),
                      if (archivedConversations.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        _ArchivedHeader(
                          count: archivedConversations.length,
                          expanded: _archivedExpanded,
                          onTap: () => setState(
                            () => _archivedExpanded = !_archivedExpanded,
                          ),
                        ),
                        if (_archivedExpanded)
                          for (final record in archivedConversations)
                            _buildConversationRow(
                              record: record,
                              avatarColorIndices: avatarColorIndices,
                            ),
                      ],
                    ],
                  ),
                ),
                _buildFooter(cb),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildHeader(BuildContext context, OmniThemePalette palette) {
    return ListenableBuilder(
      listenable: DesktopWindowChrome.instance,
      builder: (context, _) {
        final reserveTrafficLights =
            DesktopWindowChrome.instance.hasIntegratedTrafficLights;
        final duration = MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 200);
        return DesktopWindowDragArea(
          child: SizedBox(
            height: kDesktopTopBarHeight,
            child: AnimatedPadding(
              duration: duration,
              curve: Curves.easeOutCubic,
              padding: EdgeInsets.only(
                left: reserveTrafficLights ? kDesktopTrafficLightInset : 12,
                right: 8,
              ),
              child: Row(
                children: [
                  const AppIconImage(size: 21),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      'Anna',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.1,
                        color: palette.textPrimary,
                        height: 1.1,
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  DesktopToolbarIconButton(
                    key: const ValueKey('sidebar-search-button'),
                    icon: LucideIcons.search,
                    tooltip: '搜索 (⌘K)',
                    onPressed: widget.callbacks.onOpenSearch,
                    size: 28,
                    iconSize: 15,
                    foregroundColor: palette.textSecondary,
                  ),
                  const SizedBox(width: 2),
                  DesktopToolbarIconButton(
                    key: const ValueKey('sidebar-collapse-button'),
                    icon: LucideIcons.panelLeft,
                    tooltip: '收起侧栏 (⌘B)',
                    onPressed: widget.callbacks.onToggleSidebar,
                    size: 28,
                    iconSize: 15.5,
                    foregroundColor: palette.textSecondary,
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildEmptyProjects(
    BuildContext context,
    OmniThemePalette palette,
    VoidCallback onOpenDirectory,
  ) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 20, 10, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '还没有打开的项目目录',
            style: TextStyle(fontSize: 12, color: palette.textSecondary),
          ),
          const SizedBox(height: 4),
          Text(
            '直接聊天会为每个会话创建独立目录。',
            style: TextStyle(
              fontSize: 11.5,
              height: 1.4,
              color: palette.textTertiary,
            ),
          ),
          const SizedBox(height: 10),
          TextButton.icon(
            onPressed: onOpenDirectory,
            icon: const Icon(LucideIcons.folderPlus, size: 14),
            label: const Text('打开目录'),
            style: TextButton.styleFrom(
              minimumSize: const Size(0, 28),
              textStyle: const TextStyle(fontSize: 12),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFooter(DesktopSidebarCallbacks cb) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(9, 4, 9, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (widget.runningCount > 0)
            DesktopNavigationRow(
              actionKey: const ValueKey('sidebar-working'),
              icon: LucideIcons.activity,
              label: '${widget.runningCount} 个 Agent 运行中',
              selected: _scope == _ConversationScope.working,
              onTap: () {
                setState(() {
                  _scope = _scope == _ConversationScope.working
                      ? _ConversationScope.all
                      : _ConversationScope.working;
                });
              },
            ),
          if (cb.onPhoneBridge != null)
            DesktopNavigationRow(
              actionKey: const ValueKey('sidebar-phone-bridge'),
              icon: LucideIcons.smartphone,
              label: '手机互联',
              shortcut: widget.phoneBridgeRunning ? '已开启' : null,
              onTap: cb.onPhoneBridge!,
            ),
          DesktopNavigationRow(
            actionKey: const ValueKey('sidebar-settings-button'),
            icon: LucideIcons.settings,
            label: '设置',
            onTap: cb.onOpenSettings,
            trailing: _ThemeMenu(
              themeMode: widget.themeMode,
              onChanged: cb.onThemeModeChanged,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildProjectGroup(
    BuildContext context,
    DesktopProjectGroup? project,
    List<DesktopConversationRecord> groupConversations,
    Map<String, int> avatarColorIndices,
  ) {
    final cb = widget.callbacks;
    final expanded =
        !(project?.collapsed ?? _projectlessCollapsed) || _filtering;
    if (_filtering && groupConversations.isEmpty) {
      return const SizedBox.shrink();
    }

    final sorted = [...groupConversations]
      ..sort((a, b) {
        if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
        return b.updatedAt.compareTo(a.updatedAt);
      });

    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _ProjectHeader(
            project: project,
            count: groupConversations.length,
            expanded: expanded,
            onToggle: project == null
                ? () => setState(
                    () => _projectlessCollapsed = !_projectlessCollapsed,
                  )
                : () => cb.onToggleProjectCollapsed(project.cwd),
            onAdd: project == null
                ? cb.onNewConversation
                : () => cb.onNewConversationInProject(project.cwd),
            onAction: (value) {
              if (project == null) return;
              switch (value) {
                case 'add':
                  cb.onNewConversationInProject(project.cwd);
                case 'finder':
                  cb.onOpenProjectInFinder(project.cwd);
                case 'copy_path':
                  cb.onCopyProjectPath(project.cwd);
                case 'rename':
                  unawaited(_renameProjectInline(context, project));
                case 'remove':
                  cb.onRemoveProject(project.cwd);
              }
            },
          ),
          if (expanded)
            for (final record in sorted)
              _buildConversationRow(
                record: record,
                avatarColorIndices: avatarColorIndices,
              ),
        ],
      ),
    );
  }

  Widget _buildConversationRow({
    required DesktopConversationRecord record,
    required Map<String, int> avatarColorIndices,
  }) {
    final conversation = _desktopConversationModel(record);
    final onDrop = widget.callbacks.onDropFiles;
    return DesktopFileDropTarget(
      key: ValueKey('sidebar-drop-${record.id}'),
      compact: true,
      onDrop: onDrop == null || record.archived
          ? null
          : (files) => onDrop(record.id, files),
      child: _ConversationRow(
        key: ValueKey('sidebar-conv-${record.id}'),
        record: record,
        conversation: conversation,
        avatarColorIndex:
            avatarColorIndices[record.id] ??
            HomeConversationAvatarColors.indexFor(record.id),
        selected:
            !widget.showingSchedules &&
            record.id == widget.selectedConversationId,
        busy: widget.busyIds.contains(record.id),
        attention: widget.attentionIds.contains(record.id),
        hasError: widget.errorIds.contains(record.id),
        needsPermission: widget.permissionIds.contains(record.id),
        sessionActive: widget.activeSessionIds.contains(record.id),
        onTap: () => widget.callbacks.onSelectConversation(record.id),
        onRename: (title) =>
            widget.callbacks.onRenameConversation(record.id, title),
        onMenuAction: (value, startRename) => _handleConversationMenuAction(
          value,
          record,
          widget.callbacks,
          startRename,
        ),
      ),
    );
  }

  Future<void> _renameProjectInline(
    BuildContext context,
    DesktopProjectGroup project,
  ) async {
    final palette = context.omniPalette;
    final controller = TextEditingController(text: project.name);
    final result = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('重命名项目分组', style: TextStyle(fontSize: 15)),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: InputDecoration(
            labelText: '分组名称',
            hintStyle: TextStyle(color: palette.textTertiary),
          ),
          onSubmitted: (value) => Navigator.of(dialogContext).pop(value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(controller.text),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (result != null && result.trim().isNotEmpty) {
      widget.callbacks.onRenameProject(project.cwd, result.trim());
    }
  }
}

String _desktopAgentIdFor(DesktopConversationRecord record) {
  final id = record.presetId.trim();
  if (id.isNotEmpty && AgentBrandIcon.normalizeAgentId(id) != 'xiaowan-acp') {
    return id;
  }
  // Only legacy rows without a desktop preset need the executable hint.
  final command = desktopAdapterName(record.executable);
  return AgentBrandIcon.hasKnownBrand(command) ? command : 'desktop-agent';
}

ConversationModel _desktopConversationModel(DesktopConversationRecord record) {
  final now = DateTime.now().millisecondsSinceEpoch;
  final created = record.createdAt > 0 ? record.createdAt : now;
  final updated = record.updatedAt > 0 ? record.updatedAt : created;
  final preview = record.lastPreview.trim();
  return ConversationModel(
    id: record.id.hashCode,
    mode: ConversationMode.agent,
    agentCwd: record.cwd,
    agentId: _desktopAgentIdFor(record),
    isArchived: record.archived,
    isPinned: record.pinned,
    title: record.title,
    lastMessage: preview.isEmpty ? null : preview,
    status: 0,
    messageCount: preview.isEmpty ? 0 : 1,
    createdAt: created,
    updatedAt: updated,
  );
}

class _NewConversationSplitButton extends StatelessWidget {
  final bool selected;
  final VoidCallback onPressed;
  final List<AgentCliPreset> presets;
  final void Function(AgentCliPreset preset) onSelectPreset;

  const _NewConversationSplitButton({
    required this.selected,
    required this.onPressed,
    required this.presets,
    required this.onSelectPreset,
  });

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    return DesktopNavigationRow(
      actionKey: const ValueKey('new-conversation-button'),
      selected: selected,
      label: '新建会话',
      icon: LucideIcons.squarePen,
      onTap: onPressed,
      trailing: OmniCircleButton.popup(
        key: const ValueKey('new-conversation-preset-menu'),
        icon: LucideIcons.chevronDown,
        tooltip: '选择 Agent 新建会话',
        size: 26,
        iconSize: 14,
        foregroundColor: palette.textSecondary,
        surfaceOpacity: 0,
        onOpen: (ctx) => unawaited(_showPresetMenu(ctx)),
      ),
    );
  }

  Future<void> _showPresetMenu(BuildContext anchorContext) async {
    final anchor = glassPopupAnchorFromContext(anchorContext);
    if (anchor == null) return;
    final palette = anchorContext.omniPalette;
    final selected = await showOmniMenu<AgentCliPreset>(
      context: anchorContext,
      sourceContext: anchorContext,
      anchor: anchor,
      width: 240,
      items: [
        for (final preset in presets)
          OmniPopupMenuItem<AgentCliPreset>(
            key: ValueKey('preset-option-${preset.id}'),
            value: preset,
            child: Row(
              children: [
                AgentBrandIcon(agentId: preset.id, size: 17),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        preset.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        preset.id.startsWith('provider-')
                            ? preset.description
                            : preset.shortCommandLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          height: 1.25,
                          color: palette.textTertiary,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
      ],
    );
    if (selected != null) {
      onSelectPreset(selected);
    }
  }
}

class _ProjectHeader extends StatefulWidget {
  final DesktopProjectGroup? project;
  final int count;
  final bool expanded;
  final VoidCallback onToggle;
  final VoidCallback onAdd;
  final ValueChanged<String> onAction;

  const _ProjectHeader({
    required this.project,
    required this.count,
    required this.expanded,
    required this.onToggle,
    required this.onAdd,
    required this.onAction,
  });

  @override
  State<_ProjectHeader> createState() => _ProjectHeaderState();
}

class _ProjectHeaderState extends State<_ProjectHeader> {
  bool _hover = false;

  Future<void> _openMenu(BuildContext anchorContext) async {
    final anchor = glassPopupAnchorFromContext(anchorContext);
    if (anchor == null) return;
    final selected = await showOmniMenu<String>(
      context: anchorContext,
      sourceContext: anchorContext,
      anchor: anchor,
      width: 220,
      items: [
        OmniPopupMenuItem<String>(
          value: 'add',
          child: _menuRowContent(LucideIcons.folderPlus, '新建会话'),
        ),
        OmniPopupMenuItem<String>(
          value: 'finder',
          child: _menuRowContent(LucideIcons.folderOpen, '在 Finder 中打开'),
        ),
        OmniPopupMenuItem<String>(
          value: 'copy_path',
          child: _menuRowContent(LucideIcons.copy, '复制路径'),
        ),
        OmniPopupMenuItem<String>(
          value: 'rename',
          child: _menuRowContent(LucideIcons.pencil, '重命名分组'),
        ),
        const PopupMenuDivider(height: 8),
        OmniPopupMenuItem<String>(
          value: 'remove',
          destructive: true,
          child: _menuRowContent(LucideIcons.trash2, '移除分组'),
        ),
      ],
    );
    if (selected != null && mounted) {
      widget.onAction(selected);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final project = widget.project;
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: Material(
        color: _hover
            ? palette.textPrimary.withValues(alpha: 0.04)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          key: ValueKey('project-header-${project?.cwd ?? 'none'}'),
          onTap: widget.onToggle,
          borderRadius: BorderRadius.circular(10),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 3, 2, 3),
            child: Row(
              children: [
                Icon(
                  project == null
                      ? LucideIcons.messagesSquare
                      : LucideIcons.folder,
                  size: 15,
                  color: palette.textSecondary,
                ),
                const SizedBox(width: 9),
                Expanded(
                  child: Tooltip(
                    message: project?.cwd ?? '每个会话使用独立目录',
                    child: Row(
                      children: [
                        Flexible(
                          child: Text(
                            project?.name ?? '无项目',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                              color: palette.textPrimary,
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                        AnimatedOpacity(
                          opacity: _hover ? 1.0 : 0.0,
                          duration: MediaQuery.disableAnimationsOf(context)
                              ? Duration.zero
                              : const Duration(milliseconds: 140),
                          curve: Curves.easeOutCubic,
                          child: AnimatedRotation(
                            turns: widget.expanded ? 0 : -0.25,
                            duration: MediaQuery.disableAnimationsOf(context)
                                ? Duration.zero
                                : const Duration(milliseconds: 160),
                            curve: Curves.easeOutCubic,
                            child: Icon(
                              LucideIcons.chevronDown,
                              size: 13,
                              color: palette.textTertiary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                OmniCircleButton(
                  key: ValueKey('project-add-${project?.cwd ?? 'none'}'),
                  icon: LucideIcons.plus,
                  tooltip: '新建会话',
                  onPressed: widget.onAdd,
                  size: 26,
                  iconSize: 14,
                  foregroundColor: palette.textSecondary,
                  surfaceOpacity: 0,
                ),
                if (project != null)
                  OmniCircleButton.popup(
                    key: ValueKey('project-menu-${project.cwd}'),
                    icon: LucideIcons.ellipsis,
                    tooltip: '项目菜单',
                    size: 26,
                    iconSize: 14,
                    foregroundColor: palette.textSecondary,
                    surfaceOpacity: 0,
                    onOpen: (sourceContext) =>
                        unawaited(_openMenu(sourceContext)),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ArchivedHeader extends StatefulWidget {
  final int count;
  final bool expanded;
  final VoidCallback onTap;

  const _ArchivedHeader({
    required this.count,
    required this.expanded,
    required this.onTap,
  });

  @override
  State<_ArchivedHeader> createState() => _ArchivedHeaderState();
}

class _ArchivedHeaderState extends State<_ArchivedHeader> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: Material(
        color: _hover
            ? palette.textPrimary.withValues(alpha: 0.04)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          key: const ValueKey('sidebar-archived-header'),
          onTap: widget.onTap,
          borderRadius: BorderRadius.circular(10),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 6, 8, 6),
            child: Row(
              children: [
                Icon(
                  LucideIcons.archive,
                  size: 13,
                  color: palette.textTertiary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Row(
                    children: [
                      Flexible(
                        child: Text(
                          '已归档',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w500,
                            color: palette.textSecondary,
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      AnimatedOpacity(
                        opacity: _hover ? 1.0 : 0.0,
                        duration: MediaQuery.disableAnimationsOf(context)
                            ? Duration.zero
                            : const Duration(milliseconds: 140),
                        curve: Curves.easeOutCubic,
                        child: AnimatedRotation(
                          turns: widget.expanded ? 0 : -0.25,
                          duration: MediaQuery.disableAnimationsOf(context)
                              ? Duration.zero
                              : const Duration(milliseconds: 160),
                          curve: Curves.easeOutCubic,
                          child: Icon(
                            LucideIcons.chevronDown,
                            size: 12,
                            color: palette.textTertiary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                Text(
                  '${widget.count}',
                  style: TextStyle(fontSize: 11, color: palette.textTertiary),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ConversationRow extends StatefulWidget {
  final DesktopConversationRecord record;
  final ConversationModel conversation;
  final int avatarColorIndex;
  final bool selected;
  final bool busy;
  final bool attention;
  final bool hasError;
  final bool needsPermission;
  final bool sessionActive;
  final VoidCallback onTap;
  final ValueChanged<String> onRename;
  final void Function(String value, VoidCallback onStartRename) onMenuAction;

  const _ConversationRow({
    super.key,
    required this.record,
    required this.conversation,
    required this.avatarColorIndex,
    required this.selected,
    required this.busy,
    required this.attention,
    required this.hasError,
    required this.needsPermission,
    required this.sessionActive,
    required this.onTap,
    required this.onRename,
    required this.onMenuAction,
  });

  @override
  State<_ConversationRow> createState() => _ConversationRowState();
}

class _ConversationRowState extends State<_ConversationRow> {
  bool _hover = false;
  bool _renaming = false;
  bool _contextMenuOpen = false;
  late final TextEditingController _renameController;
  late final FocusNode _renameFocusNode;

  String get _title =>
      widget.record.title.trim().isEmpty ? '未命名会话' : widget.record.title;

  @override
  void initState() {
    super.initState();
    _renameController = TextEditingController(text: _title);
    _renameFocusNode = FocusNode(
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.escape) {
          _cancelRename();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
    );
  }

  @override
  void didUpdateWidget(covariant _ConversationRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_renaming && oldWidget.record.title != widget.record.title) {
      _renameController.text = _title;
    }
  }

  @override
  void dispose() {
    _renameController.dispose();
    _renameFocusNode.dispose();
    super.dispose();
  }

  void _startRename() {
    setState(() {
      _renaming = true;
      _renameController.text = _title;
      _renameController.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _title.length,
      );
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _renaming) _renameFocusNode.requestFocus();
    });
  }

  void _cancelRename() {
    if (!_renaming) return;
    setState(() => _renaming = false);
  }

  void _commitRename() {
    final value = _renameController.text.trim();
    if (value.isNotEmpty && value != _title) {
      widget.onRename(value);
    }
    _cancelRename();
  }

  Future<void> _openContextMenu(Offset pressPosition) async {
    if (_contextMenuOpen) return;
    final box = context.findRenderObject() as RenderBox?;
    final navigator = Navigator.of(context, rootNavigator: true);
    final overlay = navigator.overlay?.context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize || overlay == null || !overlay.hasSize) {
      return;
    }
    final rowTopLeft = box.localToGlobal(Offset.zero, ancestor: overlay);
    final rowBottomRight = box.localToGlobal(
      box.size.bottomRight(Offset.zero),
      ancestor: overlay,
    );
    final record = widget.record;
    final specs = _conversationActionSpecs(
      record,
      sessionActive: widget.sessionActive,
    );
    setState(() => _contextMenuOpen = true);
    final route = ConversationContextMenuRoute<String>(
      reduceMotion: MediaQuery.disableAnimationsOf(context),
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      pageBuilder: (dialogContext, animation, secondaryAnimation) {
        return ConversationContextMenu(
          animation: animation,
          onDismiss: () => Navigator.of(dialogContext).pop(),
          anchor: Rect.fromPoints(rowTopLeft, rowBottomRight),
          origin: overlay.globalToLocal(pressPosition),
          preview: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: HomeConversationTileContent(
              conversation: widget.conversation,
              avatarColorIndex: widget.avatarColorIndex,
              title: _title,
              leading: _buildLeadingIcon(
                dialogContext,
                dialogContext.omniPalette,
              ),
              compact: true,
              isExecuting: false,
            ),
          ),
          actions: [
            for (final spec in specs)
              OmniMenuItem(
                key: ValueKey('sidebar-context-${spec.value}'),
                label: spec.label,
                leading: Icon(spec.icon),
                destructive: spec.destructive,
                onTap: () {
                  if (ModalRoute.of(dialogContext)?.isCurrent != true) return;
                  Navigator.of(dialogContext).pop(spec.value);
                },
              ),
          ],
        );
      },
    );
    var sourceRestored = false;
    void restoreSource() {
      if (sourceRestored) return;
      sourceRestored = true;
      if (mounted && _contextMenuOpen) {
        setState(() => _contextMenuOpen = false);
      }
    }

    final selection = navigator.push(route);
    final animation = route.animation!;
    void restoreWhenReturned() {
      if (animation.value == 0 && animation.status != AnimationStatus.forward) {
        restoreSource();
      }
    }

    animation.addListener(restoreWhenReturned);
    String? selected;
    try {
      selected = await selection;
      await route.completed;
    } finally {
      animation.removeListener(restoreWhenReturned);
      restoreSource();
    }
    if (!mounted || selected == null) return;
    widget.onMenuAction(selected, _startRename);
  }

  Widget _buildLeadingIcon(BuildContext context, OmniThemePalette palette) {
    final agentId = widget.conversation.agentId?.trim() ?? '';
    if (widget.busy) {
      return _SidebarRunningAgentIcon(
        key: ValueKey('sidebar-running-${widget.record.id}'),
        agentId: agentId,
        fallbackColor: palette.textSecondary,
      );
    }
    final baseIcon = AgentBrandIcon(
      agentId: agentId,
      size: 15,
      fallbackColor: palette.textSecondary,
    );
    if (widget.attention && !widget.selected) {
      return Stack(
        alignment: Alignment.center,
        clipBehavior: Clip.none,
        children: [
          baseIcon,
          PositionedDirectional(
            end: -2,
            bottom: -2,
            child: Semantics(
              label: '有新回复',
              child: Container(
                key: ValueKey('sidebar-attention-${widget.record.id}'),
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  color: palette.brandPrimary,
                  shape: BoxShape.circle,
                  border: Border.all(color: desktopSidebarColor(context)),
                ),
              ),
            ),
          ),
        ],
      );
    }
    return baseIcon;
  }

  Widget? _buildTrailingStatus(BuildContext context, OmniThemePalette palette) {
    final record = widget.record;
    Widget icon(IconData icon, Color color, Key key) {
      return Icon(icon, key: key, size: 13, color: color);
    }

    if (widget.needsPermission) {
      return Tooltip(
        message: '等待审批',
        child: icon(
          LucideIcons.shield,
          const Color(0xFFD99A2B),
          ValueKey('sidebar-permission-${record.id}'),
        ),
      );
    }
    if (widget.hasError) {
      return Tooltip(
        message: '连接异常',
        child: icon(
          LucideIcons.circleAlert,
          const Color(0xFFD9534F),
          ValueKey('sidebar-error-${record.id}'),
        ),
      );
    }
    if (record.pinned) {
      return Tooltip(
        message: '已置顶',
        child: icon(
          LucideIcons.pin,
          palette.textTertiary,
          ValueKey('sidebar-pinned-${record.id}'),
        ),
      );
    }
    if (record.archived) {
      return Tooltip(
        message: '归档会话',
        child: icon(
          LucideIcons.archive,
          palette.textTertiary,
          ValueKey('sidebar-archived-${record.id}'),
        ),
      );
    }
    return null;
  }

  Widget _buildRenameField(BuildContext context, OmniThemePalette palette) {
    return TextField(
      key: const ValueKey('sidebar-rename-field'),
      controller: _renameController,
      focusNode: _renameFocusNode,
      onSubmitted: (_) => _commitRename(),
      onTapOutside: (_) => _commitRename(),
      style: TextStyle(
        fontSize: 13.5,
        fontWeight: FontWeight.w500,
        color: palette.textPrimary,
      ),
      decoration: const InputDecoration(
        isDense: true,
        contentPadding: EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      ),
    );
  }

  Widget _buildMoreButton(BuildContext context, OmniThemePalette palette) {
    return Builder(
      builder: (buttonContext) => IgnorePointer(
        ignoring: !_hover,
        child: AnimatedOpacity(
          opacity: _hover ? 1 : 0,
          duration: const Duration(milliseconds: 140),
          curve: Curves.easeOut,
          child: OmniCircleButton(
            key: ValueKey('conv-more-${widget.record.id}'),
            icon: LucideIcons.ellipsis,
            tooltip: '会话操作',
            size: 24,
            iconSize: 14,
            foregroundColor: palette.textSecondary,
            surfaceOpacity: 0,
            onPressed: () {
              final box = buttonContext.findRenderObject() as RenderBox?;
              if (box == null || !box.hasSize) return;
              unawaited(
                _openContextMenu(
                  box.localToGlobal(box.size.center(Offset.zero)),
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final status = _buildTrailingStatus(context, palette);
    final updated = widget.conversation.updatedDate.toLocal();
    final now = DateTime.now();
    String two(int value) => value.toString().padLeft(2, '0');
    final timestamp = DateUtils.isSameDay(updated, now)
        ? '${two(updated.hour)}:${two(updated.minute)}'
        : '${updated.month}/${updated.day}';
    const radius = BorderRadius.all(Radius.circular(8));
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onSecondaryTapUp: (event) =>
            unawaited(_openContextMenu(event.globalPosition)),
        child: Opacity(
          opacity: _contextMenuOpen ? 0 : 1,
          child: Semantics(
            selected: widget.selected,
            child: Material(
              color: widget.selected
                  ? palette.textPrimary.withValues(
                      alpha: context.isDarkTheme ? 0.085 : 0.07,
                    )
                  : Colors.transparent,
              animationDuration: MediaQuery.disableAnimationsOf(context)
                  ? Duration.zero
                  : const Duration(milliseconds: 150),
              borderRadius: radius,
              child: InkWell(
                onTap: widget.onTap,
                borderRadius: radius,
                hoverColor: palette.textPrimary.withValues(alpha: .045),
                child: Padding(
                  padding: const EdgeInsets.only(left: 23, right: 9),
                  child: HomeConversationTileContent(
                    compact: true,
                    conversation: widget.conversation,
                    avatarColorIndex: widget.avatarColorIndex,
                    leading: _buildLeadingIcon(context, palette),
                    title: _title,
                    titleWidget: _renaming
                        ? _buildRenameField(context, palette)
                        : Text(
                            _title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontWeight: widget.selected
                                  ? FontWeight.w500
                                  : FontWeight.w400,
                            ),
                          ),
                    isExecuting: false,
                    badge: status,
                    trailing: _renaming
                        ? null
                        : SizedBox(
                            width: 34,
                            height: 28,
                            child: Stack(
                              alignment: Alignment.centerRight,
                              children: [
                                if (!_hover)
                                  Text(
                                    timestamp,
                                    maxLines: 1,
                                    style: TextStyle(
                                      fontFeatures: const [
                                        FontFeature.tabularFigures(),
                                      ],
                                      fontSize: 11,
                                      color: palette.textTertiary,
                                    ),
                                  ),
                                _buildMoreButton(context, palette),
                              ],
                            ),
                          ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ThemeMenu extends StatelessWidget {
  final ThemeMode themeMode;
  final ValueChanged<ThemeMode> onChanged;

  const _ThemeMenu({required this.themeMode, required this.onChanged});

  Future<void> _openMenu(BuildContext anchorContext) async {
    final anchor = glassPopupAnchorFromContext(anchorContext);
    if (anchor == null) return;
    final selected = await showOmniMenu<ThemeMode>(
      context: anchorContext,
      sourceContext: anchorContext,
      anchor: anchor,
      width: 176,
      preferBelow: false,
      items: [
        _themeItem(ThemeMode.light, LucideIcons.sun, '浅色'),
        _themeItem(ThemeMode.dark, LucideIcons.moon, '深色'),
        _themeItem(ThemeMode.system, LucideIcons.monitor, '跟随系统'),
      ],
    );
    if (selected != null) {
      onChanged(selected);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    return OmniCircleButton.popup(
      key: const ValueKey('sidebar-theme-menu'),
      tooltip: '切换浅色 / 深色主题',
      icon: switch (themeMode) {
        ThemeMode.light => LucideIcons.sun,
        ThemeMode.dark => LucideIcons.moon,
        ThemeMode.system => LucideIcons.monitor,
      },
      size: 26,
      iconSize: 15,
      foregroundColor: palette.textSecondary,
      surfaceOpacity: 0,
      onOpen: (sourceContext) => unawaited(_openMenu(sourceContext)),
    );
  }

  PopupMenuEntry<ThemeMode> _themeItem(
    ThemeMode mode,
    IconData icon,
    String label,
  ) {
    return OmniPopupMenuItem<ThemeMode>(
      value: mode,
      selected: mode == themeMode,
      child: Row(
        children: [
          Expanded(child: _menuRowContent(icon, label)),
          if (mode == themeMode) const Icon(LucideIcons.check, size: 14),
        ],
      ),
    );
  }
}

/// Graceful looping particle dissolve-and-reassemble breathing animation for
/// the leading agent brand icon of an actively running sidebar conversation.
class _SidebarRunningAgentIcon extends StatefulWidget {
  const _SidebarRunningAgentIcon({
    super.key,
    required this.agentId,
    required this.fallbackColor,
  });

  final String agentId;
  final Color fallbackColor;

  @override
  State<_SidebarRunningAgentIcon> createState() =>
      _SidebarRunningAgentIconState();
}

class _SidebarRunningAgentIconState extends State<_SidebarRunningAgentIcon>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2800),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final disable = MediaQuery.disableAnimationsOf(context);
    if (disable) {
      _controller.stop();
      _controller.value = 0;
    } else if (!_controller.isAnimating) {
      _controller.repeat();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final icon = AgentBrandIcon(
      agentId: widget.agentId,
      size: 15,
      fallbackColor: widget.fallbackColor,
    );
    if (disableAnimations) {
      return Semantics(label: '进行中', child: icon);
    }
    return Semantics(
      label: '进行中',
      child: RepaintBoundary(
        child: SizedBox.square(
          dimension: 16,
          child: Stack(
            alignment: Alignment.center,
            clipBehavior: Clip.none,
            children: [
              AnimatedBuilder(
                animation: _controller,
                child: icon,
                builder: (context, child) {
                  final breath = _breathingEnvelope(_controller.value);
                  final opacity = (1.0 - breath * 0.86).clamp(0.14, 1.0);
                  final scale = 1.0 - breath * 0.14 +
                      math.sin(_controller.value * 2 * math.pi) * 0.025;
                  return Opacity(
                    opacity: opacity,
                    child: Transform.scale(scale: scale, child: child),
                  );
                },
              ),
              IgnorePointer(
                child: OverflowBox(
                  maxWidth: 28,
                  maxHeight: 28,
                  child: CustomPaint(
                    size: const Size.square(28),
                    painter: _SidebarIconParticlePainter(
                      progress: _controller,
                      primaryColor: palette.textPrimary,
                      accentColor: palette.brandPrimary,
                      isDark: context.isDarkTheme,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Smooth raised-cosine breathing envelope with a brief assembled rest at both
/// ends of the loop so the agent mark stays clearly recognizable.
double _breathingEnvelope(double t) {
  const start = 0.10;
  const end = 0.90;
  if (t <= start || t >= end) return 0.0;
  final u = (t - start) / (end - start);
  final s = math.sin(math.pi * u);
  return s * s;
}

class _ParticleSpec {
  const _ParticleSpec({
    required this.homeRadius,
    required this.angle,
    required this.drift,
    required this.swirl,
    required this.lift,
    required this.stagger,
    required this.radius,
    required this.accent,
  });

  final double homeRadius;
  final double angle;
  final double drift;
  final double swirl;
  final double lift;
  final double stagger;
  final double radius;
  final bool accent;
}

class _SidebarIconParticlePainter extends CustomPainter {
  _SidebarIconParticlePainter({
    required this.progress,
    required this.primaryColor,
    required this.accentColor,
    required this.isDark,
  }) : super(repaint: progress);

  final Animation<double> progress;
  final Color primaryColor;
  final Color accentColor;
  final bool isDark;

  static final List<_ParticleSpec> _particles = _buildParticles();

  static List<_ParticleSpec> _buildParticles() {
    const count = 18;
    const goldenAngle = 2.399963229728653;
    return List<_ParticleSpec>.generate(count, (i) {
      final norm = (i + 0.5) / count;
      final r = math.sqrt(norm) * 5.6;
      final angle = i * goldenAngle;
      // Outer rim particles detach slightly earlier and return last.
      final stagger = (0.5 - math.sqrt(norm)) * 0.12;
      return _ParticleSpec(
        homeRadius: r,
        angle: angle,
        drift: 3.1 + (i % 4) * 0.72,
        swirl: (i.isEven ? 1 : -1) * (0.42 + (i % 3) * 0.14),
        lift: -0.6 - (i % 3) * 0.35,
        stagger: stagger,
        radius: 0.78 + (i % 3) * 0.24,
        accent: i % 3 == 0,
      );
    }, growable: false);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final t = progress.value;
    final cx = size.width / 2;
    final cy = size.height / 2;
    final corePaint = Paint()..style = PaintingStyle.fill;
    final haloPaint = Paint()..style = PaintingStyle.fill;

    for (final p in _particles) {
      final localT = (t + p.stagger).clamp(0.0, 1.0);
      final disperse = _breathingEnvelope(localT);
      if (disperse <= 0.004) continue;

      final travel = Curves.easeInOutCubic.transform(disperse);
      final theta = p.angle + p.swirl * travel;
      final radiusFromCenter = p.homeRadius + p.drift * travel;
      final x = cx + math.cos(theta) * radiusFromCenter;
      final y = cy + math.sin(theta) * radiusFromCenter + p.lift * travel;

      // Particles bloom in as the icon dissolves and gently fade out as they
      // merge back into the crisp icon silhouette.
      final alpha =
          (math.sin(math.pi * disperse.clamp(0.0, 1.0)) * (isDark ? 0.92 : 0.85))
              .clamp(0.0, 1.0);
      if (alpha <= 0.01) continue;

      final r = p.radius * (0.65 + 0.55 * math.sin(math.pi * travel));
      final base = p.accent
          ? Color.lerp(primaryColor, accentColor, isDark ? 0.72 : 0.82)!
          : primaryColor;

      haloPaint.color = base.withValues(alpha: alpha * 0.22);
      canvas.drawCircle(Offset(x, y), r * 1.95, haloPaint);

      corePaint.color = base.withValues(alpha: alpha);
      canvas.drawCircle(Offset(x, y), r, corePaint);
    }
  }

  @override
  bool shouldRepaint(covariant _SidebarIconParticlePainter oldDelegate) =>
      oldDelegate.primaryColor != primaryColor ||
      oldDelegate.accentColor != accentColor ||
      oldDelegate.isDark != isDark ||
      oldDelegate.progress != progress;
}
