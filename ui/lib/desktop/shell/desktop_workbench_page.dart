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
import 'package:ui/widgets/agent_brand_icon.dart';
import 'package:ui/widgets/settings_ui.dart';
import 'package:ui/desktop/desktop_models.dart';
import 'package:ui/desktop/desktop_window_chrome.dart';
import 'package:ui/desktop/bridge/phone_bridge.dart';
import 'package:ui/desktop/dispatch/dispatch_dialog.dart';
import 'package:ui/desktop/shell/desktop_chat_header.dart';
import 'package:ui/desktop/shell/desktop_chat_link.dart';
import 'package:ui/desktop/shell/desktop_composer.dart';
import 'package:ui/desktop/shell/desktop_dialogs.dart';
import 'package:ui/desktop/shell/desktop_approval_card.dart';
import 'package:ui/desktop/shell/desktop_notifications.dart';
import 'package:ui/desktop/shell/desktop_right_pane_tabs.dart';
import 'package:ui/desktop/shell/desktop_sidebar.dart';
import 'package:ui/desktop/shell/desktop_file_drop.dart';
import 'package:ui/desktop/runtime/desktop_runtime.dart';
import 'package:ui/desktop/workspace/workspace_panel.dart';
import 'package:ui/desktop/workspace/workspace_review_view.dart';
import 'package:ui/desktop/workspace/workspace_git.dart'
    show WorkspaceTurnReviews;
import 'package:ui/widgets/navigation/page_route.dart';
import 'package:ui/chat/layout/chat_pane_layout.dart';
import 'package:ui/chat/runtime/chat_conversation_runtime_coordinator.dart';
import 'package:ui/chat/layout/chat_tablet_layout.dart';
import 'package:ui/chat/timeline/chat_message_list.dart';
import 'package:ui/chat/widgets/chat_app_bar_action.dart';
import 'package:ui/chat/cards/desktop_compaction_status.dart';
import 'package:ui/chat/cards/agent_tool_summary_card.dart';
import 'package:ui/models/chat_message_model.dart';
import 'package:ui/services/agent_tool_call_parser.dart';
import 'package:ui/services/app_background_service.dart';
import 'package:ui/services/home_greeting_settings_service.dart';
import 'package:ui/theme/theme_context.dart';
import 'package:ui/widgets/omni_adaptive_layout.dart';
import 'package:ui/widgets/chat_link_scope.dart';
import 'package:ui/widgets/omni_header_body.dart';

part 'workbench_actions.dart';
part 'subagent_views.dart';
part 'subagent_panel.dart';
part 'linked_agents_sheet.dart';

typedef ShowDispatchDialogFn = Future<List<DispatchTarget>?> Function(
  BuildContext context, {
  required String cwd,
  required List<AgentCliPreset> agents,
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

enum _RightPaneTabKind {
  newTab,
  files,
  git,
  commandTerminal,
  terminal,
  pendingSide,
  agent,
}

class _PendingSideChat {
  _PendingSideChat({
    required this.id,
    required this.parentId,
    this.throughMessageId,
    String initialDraft = '',
  }) : draft = initialDraft;

  final int id;
  final String parentId;
  final String? throughMessageId;
  String draft;
  final List<DesktopAttachment> attachments = <DesktopAttachment>[];
  bool sending = false;
  String? presetIdOverride;
  String? modelIdOverride;
  DesktopPermissionPolicy? permissionOverride;

  String get composerKey => 'pending-side:$parentId:$id';
}

class _RightPaneTab {
  const _RightPaneTab._(
    this.kind, {
    this.newTabId,
    this.terminalId,
    this.pendingSideId,
    this.agent,
  });

  static const files = _RightPaneTab._(_RightPaneTabKind.files);
  static const git = _RightPaneTab._(_RightPaneTabKind.git);
  static const commandTerminal = _RightPaneTab._(
    _RightPaneTabKind.commandTerminal,
  );

  factory _RightPaneTab.newTab(int newTabId) =>
      _RightPaneTab._(_RightPaneTabKind.newTab, newTabId: newTabId);

  factory _RightPaneTab.terminal(int sessionId) =>
      _RightPaneTab._(_RightPaneTabKind.terminal, terminalId: sessionId);

  factory _RightPaneTab.pendingSide(int pendingId) =>
      _RightPaneTab._(_RightPaneTabKind.pendingSide, pendingSideId: pendingId);

  factory _RightPaneTab.agent(_AgentRef ref) =>
      _RightPaneTab._(_RightPaneTabKind.agent, agent: ref);

  final _RightPaneTabKind kind;
  final int? newTabId;
  final int? terminalId;
  final int? pendingSideId;
  final _AgentRef? agent;

  String get id => switch (kind) {
    _RightPaneTabKind.newTab => 'new-tab:$newTabId',
    _RightPaneTabKind.files => 'workspace:files',
    _RightPaneTabKind.git => 'workspace:git',
    _RightPaneTabKind.commandTerminal => 'workspace:terminal',
    _RightPaneTabKind.terminal => 'terminal:$terminalId',
    _RightPaneTabKind.pendingSide => 'pending-side:$pendingSideId',
    _RightPaneTabKind.agent =>
      'agent:${agent!.owner}:${agent!.nativeKey ?? ''}',
  };

  @override
  bool operator ==(Object other) => other is _RightPaneTab && other.id == id;

  @override
  int get hashCode => id.hashCode;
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
  final _openFileRequest = ValueNotifier<String?>(null);
  final _subagentPanels = <String, _AgentRef>{};
  final _rightPaneTabs = <String, List<_RightPaneTab>>{};
  final _activeRightTabs = <String, _RightPaneTab>{};
  final _lastKnownSideIds = <String, String?>{};
  final _pendingSideChats = <int, _PendingSideChat>{};
  int _nextNewTabId = 1;
  int _nextPendingSideId = 1;
  String? _mountedWorkspaceCwd;
  _AgentRef? _mainNative;
  String? _nativeRoot;
  final _requestSelection = <String, DesktopPermissionRequest>{};
  final _questionSelection = <String, DesktopPermissionRequest>{};
  final _questionDrafts =
      <DesktopPermissionRequest, DesktopQuestionDraftState>{};
  final Object _sidebarChromeOwner = Object();

  void _updateAgentPanel(VoidCallback change) => setState(change);

  void _showPaneIndex(int index) {
    if (mounted && !_isWorkspaceViewport()) {
      setState(() => _narrowPaneIndex = index);
    }
  }

  // Outside clicks release a field to its enclosing scope. Keep that scope
  // inside this route so its shortcuts survive without intercepting overlays.
  final _workbenchFocusNode = FocusScopeNode();
  final GlobalKey<DesktopComposerState> _composerKey =
      GlobalKey<DesktopComposerState>();

  late bool _lastSyncedSidebarCollapsed;
  late bool _lastSyncedWorkspaceOpen;
  String get _homeDraftKey => controller.newChatDraftKey;
  String get _homeDraft => controller.draftFor(_homeDraftKey);
  String get _terminalFallbackCwd {
    final home = Platform.environment['HOME']?.trim();
    if (home != null && home.isNotEmpty) return home;
    return Directory.current.path;
  }

  bool get _isSideChatActive {
    if (!controller.workspacePanelOpen) return false;
    final record = controller.selectedConversation;
    if (record == null) return false;
    final active = _activeRightTabs[record.id];
    if (active == null) return controller.sideConversation != null;
    if (active.kind == _RightPaneTabKind.pendingSide) return true;
    if (active.kind != _RightPaneTabKind.agent) return false;
    final target = active.agent!;
    if (target.nativeKey != null || target.owner == record.id) return false;
    final owner = controller.recordById(target.owner);
    return owner != null && !owner.thread.linked;
  }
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
      _mainNative = null;
      _nativeRoot = null;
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
    setState(() {
      _schedulesVisited = true;
      _schedulesOpen = true;
      _narrowPaneIndex = 1;
    });
    _syncPanesFromController();
    _workbenchFocusNode.requestScopeFocus();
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
    final agent = _mainNative;
    final native = agent == null || agent.nativeKey == null
        ? null
        : controller.nativeThread(agent.owner, agent.nativeKey!);
    if (native != null &&
        agent != null &&
        controller.selectedConversationId == _nativeRoot) {
      chat = _readOnlyAgentView(
        agent,
        native,
        main: true,
        leftHidden: leftHidden,
      );
    } else if (controller.selectedConversation?.thread.linked == true) {
      chat = _readOnlyAgentView(
        (owner: controller.selectedConversationId!, nativeKey: null),
        null,
        main: true,
        leftHidden: leftHidden,
      );
    }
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
    _lastSyncedWorkspaceOpen = controller.workspacePanelOpen;
    try {
      loadHdPadPanePreferences(defaultRightWidth: 360);
    } catch (_) {}
    unawaited(HomeGreetingSettingsService.load());
    HomeGreetingSettingsService.notifier.addListener(_handleControllerChanged);
    AppBackgroundService.notifier.addListener(_handleBackgroundChanged);
    AppBackgroundService.visualProfileNotifier.addListener(
      _handleBackgroundChanged,
    );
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
    _terminals.addListener(_handleTerminalsChanged);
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
    HomeGreetingSettingsService.notifier.removeListener(
      _handleControllerChanged,
    );
    AppBackgroundService.notifier.removeListener(_handleBackgroundChanged);
    AppBackgroundService.visualProfileNotifier.removeListener(
      _handleBackgroundChanged,
    );
    unawaited(
      DesktopWindowChrome.instance.clearSidebarEffectOwner(
        _sidebarChromeOwner,
      ),
    );
    controller.removeListener(_handleControllerChanged);
    _terminals.removeListener(_handleTerminalsChanged);
    _messageScrollController.dispose();
    _sideFocus.dispose();
    _sideScroll.dispose();
    _terminals.dispose();
    _workspaceTab.dispose();
    _openFileRequest.dispose();
    _workbenchFocusNode.dispose();
    _composerFocusNode.dispose();
    super.dispose();
  }

  @override
  void dismissPaneFocus() {
    // Keep the workbench keyboard target alive across tablet pane toggles.
    // The desktop composer has no software keyboard to dismiss.
    if (!_composerFocusNode.hasFocus) _workbenchFocusNode.requestScopeFocus();
  }

  void _handleTerminalsChanged() {
    if (mounted) setState(() {});
  }

  void _handleBackgroundChanged() {
    if (mounted) setState(() {});
  }

  void _handleControllerChanged() {
    if (!mounted) return;
    _requestSelection.removeWhere(
      (_, request) => !controller.runtime.sessions.values.any(
        (session) => session.pendingPermissions.contains(request),
      ),
    );
    _questionSelection.removeWhere(
      (_, request) => !controller.runtime.sessions.values.any(
        (session) => session.pendingPermissions.contains(request),
      ),
    );
    _questionDrafts.removeWhere(
      (request, _) => !controller.runtime.sessions.values.any(
        (session) => session.pendingPermissions.contains(request),
      ),
    );
    _pendingSideChats.removeWhere(
      (_, pending) => controller.recordById(pending.parentId) == null,
    );
    if (_nativeRoot != controller.selectedConversationId) {
      _nativeRoot = null;
      _mainNative = null;
    }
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
        !_schedulesOpen && controller.workspacePanelOpen;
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
    showDesktopNotification(context, message);
  }

  KeyEventResult _handleGlobalKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return KeyEventResult.ignored;

    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isAltPressed || keyboard.isControlPressed) {
      return KeyEventResult.ignored;
    }
    if (keyboard.isMetaPressed) {
      switch ((event.logicalKey, keyboard.isShiftPressed)) {
        case (LogicalKeyboardKey.keyL, true):
          final id = controller.selectedConversationId;
          if (id == null) {
            _showSnack('请先发送一条消息或选择已有会话');
          } else {
            unawaited(_newRelated(id));
          }
          return KeyEventResult.handled;
        case (LogicalKeyboardKey.backquote, false):
          _presentWorkspace(2);
          return KeyEventResult.handled;
        case (LogicalKeyboardKey.keyJ, false):
          _toggleTerminal();
          return KeyEventResult.handled;
        case (LogicalKeyboardKey.keyG, true):
          _presentWorkspace(1);
          return KeyEventResult.handled;
        case (LogicalKeyboardKey.keyN, final shift):
          unawaited(shift ? _scratch() : _createConversationFlow());
          return KeyEventResult.handled;
        case (LogicalKeyboardKey.keyO, false):
          unawaited(_openDirectoryFlow());
          return KeyEventResult.handled;
        case (LogicalKeyboardKey.keyB, false):
          _toggleLeftPaneUser();
          return KeyEventResult.handled;
        case (LogicalKeyboardKey.keyS, false)
            when node.hasPrimaryFocus &&
                !_schedulesOpen &&
                !_isSideChatActive &&
                _composerKey.currentState != null:
          unawaited(
            _useStash(controller.selectedConversationId ?? _homeDraftKey),
          );
          return KeyEventResult.handled;
        case (LogicalKeyboardKey.keyK, false):
          unawaited(_openQuickSearch());
          return KeyEventResult.handled;
        case (LogicalKeyboardKey.comma, false):
          unawaited(_openSettings());
          return KeyEventResult.handled;
      }
    }
    if (!keyboard.isMetaPressed &&
        !keyboard.isShiftPressed &&
        event.logicalKey == LogicalKeyboardKey.escape) {
      if (_schedulesOpen) {
        _scheduleKey.currentState?.back();
        return KeyEventResult.handled;
      }
      if (_mainNative != null) {
        _showChatPane();
        return KeyEventResult.handled;
      }
      final selected = _sideFocus.hasFocus
          ? controller.sideConversation
          : controller.selectedConversation;
      final session = selected == null
          ? null
          : controller.runtime.lookup(selected.id);
      final hasPendingQuestion =
          selected != null &&
          _pendingRequestsFor(
            selected,
            _AgentRowData.collect(controller, selected.id),
            questionsOnly: true,
          ).isNotEmpty;
      if (selected != null &&
          !hasPendingQuestion &&
          (session?.busy == true || controller.isSending(selected.id))) {
        unawaited(controller.cancel(selected.id));
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  Future<void> _createConversationFlow({
    AgentCliPreset? preset,
    String? cwd,
    String? initialDraft,
  }) async {
    if (_homeActionInFlight) return;
    try {
      controller.beginNewChat(
        cwd: cwd,
        preset: preset,
        initialDraft: initialDraft,
      );
      _showNewChat();
    } catch (e) {
      if (mounted) _showSnack('无法新建会话，${workbenchError(e)}');
    }
  }

  void _showNewChat() {
    _showChatPane();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          !_schedulesOpen &&
          controller.selectedConversationId == null) {
        _composerKey.currentState?.requestComposerFocus();
      }
    });
  }

  Future<bool> _chooseDraftProject(String? cwd) async {
    final previous = controller.selectedConversationId ?? _homeDraftKey;
    final carry = controller.selectedConversationId == null;
    if (carry && cwd == controller.newChatCwd) {
      _showNewChat();
      return true;
    }
    if (carry && controller.wouldMergeNewChatDraft(cwd)) {
      if (!await confirmWorkbenchAction(
        context,
        title: '合并未发送的草稿？',
        message: '目标位置已有草稿。将保留原文，并在末尾追加当前输入和附件。',
        action: '合并',
      )) {
        return false;
      }
    }
    if (!mounted ||
        previous != (controller.selectedConversationId ?? _homeDraftKey)) {
      return false;
    }
    try {
      controller.beginNewChat(cwd: cwd, carryInput: carry);
      _showNewChat();
      return true;
    } catch (error) {
      _showSnack('切换项目失败，${workbenchError(error)}');
      return false;
    }
  }

  Future<void> _openDirectoryFlow() async {
    if (_homeActionInFlight) return;
    final previous = controller.selectedConversationId ?? _homeDraftKey;
    setState(() => _homeActionInFlight = true);
    try {
      final cwd = await controller.openDirectoryFlow();
      if (!mounted ||
          cwd == null ||
          previous != (controller.selectedConversationId ?? _homeDraftKey)) {
        return;
      }
      await _chooseDraftProject(cwd);
    } catch (error) {
      if (mounted) _showSnack('打开目录失败：${workbenchError(error)}');
    } finally {
      _homeActionInFlight = false;
      if (mounted) setState(() {});
    }
  }

  Future<void> _sendFromHome() async {
    if (_homeActionInFlight || controller.selectedConversation != null) return;
    final key = _homeDraftKey;
    final text = _homeDraft;
    final files = controller.attachmentsFor(key);
    if (text.trim().isEmpty && files.isEmpty) return;
    if (files.isEmpty &&
        text.trimLeft().startsWith('/') &&
        await _handleLocalCommand(key, text)) {
      return;
    }
    if (!mounted ||
        _homeActionInFlight ||
        key != _homeDraftKey ||
        _homeDraft != text ||
        controller.selectedConversation != null) {
      return;
    }
    setState(() => _homeActionInFlight = true);
    try {
      final id = await controller.materializeNewChat();
      if (id == null || !mounted) return;
      _showChatPane();
      _homeActionInFlight = false;
      unawaited(_sendFromComposer(id, parseCommands: false));
      if (mounted &&
          controller.selectedConversationId == id &&
          !_sideFocus.hasFocus) {
        _composerFocusNode.requestFocus();
      }
    } catch (error) {
      if (mounted) _showSnack('发送失败：${workbenchError(error)}');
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
    final entry = _homeDraftKey;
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
      if (conversationId == null) {
        if (controller.selectedConversation != null || _homeDraftKey != entry) {
          return;
        }
        if (project != null && !await _chooseDraftProject(project)) return;
        controller.addAttachmentList(_homeDraftKey, attachments);
        _showNewChat();
        return;
      }
      final id = conversationId;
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
    final key = _homeDraftKey;
    setState(() => _homeActionInFlight = true);
    try {
      await controller.pickAndAddAttachments(key);
      if (mounted &&
          key == _homeDraftKey &&
          controller.selectedConversation == null) {
        _showNewChat();
      }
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
      attentionIds: controller.attentionIds,
      transcript: controller.findTranscript,
      storedTranscript: controller.findStoredTranscript,
      quickActions: [
        DesktopQuickSearchAction(
          id: 'new-chat',
          label: '新建会话',
          icon: LucideIcons.squarePen,
          shortcut: '⌘N',
          keywords: 'new chat 新建 对话',
          onSelected: () => _createConversationFlow(),
        ),
        DesktopQuickSearchAction(
          id: 'open-folder',
          label: '打开项目目录',
          icon: LucideIcons.folderOpen,
          shortcut: '⌘O',
          keywords: 'open folder directory 打开 目录 项目',
          onSelected: () => _openDirectoryFlow(),
        ),
        DesktopQuickSearchAction(
          id: 'schedules',
          label: '定时任务',
          icon: LucideIcons.calendarClock,
          keywords: 'schedule cron 定时 任务',
          onSelected: _showSchedulePane,
        ),
        DesktopQuickSearchAction(
          id: 'settings',
          label: '工作台设置',
          icon: LucideIcons.settings,
          shortcut: '⌘,',
          keywords: 'settings preferences 设置 外观 主题',
          onSelected: () => _openSettings(),
        ),
      ],
      onSelectProject: (cwd) => unawaited(_createConversationFlow(cwd: cwd)),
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
    final preset = controller.presetById(
      record?.presetId ?? controller.defaultPresetId,
    );
    final presetId = record?.presetId ?? preset.id;
    final executable = record?.executable ?? preset.executable;
    final args = record?.args ?? preset.args;
    final profile = controller.providerFor(presetId);
    final model = record == null
        ? controller.newChatModel(presetId)
        : record.modelId;
    if (executable.isEmpty ||
        (record != null && controller.launcherMissing(record))) {
      _showSnack('请先选择可用的模型提供商');
      return;
    }
    final String cwd;
    try {
      cwd = controller.preparePairingDirectory();
    } catch (error) {
      _showSnack('准备配对目录失败，${workbenchError(error)}');
      return;
    }
    final workbench = controller;
    await showPhoneBridge(
      context,
      providerId: presetId,
      spawnAgent: profile == null
          ? (exe, arguments, folder) => startDesktopAgent(
              exe,
              arguments,
              folder,
              environment: record == null
                  ? workbench.launcherFlags(preset)
                  : workbench.registryFlagsFor(record),
            )
          : (_, _, cwd) {
              if (workbench.providerFor(profile.id)?.revision !=
                  profile.revision) {
                throw StateError('模型配置已更改，请重新配对');
              }
              return workbench.providerService.startBridgeAgent(
                profile,
                model,
                cwd,
              );
            },
      bridge: controller.phoneBridge,
      cwd: cwd,
      executable: executable,
      args: args,
    );
  }

  Future<void> _closePhoneBridge() async {
    final bridge = controller.phoneBridge;
    final confirmed = await confirmWorkbenchAction(
      context,
      title: '关闭手机互联？',
      message: '手机连接和手机发起的任务将结束。下次连接需要重新扫码。',
      action: '关闭',
      destructive: true,
    );
    if (confirmed && mounted) await bridge.stop();
  }

  Future<void> _replyPermission(
    String conversationId,
    String optionId,
    DesktopPermissionRequest request,
  ) async {
    try {
      await controller.replyPermission(
        conversationId,
        optionId,
        request: request,
      );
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
    final initialPrompt = controller.draftFor(record.id);
    try {
      final targets = await widget.showDispatchDialogFn(
        context,
        cwd: record.cwd,
        agents: snapshot,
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
        content: Text(
          '将从侧栏移除项目 $cwd 及其本地会话记录，并断开相关 Agent 连接。'
          '${controller.linkedAgentsFor(cwd).isEmpty ? '' : '此项目保存的其他电脑配对也会移除。'}'
          '磁盘上的文件不会被删除。',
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
            child: const Text('移除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final removed = await controller.removeProject(cwd);
    if (removed && mounted) _terminals.closeProject(cwd);
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final backgroundActive = AppBackgroundService.current.isActive;
    final translucentSidebar = controller.sidebarTranslucent;
    return FocusScope(
      node: _workbenchFocusNode,
      autofocus: true,
      onKeyEvent: _handleGlobalKeyEvent,
      child: Scaffold(
        backgroundColor: (backgroundActive || translucentSidebar)
            ? Colors.transparent
            : palette.pageBackground,
        body: LayoutBuilder(
          builder: (context, constraints) {
            if (!_isWorkspaceViewport()) {
              unawaited(
                DesktopWindowChrome.instance.syncSidebarEffect(
                  enabled: translucentSidebar,
                  owner: _sidebarChromeOwner,
                  width: 0.0,
                ),
              );
              return _buildNarrowWorkspace(context);
            }
            return buildTabletWorkspace(
              conversations: (leftHidden) => _buildSidebar(
                translucent: translucentSidebar,
                backgroundActive: backgroundActive,
              ),
              chat: _buildTabletChatPane,
              workspace: _buildTabletWorkspacePane,
              backgroundActive: backgroundActive,
              desktopChrome: true,
              translucentSidebar: translucentSidebar,
              sidebarBackdropColor: desktopSidebarColor(
                context,
                translucent: translucentSidebar,
                backgroundActive: backgroundActive,
              ),
              onLeftPaneWidthChanged: (width) => unawaited(
                DesktopWindowChrome.instance.syncSidebarEffect(
                  enabled: translucentSidebar,
                  owner: _sidebarChromeOwner,
                  width: width,
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildSidebar({
    bool translucent = false,
    bool backgroundActive = false,
  }) {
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
      translucent: translucent,
      backgroundActive: backgroundActive,
      callbacks: _buildSidebarCallbacks(),
    );
  }

  DesktopSidebarCallbacks _buildSidebarCallbacks() {
    return DesktopSidebarCallbacks(
      onNewConversation: () => unawaited(_createConversationFlow()),
      onNewConversationWithPreset: (preset) =>
          unawaited(_createConversationFlow(preset: preset)),
      onNewConversationInProject: (cwd) =>
          unawaited(_createConversationFlow(cwd: cwd)),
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
    final backgroundActive = AppBackgroundService.current.isActive;
    return _mainDestination(
      ColoredBox(
        color: backgroundActive
            ? Colors.transparent
            : context.omniPalette.pageBackground,
        child: OmniHeaderBody(
          header: _buildChatHeader(
            record: record,
            leftHidden: leftHidden,
            rightHidden: rightHidden,
            padHeader: true,
          ),
          body: _buildChatColumnBody(
            record: record,
            session: record == null
                ? null
                : controller.runtime.lookup(record.id),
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
    final sideChats = record == null
        ? const <DesktopHeaderSideChatItem>[]
        : <DesktopHeaderSideChatItem>[
            for (final child in controller.childrenOf(record.id))
              if (child.thread.kind == DesktopThreadKind.side)
                DesktopHeaderSideChatItem(
                  id: child.id,
                  title: child.title,
                  active:
                      controller.sideConversation?.id == child.id &&
                      controller.workspacePanelOpen,
                  busy: controller.isThreadOccupied(child.id),
                  waitingPermission: controller.hasPendingPermission(child.id),
                  onSelected: () => _openAgent(
                    (owner: child.id, nativeKey: null),
                    main: _openInAlternatePane
                        ? !controller.openRelatedInMain
                        : null,
                  ),
                ),
          ];
    return DesktopChatHeader(
      title: record?.title,
      showMenuButton: !padHeader,
      showSidebarExpandButton: padHeader && leftHidden,
      showTrafficLightInset: !padHeader || leftHidden,
      workspacePaneVisible: padHeader && !rightHidden,
      onMenuTap: _toggleLeftPaneUser,
      onConversationPaneTap: padHeader ? _toggleLeftPaneUser : null,
      onWorkspacePaneTap: _toggleFiles,
      onSchedules: leftHidden ? _showSchedulePane : null,
      onNewConversation: () => unawaited(_createConversationFlow()),
      sideChats: sideChats,
      actions: [
        if (record != null) ...[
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
          ChatAppBarAction(
            label: '连接其他电脑…',
            icon: LucideIcons.monitor,
            onSelected: (_) => showWorkbenchSheet<void>(
              context,
              (_) => _LinkedAgentsSheet(
                controller: controller,
                project: record.cwd,
              ),
            ),
          ),
          if (record.thread.kind == DesktopThreadKind.delegated)
            ChatAppBarAction(
              label: '删除子智能体',
              icon: LucideIcons.trash2,
              onSelected: (_) => _confirmDeleteConversation(record.id),
            ),
        ],
        if (controller.phoneBridge.running ||
            controller.phoneBridge.status.phase == PhoneBridgePhase.starting)
          ChatAppBarAction(
            label: '关闭手机互联',
            icon: LucideIcons.power,
            onSelected: (_) => _closePhoneBridge(),
          ),
      ],
    );
  }

  Widget _buildTabletWorkspacePane() {
    final record = controller.selectedConversation;
    if (!controller.workspacePanelOpen || currentPadLayout().rightWidth <= 0) {
      return const SizedBox.shrink();
    }
    return _workspaceContent(record);
  }

  Widget _buildNarrowWorkspace(BuildContext context) {
    final record = controller.selectedConversation;
    final session = record == null
        ? null
        : controller.runtime.lookup(record.id);
    final backgroundActive = AppBackgroundService.current.isActive;
    return IndexedStack(
      index: _narrowPaneIndex,
      children: [
        _buildSidebar(backgroundActive: backgroundActive),
        _mainDestination(
          ColoredBox(
            color: backgroundActive
                ? Colors.transparent
                : context.omniPalette.pageBackground,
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
        _workspaceContent(record, narrow: true),
      ],
    );
  }

  Widget _buildChatColumnBody({
    required DesktopConversationRecord? record,
    required DesktopSession? session,
    bool side = false,
  }) {
    final palette = context.omniPalette;
    final inputId = record?.id ?? _homeDraftKey;
    final cwd = record?.cwd ?? controller.newChatCwd;
    final contentWidth = controller.chatContentWidth;
    final appearanceConfig = AppBackgroundService.current.copyWith(
      chatTextSize: controller.chatFontSize,
    );
    final visualProfile = AppBackgroundVisualProfile.derive(
      config: appearanceConfig,
      sampledImageLuminance:
          AppBackgroundService.currentVisualProfile.sampledImageLuminance,
      surfaceBrightness: Theme.of(context).brightness,
    );
    final composerFontSize = (controller.chatFontSize - 1).clamp(11.0, 21.0);
    final messages = record == null
        ? const <ChatMessageModel>[]
        : controller.timelineMessagesFor(record.id);
    final pending = record == null
        ? null
        : controller.pendingPromptFor(record.id);
    final visibleMessages = pending == null ? messages : [pending, ...messages];
    final usageByTurn = desktopUsageByTurn(messages);
    final busy = session?.busy ?? false;
    final compacting = record != null && controller.isCompacting(record.id);
    final activeTurns = _resolveActiveTurnIds(session);
    // A provider can compact during a workbench summary. In that case its
    // own timeline entry already shows progress for this conversation.
    final showSummaryProgress =
        compacting &&
        !messages.any((message) {
          final card = message.cardData;
          return card != null &&
              activeTurns.contains(message.runId) &&
              isAgentCompactionTool(card) &&
              normalizeAgentToolStatus(card) == 'running';
        });
    final queued = record != null && controller.queuedFor(record.id).isNotEmpty;
    final modeInConfig =
        session?.configOptions.any(
          (item) => (item['category'] ?? item['id']) == 'mode',
        ) ==
        true;
    final agents = record == null
        ? const <_AgentRowData>[]
        : _AgentRowData.collect(controller, record.id);
    final byTurn = <String, List<_AgentRowData>>{};
    for (final agent in agents) {
      for (final turn in agent.turns) {
        byTurn.putIfAbsent(turn, () => []).add(agent.inTurn(turn));
      }
    }
    final workDurations = <String, Duration>{};
    if (byTurn.isNotEmpty) {
      for (final message in messages) {
        final ms = message.turnUsage?['durationMs'];
        if (message.user != 2 || ms is! int || ms < 0) continue;
        final turn = message.runId;
        if (turn != null && byTurn.containsKey(turn)) {
          workDurations.putIfAbsent(turn, () => Duration(milliseconds: ms));
        }
      }
    }
    final homeGreeting = HomeGreetingSettingsService.notifier.value;
    final pendingQuestions = record == null
        ? const <(String, DesktopPermissionRequest)>[]
        : _pendingRequestsFor(record, agents, questionsOnly: true);
    final activeQuestionEntry = pendingQuestions.isEmpty
        ? null
        : pendingQuestions
                  .where(
                    (e) => identical(e.$2, _questionSelection[record!.id]),
                  )
                  .firstOrNull ??
              pendingQuestions.first;
    final activeQuestionOwner = activeQuestionEntry?.$1;
    final activeQuestionRequest = activeQuestionEntry?.$2;
    final activeQuestion = activeQuestionRequest?.question;
    final activeQuestionIndex = activeQuestionEntry == null
        ? 0
        : pendingQuestions.indexOf(activeQuestionEntry);
    final activeQuestionSource = activeQuestionEntry == null
        ? null
        : agents
              .where(
                (r) =>
                    r.owner.id == activeQuestionOwner &&
                    r.owns(activeQuestionRequest!),
              )
              .firstOrNull;
    final activeQuestionState = activeQuestionRequest == null
        ? null
        : _questionDrafts.putIfAbsent(
            activeQuestionRequest,
            () => DesktopQuestionDraftState(activeQuestion!),
          );
    final composerKey = side ? _sideKey : _composerKey;
    final questionComposerId = activeQuestionRequest == null
        ? null
        : 'question:$activeQuestionOwner:${activeQuestionRequest.requestId ?? identityHashCode(activeQuestionRequest)}:${activeQuestionState!.stepIndex}';
    final queuedCount = record == null ? 0 : controller.queuedFor(record.id).length;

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
              reveal: (id) => _openAgent(
                (owner: id, nativeKey: null),
                main: _openInAlternatePane
                    ? !controller.openRelatedInMain
                    : null,
              ),
              select: _selectMain,
              agents: agents.isEmpty ? null : _agentCount(record.id, agents),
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
              loginRequired: session?.authStatus.state == 'unauthenticated',
              onProvider: () => _openProviders(record.id, record.presetId),
              onRetry: controller.launcherMissing(record)
                  ? null
                  : () => unawaited(
                      controller.ensureSessionOpen(record.id, force: true),
                    ),
              onFreshStart: controller.launcherMissing(record)
                  ? null
                  : () => unawaited(_recoverConversation(record)),
              carryHistory: messages.isNotEmpty,
            ),
          Expanded(
            child: ChatMessageList(
              key: ValueKey('message-list-${record?.id ?? 'home'}'),
              messages: visibleMessages,
              scrollController: side ? _sideScroll : _messageScrollController,
              onCancelTask: record == null
                  ? null
                  : (_) => unawaited(controller.cancel(record.id)),
              onLatestUserMessageEditTap: record == null || pending != null
                  ? null
                  : (message) => _recallMessage(record.id, message),
              messageDecorator: record == null
                  ? null
                  : (message, row) {
                      final id = message?.id;
                      final turn =
                          message?.user == 1 &&
                              id != null &&
                              id.endsWith('-user')
                          ? '${id.substring(0, id.length - 5)}-ai'
                          : null;
                      final children = byTurn[turn];
                      final reports = message == null
                          ? const <Map<String, dynamic>>[]
                          : desktopChildReports(message);
                      final decorated = OmniContentWidth(
                        maxWidth: contentWidth,
                        child: reports.isNotEmpty
                            ? _returnNotice(record, reports)
                            : DesktopMessageActions(
                                message: message,
                                pending:
                                    pending != null &&
                                    message?.id == pending.id,
                                promptUsage: usageByTurn[message?.runId],
                                onQuote: (selected) =>
                                    _quote(record.id, selected),
                                onReview: message == null
                                    ? null
                                    : () => _reviewTurn(record, message),
                                onRecall: () {
                                  if (message != null) {
                                    _recallMessage(record.id, message);
                                  }
                                },
                                onSide: (selected) => _newRelated(
                                  record.id,
                                  throughMessageId: message?.id,
                                  prompt: selected == null
                                      ? null
                                      : _quotedText(selected),
                                ),
                                onFork: () {
                                  if (message != null) {
                                    unawaited(_forkAt(record.id, message));
                                  }
                                },
                                child: ChatLinkScope(
                                  onOpen: (context, href) =>
                                      openDesktopChatLink(
                                        context,
                                        href,
                                        cwd: record.cwd,
                                      ),
                                  child: row,
                                ),
                              ),
                      );
                      if (children == null) return decorated;
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          decorated,
                          OmniContentWidth(
                            maxWidth: contentWidth,
                            child: _AgentGroup(
                              key: ValueKey('agent-turn-$id'),
                              rows: children,
                              duration: workDurations[turn],
                              started: activeTurns.contains(turn)
                                  ? message?.createAt
                                  : null,
                              open: _openAgent,
                            ),
                          ),
                        ],
                      );
                    },
              onUserMessageLongPressStart: record == null
                  ? null
                  : (message, details) {
                      if (message.id != pending?.id) {
                        unawaited(_messageActions(record.id, message));
                      }
                    },
              useAcpPresentation: true,
              visualProfile: visualProfile,
              appearanceConfig: appearanceConfig,
              activeAgentTurnIds: activeTurns,
              activeAcpAgentId: record?.presetId ?? controller.defaultPresetId,
              showEmptyGreeting: homeGreeting.greetingEnabled &&
                  (record == null || !controller.isLoadingHistory(record.id)),
              emptyGreetingQuickPrompts: homeGreeting.quickPrompts,
              emptyGreetingPinnedQuickPromptIds:
                  homeGreeting.pinnedQuickPromptIds,
              onQuickPromptSelected: (prompt) =>
                  _applyQuickPrompt(prompt, side: side),
              emptyGreetingAgentName: record == null
                  ? controller.presetById(controller.defaultPresetId).name
                  : presetLabelFor(record),
              emptyGreetingAgentWorkspaceName:
                  record == null || record.projectless
                  ? null
                  : _workspaceDisplayName(record),
              onEmptyGreetingAgentWorkspaceTap: record == null
                  ? null
                  : () => unawaited(_moveToProject(record.id)),
            ),
          ),
          if (record != null) _agentRequestBar(record, agents),
          if (showSummaryProgress)
            OmniContentWidth(
              maxWidth: contentWidth,
              child: const Padding(
                padding: EdgeInsets.symmetric(horizontal: 16),
                child: DesktopCompactionStatus(status: 'running'),
              ),
            ),
          DesktopComposer(
            key: composerKey,
            maxWidth: contentWidth,
            fontSize: composerFontSize,
            commands: activeQuestionRequest != null
                ? const []
                : session?.commands ?? const [],
            modelMentions: activeQuestionRequest != null
                ? null
                : (query) =>
                      controller.modelMentions(query, conversationId: record?.id),
            phrases: activeQuestionRequest != null
                ? const []
                : homeGreeting.quickPrompts,
            onMention: activeQuestionRequest != null || cwd == null
                ? null
                : (path) => controller.addAttachmentPath(inputId, path),
            onPasteImages:
                activeQuestionRequest != null || record?.archived == true
                ? null
                : (images) => controller.addAttachmentList(inputId, images),
            queueEnabled: activeQuestionRequest == null && record != null,
            questionMode: activeQuestionRequest != null,
            questionCanSubmit:
                activeQuestionState?.canSubmitFromComposer ?? false,
            customHintBuilder: activeQuestionState == null
                ? null
                : (compact) => activeQuestionState.composerHint(
                    sendWithEnter: controller.sendWithEnter,
                    compact: compact,
                  ),
            contextControl: record == null
                ? null
                : DesktopContextButton(
                    controller: controller,
                    record: record,
                    open: () => unawaited(
                      showDesktopContext(context, controller, record.id),
                    ),
                  ),
            suggestion:
                activeQuestionRequest == null &&
                    record != null &&
                    !queued &&
                    controller.modelPreferences(record.presetId).suggestions
                ? session?.promptSuggestion
                : null,
            onDismissSuggestion: session?.dismissPromptSuggestion,
            modelControl: DesktopModelPicker(
              controller: controller,
              conversationId: record?.id,
              presetId: record?.presetId ?? controller.defaultPresetId,
              onSelect: (preset, model) =>
                  _choosePreset(record?.id, preset, model: model),
              onManage: (presetId) => _openProviders(record?.id, presetId),
              onFocus: () => composerKey.currentState?.requestComposerFocus(),
              readOnly: busy || queued || compacting,
            ),
            conversationId: questionComposerId ?? inputId,
            initialDraft: activeQuestionState != null
                ? activeQuestionState.activeComposerText
                : controller.draftFor(inputId),
            onDraftChanged: activeQuestionState != null
                ? (value) {
                    if (activeQuestionState.activeComposerText == value) return;
                    setState(
                      () => activeQuestionState.setActiveComposerText(value),
                    );
                  }
                : (value) =>
                      controller.setDraft(inputId, value, notify: false),
            attachments: activeQuestionRequest != null
                ? const <DesktopAttachment>[]
                : controller.attachmentsFor(inputId),
            onAddAttachments: () =>
                unawaited(_addAttachmentsForConversation(record)),
            onRemoveAttachment: (path) =>
                controller.removeAttachment(inputId, path),
            busy: busy || record != null && controller.isSending(record.id),
            sending:
                activeQuestionState?.submitting == true ||
                (record == null && _homeActionInFlight) ||
                record != null && controller.isSteering(record.id),
            onSteer:
                activeQuestionRequest != null ||
                    record == null ||
                    compacting ||
                    session?.supportsSteering != true ||
                    !busy
                ? null
                : () => _steer(record.id),
            onRecall: activeQuestionRequest != null || record == null
                ? null
                : () {
                    final previous = messages
                        .where(
                          (m) =>
                              m.user == 1 && !m.id.startsWith('agent-result-'),
                        )
                        .firstOrNull;
                    if (previous != null) _recallMessage(record.id, previous);
                  },
            onTakeQueued: activeQuestionRequest != null || !queued
                ? null
                : () {
                    final latest = controller.queuedFor(record.id).lastOrNull;
                    if (latest != null) {
                      unawaited(_editQueued(record.id, latest.id));
                    }
                  },
            onRunQueued: activeQuestionRequest != null || !queued
                ? null
                : () {
                    final first = controller.queuedFor(record.id).firstOrNull;
                    if (first != null) {
                      controller.prioritizeQueued(record.id, first.id);
                    }
                  },
            onSend: activeQuestionRequest != null
                ? () => _handleComposerQuestionEnter(
                    activeQuestionOwner!,
                    activeQuestionRequest,
                    activeQuestionState!,
                    composerKey: composerKey,
                  )
                : record == null
                ? () => unawaited(_sendFromHome())
                : () => unawaited(_sendFromComposer(record.id)),
            onCancel: () {
              if (record != null) unawaited(controller.cancel(record.id));
            },
            sendWithEnter: controller.sendWithEnter,
            renderMarkdown: controller.composerMarkdown,
            preferSteer: controller.preferSteer,
            onStash: activeQuestionRequest != null
                ? null
                : () => _useStash(inputId),
            onBrowseStash:
                activeQuestionRequest != null ||
                    controller.stashedDrafts(inputId).isEmpty
                ? null
                : () => _useStash(inputId, browse: true),
            modeOptions: record == null || modeInConfig
                ? const <DesktopChoiceOption>[]
                : controller.modeOptionsFor(record.id),
            selectedModeId: record == null
                ? null
                : controller.currentModeIdFor(record.id),
            onModeChanged: record == null
                ? null
                : (modeId) => unawaited(controller.setMode(record.id, modeId)),
            topPanel: activeQuestionRequest == null
                ? null
                : DesktopQuestionComposerPanel(
                    key: ObjectKey(activeQuestionRequest),
                    question: activeQuestion!,
                    state: activeQuestionState!,
                    sourceTitle: activeQuestionSource?.title,
                    onOpenSource: activeQuestionSource == null
                        ? null
                        : () => _openAgent(activeQuestionSource.ref),
                    questionIndex: activeQuestionIndex,
                    totalQuestions: pendingQuestions.length,
                    onPreviousQuestion: pendingQuestions.length > 1
                        ? () => setState(() {
                            _questionSelection[record!.id] =
                                pendingQuestions[(activeQuestionIndex -
                                            1 +
                                            pendingQuestions.length) %
                                        pendingQuestions.length]
                                    .$2;
                          })
                        : null,
                    onNextQuestion: pendingQuestions.length > 1
                        ? () => setState(() {
                            _questionSelection[record!.id] =
                                pendingQuestions[(activeQuestionIndex + 1) %
                                        pendingQuestions.length]
                                    .$2;
                          })
                        : null,
                    queuedCount: queuedCount,
                    onSelectSingleChoice: (field, choiceKey) =>
                        _selectQuestionSingleChoice(
                          activeQuestionOwner!,
                          activeQuestionRequest,
                          activeQuestionState,
                          field,
                          choiceKey,
                          composerKey: composerKey,
                        ),
                    onSelectBoolean: (field, value) => _selectQuestionBoolean(
                      activeQuestionOwner!,
                      activeQuestionRequest,
                      activeQuestionState,
                      field,
                      value,
                      composerKey: composerKey,
                    ),
                    onToggleMultiChoice: (field, choiceKey) => setState(
                      () => activeQuestionState.toggleMultiChoice(
                        field,
                        choiceKey,
                      ),
                    ),
                    onSelectStep: (step) {
                      setState(() => activeQuestionState.setStep(step));
                      composerKey.currentState?.requestComposerFocus();
                    },
                    onClearCustomText: () {
                      setState(activeQuestionState.clearActiveComposerText);
                      composerKey.currentState?.setDraftText('');
                      composerKey.currentState?.requestComposerFocus();
                    },
                    onSubmit: () => _submitQuestionAnswer(
                      activeQuestionOwner!,
                      activeQuestionRequest,
                      activeQuestionState,
                    ),
                    onDecline: () => _declineQuestion(
                      activeQuestionOwner!,
                      activeQuestionRequest,
                      activeQuestionState,
                    ),
                  ),
            topBar: queued
                ? DesktopQueueStrip(
                    key: ValueKey('queue-bar-$inputId'),
                    controller: controller,
                    id: inputId,
                    onEdit: (promptId) =>
                        unawaited(_editQueued(inputId, promptId)),
                    onOpenInSideChat: side
                        ? null
                        : (promptId) =>
                              unawaited(_openQueuedInSideChat(inputId, promptId)),
                  )
                : side || visibleMessages.isNotEmpty
                ? null
                : DesktopProjectBar(
                    key: ValueKey('project-bar-$inputId'),
                    projects: controller.projects,
                    selected: record?.projectless == true ? null : cwd,
                    onPair: () => unawaited(_openPhoneBridgePage()),
                    pick: _homeActionInFlight
                        ? null
                        : record == null
                        ? () => unawaited(_openDirectoryFlow())
                        : () => unawaited(_moveToProject(record.id)),
                    onSelect: record == null
                        ? (path) => unawaited(_chooseDraftProject(path))
                        : null,
                  ),
            permissionControl: DesktopPermissionButton(
              key: ValueKey('permission-$inputId'),
              controller: controller,
              record: record,
            ),
            externalFocusNode: side ? _sideFocus : _composerFocusNode,
            cwd: cwd ?? '',
          ),
        ],
      ),
    );
  }

  void _selectQuestionSingleChoice(
    String owner,
    DesktopPermissionRequest request,
    DesktopQuestionDraftState state,
    DesktopQuestionField field,
    String choiceKey, {
    required GlobalKey<DesktopComposerState> composerKey,
  }) {
    setState(() => state.selectSingleChoice(field, choiceKey));
    if (!state.isMultiField) {
      _submitQuestionAnswer(owner, request, state);
      return;
    }
    final next = state.nextUnfilledStepIndex(after: state.stepIndex);
    if (next != null) {
      setState(() => state.setStep(next));
      composerKey.currentState?.requestComposerFocus();
    }
  }

  void _selectQuestionBoolean(
    String owner,
    DesktopPermissionRequest request,
    DesktopQuestionDraftState state,
    DesktopQuestionField field,
    bool value, {
    required GlobalKey<DesktopComposerState> composerKey,
  }) {
    setState(() => state.selectBoolean(field, value));
    if (!state.isMultiField) {
      _submitQuestionAnswer(owner, request, state);
      return;
    }
    final next = state.nextUnfilledStepIndex(after: state.stepIndex);
    if (next != null) {
      setState(() => state.setStep(next));
      composerKey.currentState?.requestComposerFocus();
    }
  }

  void _handleComposerQuestionEnter(
    String owner,
    DesktopPermissionRequest request,
    DesktopQuestionDraftState state, {
    required GlobalKey<DesktopComposerState> composerKey,
  }) {
    if (state.submitting) return;
    final field = state.activeField;
    if (state.isMultiField && field != null && !state.isLastStep) {
      // Validate current step first if it has input or is required; if valid
      // and other fields still need answers, advance to the next step smoothly.
      if (!state.allRequiredFilled) {
        final next = state.nextUnfilledStepIndex(after: state.stepIndex);
        if (state.isFieldFilled(field) || !field.required) {
          if (next != null) {
            setState(() => state.setStep(next));
            composerKey.currentState?.requestComposerFocus();
            return;
          }
        }
      }
    }
    _submitQuestionAnswer(owner, request, state);
  }

  void _submitQuestionAnswer(
    String owner,
    DesktopPermissionRequest request,
    DesktopQuestionDraftState state,
  ) {
    if (state.submitting) return;
    if (controller.runtime.lookup(owner)?.pendingPermissions.contains(
          request,
        ) !=
        true) {
      _questionDrafts.remove(request);
      _showSnack('该提问已失效');
      if (mounted) setState(() {});
      return;
    }
    final content = state.buildValidatedContent();
    if (content == null) {
      if (mounted) setState(() {});
      return;
    }
    setState(() => state.submitting = true);
    try {
      controller.runtime.answerQuestion(
        owner,
        request,
        content: content,
        allowCustomChoices: true,
      );
      _questionDrafts.remove(request);
      if (mounted) setState(() {});
    } catch (error) {
      if (!mounted) return;
      setState(() {
        state.submitting = false;
        state.error = workbenchError(error);
      });
    }
  }

  void _declineQuestion(
    String owner,
    DesktopPermissionRequest request,
    DesktopQuestionDraftState state,
  ) {
    if (state.submitting) return;
    if (controller.runtime.lookup(owner)?.pendingPermissions.contains(
          request,
        ) !=
        true) {
      _questionDrafts.remove(request);
      if (mounted) setState(() {});
      return;
    }
    setState(() => state.submitting = true);
    try {
      controller.runtime.answerQuestion(owner, request, declined: true);
      _questionDrafts.remove(request);
      if (mounted) setState(() {});
    } catch (error) {
      if (!mounted) return;
      setState(() {
        state.submitting = false;
        state.error = workbenchError(error);
      });
    }
  }

  void _applyQuickPrompt(HomeQuickPrompt prompt, {bool side = false}) {
    final text = prompt.resolvePrompt(context).trim();
    if (text.isEmpty || _homeActionInFlight) return;
    (side ? _sideKey : _composerKey).currentState?.insertPhrase(text);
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

  String _workspaceDisplayName(DesktopConversationRecord record) =>
      record.projectless ? '无项目' : _projectName(record.cwd);

  String _projectName(String cwd) {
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
    await controller.ensureHistoryLoaded(source.id);
    if (!mounted || controller.recordById(source.id) != source) return;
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
    await _createConversationFlow(
      cwd: source.projectless ? null : source.cwd,
      preset: preset,
    );
  }

  Future<void> _editQueued(String id, String promptId) async {
    try {
      await controller.returnQueuedToDraft(id, promptId);
      if (mounted) _focusThread(id);
    } catch (error) {
      if (mounted) _showSnack(workbenchError(error));
    }
  }

  Future<void> _sendFromComposer(
    String conversationId, {
    bool parseCommands = true,
  }) async {
    final text = controller.draftFor(conversationId);
    final attachments = controller.attachmentsFor(conversationId);
    if (text.trim().isEmpty && attachments.isEmpty) return;
    if (parseCommands &&
        attachments.isEmpty &&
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
    // The command path already reported the concrete refusal (no history,
    // unsupported command or pending handoff). Keep that notice on screen.
    if (await submitted ||
        !mounted ||
        attachments.isEmpty && DesktopHandoff.compactFocus(text) != null) {
      return;
    }
    final record = controller.recordById(conversationId);
    if (record == null ||
        (controller.selectedConversationId != conversationId &&
            controller.sideConversation?.id != conversationId) ||
        _errorMessageFor(record, controller.runtime.lookup(conversationId)) !=
            null) {
      return;
    }
    if (controller.draftFor(conversationId).isNotEmpty ||
        controller.attachmentsFor(conversationId).isNotEmpty) {
      _showSnack('消息未发出，草稿已保留');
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
  final bool loginRequired;
  final VoidCallback? onFreshStart;

  const _ErrorBanner({
    required this.message,
    required this.onRetry,
    required this.onProvider,
    required this.carryHistory,
    required this.loginRequired,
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
          child: Text(
            loginRequired ? '去登录' : '切换提供商',
            style: const TextStyle(fontSize: 12),
          ),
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
