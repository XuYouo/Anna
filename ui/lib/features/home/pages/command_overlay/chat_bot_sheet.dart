import 'dart:async';

import 'package:ui/features/home/pages/common/chat_attachment_picker.dart';
import 'package:flutter/material.dart';
import 'package:ui/chat/messages/chat_attachments.dart';
import 'package:ui/l10n/legacy_text_localizer.dart';
import 'package:ui/chat/messages/chat_link_previews.dart';
import 'package:ui/chat/messages/observable_chat_message_list.dart';
import 'package:ui/models/chat_message_model.dart';
import 'package:ui/models/conversation_model.dart';

import 'package:ui/chat/composer/chat_input_area.dart';

import 'package:ui/services/agent_runtime_service.dart';
import 'package:ui/features/home/pages/command_overlay/services/manual_recording_flow_controller.dart';
import 'package:ui/features/home/pages/command_overlay/services/manual_recording_result_card.dart';
import 'package:ui/features/task/run_log/omniflow_tool_client.dart';
import 'package:ui/features/home/pages/chat/utils/deep_thinking_persistence.dart';
import 'package:ui/features/home/pages/chat/utils/keyboard_inset_motion_tracker.dart';
import 'package:ui/chat/timeline/chat_message_list.dart';
import 'package:ui/chat/widgets/chat_empty_greeting.dart';
import 'package:ui/services/storage_service.dart';
import 'package:ui/services/screen_dialog_service.dart';
import 'package:ui/services/conversation_service.dart';
import 'package:ui/services/conversation_history_service.dart';
import 'package:ui/services/scene_model_config_service.dart';
import 'package:ui/services/home_greeting_settings_service.dart';
import 'package:ui/widgets/ai_generated_badge.dart';
import 'package:ui/constants/openclaw/openclaw_keys.dart';
import 'package:ui/utils/ui.dart';
import 'package:ui/chat/runtime/chat_conversation_runtime_coordinator.dart';
import 'package:ui/theme/theme_context.dart';
import 'package:ui/widgets/omni_glass.dart';
import 'package:ui/widgets/flclash/liquid_glass.dart';
import 'package:ui/widgets/omni_sheet_motion.dart';

const String kChatResumeAfterAuthKey = 'chat_resume_after_auth';

/// 启动场景类型
enum ChatBotLaunchScene {
  /// 普通场景
  normal,

  /// 总结场景
  summary,

  /// 授权后恢复场景
  resumeAfterAuth,
}

class ChatBotSheet extends StatefulWidget {
  final String? initialMessage;
  final String agentId;
  final List<Map<String, dynamic>> initialAttachments;

  /// 启动场景，用于控制是否加载之前保存的上下文
  final ChatBotLaunchScene launchScene;
  final bool? openClawEnabled;

  const ChatBotSheet({
    super.key,
    this.initialMessage,
    this.agentId = 'xiaowan-acp',
    this.initialAttachments = const [],
    this.launchScene = ChatBotLaunchScene.normal,
    this.openClawEnabled,
  });

  @override
  State<ChatBotSheet> createState() => _ChatBotSheetState();
}

class _ChatBotSheetState extends State<ChatBotSheet>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  final TextEditingController _messageController = TextEditingController();
  final ScrollController _messageScrollController = ScrollController();
  final DraggableScrollableController _sheetController =
      DraggableScrollableController();
  late final _sheetElastic = OmniSheetElasticController(this);
  // Before admission the sheet holds the user's draft. From admission on
  // this references the coordinator's observable list, including on follow-up.
  List<ChatMessageModel> _messages = [];
  final FocusNode _inputFocusNode = FocusNode();
  final GlobalKey<ChatInputAreaState> _chatInputAreaKey =
      GlobalKey<ChatInputAreaState>();
  final KeyboardInsetMotionTracker _emptyGreetingKeyboardLiftTracker =
      KeyboardInsetMotionTracker();
  final List<ChatInputAttachment> _pendingAttachments = <ChatInputAttachment>[];

  bool _isAiResponding = false;
  bool _isPopupVisible = false;

  String? _currentDispatchTurnId;
  String? _acpSessionId;
  String? _acpPromptId;
  String get _activeAcpAgentId => widget.agentId;
  bool _closeRequested = false;
  bool _cancelRequested = false;
  bool _acpCloseStarted = false;
  ChatAgentEventProjection? _lastAgentEventProjection;
  final ChatConversationRuntimeCoordinator _runtimeCoordinator =
      ChatConversationRuntimeCoordinator.instance;
  static const String _runtimeMode = 'command_overlay';

  // OpenClaw 配置与开关
  bool _openClawEnabled = false;
  String _openClawBaseUrl = '';
  String _openClawToken = '';
  String _openClawUserId = '';
  bool _showSlashCommandPanel = false;
  bool _openClawPanelExpanded = false;
  final TextEditingController _openClawBaseUrlController =
      TextEditingController();
  final TextEditingController _openClawTokenController =
      TextEditingController();
  final TextEditingController _openClawUserIdController =
      TextEditingController();
  final GlobalKey _openClawPanelKey = GlobalKey();
  final GlobalKey _inputAreaKey = GlobalKey();
  double _inputAreaHeight = 0;

  // 控制输入框显示/隐藏
  bool _isInputAreaVisible = true;

  // 对话持久化相关
  int? _currentConversationId;
  ConversationModel? _currentConversation;

  @override
  void initState() {
    super.initState();

    WidgetsBinding.instance.addObserver(this);
    HomeGreetingSettingsService.notifier.addListener(
      _handleHomeGreetingSettingsChanged,
    );
    unawaited(HomeGreetingSettingsService.load());
    _inputFocusNode.addListener(_onFocusChange);
    _messageController.addListener(_handleSlashCommandInput);
    _openClawEnabled = widget.openClawEnabled ?? _openClawEnabled;
    _loadOpenClawConfig();

    // 根据启动场景处理上下文
    if (widget.launchScene == ChatBotLaunchScene.summary) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _addLoadingMessage();
      });
    } else if (widget.launchScene == ChatBotLaunchScene.resumeAfterAuth) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _closeRequested) return;
        _restoreAuthorizationDraft();
      });
    } else {
      // A fresh command supersedes a pending authorization draft.
      StorageService.remove(kChatResumeAfterAuthKey);

      // 如果有初始文本或附件，立即发送
      final hasInitialPayload =
          (widget.initialMessage?.trim().isNotEmpty ?? false) ||
          widget.initialAttachments.isNotEmpty;
      if (hasInitialPayload) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || _closeRequested) return;
          _pendingAttachments
            ..clear()
            ..addAll(_chatInputAttachmentsFromMaps(widget.initialAttachments));
          _sendMessage(text: widget.initialMessage ?? '');
        });
      }
    }

    // 页面关闭回调
    ScreenDialogService.setOnBeforeCloseChatBotDialog(_onDialogClose);

    _runtimeCoordinator.ensureInitialized();
    // The shared coordinator is the only native ACP event consumer. Attaching
    // a sheet observes fresh presentation metadata without replaying an event.
    _lastAgentEventProjection = _runtimeCoordinator.latestAgentEventProjection;
    _runtimeCoordinator.addListener(_handleRuntimeCoordinatorChanged);
  }

  Future<void> _loadOpenClawConfig() async {
    try {
      final enabled =
          widget.openClawEnabled ??
          (StorageService.getBool(kOpenClawEnabledKey, defaultValue: false) ??
              false);
      final baseUrl =
          StorageService.getString(kOpenClawBaseUrlKey, defaultValue: '') ?? '';
      final token =
          StorageService.getString(kOpenClawTokenKey, defaultValue: '') ?? '';
      final userId =
          StorageService.getString(kOpenClawUserIdKey, defaultValue: '') ?? '';
      final effectiveEnabled = enabled && baseUrl.trim().isNotEmpty;
      if (enabled && !effectiveEnabled) {
        await StorageService.setBool(kOpenClawEnabledKey, false);
      }
      if (!mounted) return;
      setState(() {
        _openClawEnabled = effectiveEnabled;
        _openClawBaseUrl = baseUrl;
        _openClawToken = token;
        _openClawUserId = userId;
      });
      await _ensureOpenClawUserId();
    } catch (e) {
      debugPrint('加载OpenClaw配置失败: $e');
    }
  }

  Future<void> _ensureOpenClawUserId() async {
    if (_openClawUserId.isNotEmpty) return;
    final existing =
        StorageService.getString(kOpenClawUserIdKey, defaultValue: '') ?? '';
    if (existing.isNotEmpty) {
      if (!mounted) return;
      setState(() => _openClawUserId = existing);
      return;
    }
    final generated = DateTime.now().microsecondsSinceEpoch.toString();
    await StorageService.setString(kOpenClawUserIdKey, generated);
    if (!mounted) return;
    setState(() => _openClawUserId = generated);
  }

  Future<void> _setOpenClawEnabled(bool enabled) async {
    if (enabled && _openClawBaseUrl.trim().isEmpty) {
      AppToast.show(
        LegacyTextLocalizer.isEnglish
            ? 'Please configure OpenClaw first using /openclaw'
            : '请先使用 /openclaw 配置 OpenClaw',
      );
      _showOpenClawCommandPanel(expand: true);
      return;
    }
    if (!mounted) return;
    setState(() => _openClawEnabled = enabled);
    await StorageService.setBool(kOpenClawEnabledKey, enabled);
  }

  void _showSnackBar(String message) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.hideCurrentSnackBar();
    messenger?.showSnackBar(
      SnackBar(
        content: Text(message),
        duration: const Duration(milliseconds: 1200),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  void _handleSlashCommandInput() {
    final text = _messageController.text.trimLeft();
    final shouldShow = text.startsWith('/');
    if (!mounted) return;
    if (shouldShow != _showSlashCommandPanel) {
      setState(() {
        _showSlashCommandPanel = shouldShow;
        if (!shouldShow) {
          _openClawPanelExpanded = false;
        }
      });
    }
  }

  void _showOpenClawCommandPanel({bool expand = false}) {
    if (!mounted) return;
    setState(() {
      _showSlashCommandPanel = true;
      _openClawPanelExpanded = expand;
      if (expand) {
        _openClawBaseUrlController.text = _openClawBaseUrl;
        _openClawTokenController.text = _openClawToken;
        _openClawUserIdController.text = _openClawUserId;
      }
    });
  }

  void _hideSlashCommandPanel() {
    if (!mounted) return;
    setState(() {
      _showSlashCommandPanel = false;
      _openClawPanelExpanded = false;
    });
  }

  bool _isPointerInside(GlobalKey key, Offset position) {
    final context = key.currentContext;
    if (context == null) return false;
    final renderBox = context.findRenderObject() as RenderBox?;
    if (renderBox == null || !renderBox.hasSize) return false;
    final offset = renderBox.localToGlobal(Offset.zero);
    final rect = offset & renderBox.size;
    return rect.contains(position);
  }

  Future<void> _handleOutsideTap(Offset position) async {
    if (!_showSlashCommandPanel && !_openClawPanelExpanded) return;
    if (_isPointerInside(_openClawPanelKey, position) ||
        _isPointerInside(_inputAreaKey, position)) {
      return;
    }
    if (_openClawPanelExpanded) {
      await _applyOpenClawConfig(
        baseUrl: _openClawBaseUrlController.text.trim(),
        token: _openClawTokenController.text.trim(),
        userId: _openClawUserIdController.text.trim(),
        enable: _openClawEnabled,
      );
    }
    _hideSlashCommandPanel();
  }

  Future<void> _startManualRecordingFromCommandPanel() async {
    _messageController.clear();
    _hideSlashCommandPanel();
    await _startManualRecordingCommand('/record');
  }

  Future<void> _applyOpenClawConfig({
    required String baseUrl,
    required String token,
    String? userId,
    bool enable = true,
  }) async {
    await StorageService.setString(kOpenClawBaseUrlKey, baseUrl);
    await StorageService.setString(kOpenClawTokenKey, token);
    if (userId != null && userId.isNotEmpty) {
      await StorageService.setString(kOpenClawUserIdKey, userId);
    }
    if (!mounted) return;
    setState(() {
      _openClawBaseUrl = baseUrl;
      _openClawToken = token;
      if (userId != null && userId.isNotEmpty) {
        _openClawUserId = userId;
      }
      _openClawEnabled = enable && baseUrl.trim().isNotEmpty;
    });
    await StorageService.setBool(kOpenClawEnabledKey, _openClawEnabled);
    await _ensureOpenClawUserId();
  }

  Future<bool> _tryHandleSlashCommand(String messageText) async {
    final trimmed = messageText.trim();
    if (!trimmed.startsWith('/')) return false;

    if (trimmed == '/record') {
      await _startManualRecordingFromCommandPanel();
      return true;
    }

    if (!trimmed.startsWith('/openclaw')) {
      _showSnackBar(
        LegacyTextLocalizer.isEnglish
            ? 'Unknown command, please use /openclaw'
            : '未知指令，请使用 /openclaw',
      );
      return true;
    }

    final parts = trimmed.split(RegExp(r'\\s+'));
    if (parts.length < 2) {
      _showSnackBar(
        LegacyTextLocalizer.isEnglish
            ? 'Format: /openclaw <baseurl> --token <token> <userid>'
            : '格式: /openclaw <baseurl> --token <token> <userid>',
      );
      return true;
    }

    final baseUrl = parts[1];
    final tokenIndex = parts.indexOf('--token');
    if (tokenIndex == -1) {
      _showSnackBar(
        LegacyTextLocalizer.isEnglish
            ? 'Please include --token explicitly in the command'
            : '请在命令中显式包含 --token',
      );
      return true;
    }
    String token = '';
    String? userId;
    if (tokenIndex + 1 < parts.length) {
      token = parts[tokenIndex + 1];
    }
    if (token == '-' || token == 'null') {
      token = '';
    }
    if (tokenIndex + 2 < parts.length) {
      userId = parts[tokenIndex + 2];
    }

    if (baseUrl.trim().isEmpty) {
      _showSnackBar(
        LegacyTextLocalizer.isEnglish
            ? 'OpenClaw baseurl cannot be empty'
            : 'OpenClaw baseurl 不能为空',
      );
      return true;
    }

    await _applyOpenClawConfig(
      baseUrl: baseUrl.trim(),
      token: token.trim(),
      userId: userId?.trim(),
      enable: true,
    );
    _messageController.clear();
    _inputFocusNode.unfocus();
    _hideSlashCommandPanel();
    _showSnackBar(
      LegacyTextLocalizer.isEnglish
          ? 'OpenClaw configured and enabled'
          : 'OpenClaw 已配置并启用',
    );
    return true;
  }

  /// 保存对话到数据库，用于持久化对话历史
  Future<void> _saveConversationToDb({bool markComplete = false}) async {
    if (_messages.isEmpty) return;

    try {
      final now = DateTime.now().millisecondsSinceEpoch;
      final lastMessage = _messages.first.text ?? '';
      final messageCount = _messages.length;
      final thinkingCards = _messages
          .where(
            (item) =>
                item.type == 2 && item.cardData?['type'] == 'deep_thinking',
          )
          .toList(growable: false);

      final firstUserMessage = _messages.firstWhere(
        (m) => m.user == 1,
        orElse: () => ChatMessageModel.userMessage(
          LegacyTextLocalizer.isEnglish ? "New conversation" : "新对话",
        ),
      );
      final userText =
          firstUserMessage.text ??
          (LegacyTextLocalizer.isEnglish ? 'New conversation' : '新对话');
      final title = userText.length > 20
          ? '${userText.substring(0, 20)}...'
          : userText;

      String? summary;

      if (_currentConversationId == null) {
        final newId = await ConversationService.createConversation(
          title: title,
          summary: summary,
          mode: ConversationMode.agent,
          agentId: widget.agentId,
        );
        if (newId != null) {
          _currentConversationId = newId;
          _currentConversation = ConversationModel(
            id: newId,
            mode: ConversationMode.agent,
            agentId: widget.agentId,
            title: title,
            summary: summary,
            status: 0,
            lastMessage: lastMessage,
            messageCount: messageCount,
            createdAt: now,
            updatedAt: now,
          );
          debugPrint('[ChatBotSheet] 创建对话成功，ID: $newId');
        }
      }

      if (_currentConversationId != null) {
        await ConversationService.setCurrentConversationId(
          _currentConversationId,
        );
        await ConversationHistoryService.saveCurrentConversationId(
          _currentConversationId,
        );
        final baseConversation =
            _currentConversation ??
            ConversationModel(
              id: _currentConversationId!,
              mode: ConversationMode.agent,
              agentId: widget.agentId,
              title: title,
              summary: summary,
              status: 0,
              lastMessage: lastMessage,
              messageCount: messageCount,
              createdAt: now,
              updatedAt: now,
            );

        final updatedConversation = baseConversation.copyWith(
          summary: summary ?? baseConversation.summary,
          lastMessage: lastMessage,
          messageCount: messageCount,
          updatedAt: now,
        );

        await ConversationService.updateConversation(
          updatedConversation,
          preserveLatestMetadata: true,
        );
        _currentConversation = updatedConversation;
        for (final message in thinkingCards) {
          final cardData = message.cardData;
          if (cardData == null) continue;
          await ConversationHistoryService.upsertConversationUiCard(
            _currentConversationId!,
            entryId: message.id,
            cardData: buildPersistentDeepThinkingCardData(
              Map<String, dynamic>.from(cardData),
            ),
            createdAtMillis: message.createAt.millisecondsSinceEpoch,
          );
        }

        if (markComplete) {
          await ConversationService.completeConversation(
            _currentConversationId!,
          );
        }
      }
    } catch (e) {
      debugPrint('[ChatBotSheet] 保存对话到数据库失败: $e');
    }
  }

  Future<void> _restoreAuthorizationDraft() async {
    try {
      final resumeData = StorageService.getJson<Map<String, dynamic>>(
        kChatResumeAfterAuthKey,
      );
      if (resumeData == null) return;

      final timestamp = resumeData['timestamp'] as int? ?? 0;
      final now = DateTime.now().millisecondsSinceEpoch;
      if (timestamp > 0 && now - timestamp > 30 * 60 * 1000) return;

      final rawMessages = (resumeData['messages'] as List?) ?? const [];
      final prompt = (resumeData['prompt'] as String?) ?? '';

      if (rawMessages.isNotEmpty) {
        final loaded = rawMessages
            .map(
              (e) => ChatMessageModel.fromJson(
                Map<String, dynamic>.from(e as Map),
              ),
            )
            .toList();
        setState(() {
          _messages
            ..clear()
            ..addAll(loaded);
        });
      }

      // Old authorization drafts have no ACP reservation. Restore the
      // editor and leave the next submission to the user.
      if (prompt.isNotEmpty) {
        _messageController.value = TextEditingValue(
          text: prompt,
          selection: TextSelection.collapsed(offset: prompt.length),
        );
      }
    } catch (e) {
      debugPrint('加载授权恢复数据失败: $e');
    } finally {
      await StorageService.remove(kChatResumeAfterAuthKey);
    }
  }

  void _onDialogClose() {
    _closeRequested = true;
    final hasLiveTurn = _hasLiveAcpTurn;
    unawaited(_closeAcpLifecycle());
    // Closing the presentation is not proof that an ACP turn completed. A
    // cancelled/unfinished turn remains an active conversation; only an ACP
    // terminal event (or an explicit user cancellation) may complete it.
    if (_currentConversationId != null) {
      unawaited(_saveConversationToDb(markComplete: !hasLiveTurn));
    }
  }

  @override
  void didChangeMetrics() {
    super.didChangeMetrics();
    _syncEmptyGreetingKeyboardLiftFromView();
  }

  void _syncEmptyGreetingKeyboardLiftFromView() {
    if (!mounted) return;
    final view = View.of(context);
    final bottomInset = view.viewInsets.bottom / view.devicePixelRatio;
    if (_emptyGreetingKeyboardLiftTracker.update(bottomInset)) {
      setState(() {});
    }
  }

  void _handleHomeGreetingSettingsChanged() {
    if (!mounted) return;
    setState(() {});
  }

  void _applyHomeQuickPrompt(HomeQuickPrompt prompt) {
    final text = prompt.resolvePrompt(context).trim();
    if (text.isEmpty) {
      return;
    }
    _messageController.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    _handleSlashCommandInput();
    _inputFocusNode.requestFocus();
  }

  @override
  void dispose() {
    _closeRequested = true;
    unawaited(_closeAcpLifecycle());
    WidgetsBinding.instance.removeObserver(this);
    HomeGreetingSettingsService.notifier.removeListener(
      _handleHomeGreetingSettingsChanged,
    );
    _messageController.removeListener(_handleSlashCommandInput);
    _messageController.dispose();
    _messageScrollController.dispose();
    _sheetElastic.dispose();
    _sheetController.dispose();
    _inputFocusNode.dispose();
    _openClawBaseUrlController.dispose();
    _openClawTokenController.dispose();
    _openClawUserIdController.dispose();
    _runtimeCoordinator.removeListener(_handleRuntimeCoordinatorChanged);
    ScreenDialogService.setOnBeforeCloseChatBotDialog(null);
    final conversationId = _currentConversationId;
    if (conversationId != null) {
      _runtimeCoordinator.discardConversationRuntime(
        conversationId: conversationId,
        mode: _runtimeMode,
      );
    }
    super.dispose();
  }

  bool get _hasLiveAcpTurn => _currentDispatchTurnId != null || _isAiResponding;

  /// Close the ACP resources owned by this short-lived presentation. The
  /// session id is obtained from `session/new` before `session/prompt`, so a
  /// close can cancel the official ACP turn instead of only clearing Flutter
  /// state. If close races session creation, `_tryAgentFlow` repeats this
  /// check after `session/new` and closes the session there.
  Future<void> _closeAcpLifecycle() async {
    final sessionId = _acpSessionId?.trim();
    final conversationId = _currentConversationId;
    if (conversationId == null) {
      return;
    }
    if (_acpCloseStarted) return;
    _acpCloseStarted = true;
    if (sessionId != null && sessionId.isNotEmpty) {
      try {
        await AgentRuntimeService.closeSession(
          agentId: widget.agentId,
          sessionId: sessionId,
          conversationId: conversationId,
        );
      } catch (error) {
        _acpCloseStarted = false;
        debugPrint('关闭 ACP 会话失败: $error');
        if (mounted && !_closeRequested) {
          showToast(
            formatAgentRuntimeErrorForUser(error),
            type: ToastType.error,
          );
        }
      }
    }
  }

  /// Waits for the ACP cancellation request to settle, then mirrors the
  /// coordinator projection. The original prompt response owns the terminal
  /// state; the cancellation acknowledgement cannot end the turn.
  Future<void> _finishAcpCancellationPresentation() async {
    try {
      await AgentRuntimeService.cancelPrompt(
        agentId: widget.agentId,
        sessionId: _acpSessionId,
        conversationId: _currentConversationId,
        promptId: _acpPromptId,
        runId: _currentDispatchTurnId,
      );
    } catch (error) {
      _cancelRequested = false;
      debugPrint('ACP cancellation failed: $error');
      if (mounted) {
        showToast(formatAgentRuntimeErrorForUser(error), type: ToastType.error);
      }
      return;
    }
    if (!mounted) return;
    final conversationId = _currentConversationId;
    final runtime = conversationId == null
        ? null
        : _runtimeCoordinator.runtimeFor(
            conversationId: conversationId,
            mode: _runtimeMode,
          );
    if (runtime?.isAiResponding == true) {
      // The Agent may still send final updates before PromptResponse.
      debugPrint('ACP cancellation returned before prompt response');
      return;
    }
    _resetDispatchState();
    if (mounted) {
      setState(() {
        _isAiResponding = false;
        _isInputAreaVisible = true;
      });
    }
  }

  void _onFocusChange() {
    if (!mounted) return;
    setState(() {});
  }

  void _updateInputAreaMetrics() {
    final context = _inputAreaKey.currentContext;
    if (context == null) return;
    final renderBox = context.findRenderObject() as RenderBox?;
    if (renderBox == null || !renderBox.hasSize) return;
    final height = renderBox.size.height;
    if (height != _inputAreaHeight && mounted) {
      setState(() {
        _inputAreaHeight = height;
      });
    }
  }

  void _onInputHeightChanged(double height) {
    if (height == _inputAreaHeight || !mounted) return;
    setState(() {
      _inputAreaHeight = height;
    });
  }

  /// 添加loading消息
  void _addLoadingMessage() {
    final loadingId = '${DateTime.now().millisecondsSinceEpoch}-loading';
    setState(() {
      _messages.insert(
        0,
        ChatMessageModel(
          id: loadingId,
          type: 1,
          user: 2, // AI消息
          content: {'text': '', 'id': loadingId},
          isLoading: true,
        ),
      );
    });
  }

  Future<void> _syncMessageLinkPreviews(String messageId) {
    final startingId = _currentConversationId;
    return syncChatLinkPreviews(
      messageId: messageId,
      includeReplies: true,
      currentMessages: () =>
          mounted &&
              (startingId == null || startingId == _currentConversationId)
          ? _messages
          : null,
      replace: (index, message) {
        if (_messages is ObservableChatMessageList) {
          _messages[index] = message;
        } else {
          setState(() => _messages[index] = message);
        }
      },
      persist: () async {
        final id = _currentConversationId;
        if (id == null) return;
        await _runtimeCoordinator.persistConversationMessageSnapshot(
          conversationId: id,
          mode: _runtimeMode,
          messages: _messages,
          conversation: _currentConversation,
        );
      },
    );
  }

  /// 重置dispatch状态
  void _resetDispatchState() {
    final conversationId = _currentConversationId;
    if (conversationId != null) {
      _runtimeCoordinator.clearConversationRuntimeSession(
        conversationId: conversationId,
        mode: _runtimeMode,
      );
    }
    _currentDispatchTurnId = null;
    _acpPromptId = null;
  }

  Future<void> _sendMessage({String? text}) async {
    final messageText = text ?? _messageController.text.trim();
    final hasAttachments = _pendingAttachments.isNotEmpty;
    if ((messageText.isEmpty && !hasAttachments) || _isAiResponding) return;

    final handledSlash = await _tryHandleSlashCommand(messageText);
    if (handledSlash || !mounted || _closeRequested || _isAiResponding) return;

    if (hasAttachments == false &&
        ManualRecordingFlowController.isCommand(messageText)) {
      await _startManualRecordingCommand(messageText);
      return;
    }

    _inputFocusNode.unfocus();
    final attachments = _pendingAttachments
        .map((item) => item.toMap())
        .toList(growable: false);
    final prompt = buildChatPromptContent(
      messageText,
      attachments,
      explicitPathsOnly: true,
    );
    final submitted = _addUserMessage(messageText, attachments: attachments);
    final aiMessageId = submitted.aiMessageId;
    await _saveConversationToDb();
    if (!mounted || _closeRequested) return;
    final handled = await _tryAgentFlow(aiMessageId, prompt);
    if (!handled &&
        mounted &&
        !_closeRequested &&
        _currentDispatchTurnId == aiMessageId) {
      _showAcpStartError(
        aiMessageId,
        LegacyTextLocalizer.isEnglish
            ? 'Failed to start unified Agent. Please check model provider and scene model config.'
            : '统一 Agent 启动失败，请检查模型提供商与场景模型配置。',
      );
    }
  }

  Future<void> _startManualRecordingCommand(String messageText) async {
    await ManualRecordingFlowController.start(
      context: context,
      inputFocusNode: _inputFocusNode,
      userMessageText: messageText,
      recordDebugScreenshots: true,
      isMounted: () => mounted,
      addUserMessage: (text) {
        final ids = _addUserMessage(text);
        setState(() {
          _messages.insert(
            0,
            ChatMessageModel.assistantMessage(
              '',
              id: ids.aiMessageId,
              isLoading: true,
            ),
          );
        });
        return ManualRecordingFlowMessageIds(
          userMessageId: ids.userMessageId,
          aiMessageId: ids.aiMessageId,
        );
      },
      afterUserMessageAdded: (_) => _saveConversationToDb(),
      insertResultMessage: (messageId, result) {
        if (!mounted) return;
        final index = _messages.indexWhere(
          (message) => message.id == messageId,
        );
        final text = _manualRecordingResultText(result);
        final card = buildManualRecordingResultCard(
          messageId: messageId,
          result: result,
          summary: text,
        );
        setState(() {
          if (index == -1) {
            _messages.insert(0, card);
          } else {
            _messages[index] = card;
          }
        });
        unawaited(_saveConversationToDb(markComplete: true));
      },
      onFinally: () {
        if (!mounted) return;
        setState(() => _isAiResponding = false);
      },
    );
  }

  String _manualRecordingResultText(Map<String, dynamic> result) {
    if (result['success'] == true) {
      return hasOmniFlowRegisteredFunction(result)
          ? '手动录制完成，复用指令已保存'
          : '手动录制完成，RunLog 已保存；复用指令生成失败';
    }
    final error = result['error_message']?.toString().trim() ?? '';
    return error.isEmpty ? '手动录制失败' : '手动录制失败：$error';
  }

  ({String userMessageId, String aiMessageId}) _addUserMessage(
    String text, {
    List<Map<String, dynamic>> attachments = const [],
  }) {
    final timestamp = DateTime.now().millisecondsSinceEpoch.toString();
    final userMessageId = '$timestamp-user';
    final aiMessageId = '$timestamp-ai';
    final content = <String, dynamic>{'text': text, 'id': userMessageId};
    if (attachments.isNotEmpty) {
      content['attachments'] = attachments;
    }

    setState(() {
      _messages.insert(
        0,
        ChatMessageModel(id: userMessageId, type: 1, user: 1, content: content),
      );
      _pendingAttachments.clear();
      _messageController.clear();
      _isAiResponding = true;
    });
    _syncMessageLinkPreviews(userMessageId);

    return (userMessageId: userMessageId, aiMessageId: aiMessageId);
  }

  Future<bool> _tryAgentFlow(
    String aiMessageId,
    ChatPromptContent prompt,
  ) async {
    final conversationId = _currentConversationId;
    try {
      setState(() {
        _currentDispatchTurnId = aiMessageId;
      });
      _cancelRequested = false;

      if (conversationId == null) {
        throw StateError('conversationId is not ready');
      }
      final runtime = _runtimeCoordinator.ensureEphemeralRuntime(
        conversationId: conversationId,
        mode: _runtimeMode,
        initialMessages: _messages,
        conversation: _currentConversation,
      );
      _runtimeCoordinator.replaceConversationSnapshot(
        conversationId: conversationId,
        mode: _runtimeMode,
        messages: _messages,
        conversation: _currentConversation,
        isAiResponding: true,
        currentDispatchTurnId: aiMessageId,
      );
      _messages = runtime.messages;
      // The command overlay is another ACP entry point, not a separate
      // lifecycle. Admit the logical turn through the shared coordinator
      // before any status/session await so early events and failure cleanup
      // have one task binding.
      _runtimeCoordinator.beginAcpTurn(
        taskId: aiMessageId,
        conversationId: conversationId,
        mode: _runtimeMode,
      );
      final catalog = await SceneModelConfigService.getSceneCatalog();
      final dispatchScene = catalog
          .where((item) => item.sceneId == 'scene.dispatch.model')
          .firstOrNull;
      if (!_canContinueAcpTurn(aiMessageId)) return false;
      // ACP separates session ownership from prompt execution. Reserve the
      // session first so cancellation and late-event attribution have a
      // stable official identity before the potentially long prompt call.
      final sessionResponse = await AgentRuntimeService.newSession(
        agentId: widget.agentId,
        conversationId: conversationId,
        model: dispatchScene?.effectiveModel.trim(),
        conversationMode: ConversationMode.agent.storageValue,
      );
      _acpSessionId =
          (sessionResponse['sessionId'] ?? sessionResponse['threadId'])
              ?.toString()
              .trim();
      if ((_acpSessionId ?? '').isEmpty) {
        throw StateError('ACP did not return a session id');
      }
      // A stop may have arrived while session/new was pending. Its earlier
      // cleanup did not own this newly returned session.
      _acpCloseStarted = false;
      if (!_canContinueAcpTurn(aiMessageId)) {
        await _closeAcpLifecycle();
        return false;
      }

      if (!_runtimeCoordinator.bindAcpSession(
        taskId: aiMessageId,
        conversationId: conversationId,
        mode: _runtimeMode,
        sessionId: _acpSessionId!,
      )) {
        // The coordinator may have released this reservation while the
        // session was being created, before the sheet received an update.
        await _closeAcpLifecycle();
        return false;
      }

      final response = await AgentRuntimeService.promptSession(
        sessionId: _acpSessionId,
        conversationId: conversationId,
        requestId: aiMessageId,
        agentId: widget.agentId,
        text: prompt.text,
        attachments: prompt.attachments,
        model: dispatchScene?.effectiveModel.trim(),
        conversationMode: ConversationMode.agent.storageValue,
      );
      final responseSessionId =
          (response['sessionId'] ?? response['threadId'] ?? _acpSessionId)
              ?.toString()
              .trim();
      final responsePromptId = (response['promptId'] ?? response['turnId'])
          ?.toString()
          .trim();
      final result = _runtimeCoordinator.applyAcpPromptResponse(
        taskId: aiMessageId,
        conversationId: conversationId,
        mode: _runtimeMode,
        sessionId: responseSessionId,
        turnId: responsePromptId,
        stopReason:
            response['stopReason']?.toString() ??
            response['status']?.toString(),
        error: response['error']?.toString(),
        conversation: _currentConversation,
      );
      if (result.handled) {
        _acpSessionId = responseSessionId;
        _acpPromptId = responsePromptId;
        _syncAcpRuntimePresentation(conversationId);
      }
      return true;
    } catch (e) {
      final conversationId = _currentConversationId;
      final runtime = conversationId == null
          ? null
          : _runtimeCoordinator.runtimeFor(
              conversationId: conversationId,
              mode: _runtimeMode,
            );
      if (conversationId != null && runtime?.isAiResponding == true) {
        final result = _runtimeCoordinator.applyAcpPromptResponse(
          taskId: aiMessageId,
          conversationId: conversationId,
          mode: _runtimeMode,
          sessionId: runtime?.activeAcpSessionId ?? _acpSessionId,
          turnId: runtime?.activeAcpTurnId ?? _acpPromptId,
          stopReason: 'error',
          error: e.toString(),
          conversation: _currentConversation,
        );
        if (result.handled) {
          _syncAcpRuntimePresentation(conversationId);
        }
      }
      debugPrint('Agent flow error: $e');
      return false;
    } finally {
      if (conversationId != null) {
        // If preparation stopped before session/prompt, there is no ACP
        // PromptResponse to await. Release only this host reservation. For
        // submitted prompts, the response/error above has already reduced it.
        _runtimeCoordinator.unregisterTask(
          aiMessageId,
          conversationId: conversationId,
          mode: _runtimeMode,
        );
        if (_currentDispatchTurnId == aiMessageId) {
          _syncAcpRuntimePresentation(conversationId);
        }
      }
    }
  }

  bool _canContinueAcpTurn(String taskId) =>
      mounted &&
      !_closeRequested &&
      !_cancelRequested &&
      _currentDispatchTurnId == taskId;

  void _handleRuntimeCoordinatorChanged() {
    final projection = _runtimeCoordinator.latestAgentEventProjection;
    if (identical(projection, _lastAgentEventProjection)) return;
    _lastAgentEventProjection = projection;
    final conversationId = projection?.conversationId;
    if (!mounted ||
        projection == null ||
        projection.mode != _runtimeMode ||
        _currentDispatchTurnId == null ||
        conversationId == null ||
        conversationId != _currentConversationId ||
        !projection.result.handled) {
      return;
    }
    final eventTurnId =
        projection.result.turnId ??
        projection.event['turnId']?.toString().trim();
    if (eventTurnId != null && eventTurnId.isNotEmpty) {
      _acpPromptId = eventTurnId;
    }
    _syncAcpRuntimePresentation(conversationId);
  }

  void _syncAcpRuntimePresentation(int conversationId) {
    if (!mounted || conversationId != _currentConversationId) return;
    final runtime = _runtimeCoordinator.runtimeFor(
      conversationId: conversationId,
      mode: _runtimeMode,
    );
    if (runtime == null) return;
    // Deltas already reach mounted rows through the observable transcript.
    // Rebuild the sheet only when its controls or conversation change.
    if (identical(_messages, runtime.messages) &&
        _isAiResponding == runtime.isAiResponding &&
        _currentDispatchTurnId == runtime.currentDispatchTurnId) {
      return;
    }
    setState(() {
      _messages = runtime.messages;
      _isAiResponding = runtime.isAiResponding;
      _currentDispatchTurnId = runtime.currentDispatchTurnId;
    });
    if (runtime.isAiResponding) return;
    // Resolve complete reply links once. Earlier turns are already persisted.
    for (final message in _messages) {
      if (message.user == 1) break;
      if (message.user == 2 && message.text?.trim().isNotEmpty == true) {
        unawaited(_syncMessageLinkPreviews(message.id));
      }
    }
    unawaited(_saveConversationToDb());
  }

  Future<void> _pickAttachments() async {
    try {
      final files = await pickChatAttachments(fromOverlay: true);
      if (files.isEmpty || !mounted) return;
      setState(() => addPickedChatAttachments(_pendingAttachments, files));
    } catch (e) {
      if (mounted) _showSnackBar('添加附件失败：$e');
    }
  }

  void _removePendingAttachment(String id) {
    if (!mounted) return;
    setState(() {
      _pendingAttachments.removeWhere((item) => item.id == id);
    });
  }

  List<ChatInputAttachment> _chatInputAttachmentsFromMaps(
    List<Map<String, dynamic>> rawAttachments,
  ) {
    return rawAttachments
        .map((item) {
          final path = (item['path'] as String? ?? '').trim();
          final name = (item['name'] as String? ?? '').trim();
          final mimeType = item['mimeType'] as String?;
          final size = item['size'];
          return ChatInputAttachment(
            id: (item['id'] as String? ?? '').trim().isNotEmpty
                ? (item['id'] as String).trim()
                : '${path}_${DateTime.now().microsecondsSinceEpoch}',
            name: name.isNotEmpty ? name : chatAttachmentFileName(path),
            path: path,
            size: size is int ? size : int.tryParse(size?.toString() ?? ''),
            mimeType: mimeType,
            isImage: item['isImage'] is bool
                ? item['isImage'] as bool
                : isChatImagePath(path, mimeType: mimeType),
            promptPath: item['promptPath'] as String?,
            sendToModel:
                item['sendToModel']?.toString().toLowerCase() != 'false',
          );
        })
        .where((item) => item.path.isNotEmpty)
        .toList();
  }

  void _showAcpStartError(String taskId, String message) {
    if (!mounted) return;
    final messageId = '$taskId-error';
    setState(() {
      _messages.removeWhere((item) => item.isLoading);
      _messages.removeWhere((item) => item.id == messageId);
      _messages.insert(
        0,
        ChatMessageModel(
          id: messageId,
          type: 1,
          user: 2,
          content: <String, dynamic>{'text': message, 'id': messageId},
          isError: true,
        ),
      );
      _isAiResponding = false;
    });
    _resetDispatchState();
    unawaited(_saveConversationToDb());
  }

  void _onCancelTask() {
    if (_cancelRequested) return;
    _cancelRequested = true;
    unawaited(_finishAcpCancellationPresentation());
  }

  void _onCancelTaskFromCard(String taskId) {
    final conversationId = _currentConversationId;
    if (conversationId == null ||
        !_runtimeCoordinator.isTaskActive(
          taskId: taskId,
          conversationId: conversationId,
          mode: _runtimeMode,
        )) {
      return;
    }
    _onCancelTask();
  }

  void _onPopupVisibilityChanged(bool visible) {
    setState(() {
      _isPopupVisible = visible;
    });
  }

  void _resizeSheet(DragUpdateDetails details) {
    if (!_sheetController.isAttached) return;
    final height = MediaQuery.sizeOf(context).height;
    final elasticEnabled =
        LiquidGlassScope.of(context) &&
        !MediaQuery.disableAnimationsOf(context);
    final limit = (height * (1 - 0.85) - MediaQuery.paddingOf(context).top - 14)
        .clamp(0.0, 100.0);
    var upward = -(details.primaryDelta ?? 0);
    if (elasticEnabled && _sheetElastic.pull > 0) {
      upward -= _sheetElastic.dragBy(upward, limit: limit);
    }
    final before = _sheetController.size;
    final after = (before + upward / height).clamp(0.4, 0.85);
    _sheetController.jumpTo(after);
    final excess = upward - (after - before) * height;
    if (elasticEnabled && excess > 0) {
      _sheetElastic.dragBy(excess, limit: limit);
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    final inputAreaHeight = _inputAreaHeight > 0 ? _inputAreaHeight : 72.0;
    final palette = context.omniPalette;
    final isDark = context.isDarkTheme;
    final liftEmptyGreeting = _emptyGreetingKeyboardLiftTracker.resolveForBuild(
      bottomInset,
    );
    final homeGreetingSettings = HomeGreetingSettingsService.notifier.value;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _updateInputAreaMetrics();
    });
    return DraggableScrollableSheet(
      controller: _sheetController,
      initialChildSize: 0.75,
      minChildSize: 0.3,
      maxChildSize: 0.85,
      expand: false,
      snap: true, // 启用吸附效果，防止中间状态
      snapSizes: const [0.4, 0.75, 0.8], // 吸附点
      shouldCloseOnMinExtent: false, // 防止拖到最低时关闭 sheet
      builder: (context, scrollController) {
        return Stack(
          children: [
            // 隐藏的 SingleChildScrollView 用于附加 scrollController
            // 使用 NeverScrollableScrollPhysics 防止它响应滚动手势
            Positioned.fill(
              child: SingleChildScrollView(
                controller: scrollController,
                physics: const NeverScrollableScrollPhysics(),
                child: const SizedBox(height: 1),
              ),
            ),
            // 实际内容
            Listener(
              behavior: HitTestBehavior.translucent,
              onPointerDown: (event) => _handleOutsideTap(event.position),
              child: OmniSheetElasticSurface(
                controller: _sheetElastic,
                keyboardInset: bottomInset,
                child: OmniGlassSheet(
                  backgroundColor: isDark
                      ? palette.pageBackground
                      : const Color(0xFFF9FCFF),
                  borderRadius: const BorderRadius.vertical(
                    top: Radius.circular(20),
                  ),
                  child: Stack(
                    children: [
                      Column(
                        children: [
                          // 拖动指示条 - 仅用于拖动整个 sheet 高度
                          GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onVerticalDragUpdate: _resizeSheet,
                            onVerticalDragEnd: (details) =>
                                _sheetElastic.release(
                                  velocity: -(details.primaryVelocity ?? 0),
                                ),
                            onVerticalDragCancel: _sheetElastic.release,
                            child: Container(
                              width: double.infinity,
                              padding: const EdgeInsets.fromLTRB(0, 8, 0, 0),
                              child: Center(
                                child: Container(
                                  width: 100,
                                  height: 4,
                                  decoration: BoxDecoration(
                                    color: isDark
                                        ? palette.borderStrong
                                        : const Color(0xFFCCCCCC),
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                ),
                              ),
                            ),
                          ),
                          // AI 生成标识
                          const Padding(
                            padding: EdgeInsets.only(top: 4),
                            child: Align(
                              alignment: Alignment.center,
                              child: AiGeneratedBadge(),
                            ),
                          ),
                          // 消息列表 - 使用 NotificationListener 阻止滚动事件影响 sheet
                          Expanded(
                            child: NotificationListener<ScrollNotification>(
                              onNotification: (_) => true,
                              child: _buildMessageList(),
                            ),
                          ),
                          // 输入框 - 根据 _isInputAreaVisible 控制显示
                          if (_isInputAreaVisible) _buildInputArea(),
                          SizedBox(height: bottomInset),
                        ],
                      ),
                      if (_messages.isEmpty &&
                          homeGreetingSettings.greetingEnabled)
                        AnimatedPositioned(
                          duration: const Duration(milliseconds: 280),
                          curve: Curves.easeInOutCubic,
                          left: 0,
                          right: 0,
                          top: liftEmptyGreeting ? 56 : 116,
                          child: IgnorePointer(
                            child: AnimatedAlign(
                              duration: const Duration(milliseconds: 280),
                              curve: Curves.easeInOutCubic,
                              alignment: liftEmptyGreeting
                                  ? Alignment.centerLeft
                                  : Alignment.center,
                              child: ChatEmptyGreeting(
                                compact: true,
                                primaryTextColor: palette.textPrimary,
                                secondaryTextColor: palette.textSecondary,
                                accentColor: palette.accentPrimary,
                                quickPrompts: homeGreetingSettings.quickPrompts,
                                pinnedQuickPromptIds:
                                    homeGreetingSettings.pinnedQuickPromptIds,
                                onQuickPromptSelected: _applyHomeQuickPrompt,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: bottomInset + inputAreaHeight,
              child: _buildSlashCommandPanel(),
            ),
            // Popup menu 放在 Stack 层级，确保可以响应点击
            if (_isPopupVisible)
              Positioned(
                right: 24,
                bottom: bottomInset + 72,
                child:
                    _chatInputAreaKey.currentState?.buildPopupMenu() ??
                    const SizedBox.shrink(),
              ),
          ],
        );
      },
    );
  }

  Widget _buildMessageList() {
    if (_messages.isEmpty) {
      // 使用 GestureDetector 阻止手势穿透到原生层
      return GestureDetector(
        onVerticalDragUpdate: (_) {},
        behavior: HitTestBehavior.opaque,
        child: const SizedBox.expand(),
      );
    }

    final conversationId = _currentConversationId;
    final runtime = conversationId == null
        ? null
        : _runtimeCoordinator.runtimeFor(
            conversationId: conversationId,
            mode: _runtimeMode,
          );
    return ChatMessageList(
      key: ValueKey((_runtimeMode, conversationId)),
      messages: _messages,
      scrollController: _messageScrollController,
      onCancelTask: _onCancelTaskFromCard,
      activeAgentTurnIds: runtime?.activeAgentTurnIds ?? const {},
      activeAcpAgentId: _activeAcpAgentId,
      useAcpPresentation: true,
      showEmptyGreeting: false,
      latestBottomContentPadding: _messages.length > 1 ? 40 : 0,
      transparentBackground: true,
    );
  }

  Widget _buildSlashCommandPanel() {
    final visible = _showSlashCommandPanel || _openClawPanelExpanded;
    final palette = context.omniPalette;
    final isDark = context.isDarkTheme;
    final panelTextColor = isDark
        ? palette.textPrimary
        : const Color(0xFF1F2937);
    final panelSecondaryTextColor = isDark
        ? palette.textSecondary
        : const Color(0xFF6B7280);
    final panelAccentColor = isDark
        ? palette.accentPrimary
        : const Color(0xFF2563EB);
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 180),
      transitionBuilder: (child, animation) {
        final slide = Tween<Offset>(
          begin: const Offset(0, 0.15),
          end: Offset.zero,
        ).animate(animation);
        return ClipRect(
          child: SlideTransition(
            position: slide,
            child: FadeTransition(opacity: animation, child: child),
          ),
        );
      },
      child: !visible
          ? const SizedBox.shrink()
          : Container(
              key: _openClawPanelKey,
              margin: const EdgeInsets.fromLTRB(24, 0, 24, 6),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: isDark ? palette.surfacePrimary : Colors.white,
                borderRadius: BorderRadius.circular(12),
                border: isDark ? Border.all(color: palette.borderSubtle) : null,
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: isDark ? 0.24 : 0.08),
                    blurRadius: 10,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: _openClawPanelExpanded
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'OpenClaw 配置',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: panelTextColor,
                          ),
                        ),
                        const SizedBox(height: 8),
                        TextField(
                          controller: _openClawBaseUrlController,
                          decoration: const InputDecoration(
                            labelText: 'Base URL',
                            hintText: 'http://192.168.1.10:18789',
                            isDense: true,
                          ),
                        ),
                        const SizedBox(height: 6),
                        TextField(
                          controller: _openClawTokenController,
                          decoration: InputDecoration(
                            labelText: LegacyTextLocalizer.isEnglish
                                ? 'Token (optional)'
                                : 'Token（可选）',
                            hintText: LegacyTextLocalizer.isEnglish
                                ? 'Leave empty if no token required'
                                : '为空表示无需 token',
                            isDense: true,
                          ),
                        ),
                        const SizedBox(height: 6),
                        TextField(
                          controller: _openClawUserIdController,
                          decoration: const InputDecoration(
                            labelText: 'User ID（可选）',
                            isDense: true,
                          ),
                        ),
                      ],
                    )
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        InkWell(
                          onTap: () => unawaited(
                            _startManualRecordingFromCommandPanel(),
                          ),
                          borderRadius: BorderRadius.circular(10),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: Row(
                              children: [
                                Icon(
                                  Icons.route_rounded,
                                  size: 16,
                                  color: panelAccentColor,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    '/record',
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                      color: panelTextColor,
                                    ),
                                  ),
                                ),
                                Text(
                                  LegacyTextLocalizer.isEnglish
                                      ? 'Manual recording'
                                      : '手动录制',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: panelSecondaryTextColor,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        Divider(height: 12, color: palette.borderSubtle),
                        InkWell(
                          onTap: () {
                            _showOpenClawCommandPanel(expand: true);
                          },
                          borderRadius: BorderRadius.circular(10),
                          child: Row(
                            children: [
                              Icon(
                                Icons.link,
                                size: 16,
                                color: panelAccentColor,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  'OpenClaw',
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                    color: panelTextColor,
                                  ),
                                ),
                              ),
                              Text(
                                LegacyTextLocalizer.isEnglish ? 'Config' : '配置',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: panelSecondaryTextColor,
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

  Widget _buildInputArea() {
    return Container(
      key: _inputAreaKey,
      padding: const EdgeInsets.fromLTRB(24, 8, 24, 20),
      child: ChatInputArea(
        key: _chatInputAreaKey,
        controller: _messageController,
        focusNode: _inputFocusNode,
        isProcessing: _isAiResponding,
        onSendMessage: _sendMessage,
        onCancelTask: _onCancelTask,
        onPopupVisibilityChanged: _onPopupVisibilityChanged,
        onInputHeightChanged: _onInputHeightChanged,
        openClawEnabled: _openClawEnabled,
        onToggleOpenClaw: _setOpenClawEnabled,
        useLargeComposerStyle: true,
        useAttachmentPickerForPlus: true,
        onPickAttachment: _pickAttachments,
        attachments: _pendingAttachments,
        onRemoveAttachment: _removePendingAttachment,
      ),
    );
  }
}
