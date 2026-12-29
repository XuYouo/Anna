import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:ui/desktop/desktop_controller.dart';
import 'package:ui/desktop/desktop_models.dart';
import 'package:ui/desktop/desktop_window_chrome.dart';
import 'package:ui/desktop/bridge/phone_bridge.dart';
import 'package:ui/desktop/dispatch/dispatch_dialog.dart';
import 'package:ui/desktop/shell/desktop_chat_header.dart';
import 'package:ui/desktop/shell/desktop_composer.dart';
import 'package:ui/desktop/shell/desktop_dialogs.dart';
import 'package:ui/desktop/shell/desktop_message_item.dart';
import 'package:ui/desktop/shell/desktop_sidebar.dart';
import 'package:ui/desktop/runtime/desktop_runtime.dart';
import 'package:ui/desktop/workspace/workspace_panel.dart';
import 'package:ui/features/home/pages/chat/chat_page_models.dart';
import 'package:ui/features/home/pages/chat/services/chat_conversation_runtime_coordinator.dart';
import 'package:ui/features/home/pages/chat/widgets/chat_tablet_layout.dart';
import 'package:ui/features/home/pages/chat/widgets/chat_widgets.dart';
import 'package:ui/models/chat_message_model.dart';
import 'package:ui/services/home_greeting_settings_service.dart';
import 'package:ui/theme/theme_context.dart';
import 'package:ui/widgets/omni_adaptive_layout.dart';
import 'package:ui/widgets/omni_header_body.dart';

typedef ShowDispatchDialogFn = Future<List<DispatchTarget>?> Function(
  BuildContext context, {
  required String cwd,
  required List<String> agents,
  required String initialPrompt,
});

class DesktopWorkbenchPage extends StatefulWidget {
  final DesktopWorkbenchController controller;
  final ShowDispatchDialogFn showDispatchDialogFn;
  final Future<void> Function(BuildContext context)? onOpenPhoneBridge;

  const DesktopWorkbenchPage({
    super.key,
    required this.controller,
    this.showDispatchDialogFn = showDispatchDialog,
    this.onOpenPhoneBridge,
  });

  @override
  State<DesktopWorkbenchPage> createState() => DesktopWorkbenchPageState();
}

class DesktopWorkbenchPageState extends State<DesktopWorkbenchPage>
    with ChatTabletLayout<DesktopWorkbenchPage> {
  final ScrollController _messageScrollController = ScrollController();
  final FocusNode _composerFocusNode = FocusNode();
  final FocusNode _workbenchFocusNode = FocusNode();
  final GlobalKey<DesktopComposerState> _composerKey =
      GlobalKey<DesktopComposerState>();

  late bool _lastSyncedSidebarCollapsed;
  late bool _lastSyncedWorkspaceOpen;
  static const String _homeDraftKey = 'desktop-home-local-draft';
  String _homeDraft = '';
  bool _homeActionInFlight = false;
  int _narrowPaneIndex = 1;

  DesktopWorkbenchController get controller => widget.controller;

  @override
  void initState() {
    super.initState();
    _lastSyncedSidebarCollapsed = controller.sidebarCollapsed;
    _lastSyncedWorkspaceOpen =
        controller.workspacePanelOpen &&
        controller.selectedConversation != null;
    try {
      loadHdPadPanePreferences();
    } catch (_) {}
    controller.onNotice = _showSnack;
    controller.addListener(_handleControllerChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _syncPanesFromController(initial: true);
    });
  }

  @override
  void dispose() {
    if (identical(controller.onNotice, _showSnack)) {
      controller.onNotice = null;
    }
    controller.removeListener(_handleControllerChanged);
    _messageScrollController.dispose();
    _workbenchFocusNode.dispose();
    _composerFocusNode.dispose();
    super.dispose();
  }

  @override
  void dismissPaneFocus() {
    // Keep the workbench keyboard target alive across tablet pane toggles.
    // The desktop composer has no software keyboard to dismiss.
    if (!_composerFocusNode.hasFocus) _workbenchFocusNode.requestFocus();
  }

  void _handleControllerChanged() {
    if (!mounted) return;
    setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _syncPanesFromController();
    });
  }

  void _syncPanesFromController({bool initial = false}) {
    if (!mounted || MediaQuery.sizeOf(context).width == 0) return;
    if (!_isWorkspaceViewport()) return;
    final paneWidth =
        MediaQuery.sizeOf(context).width -
        MediaQuery.viewPaddingOf(context).horizontal;

    if (initial || controller.sidebarCollapsed != _lastSyncedSidebarCollapsed) {
      _lastSyncedSidebarCollapsed = controller.sidebarCollapsed;
      final isCollapsed =
          currentPadLayout(availableWidth: paneWidth).leftWidth == 0;
      if (controller.sidebarCollapsed != isCollapsed) {
        toggleHdPadLeftPaneCollapsed();
      }
    }

    final wantWorkspaceOpen =
        controller.workspacePanelOpen &&
        controller.selectedConversation != null;
    if (initial || wantWorkspaceOpen != _lastSyncedWorkspaceOpen) {
      _lastSyncedWorkspaceOpen = wantWorkspaceOpen;
      final isOpen = currentPadLayout(availableWidth: paneWidth).rightWidth > 0;
      if (wantWorkspaceOpen != isOpen) {
        toggleHdPadRightPaneCollapsed();
      }
    }
  }

  bool _isWorkspaceViewport() {
    final size = MediaQuery.sizeOf(context);
    final viewPadding = MediaQuery.viewPaddingOf(context);
    return isChatWorkspaceViewport(
      Size(size.width - viewPadding.horizontal, size.height),
    );
  }

  void _toggleLeftPaneUser() {
    if (!_isWorkspaceViewport()) {
      setState(() => _narrowPaneIndex = _narrowPaneIndex == 0 ? 1 : 0);
      return;
    }
    toggleHdPadLeftPaneCollapsed();
    _syncControllerAfterPaneToggle();
  }

  void _toggleRightPaneUser() {
    if (controller.selectedConversation == null) return;
    if (!_isWorkspaceViewport()) {
      setState(() {
        controller.setWorkspacePanelOpen(true);
        _narrowPaneIndex = 2;
      });
      return;
    }
    toggleHdPadRightPaneCollapsed();
    _syncControllerAfterPaneToggle();
  }

  void _closeWorkspacePane() {
    if (_isWorkspaceViewport()) {
      final layout = currentPadLayout();
      if (layout.rightWidth > 0) toggleHdPadRightPaneCollapsed();
      _syncControllerAfterPaneToggle();
    } else {
      controller.setWorkspacePanelOpen(false);
      if (mounted) setState(() => _narrowPaneIndex = 1);
    }
  }

  void _syncControllerAfterPaneToggle() {
    final layout = currentPadLayout();
    final leftCollapsed = layout.leftWidth == 0;
    final rightOpen = layout.rightWidth > 0;
    _lastSyncedSidebarCollapsed = leftCollapsed;
    _lastSyncedWorkspaceOpen = rightOpen;
    if (controller.sidebarCollapsed != leftCollapsed) {
      controller.setSidebarCollapsed(leftCollapsed);
    }
    if (controller.workspacePanelOpen != rightOpen) {
      controller.setWorkspacePanelOpen(rightOpen);
    }
  }

  void _showSnack(String message) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.hideCurrentSnackBar();
    messenger?.showSnackBar(
      SnackBar(
        content: Text(message, style: const TextStyle(fontSize: 12.5)),
        duration: const Duration(seconds: 4),
      ),
    );
  }

  KeyEventResult _handleGlobalKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return KeyEventResult.ignored;

    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isMetaPressed) {
      switch (event.logicalKey) {
        case LogicalKeyboardKey.keyN:
          unawaited(_createConversationFlow());
          return KeyEventResult.handled;
        case LogicalKeyboardKey.keyO:
          unawaited(_openDirectoryFlow());
          return KeyEventResult.handled;
        case LogicalKeyboardKey.keyB:
          _toggleLeftPaneUser();
          return KeyEventResult.handled;
        case LogicalKeyboardKey.keyK:
          unawaited(_openQuickSearch());
          return KeyEventResult.handled;
        case LogicalKeyboardKey.comma:
          unawaited(_openSettings());
          return KeyEventResult.handled;
      }
    }
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      final selected = controller.selectedConversation;
      final session = selected == null
          ? null
          : controller.runtime.lookup(selected.id);
      if (selected != null && session != null && session.busy) {
        unawaited(controller.cancel(selected.id));
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  Future<void> _createConversationFlow() async {
    final id = await controller.createConversation(startSession: true);
    if (id != null && mounted) {
      setState(() => _narrowPaneIndex = 1);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _composerFocusNode.requestFocus();
      });
    }
  }

  Future<void> _createConversationWithPresetFlow(AgentCliPreset preset) async {
    final id = await controller.createConversation(
      preset: preset,
      startSession: true,
    );
    if (id != null && mounted) {
      controller.setDefaultPreset(preset.id);
      setState(() => _narrowPaneIndex = 1);
    }
  }

  Future<void> _openDirectoryFlow() async {
    if (_homeActionInFlight) return;
    final wasHome = controller.selectedConversation == null;
    _homeActionInFlight = true;
    if (mounted) setState(() {});
    try {
      final id = await controller.openDirectoryFlow();
      if (id == null || !mounted) return;
      if (wasHome) {
        _adoptHomeDraft(id);
        unawaited(controller.ensureSessionOpen(id));
      }
      setState(() => _narrowPaneIndex = 1);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _composerFocusNode.requestFocus();
      });
    } catch (error) {
      _showSnack('打开目录失败：$error');
    } finally {
      _homeActionInFlight = false;
      if (mounted) setState(() {});
    }
  }

  void _adoptHomeDraft(String conversationId) {
    final draft = _homeDraft;
    if (draft.isNotEmpty) {
      controller.setDraft(conversationId, draft, notify: false);
      _homeDraft = '';
    }
  }

  Future<void> _sendFromHome() async {
    if (_homeActionInFlight) return;
    final text = _homeDraft;
    if (text.trim().isEmpty) return;
    _homeActionInFlight = true;
    if (mounted) setState(() {});
    try {
      final id = await controller.openDirectoryFlow();
      if (id == null || !mounted) return;
      _homeDraft = '';
      controller.setDraft(id, text, notify: false);
      setState(() => _narrowPaneIndex = 1);
      final ok = await controller.sendMessage(id, text);
      if (!ok) {
        _showSnack('消息未发出，草稿已保留在会话中');
      } else if (mounted) {
        _composerFocusNode.requestFocus();
      }
    } catch (error) {
      _showSnack('发送失败：$error');
    } finally {
      _homeActionInFlight = false;
      if (mounted) setState(() {});
    }
  }

  Future<void> _addAttachmentsForConversation(
    DesktopConversationRecord? record,
  ) async {
    if (_homeActionInFlight) return;
    if (record != null) {
      await controller.pickAndAddAttachments(record.id);
      return;
    }
    _homeActionInFlight = true;
    if (mounted) setState(() {});
    try {
      final id = await controller.openDirectoryFlow();
      if (id == null || !mounted) return;
      _adoptHomeDraft(id);
      unawaited(controller.ensureSessionOpen(id));
      setState(() => _narrowPaneIndex = 1);
      await controller.pickAndAddAttachments(id);
    } catch (error) {
      _showSnack('添加附件失败：$error');
    } finally {
      _homeActionInFlight = false;
      if (mounted) setState(() {});
    }
  }

  Future<void> _openSettings() async {
    final result = await showDesktopSettingsDialog(
      context,
      initialPreferences: controller.currentPreferences(),
      effectivePresets: controller.effectivePresets,
      customPresets: controller.customPresets,
      presetOverrides: controller.presetOverrides,
      onPickExecutable:
          controller.pickExecutableHandler ??
          () async {
            final file = await FilePicker.pickFile(
              dialogTitle: '选择 Agent 可执行文件',
            );
            return file?.path;
          },
    );
    if (result != null && mounted) {
      await controller.applySettingsResult(result);
      _showSnack('设置已保存');
    }
  }

  Future<void> _openQuickSearch() async {
    final selected = await showDesktopQuickSearchDialog(
      context,
      conversations: controller.conversations,
      projects: controller.projects,
      busyIds: controller.busyConversationIds,
    );
    if (selected != null && mounted) {
      setState(() => _narrowPaneIndex = 1);
      controller.selectConversation(selected);
    }
  }

  Future<void> _openPhoneBridgePage() async {
    if (widget.onOpenPhoneBridge != null) {
      await widget.onOpenPhoneBridge!(context);
      return;
    }
    final record = controller.selectedConversation;
    final cwd = record?.cwd;
    if (cwd == null || cwd.isEmpty) {
      _showSnack('请先打开一个项目目录后再使用手机桥接');
      return;
    }
    final executable =
        record?.executable ??
        controller.presetById(controller.defaultPresetId).executable;
    final args =
        record?.args ?? controller.presetById(controller.defaultPresetId).args;
    await showPhoneBridge(
      context,
      bridge: controller.phoneBridge,
      cwd: cwd,
      executable: executable,
      args: args,
    );
  }

  Future<void> _replyPermission(String conversationId, String optionId) async {
    try {
      await controller.replyPermission(conversationId, optionId);
    } catch (error) {
      _showSnack('审批回复未送达：$error');
      rethrow;
    }
  }

  Future<void> _dispatchFromComposer() async {
    final record = controller.selectedConversation;
    if (record == null) {
      _showSnack('请先选择项目目录再使用并行派发');
      return;
    }
    final snapshot = controller.effectivePresets;
    final agents = <String>[for (final preset in snapshot) preset.name];
    final initialPrompt = controller.draftFor(record.id);
    try {
      final targets = await widget.showDispatchDialogFn(
        context,
        cwd: record.cwd,
        agents: agents,
        initialPrompt: initialPrompt,
      );
      if (!mounted || targets == null || targets.isEmpty) return;
      controller.setDraft(record.id, '', notify: true);
      await controller.dispatchTargets(
        targets,
        agentPresetsSnapshot: snapshot,
        originConversationId: record.id,
      );
    } catch (error) {
      _showSnack('并行派发失败：$error');
    }
  }

  Future<void> _confirmDeleteConversation(String id) async {
    final record = controller.recordById(id);
    if (record == null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('删除本地会话记录？', style: TextStyle(fontSize: 15)),
        content: Text(
          '将删除「${record.title}」的本地元数据、草稿和缓存历史，并断开运行中的 Agent 连接。此操作不可撤销。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFD9534F),
              foregroundColor: Colors.white,
            ),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      await controller.deleteConversation(id);
    }
  }

  Future<void> _confirmRemoveProject(String cwd) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('移除项目分组？', style: TextStyle(fontSize: 15)),
        content: Text('将从侧栏移除项目 $cwd 及其本地会话记录，并断开相关 Agent 连接。磁盘上的文件不会被删除。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFD9534F),
              foregroundColor: Colors.white,
            ),
            child: const Text('移除'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      await controller.removeProject(cwd);
    }
  }

  Future<void> _showRenameConversationDialog(String id) async {
    final record = controller.recordById(id);
    if (record == null) return;
    final textController = TextEditingController(text: record.title);
    final result = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('重命名会话', style: TextStyle(fontSize: 15)),
        content: TextField(
          controller: textController,
          autofocus: true,
          key: const ValueKey('header-rename-field'),
          decoration: const InputDecoration(labelText: '会话名称'),
          onSubmitted: (v) => Navigator.of(dialogContext).pop(v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.of(dialogContext).pop(textController.text),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (result != null && result.trim().isNotEmpty) {
      controller.renameConversation(id, result.trim());
    }
  }

  Future<void> _showCustomModelDialog(String conversationId) async {
    final textController = TextEditingController(
      text: controller.currentModelIdFor(conversationId) ?? '',
    );
    final result = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('切换模型', style: TextStyle(fontSize: 15)),
        content: TextField(
          key: const ValueKey('custom-model-field'),
          controller: textController,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: '模型 ID',
            hintText: '输入 Agent 支持的模型标识',
          ),
          onSubmitted: (v) => Navigator.of(dialogContext).pop(v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.of(dialogContext).pop(textController.text),
            child: const Text('应用'),
          ),
        ],
      ),
    );
    if (result != null && result.trim().isNotEmpty) {
      await controller.setModel(conversationId, result.trim());
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    return Focus(
      focusNode: _workbenchFocusNode,
      autofocus: true,
      onKeyEvent: _handleGlobalKeyEvent,
      child: Scaffold(
        backgroundColor: palette.pageBackground,
        body: LayoutBuilder(
          builder: (context, constraints) {
            if (!_isWorkspaceViewport()) {
              return _buildNarrowWorkspace(context);
            }
            return buildTabletWorkspace(
              conversations: (leftHidden) => _buildSidebar(),
              chat: _buildTabletChatPane,
              workspace: _buildTabletWorkspacePane,
              desktopChrome: true,
            );
          },
        ),
      ),
    );
  }

  Widget _buildSidebar() {
    return DesktopSidebar(
      key: const ValueKey('desktop-sidebar'),
      projects: controller.projects,
      conversations: controller.conversations,
      presets: controller.effectivePresets,
      selectedConversationId: controller.selectedConversationId,
      busyIds: controller.busyConversationIds,
      attentionIds: controller.attentionIds,
      errorIds: controller.errorConversationIds,
      permissionIds: controller.permissionConversationIds,
      activeSessionIds: controller.activeRuntimeSessionIds,
      themeMode: controller.themeMode,
      runningCount: controller.runningAgentCount,
      phoneBridgeRunning: controller.phoneBridge.running,
      callbacks: _buildSidebarCallbacks(),
    );
  }

  DesktopSidebarCallbacks _buildSidebarCallbacks() {
    return DesktopSidebarCallbacks(
      onNewConversation: () => unawaited(_createConversationFlow()),
      onNewConversationWithPreset: (preset) =>
          unawaited(_createConversationWithPresetFlow(preset)),
      onNewConversationInProject: (cwd) => unawaited(
        controller.createConversation(cwd: cwd, startSession: true).then((_) {
          if (mounted) setState(() => _narrowPaneIndex = 1);
        }),
      ),
      onOpenDirectory: () => unawaited(_openDirectoryFlow()),
      onOpenSearch: () => unawaited(_openQuickSearch()),
      onSelectConversation: (id) {
        if (_narrowPaneIndex == 0 && !_isWorkspaceViewport()) {
          setState(() => _narrowPaneIndex = 1);
        }
        controller.selectConversation(id);
      },
      onRenameConversation: controller.renameConversation,
      onTogglePin: controller.togglePinConversation,
      onSetArchived: controller.setConversationArchived,
      onDeleteConversation: (id) => unawaited(_confirmDeleteConversation(id)),
      onCloseSession: (id) => unawaited(controller.closeSession(id)),
      onToggleProjectCollapsed: controller.toggleProjectCollapsed,
      onRenameProject: controller.renameProject,
      onOpenProjectInFinder: (cwd) async {
        try {
          await Process.run('open', <String>[cwd]);
        } catch (error) {
          _showSnack('无法打开 Finder：$error');
        }
      },
      onCopyProjectPath: (cwd) async {
        await Clipboard.setData(ClipboardData(text: cwd));
        _showSnack('目录路径已复制');
      },
      onRemoveProject: (cwd) => unawaited(_confirmRemoveProject(cwd)),
      onToggleSidebar: _toggleLeftPaneUser,
      onOpenSettings: () => unawaited(_openSettings()),
      onThemeModeChanged: controller.setThemeMode,
    );
  }

  Widget _buildTabletChatPane(
    BuildContext context,
    BoxConstraints constraints,
    bool leftHidden,
    bool rightHidden,
  ) {
    final record = controller.selectedConversation;
    return ColoredBox(
      color: context.omniPalette.pageBackground,
      child: OmniHeaderBody(
        header: _buildChatHeader(
          record: record,
          leftHidden: leftHidden,
          rightHidden: rightHidden,
          padHeader: true,
        ),
        body: OmniContentWidth(
          maxWidth: 840,
          child: _buildChatColumnBody(
            record: record,
            session: record == null
                ? null
                : controller.runtime.lookup(record.id),
          ),
        ),
      ),
    );
  }

  Widget _buildChatHeader({
    required DesktopConversationRecord? record,
    required bool leftHidden,
    required bool rightHidden,
    required bool padHeader,
  }) {
    final activePresetId = record?.presetId ?? controller.defaultPresetId;
    final agentLabel = record == null
        ? controller.presetById(activePresetId).name
        : presetLabelFor(record);
    return DesktopChatHeader(
      title: record?.title,
      activeAcpAgentId: activePresetId,
      agentLabel: agentLabel,
      workspaceName: record == null ? null : _workspaceDisplayName(record.cwd),
      workspacePath: record?.cwd,
      showMenuButton: !padHeader,
      showSidebarExpandButton: padHeader && leftHidden,
      showTrafficLightInset: !padHeader || leftHidden,
      workspacePaneVisible: record != null && padHeader && !rightHidden,
      onMenuTap: _toggleLeftPaneUser,
      onConversationPaneTap: padHeader ? _toggleLeftPaneUser : null,
      onWorkspacePaneTap: record == null ? null : _toggleRightPaneUser,
      onNewConversation: () => unawaited(_createConversationFlow()),
      actions: [
        if (record != null) ...[
          ChatAppBarAction(
            label: '重命名会话',
            icon: LucideIcons.pencil,
            onSelected: (_) => _showRenameConversationDialog(record.id),
          ),
          ChatAppBarAction(
            label: '并行派发',
            icon: LucideIcons.send,
            onSelected: (_) => _dispatchFromComposer(),
          ),
        ],
        ChatAppBarAction(
          label: '打开目录',
          icon: LucideIcons.folderOpen,
          onSelected: (_) => _openDirectoryFlow(),
        ),
        ChatAppBarAction(
          label: '新建会话',
          icon: LucideIcons.squarePen,
          onSelected: (_) => _createConversationFlow(),
        ),
        ChatAppBarAction(
          label: '手机桥接配对',
          icon: LucideIcons.smartphone,
          onSelected: (_) => _openPhoneBridgePage(),
        ),
        ChatAppBarAction(
          label: '工作台设置',
          icon: LucideIcons.settings,
          onSelected: (_) => _openSettings(),
        ),
      ],
    );
  }

  Widget _buildTabletWorkspacePane() {
    final record = controller.selectedConversation;
    if (record == null ||
        !controller.workspacePanelOpen ||
        currentPadLayout().rightWidth <= 0) {
      return const SizedBox.shrink();
    }
    return WorkspacePanel(
      key: ValueKey('workspace-panel-${record.cwd}'),
      cwd: record.cwd,
      embedded: true,
      onAttach: (path) {
        controller.addAttachmentPath(record.id, path);
        _showSnack('已添加文件引用：${desktopFileName(path)}');
      },
      onClose: _closeWorkspacePane,
    );
  }

  Widget _buildNarrowWorkspace(BuildContext context) {
    final record = controller.selectedConversation;
    final session = record == null
        ? null
        : controller.runtime.lookup(record.id);
    final pageIndex = (_narrowPaneIndex == 2 && record == null)
        ? 1
        : _narrowPaneIndex;
    return IndexedStack(
      index: pageIndex,
      children: [
        _buildSidebar(),
        ColoredBox(
          color: context.omniPalette.pageBackground,
          child: OmniHeaderBody(
            header: _buildChatHeader(
              record: record,
              leftHidden: true,
              rightHidden: true,
              padHeader: false,
            ),
            body: _buildChatColumnBody(record: record, session: session),
          ),
        ),
        if (record != null)
          Column(
            children: [
              ListenableBuilder(
                listenable: DesktopWindowChrome.instance,
                builder: (context, _) {
                  final leftPad =
                      DesktopWindowChrome.instance.hasIntegratedTrafficLights
                      ? kDesktopTrafficLightInset
                      : 8.0;
                  return DesktopWindowDragArea(
                    child: SizedBox(
                      height: kDesktopTopBarHeight,
                      child: Padding(
                        padding: EdgeInsets.only(left: leftPad, right: 8),
                        child: Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: DesktopToolbarIconButton(
                            icon: LucideIcons.arrowLeft,
                            tooltip: '返回对话',
                            size: 30,
                            iconSize: 16,
                            onPressed: () =>
                                setState(() => _narrowPaneIndex = 1),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
              Expanded(
                child: WorkspacePanel(
                  key: ValueKey('workspace-panel-${record.cwd}'),
                  cwd: record.cwd,
                  embedded: true,
                  onAttach: (path) {
                    controller.addAttachmentPath(record.id, path);
                    _showSnack('已添加文件引用：${desktopFileName(path)}');
                  },
                  onClose: _closeWorkspacePane,
                ),
              ),
            ],
          )
        else
          const SizedBox.shrink(),
      ],
    );
  }

  Widget _buildChatColumnBody({
    required DesktopConversationRecord? record,
    required DesktopSession? session,
  }) {
    final palette = context.omniPalette;
    final messages = record == null
        ? const <ChatMessageModel>[]
        : controller.messagesFor(record.id);
    final usingCached =
        record != null && controller.isUsingCachedHistory(record.id);
    final busy = session?.busy ?? false;
    final approval = record == null ? null : controller.approvalFor(record.id);
    final homeGreeting = HomeGreetingSettingsService.notifier.value;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (record?.archived == true)
          _InfoBanner(
            color: palette.textSecondary,
            icon: LucideIcons.archive,
            text: '此会话已归档，历史记录仍可查看。',
            actions: [
              TextButton(
                onPressed: () =>
                    controller.setConversationArchived(record!.id, false),
                child: const Text('取消归档', style: TextStyle(fontSize: 12)),
              ),
            ],
          ),
        if (_dispatchBannerVisible)
          _InfoBanner(
            color: const Color(0xFFD99A2B),
            icon: LucideIcons.triangleAlert,
            text: '部分并行会话派发失败，提示词已保存在对应会话的草稿中。',
            actions: [
              TextButton(
                key: const ValueKey('view-failed-dispatch-button'),
                onPressed: () {
                  final failedIds = controller.dispatchFailedConversationIds;
                  if (failedIds.isEmpty) return;
                  final first = failedIds.first;
                  controller.clearDispatchFailures();
                  controller.selectConversation(first);
                  _composerKey.currentState?.requestComposerFocus();
                },
                child: const Text('查看草稿', style: TextStyle(fontSize: 12)),
              ),
              IconButton(
                tooltip: '关闭提示',
                visualDensity: VisualDensity.compact,
                iconSize: 18,
                onPressed: controller.clearDispatchFailures,
                icon: const Icon(LucideIcons.x, size: 16),
              ),
            ],
          ),
        if (record != null && _errorMessageFor(record, session) != null)
          _ErrorBanner(
            message: _errorMessageFor(record, session)!,
            onRetry: () =>
                unawaited(controller.ensureSessionOpen(record.id, force: true)),
            onFreshStart: () => unawaited(_createFreshConversationFrom(record)),
          ),
        if (usingCached)
          Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 2),
            child: Center(
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: palette.surfaceSecondary,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  '本地缓存历史 · 正在连接或恢复会话',
                  style: TextStyle(fontSize: 11, color: palette.textTertiary),
                ),
              ),
            ),
          ),
        Expanded(
          child: ChatMessageList(
            key: ValueKey('message-list-${record?.id ?? 'home'}'),
            messages: messages,
            scrollController: _messageScrollController,
            onBeforeTaskExecute: () async {},
            onCancelTask: record == null
                ? null
                : (_) => unawaited(controller.cancel(record.id)),
            onLatestUserMessageEditTap: record == null
                ? null
                : (message) => _fillComposer(message.text ?? '', focus: true),
            useAcpPresentation: true,
            activeAgentTurnIds: _resolveActiveTurnIds(session),
            activeAcpAgentId: record?.presetId ?? controller.defaultPresetId,
            showEmptyGreeting: homeGreeting.greetingEnabled,
            emptyGreetingQuickPrompts: homeGreeting.quickPrompts,
            emptyGreetingPinnedQuickPromptIds:
                homeGreeting.pinnedQuickPromptIds,
            onQuickPromptSelected: (prompt) =>
                unawaited(_applyQuickPrompt(prompt)),
            emptyGreetingAgentName: record == null
                ? controller.presetById(controller.defaultPresetId).name
                : presetLabelFor(record),
            emptyGreetingAgentWorkspaceName: record == null
                ? null
                : _workspaceDisplayName(record.cwd),
            onEmptyGreetingAgentWorkspaceTap: record == null
                ? null
                : () => unawaited(_openDirectoryFlow()),
          ),
        ),
        if (approval != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 6),
            child: DesktopApprovalCard(
              key: ValueKey(
                'sticky-permission-${record!.id}-${approval.requestId}-${approval.options.length}',
              ),
              request: approval,
              onReply: (optionId) => _replyPermission(record.id, optionId),
            ),
          ),
        DesktopComposer(
          key: _composerKey,
          conversationId: record?.id ?? _homeDraftKey,
          initialDraft: record == null
              ? _homeDraft
              : controller.draftFor(record.id),
          onDraftChanged: (value) {
            if (record != null) {
              controller.setDraft(record.id, value, notify: false);
            } else {
              _homeDraft = value;
            }
          },
          attachments: record == null
              ? const <DesktopAttachment>[]
              : controller.attachmentsFor(record.id),
          onAddAttachments: () =>
              unawaited(_addAttachmentsForConversation(record)),
          onRemoveAttachment: (path) {
            if (record != null) {
              controller.removeAttachment(record.id, path);
            }
          },
          busy: busy,
          sending:
              _homeActionInFlight ||
              (record != null && controller.isSending(record.id)),
          onSend: record == null
              ? () => unawaited(_sendFromHome())
              : () => unawaited(_sendFromComposer(record.id)),
          onCancel: () {
            if (record != null) unawaited(controller.cancel(record.id));
          },
          sendWithEnter: controller.sendWithEnter,
          presets: controller.effectivePresets,
          presetId: record?.presetId ?? controller.defaultPresetId,
          onPresetChanged: (preset) {
            if (record != null) {
              controller.updateConversationPreset(record.id, preset);
              controller.setDefaultPreset(preset.id);
              _showSnack('已切换为 ${preset.name}，将在下次连接该会话时生效');
            } else {
              controller.setDefaultPreset(preset.id);
            }
          },
          modelOptions: record == null
              ? const <DesktopChoiceOption>[]
              : controller.modelOptionsFor(record.id),
          selectedModelId: record == null
              ? null
              : controller.currentModelIdFor(record.id),
          onModelChanged: record == null
              ? null
              : (modelId) => unawaited(controller.setModel(record.id, modelId)),
          onCustomModel: record == null
              ? null
              : () => unawaited(_showCustomModelDialog(record.id)),
          modeOptions: record == null
              ? const <DesktopChoiceOption>[]
              : controller.modeOptionsFor(record.id),
          selectedModeId: record == null
              ? null
              : controller.currentModeIdFor(record.id),
          onModeChanged: record == null
              ? null
              : (modeId) => unawaited(controller.setMode(record.id, modeId)),
          onOpenWorkspace: _toggleRightPaneUser,
          workspaceOpen:
              record != null &&
              (_isWorkspaceViewport()
                  ? currentPadLayout().rightWidth > 0
                  : _narrowPaneIndex == 2),
          showWorkspaceButton: record != null,
          onPickDirectory: record == null
              ? () => unawaited(_openDirectoryFlow())
              : null,
          pickDirectoryEnabled: !_homeActionInFlight,
          onDispatch: record == null
              ? null
              : () => unawaited(_dispatchFromComposer()),
          externalFocusNode: _composerFocusNode,
          cwd: record?.cwd ?? '',
        ),
      ],
    );
  }

  Future<void> _applyQuickPrompt(HomeQuickPrompt prompt) async {
    final text = prompt.resolvePrompt(context).trim();
    if (text.isEmpty || !mounted) return;
    var record = controller.selectedConversation;
    if (record == null) {
      if (_homeActionInFlight) return;
      _homeActionInFlight = true;
      String? id;
      try {
        id = await controller.openDirectoryFlow();
      } finally {
        _homeActionInFlight = false;
      }
      if (!mounted || id == null) return;
      _homeDraft = '';
      record = controller.recordById(id);
    }
    final target = record;
    if (target == null) return;
    controller.setDraft(target.id, text, notify: true);
    _fillComposer(text, focus: true);
  }

  void _fillComposer(String text, {required bool focus}) {
    _composerKey.currentState?.setDraftText(text);
    if (text.isNotEmpty || focus) {
      _composerKey.currentState?.requestComposerFocus();
    }
  }

  Set<String> _resolveActiveTurnIds(DesktopSession? session) {
    if (session == null) return const <String>{};
    try {
      return ChatConversationRuntimeCoordinator.instance
              .runtimeFor(
                conversationId: session.hostConversationId,
                mode: kChatRuntimeModeAgent,
              )
              ?.activeAgentTurnIds ??
          const <String>{};
    } catch (_) {
      return const <String>{};
    }
  }

  String _workspaceDisplayName(String cwd) {
    for (final project in controller.projects) {
      if (project.cwd == cwd && project.name.trim().isNotEmpty) {
        return project.name.trim();
      }
    }
    return desktopProjectDisplayName(cwd);
  }

  String presetLabelFor(DesktopConversationRecord record) {
    return controller.effectivePresets
            .where((p) => p.id == record.presetId)
            .map((p) => p.name)
            .firstOrNull ??
        record.presetId;
  }

  bool get _dispatchBannerVisible =>
      controller.dispatchFailedConversationIds.isNotEmpty;

  String? _errorMessageFor(
    DesktopConversationRecord record,
    DesktopSession? session,
  ) {
    final sessionError = session?.error?.trim() ?? '';
    if (sessionError.isNotEmpty) return sessionError;
    final openError = controller.openErrors[record.id]?.trim() ?? '';
    return openError.isEmpty ? null : openError;
  }

  Future<void> _createFreshConversationFrom(
    DesktopConversationRecord source,
  ) async {
    final preset = controller.presetById(source.presetId);
    await controller.createConversation(
      cwd: source.cwd,
      preset: preset,
      startSession: true,
    );
  }

  Future<void> _sendFromComposer(String conversationId) async {
    final text = controller.draftFor(conversationId);
    final attachments = controller.attachmentsFor(conversationId);
    if (text.trim().isEmpty && attachments.isEmpty) return;
    final ok = await controller.sendMessage(
      conversationId,
      text,
      attachments: attachments,
    );
    if (!ok) {
      _showSnack('消息未发出，草稿已恢复');
    } else if (mounted) {
      _composerFocusNode.requestFocus();
    }
  }
}

class _InfoBanner extends StatelessWidget {
  final Color color;
  final IconData icon;
  final String text;
  final List<Widget> actions;

  const _InfoBanner({
    required this.color,
    required this.icon,
    required this.text,
    required this.actions,
  });

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    return Container(
      margin: const EdgeInsets.fromLTRB(20, 8, 20, 0),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: context.isDarkTheme ? 0.12 : 0.07),
        borderRadius: BorderRadius.circular(9),
        border: Border.all(color: color.withValues(alpha: 0.25)),
      ),
      child: Row(
        children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: palette.textPrimary),
            ),
          ),
          ...actions,
        ],
      ),
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  final String message;
  final VoidCallback onRetry;
  final VoidCallback? onFreshStart;

  const _ErrorBanner({
    required this.message,
    required this.onRetry,
    this.onFreshStart,
  });

  @override
  Widget build(BuildContext context) {
    return _InfoBanner(
      color: const Color(0xFFD9534F),
      icon: LucideIcons.circleAlert,
      text: message,
      actions: [
        if (onFreshStart != null)
          TextButton(
            key: const ValueKey('fresh-open-button'),
            onPressed: onFreshStart,
            child: const Text('新开会话上下文', style: TextStyle(fontSize: 12)),
          ),
        TextButton(
          key: const ValueKey('retry-open-button'),
          onPressed: onRetry,
          child: const Text('重试连接', style: TextStyle(fontSize: 12)),
        ),
      ],
    );
  }
}
