import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:ui/desktop/desktop_controller.dart';
import 'package:ui/desktop/conversations/thread_context.dart';
import 'package:ui/desktop/conversations/thread_controls.dart';
import 'package:ui/desktop/providers/provider_page.dart';
import 'package:ui/desktop/shell/desktop_settings_page.dart';
import 'package:ui/desktop/schedule/schedule_page.dart';
import 'package:ui/desktop/schedule/desktop_schedule.dart';
import 'package:ui/desktop/shell/workbench_sheet.dart';
import 'package:ui/desktop/shell/desktop_message_actions.dart';
import 'package:ui/desktop/shell/question_sheet.dart';
import 'package:ui/desktop/workspace/interactive_terminal.dart';
import 'package:ui/features/home/pages/chat/widgets/acp_config_button.dart';
import 'package:ui/widgets/settings_ui.dart';
import 'package:ui/desktop/desktop_models.dart';
import 'package:ui/desktop/desktop_window_chrome.dart';
import 'package:ui/desktop/bridge/phone_bridge.dart';
import 'package:ui/desktop/dispatch/dispatch_dialog.dart';
import 'package:ui/desktop/shell/desktop_chat_header.dart';
import 'package:ui/desktop/shell/desktop_composer.dart';
import 'package:ui/desktop/shell/desktop_dialogs.dart';
import 'package:ui/desktop/shell/desktop_message_item.dart';
import 'package:ui/desktop/shell/desktop_sidebar.dart';
import 'package:ui/desktop/shell/desktop_file_drop.dart';
import 'package:ui/desktop/runtime/desktop_runtime.dart';
import 'package:ui/desktop/workspace/workspace_panel.dart';
import 'package:ui/desktop/workspace/workspace_review_view.dart';
import 'package:ui/desktop/workspace/workspace_git.dart'
    show WorkspaceTurnReviews;
import 'package:ui/widgets/navigation/page_route.dart';
import 'package:ui/features/home/pages/chat/chat_page_models.dart';
import 'package:ui/features/home/pages/chat/services/chat_conversation_runtime_coordinator.dart';
import 'package:ui/features/home/pages/chat/widgets/chat_tablet_layout.dart';
import 'package:ui/features/home/pages/chat/widgets/chat_widgets.dart';
import 'package:ui/models/chat_message_model.dart';
import 'package:ui/services/home_greeting_settings_service.dart';
import 'package:ui/theme/theme_context.dart';
import 'package:ui/widgets/omni_adaptive_layout.dart';
import 'package:ui/widgets/omni_header_body.dart';

part 'workbench_actions.dart';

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
  final _sideKey = GlobalKey<DesktopComposerState>();
  final _sideScroll = ScrollController();
  final _sideFocus = FocusNode();
  final _terminals = DesktopTerminalPool();
  final _workspaceTab = ValueNotifier<int>(0);

  void _showPaneIndex(int index) {
    if (mounted && !_isWorkspaceViewport()) {
      setState(() => _narrowPaneIndex = index);
    }
  }

  final FocusNode _workbenchFocusNode = FocusNode();
  final GlobalKey<DesktopComposerState> _composerKey =
      GlobalKey<DesktopComposerState>();

  late bool _lastSyncedSidebarCollapsed;
  late bool _lastSyncedWorkspaceOpen;
  static const String _homeDraftKey = 'desktop-home-local-draft';
  String _homeDraft = '';
  bool _homeActionInFlight = false;
  int _narrowPaneIndex = 1;
  bool _schedulesOpen = false;
  bool _schedulesVisited = false;
  final _scheduleKey = GlobalKey<DesktopSchedulePageState>();

  void _showChatPane() {
    if (!mounted) return;
    if (_scheduleKey.currentState?.hasProposal == true) {
      _scheduleKey.currentState!.finish(false);
      return;
    }
    setState(() {
      _schedulesOpen = false;
      _narrowPaneIndex = 1;
    });
    _syncPanesFromController();
  }

  void _showSchedulePane() {
    if (!mounted) return;
    if (_schedulesOpen) {
      _scheduleKey.currentState?.back();
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _schedulesVisited = true;
      _schedulesOpen = true;
      _narrowPaneIndex = 1;
    });
    _syncPanesFromController();
    _workbenchFocusNode.requestFocus();
  }

  Future<bool> _proposeSchedule(
    String id,
    String prompt, {
    String? title,
    DesktopTiming? timing,
  }) async {
    if (!mounted || _scheduleKey.currentState?.editing == true) return false;
    if (!_schedulesOpen) _showSchedulePane();
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted || !_schedulesOpen) return false;
    return await _scheduleKey.currentState?.propose(
          id,
          prompt,
          title: title,
          timing: timing,
        ) ??
        false;
  }

  Widget _mainDestination(Widget chat, {required bool leftHidden}) {
    return IndexedStack(
      index: _schedulesOpen ? 1 : 0,
      sizing: StackFit.expand,
      children: [
        ExcludeFocus(
          excluding: _schedulesOpen,
          child: TickerMode(enabled: !_schedulesOpen, child: chat),
        ),
        if (_schedulesVisited)
          ExcludeFocus(
            excluding: !_schedulesOpen,
            child: TickerMode(
              enabled: _schedulesOpen,
              child: DesktopSchedulePage(
                key: _scheduleKey,
                controller: controller,
                onBack: _showChatPane,
                onShowSidebar: leftHidden ? _toggleLeftPaneUser : null,
                onOpenConversation: _selectMain,
              ),
            ),
          ),
      ],
    );
  }

  DesktopWorkbenchController get controller => widget.controller;

  @override
  void initState() {
    super.initState();
    _lastSyncedSidebarCollapsed = controller.sidebarCollapsed;
    _lastSyncedWorkspaceOpen =
        controller.workspacePanelOpen &&
        controller.selectedConversation != null;
    try {
      loadHdPadPanePreferences(defaultRightWidth: 360);
    } catch (_) {}
    controller.onNotice = _showSnack;
    controller.confirmAgentAction = (parent, title, details) async {
      if (!mounted) return false;
      final name = controller.recordById(parent)?.title ?? '会话';
      return confirmWorkbenchAction(
        context,
        title: title,
        message: '来自「$name」\n\n$details',
        action: '批准',
      );
    };
    controller.proposeSchedule = (id, prompt, timing, title) async {
      if (!mounted) return false;
      return _proposeSchedule(id, prompt, title: title, timing: timing);
    };
    controller.addListener(_handleControllerChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _syncPanesFromController(initial: true);
    });
  }

  bool? _wideLayout;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final width =
        MediaQuery.sizeOf(context).width -
        MediaQuery.viewPaddingOf(context).horizontal;
    final wide = width >= HdPadPaneLayoutResolver.threePaneMinWidth;
    if (_wideLayout != null && wide != _wideLayout) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        // Keep a side conversation reachable. Files can be reopened from the
        // header when a resize leaves room for only two panes.
        if (!wide &&
            !_schedulesOpen &&
            !controller.sidebarCollapsed &&
            controller.workspacePanelOpen &&
            controller.sideConversation == null) {
          controller.setWorkspacePanelOpen(false);
        }
        _syncPanesFromController(initial: true);
      });
    }
    _wideLayout = wide;
  }

  @override
  void dispose() {
    if (controller.onNotice == _showSnack) {
      controller.onNotice = null;
    }
    controller.confirmAgentAction = null;
    controller.proposeSchedule = null;
    controller.removeListener(_handleControllerChanged);
    _messageScrollController.dispose();
    _sideFocus.dispose();
    _sideScroll.dispose();
    _terminals.dispose();
    _workspaceTab.dispose();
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

    final wantWorkspaceOpen =
        !_schedulesOpen &&
        controller.workspacePanelOpen &&
        controller.selectedConversation != null;
    final workspaceChanged = wantWorkspaceOpen != _lastSyncedWorkspaceOpen;
    if (initial ||
        workspaceChanged ||
        controller.sidebarCollapsed != _lastSyncedSidebarCollapsed) {
      _lastSyncedSidebarCollapsed = controller.sidebarCollapsed;
      _lastSyncedWorkspaceOpen = wantWorkspaceOpen;
      final collapseLeft =
          controller.sidebarCollapsed ||
          (wantWorkspaceOpen &&
              paneWidth < HdPadPaneLayoutResolver.threePaneMinWidth);
      if (collapseLeft !=
          (currentPadLayout(availableWidth: paneWidth).leftWidth == 0)) {
        toggleHdPadLeftPaneCollapsed();
      }
      if (wantWorkspaceOpen !=
          (currentPadLayout(availableWidth: paneWidth).rightWidth > 0)) {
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
    if (!_schedulesOpen && controller.workspacePanelOpen != rightOpen) {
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
        case LogicalKeyboardKey.keyL:
          if (keyboard.isShiftPressed &&
              controller.selectedConversationId != null) {
            unawaited(_newRelated(controller.selectedConversationId!));
            return KeyEventResult.handled;
          }
          break;
        case LogicalKeyboardKey.backquote:
          _presentWorkspace(2);
          return KeyEventResult.handled;
        case LogicalKeyboardKey.keyG:
          if (keyboard.isShiftPressed) {
            _presentWorkspace(1);
            return KeyEventResult.handled;
          }
          break;
        case LogicalKeyboardKey.keyN:
          unawaited(
            keyboard.isShiftPressed ? _scratch() : _createConversationFlow(),
          );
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
      if (_schedulesOpen) {
        _scheduleKey.currentState?.back();
        return KeyEventResult.handled;
      }
      final selected = _sideFocus.hasFocus
          ? controller.sideConversation
          : controller.selectedConversation;
      final session = selected == null
          ? null
          : controller.runtime.lookup(selected.id);
      if (selected != null &&
          (session?.busy == true || controller.isSending(selected.id))) {
        unawaited(controller.cancel(selected.id));
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  Future<void> _createConversationFlow() async {
    final id = await controller.createConversation(startSession: true);
    if (id != null && mounted) {
      _showChatPane();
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
      _showChatPane();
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
      _showChatPane();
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
      _showChatPane();
      _homeActionInFlight = false;
      final ok = await controller.submitComposer(id, text);
      if (!ok) {
        _showSnack('消息未发出，草稿已保留在会话中');
      } else if (mounted &&
          controller.selectedConversationId == id &&
          !_sideFocus.hasFocus) {
        _composerFocusNode.requestFocus();
      }
    } catch (error) {
      _showSnack('发送失败：$error');
    } finally {
      _homeActionInFlight = false;
      if (mounted) setState(() {});
    }
  }

  Future<void> _receiveFiles(
    String? conversationId,
    List<String> paths, {
    bool side = false,
  }) async {
    if (paths.isEmpty || _homeActionInFlight) return;
    final home = conversationId == null;
    if (home) setState(() => _homeActionInFlight = true);
    try {
      final attachments = <DesktopAttachment>[];
      String? project;
      for (final path in paths.toSet()) {
        final stat = await FileStat.stat(path);
        if (stat.type == FileSystemEntityType.directory) {
          if (home && project == null) {
            project = path;
          } else {
            attachments.add(
              DesktopAttachment(
                name: desktopFileName(path),
                path: path,
                kind: DesktopAttachmentKind.directory,
              ),
            );
          }
        } else if (stat.type == FileSystemEntityType.file) {
          attachments.add(DesktopAttachment.fromPath(path, size: stat.size));
        }
      }
      if (!mounted || ModalRoute.isCurrentOf(context) == false) return;
      if (attachments.isEmpty && project == null) {
        _showSnack('未找到可用的本地文件');
        return;
      }
      var id = conversationId;
      if (id == null) {
        if (controller.selectedConversation != null) return;
        id = project == null
            ? await controller.startScratch(draft: _homeDraft)
            : await controller.createConversation(
                cwd: project,
                initialDraft: _homeDraft,
              );
        if (!mounted || id == null) return;
        _homeDraft = '';
      }
      if (controller.recordById(id)?.archived != false) return;
      controller.addAttachmentList(id, attachments);
      if (!side &&
          (controller.selectedConversationId != id || _schedulesOpen)) {
        _showChatPane();
        controller.selectConversation(id, ensureOpen: false);
      }
      _focusThread(id);
    } catch (error) {
      if (mounted) _showSnack('无法添加文件，${workbenchError(error)}');
    } finally {
      if (mounted && home) setState(() => _homeActionInFlight = false);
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
      _showChatPane();
      await controller.pickAndAddAttachments(id);
    } catch (error) {
      _showSnack('添加附件失败：$error');
    } finally {
      _homeActionInFlight = false;
      if (mounted) setState(() {});
    }
  }

  Future<void> _openSettings() async {
    await openDesktopSettings(context, controller: controller);
  }

  Future<void> _openQuickSearch() async {
    final selected = await showDesktopQuickSearchDialog(
      context,
      conversations: controller.conversations,
      projects: controller.projects,
      busyIds: controller.busyConversationIds,
      transcript: controller.findTranscript,
    );
    if (selected != null && mounted) {
      _showChatPane();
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
    final executable = record!.executable;
    final args = record.args;
    final profile = controller.providerFor(record.presetId);
    if (controller.launcherMissing(record)) {
      _showSnack('请先选择可用的模型提供商');
      return;
    }
    final workbench = controller;
    await showPhoneBridge(
      context,
      providerId: record.presetId,
      spawnAgent: profile == null
          ? (exe, arguments, folder) => startDesktopAgent(
              exe,
              arguments,
              folder,
              environment: workbench.registryFlagsFor(record),
            )
          : (_, _, cwd) {
              if (workbench.providerFor(profile.id)?.revision !=
                  profile.revision) {
                throw StateError('模型配置已更改，请重新配对');
              }
              return workbench.providerService.startBridgeAgent(
                profile,
                record.modelId,
                cwd,
              );
            },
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
      _terminals.closeProject(cwd);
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
      queuedIds: controller.queuedConversationIds,
      attentionIds: controller.attentionIds,
      errorIds: controller.errorConversationIds,
      permissionIds: controller.permissionConversationIds,
      activeSessionIds: controller.activeRuntimeSessionIds,
      themeMode: controller.themeMode,
      runningCount: controller.runningAgentCount,
      phoneBridgeRunning: controller.phoneBridge.running,
      showingSchedules: _schedulesOpen,
      scheduleCount: controller.schedules
          .where((job) => job.enabled || job.pending)
          .length,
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
          if (mounted) _showChatPane();
        }),
      ),
      onOpenDirectory: () => unawaited(_openDirectoryFlow()),
      onOpenSearch: () => unawaited(_openQuickSearch()),
      onDropFiles: (id, paths) => unawaited(_receiveFiles(id, paths)),
      onSelectConversation: (id) {
        _showChatPane();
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
      onSchedules: _showSchedulePane,
      onPhoneBridge: () => unawaited(_openPhoneBridgePage()),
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
    return _mainDestination(
      ColoredBox(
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
      ),
      leftHidden: leftHidden,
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
      onWorkspacePaneTap: record == null ? null : _toggleFiles,
      onProviders: () => unawaited(_openProviders(record?.id)),
      onSideChat: record == null
          ? null
          : () => unawaited(_newRelated(record.id)),
      onSchedules: leftHidden ? _showSchedulePane : null,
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
            icon: LucideIcons.layers2,
            onSelected: (_) => _dispatchFromComposer(),
          ),
          ChatAppBarAction(
            label: '会话与工具…',
            icon: LucideIcons.panelsTopLeft,
            onSelected: (_) => _showThreadTools(record),
          ),
        ] else ...[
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
            label: '新建独立会话',
            icon: LucideIcons.folderPlus,
            onSelected: (_) => _scratch(),
          ),
        ],
        ChatAppBarAction(
          label: '模型提供商',
          icon: LucideIcons.boxes,
          onSelected: (_) => _openProviders(record?.id),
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
    return _workspaceContent(record);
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
        _mainDestination(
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
          leftHidden: true,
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
              Expanded(child: _workspaceContent(record)),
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
    bool side = false,
  }) {
    final palette = context.omniPalette;
    final messages = record == null
        ? const <ChatMessageModel>[]
        : controller.messagesFor(record.id);
    final usingCached =
        record != null && controller.isUsingCachedHistory(record.id);
    final busy = session?.busy ?? false;
    final connecting = record != null && controller.isConnecting(record.id);
    final compacting = record != null && controller.isCompacting(record.id);
    final queued = record != null && controller.queuedFor(record.id).isNotEmpty;
    final sharedModel =
        record != null &&
        session != null &&
        session.isReady &&
        session.configOptions.isNotEmpty;
    final modeInConfig =
        session?.configOptions.any(
          (item) => (item['category'] ?? item['id']) == 'mode',
        ) ==
        true;
    final decision = session?.permission;
    final approval = record == null ? null : controller.approvalFor(record.id);
    final homeGreeting = HomeGreetingSettingsService.notifier.value;

    return DesktopFileDropTarget(
      onDrop: record?.archived == true
          ? null
          : (paths) => unawaited(_receiveFiles(record?.id, paths, side: side)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!side) const NodeTransferProgress(),
          if (!side && record != null)
            RelatedThreadBar(
              controller: controller,
              record: record,
              reveal: _revealSide,
              select: _selectMain,
            ),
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
          if (!side && _dispatchBannerVisible)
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
              onProvider: () => _openProviders(record.id),
              onRetry: controller.launcherMissing(record)
                  ? null
                  : () => unawaited(
                      controller.ensureSessionOpen(record.id, force: true),
                    ),
              onFreshStart: controller.launcherMissing(record)
                  ? null
                  : () => unawaited(_recoverConversation(record)),
              carryHistory: controller.messagesFor(record.id).isNotEmpty,
            ),
          if (usingCached && connecting)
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
              scrollController: side ? _sideScroll : _messageScrollController,
              onBeforeTaskExecute: () async {},
              onCancelTask: record == null
                  ? null
                  : (_) => unawaited(controller.cancel(record.id)),
              onLatestUserMessageEditTap: record == null
                  ? null
                  : (message) => _recallMessage(record.id, message),
              messageDecorator: record == null
                  ? null
                  : (message, row) => DesktopMessageActions(
                      message: message,
                      onQuote: (selected) => _quote(record.id, selected),
                      onReview: message == null
                          ? null
                          : () => _reviewTurn(record, message),
                      onRecall: () {
                        if (message != null) _recallMessage(record.id, message);
                      },
                      onSide: (selected) => _newRelated(
                        record.id,
                        throughMessageId: message?.id,
                        prompt: selected == null ? null : _quotedText(selected),
                      ),
                      onFork: () {
                        if (message != null) {
                          unawaited(_forkAt(record.id, message));
                        }
                      },
                      child: row,
                    ),
              onUserMessageLongPressStart: record == null
                  ? null
                  : (message, details) =>
                        unawaited(_messageActions(record.id, message)),
              useAcpPresentation: true,
              activeAgentTurnIds: _resolveActiveTurnIds(session),
              activeAcpAgentId: record?.presetId ?? controller.defaultPresetId,
              showEmptyGreeting: homeGreeting.greetingEnabled,
              emptyGreetingQuickPrompts: homeGreeting.quickPrompts,
              emptyGreetingPinnedQuickPromptIds:
                  homeGreeting.pinnedQuickPromptIds,
              onQuickPromptSelected: (prompt) {
                if (side && record != null) {
                  _draftMessage(record.id, prompt.resolvePrompt(context));
                } else {
                  unawaited(_applyQuickPrompt(prompt));
                }
              },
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
          if (decision?.question != null && record != null)
            DesktopQuestionBar(
              key: ObjectKey(decision!),
              runtime: controller.runtime,
              conversationId: record.id,
              request: decision,
            ),
          if (approval != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 6),
              child: DesktopApprovalCard(
                key: ObjectKey(decision),
                request: approval,
                onReply: (optionId) async {
                  if (!identical(
                    controller.runtime.lookup(record!.id)?.permission,
                    decision,
                  )) {
                    _showSnack('该审批请求已失效');
                    return;
                  }
                  await _replyPermission(record.id, optionId);
                },
              ),
            ),
          if (queued) DesktopQueueStrip(controller: controller, id: record.id),
          DesktopComposer(
            key: side ? _sideKey : _composerKey,
            commands: session?.commands ?? const [],
            onMention: record == null
                ? null
                : (path) => controller.addAttachmentPath(record.id, path),
            queueEnabled: record != null,
            activity: compacting
                ? '正在生成压缩摘要…'
                : connecting
                ? '正在连接 Agent…'
                : null,
            contextControl: record == null
                ? null
                : DesktopContextButton(
                    controller: controller,
                    record: record,
                    open: () => unawaited(
                      showDesktopContext(context, controller, record.id),
                    ),
                  ),
            modelControl: !sharedModel
                ? null
                : AcpConfigButton(
                    key: ValueKey('acp-config-${record.id}'),
                    load: () async => controller.configFor(record.id),
                    refresh: () async => controller.configFor(record.id),
                    write: (sessionId, key, value) => controller.changeConfig(
                      record.id,
                      sessionId,
                      key,
                      value,
                    ),
                    isRunning: busy || connecting || compacting || queued,
                    modelLabel: session.currentModelId,
                    presentationIdentity: (
                      record.id,
                      session.sessionId,
                      record.presetId,
                    ),
                    configureModel: (_) => _openProviders(record.id),
                  ),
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
            busy: busy || record != null && controller.isSending(record.id),
            sending:
                (record == null && _homeActionInFlight) ||
                compacting ||
                record != null && controller.isSteering(record.id),
            onSteer:
                record == null || session?.supportsSteering != true || !busy
                ? null
                : () => _steer(record.id),
            onRecall: record == null
                ? null
                : () {
                    final previous = messages
                        .where((m) => m.user == 1)
                        .firstOrNull;
                    if (previous != null) _recallMessage(record.id, previous);
                  },
            onTakeQueued: !queued
                ? null
                : () {
                    final latest = controller.queuedFor(record.id).lastOrNull;
                    if (latest != null) {
                      controller.returnQueuedToDraft(record.id, latest.id);
                    }
                  },
            onRunQueued: !queued
                ? null
                : () {
                    final first = controller.queuedFor(record.id).firstOrNull;
                    if (first != null) {
                      controller.prioritizeQueued(record.id, first.id);
                    }
                  },
            onSend: record == null
                ? () => unawaited(_sendFromHome())
                : () => unawaited(_sendFromComposer(record.id)),
            onCancel: () {
              if (record != null) unawaited(controller.cancel(record.id));
            },
            sendWithEnter: controller.sendWithEnter,
            preferSteer: controller.preferSteer,
            onStash: record == null ? null : () => _useStash(record.id),
            onBrowseStash:
                record == null || controller.stashedDrafts(record.id).isEmpty
                ? null
                : () => _useStash(record.id, browse: true),
            presets: controller.presetsOrderedByAvailability,
            onProviders: () => unawaited(_openProviders(record?.id)),
            presetId: record?.presetId ?? controller.defaultPresetId,
            onPresetChanged: (preset) =>
                unawaited(_choosePreset(record?.id, preset)),
            modelOptions: record == null
                ? const <DesktopChoiceOption>[]
                : controller.modelOptionsFor(record.id),
            selectedModelId: record == null
                ? null
                : controller.currentModelIdFor(record.id),
            onModelChanged: record == null
                ? null
                : (modelId) =>
                      unawaited(controller.setModel(record.id, modelId)),
            onCustomModel: record == null
                ? null
                : () => unawaited(_showCustomModelDialog(record.id)),
            modeOptions: record == null || modeInConfig
                ? const <DesktopChoiceOption>[]
                : controller.modeOptionsFor(record.id),
            selectedModeId: record == null
                ? null
                : controller.currentModeIdFor(record.id),
            onModeChanged: record == null
                ? null
                : (modeId) => unawaited(controller.setMode(record.id, modeId)),
            onOpenWorkspace: _toggleFiles,
            workspaceOpen:
                record != null &&
                (_isWorkspaceViewport()
                    ? currentPadLayout().rightWidth > 0
                    : _narrowPaneIndex == 2),
            showWorkspaceButton: record != null && !side,
            onPickDirectory: record == null
                ? () => unawaited(_openDirectoryFlow())
                : null,
            pickDirectoryEnabled: !_homeActionInFlight,
            onDispatch: record == null || side
                ? null
                : () => unawaited(_dispatchFromComposer()),
            externalFocusNode: side ? _sideFocus : _composerFocusNode,
            cwd: record?.cwd ?? '',
          ),
        ],
      ),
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
    if (controller.launcherMissing(record)) return '选择提供商';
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

  Future<void> _recoverConversation(DesktopConversationRecord source) async {
    final history = controller.messagesFor(source.id);
    if (history.isNotEmpty) {
      final preview = DesktopHandoff.compose(
        history,
        source.thread,
        maxChars: controller.handoffBudget(source.presetId),
      );
      if (!await confirmWorkbenchAction(
        context,
        title: '携带历史重新连接？',
        message: '将为当前会话建立新的连接，保留本地记录和草稿。下次发送时会附带以下内容。\n\n$preview',
        action: '重新连接',
      )) {
        return;
      }
      if (!mounted ||
          controller.recordById(source.id)?.presetId != source.presetId) {
        return;
      }
      try {
        await controller.resetContext(source.id, carryHistory: true);
        await controller.ensureSessionOpen(source.id);
      } catch (e) {
        if (mounted) _showSnack(workbenchError(e));
      }
      return;
    }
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
    if (attachments.isEmpty &&
        text.trimLeft().startsWith('/') &&
        await _handleLocalCommand(conversationId, text)) {
      return;
    }
    if (!mounted || controller.draftFor(conversationId) != text) return;
    final submitted = controller.submitComposer(
      conversationId,
      text,
      attachments: attachments,
    );
    final key = controller.selectedConversationId == conversationId
        ? _composerKey
        : _sideKey;
    if (controller.draftFor(conversationId).isEmpty &&
        key.currentState?.widget.conversationId == conversationId) {
      key.currentState?.setDraftText('');
      key.currentState?.requestComposerFocus();
    }
    if (!await submitted && mounted) _showSnack('消息未发出，草稿已保留');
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
      child: LayoutBuilder(
        builder: (context, box) {
          final stack =
              box.maxWidth < (actions.length >= 3 ? 640 : 500) &&
              actions.isNotEmpty;
          final message = Row(
            children: [
              Icon(icon, size: 14, color: color),
              const SizedBox(width: 8),
              Expanded(
                child: Tooltip(
                  message: text,
                  child: Text(
                    text,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: palette.textPrimary),
                  ),
                ),
              ),
              if (!stack) ...actions,
            ],
          );
          if (!stack) return message;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              message,
              Wrap(alignment: WrapAlignment.end, children: actions),
            ],
          );
        },
      ),
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  final String message;
  final VoidCallback? onRetry;
  final VoidCallback onProvider;
  final bool carryHistory;
  final VoidCallback? onFreshStart;

  const _ErrorBanner({
    required this.message,
    required this.onRetry,
    required this.onProvider,
    required this.carryHistory,
    this.onFreshStart,
  });

  @override
  Widget build(BuildContext context) {
    return _InfoBanner(
      color: const Color(0xFFD9534F),
      icon: LucideIcons.circleAlert,
      text: message,
      actions: [
        TextButton(
          key: const ValueKey('error-provider-button'),
          onPressed: onProvider,
          child: const Text('切换提供商', style: TextStyle(fontSize: 12)),
        ),
        if (onFreshStart != null)
          TextButton(
            key: const ValueKey('fresh-open-button'),
            onPressed: onFreshStart,
            child: Text(
              carryHistory ? '携带历史重连' : '新开会话',
              style: const TextStyle(fontSize: 12),
            ),
          ),
        if (onRetry != null)
          TextButton(
            key: const ValueKey('retry-open-button'),
            onPressed: onRetry,
            child: const Text('重试连接', style: TextStyle(fontSize: 12)),
          ),
      ],
    );
  }
}
