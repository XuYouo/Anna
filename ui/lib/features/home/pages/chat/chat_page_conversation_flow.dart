part of 'chat_page.dart';

/// Reserves the official ACP session for one already-admitted local run.
///
/// This is a stateless application helper shared by every new ChatPage prompt
/// path. It performs no local lifecycle transitions: the coordinator owns the
/// run, while ACP owns the session and turn. If the run loses ownership while
/// `session/new` is in flight, a newly-created session is closed and no prompt
/// is sent.
Future<String?> _prepareAcpSessionForTurn({
  required ChatConversationRuntimeCoordinator runtimeCoordinator,
  required String taskId,
  required int conversationId,
  required String mode,
  required String? agentId,
  required String? existingSessionId,
  required bool Function() isTargetCurrent,
  bool preparedForFirstPrompt = false,
  String? model,
  String? effort,
  String? collaborationMode,
  String? conversationMode,
}) async {
  bool ownsTurn() =>
      isTargetCurrent() &&
      runtimeCoordinator.isTaskActive(
        taskId: taskId,
        conversationId: conversationId,
        mode: mode,
      );
  if (!ownsTurn()) return null;

  final hadExistingSession = existingSessionId?.trim().isNotEmpty == true;
  String? preparedSessionId;
  if (preparedForFirstPrompt && hadExistingSession) {
    // The process may have reconnected since the panel configured this
    // unbound session. Restore it through ACP before native prompt admission.
    final loaded = await AgentRuntimeService.readSession(
      sessionId: existingSessionId,
      agentId: agentId,
      includeHistory: false,
      conversationMode: conversationMode,
    );
    preparedSessionId = (loaded['sessionId'] ?? loaded['threadId'])?.toString();
    if (preparedSessionId != existingSessionId) {
      if (preparedSessionId != null && preparedSessionId.isNotEmpty) {
        await AgentRuntimeService.closeSession(
          sessionId: preparedSessionId,
          agentId: agentId,
        );
      }
      throw StateError('The configured ACP session could not be restored');
    }
  }
  final sessionId = await AgentRuntimeService.ensureSession(
    sessionId: preparedSessionId ?? existingSessionId,
    conversationId: conversationId,
    agentId: agentId,
    model: model,
    effort: effort,
    collaborationMode: collaborationMode,
    conversationMode: conversationMode,
  );
  if (!ownsTurn()) {
    if (!hadExistingSession || preparedForFirstPrompt) {
      try {
        await AgentRuntimeService.closeSession(
          sessionId: sessionId,
          agentId: agentId,
          conversationId: conversationId,
        );
      } catch (error) {
        debugPrint('ACP abandoned session close failed: $error');
      }
    }
    return null;
  }
  if (!runtimeCoordinator.bindAcpSession(
    taskId: taskId,
    conversationId: conversationId,
    mode: mode,
    sessionId: sessionId,
  )) {
    if (!hadExistingSession || preparedForFirstPrompt) {
      try {
        await AgentRuntimeService.closeSession(
          sessionId: sessionId,
          agentId: agentId,
          conversationId: conversationId,
        );
      } catch (error) {
        debugPrint('ACP unowned session close failed: $error');
      }
    }
    return null;
  }
  return sessionId;
}

mixin _ChatPageConversationFlowMixin on _ChatPageStateBase {
  void _persistDeepThinkingCardIfNeeded(ChatMessageModel message) {
    final conversationId = _currentConversationId;
    final cardData = message.cardData;
    if (conversationId == null ||
        isEphemeralConversation(conversationId, activeConversationModeValue) ||
        message.isHistoryPayloadOffloaded ||
        message.type != 2 ||
        cardData?['type'] != 'deep_thinking') {
      return;
    }
    unawaited(
      ConversationHistoryService.upsertConversationUiCard(
        conversationId,
        entryId: message.id,
        cardData: buildPersistentDeepThinkingCardData(
          Map<String, dynamic>.from(cardData!),
        ),
        createdAtMillis: message.createAt.millisecondsSinceEpoch,
        mode: activeConversationModeValue,
      ),
    );
  }

  @override
  void _syncRuntimeSnapshotForMode(
    ChatPageMode mode, {
    ConversationModel? conversation,
    List<ChatMessageModel>? messages,
    bool preserveLiveStreamingState = false,
  }) {
    final conversationId = _modeState(mode).currentConversationId;
    if (conversationId == null) return;
    final runtime = _runtimeCoordinator.runtimeFor(
      conversationId: conversationId,
      mode: _modeKey(mode),
    );
    _runtimeCoordinator.replaceConversationSnapshot(
      conversationId: conversationId,
      mode: _modeKey(mode),
      messages: List<ChatMessageModel>.from(
        messages ?? runtime?.messages ?? _modeState(mode).messages,
      ),
      conversation:
          conversation ??
          runtime?.conversation ??
          _modeState(mode).currentConversation,
      isAiResponding:
          runtime?.isAiResponding ??
          (mode == ChatPageMode.agent
              ? false
              : _modeState(mode).isAiResponding),
      isContextCompressing:
          runtime?.isContextCompressing ??
          (mode == ChatPageMode.agent
              ? false
              : _modeState(mode).isContextCompressing),
      currentAiMessages: Map<String, String>.from(
        runtime?.currentAiMessages ??
            (mode == ChatPageMode.agent
                ? const <String, String>{}
                : _modeState(mode).currentAiMessages),
      ),
      currentThinkingMessages: Map<String, String>.from(
        runtime?.currentThinkingMessages ?? const <String, String>{},
      ),
      deepThinkingContent:
          runtime?.deepThinkingContent ??
          (mode == ChatPageMode.agent
              ? ''
              : _modeState(mode).deepThinkingContent),
      isDeepThinking:
          runtime?.isDeepThinking ??
          (mode == ChatPageMode.agent
              ? false
              : _modeState(mode).isDeepThinking),
      currentDispatchTurnId:
          runtime?.currentDispatchTurnId ??
          (mode == ChatPageMode.agent
              ? null
              : _modeState(mode).currentDispatchTurnId),
      currentThinkingStage:
          runtime?.currentThinkingStage ??
          (mode == ChatPageMode.agent
              ? ThinkingStage.thinking.value
              : _modeState(mode).currentThinkingStage),
      isInputAreaVisible:
          runtime?.isInputAreaVisible ?? (_modeState(mode).isInputAreaVisible),
      isExecutingTask:
          runtime?.isExecutingTask ??
          (mode == ChatPageMode.agent
              ? false
              : _modeState(mode).isExecutingTask),
      lastAgentTurnId: runtime?.lastAgentTurnId,
      activeToolCardId: runtime?.activeToolCardId,
      activeThinkingCardId: runtime?.activeThinkingCardId,
      activeContextCompactionMarkerId: runtime?.activeContextCompactionMarkerId,
      pendingAgentTextTaskId: runtime?.pendingAgentTextTaskId,
      pendingThinkingRoundSplit: runtime?.pendingThinkingRoundSplit ?? false,
      toolCardSequence: runtime?.toolCardSequence ?? 0,
      thinkingRound: runtime?.thinkingRound ?? 0,
      chatIslandDisplayLayer:
          runtime?.chatIslandDisplayLayer ??
          (_modeState(mode).chatIslandDisplayLayer),
      lastAgentToolType:
          runtime?.lastAgentToolType ?? _modeState(mode).lastAgentToolType,
      browserSessionSnapshot:
          runtime?.browserSessionSnapshot ??
          _modeState(mode).browserSessionSnapshot,
      preserveLiveStreamingState: preserveLiveStreamingState,
    );
    _rememberRuntimeUiSnapshot(mode);
  }

  /// Configuration may create an official ACP session, but never a history
  /// row. This same session is adopted by the first admitted user prompt.
  @override
  Future<Map<String, dynamic>> _readActiveAcpSessionConfig({
    bool refreshConfig = false,
  }) async {
    final generation = _conversationTargetRequestId;
    final mode = _activeMode;
    final conversationMode = activeConversationModeValue;
    final agentId = _activeAcpAgentId;
    if (agentId == null || agentId.isEmpty) {
      throw StateError('agent_identity_required: configuration');
    }
    final conversationId = _currentConversationId;
    final sessionId = mode == ChatPageMode.normal
        ? (_normalAcpSessionConversationId == conversationId
              ? _normalAcpSessionId
              : null)
        : _activeAgentThreadId;
    bool isCurrent() => mounted && generation == _conversationTargetRequestId;

    void remember(Map<String, dynamic> response) {
      final id = (response['sessionId'] ?? response['threadId'])
          ?.toString()
          .trim();
      if (id == null || id.isEmpty) {
        throw StateError('ACP session did not return a session id');
      }
      // A refresh can finish after the first send commits this same target.
      // It must not turn the now-adopted session back into an unused draft.
      final adoptedConversationId =
          _modeState(mode).currentConversationId ?? conversationId;
      if (mode == ChatPageMode.normal) {
        _normalAcpSessionId = id;
        _normalAcpSessionConversationId = adoptedConversationId;
      } else {
        _activeAgentThreadId = id;
      }
      if (sessionId != null &&
          _unboundConfigurationSessions[mode]?.sessionId == sessionId &&
          _unboundConfigurationSessions[mode]?.agentId == agentId) {
        _unboundConfigurationSessions[mode] = (sessionId: id, agentId: agentId);
      }
    }

    if (conversationId == null && (sessionId == null || sessionId.isEmpty)) {
      final pending = _configurationSessionCreation;
      if (pending != null &&
          _configurationSessionCreationTarget == generation) {
        return pending;
      }
      Future<Map<String, dynamic>> create() async {
        final response = await AgentRuntimeService.newSession(
          agentId: agentId,
          conversationMode: conversationMode.storageValue,
          model: mode == ChatPageMode.normal
              ? (_activeConversationModelOverrideSelection?.modelId ??
                    _activeNormalChatModelId)
              : _activeAgentModelId,
          effort: mode == ChatPageMode.normal
              ? _activeConversationReasoningEffort
              : _activeAgentReasoningEffort,
          collaborationMode: mode == ChatPageMode.agent
              ? _activeAgentCollaborationMode
              : null,
        );
        if (!isCurrent()) {
          final id = (response['sessionId'] ?? response['threadId'])
              ?.toString();
          if (id != null && id.isNotEmpty) {
            try {
              await AgentRuntimeService.closeSession(
                sessionId: id,
                agentId: agentId,
              );
            } catch (error) {
              debugPrint(
                'Abandoned configuration session close failed: $error',
              );
            }
          }
          throw StateError('Conversation changed');
        }
        remember(response);
        _unboundConfigurationSessions[mode] = (
          sessionId: (response['sessionId'] ?? response['threadId']).toString(),
          agentId: agentId,
        );
        return response;
      }

      final creation = create();
      _configurationSessionCreation = creation;
      _configurationSessionCreationTarget = generation;
      try {
        return await creation;
      } finally {
        if (identical(_configurationSessionCreation, creation)) {
          _configurationSessionCreation = null;
          _configurationSessionCreationTarget = null;
        }
      }
    }

    final isPreparedSession =
        sessionId != null &&
        _unboundConfigurationSessions[mode]?.sessionId == sessionId &&
        _unboundConfigurationSessions[mode]?.agentId == agentId;
    final response = await AgentRuntimeService.readSession(
      sessionId: conversationId == null || isPreparedSession ? sessionId : null,
      conversationId: isPreparedSession ? null : conversationId,
      agentId: agentId,
      conversationMode: conversationMode.storageValue,
      includeHistory: false,
      refreshConfig: refreshConfig,
    );
    if (!isCurrent()) throw StateError('Conversation changed');
    remember(response);
    return response;
  }

  @override
  void _releaseUnboundConfigurationSession(ChatPageMode mode) {
    final session = _unboundConfigurationSessions.remove(mode);
    if (session == null) return;
    unawaited(
      AgentRuntimeService.closeSession(
        sessionId: session.sessionId,
        agentId: session.agentId,
      ).catchError((Object error) {
        debugPrint('Unused configuration session close failed: $error');
        return <String, dynamic>{};
      }),
    );
  }

  @override
  Future<void> _ensureActiveConversationReadyForStreaming() async {
    if (_currentConversationId == null) {
      await persistConversationSnapshot(
        markComplete: false,
        rethrowOnFailure: true,
      );
    }
    if (_currentConversationId == null) {
      throw StateError('conversationId is not ready');
    }
    _syncRuntimeSnapshotForMode(_activeMode);
  }

  @override
  Future<void> _pickAttachments({FileType type = FileType.any}) async {
    final target = _conversationTargetRequestId;
    try {
      final files = await pickChatAttachments(type: type);
      if (files.isEmpty ||
          !mounted ||
          !_isConversationTargetRequestCurrent(target)) {
        return;
      }
      setState(() => addPickedChatAttachments(_pendingAttachments, files));
    } catch (e) {
      if (mounted && _isConversationTargetRequestCurrent(target)) {
        _showSnackBar('添加附件失败：$e');
      }
    }
  }

  @override
  void _removePendingAttachment(String id) {
    if (!mounted) return;
    setState(() {
      _pendingAttachments.removeWhere((item) => item.id == id);
    });
  }

  @override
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

  bool _hasConfiguredNormalChatProviderModel({
    List<ModelProviderProfileSummary>? profiles,
    Map<String, List<ProviderModelOption>>? modelOptionsByProfileId,
    List<SceneCatalogItem>? sceneCatalog,
  }) {
    final profileSource = profiles ?? _modelProviderProfiles;
    final optionsSource = modelOptionsByProfileId ?? _modelOptionsByProfileId;
    final catalogSource = sceneCatalog ?? _sceneCatalog;
    final configuredProfileIds = profileSource
        .where((profile) => profile.configured)
        .map((profile) => profile.id)
        .toSet();
    if (configuredProfileIds.isEmpty) {
      return false;
    }

    for (final scene in catalogSource) {
      final providerProfileId = scene.effectiveProviderProfileId.trim();
      if (!scene.providerConfigured ||
          !configuredProfileIds.contains(providerProfileId)) {
        continue;
      }
      final models =
          optionsSource[providerProfileId] ?? const <ProviderModelOption>[];
      if (models.any((model) => model.id == scene.effectiveModel)) {
        return true;
      }
    }

    final override = _activeConversationModelOverrideSelection;
    if (override == null ||
        !configuredProfileIds.contains(override.providerProfileId)) {
      return false;
    }
    return (optionsSource[override.providerProfileId] ??
            const <ProviderModelOption>[])
        .any((model) => model.id == override.modelId);
  }

  @override
  Future<bool> _ensureNormalChatModelConfigurationForSend() async {
    if (_activeMode != ChatPageMode.normal || _isOpenClawSurface) {
      return true;
    }
    // The durable scene binding is already sufficient for an ACP turn. Do
    // not block the first visible message on refreshing the whole Provider
    // catalog; the native boundary will report a stale/missing binding as a
    // typed error if it cannot use this selection.
    final persistedSelection =
        _activeConversationModelOverrideSelection ??
        _activeDispatchSceneSelection;
    if (persistedSelection != null &&
        persistedSelection.providerProfileId.trim().isNotEmpty &&
        persistedSelection.modelId.trim().isNotEmpty) {
      return true;
    }
    if (_hasConfiguredNormalChatProviderModel()) {
      return true;
    }
    if (_isCheckingSendModelConfiguration) {
      return false;
    }

    _isCheckingSendModelConfiguration = true;
    try {
      final results = await Future.wait<dynamic>([
        // Sending must validate the already persisted Provider document. It
        // is not a model-catalog refresh action; /models is requested only
        // from Provider configuration or an explicit refresh control.
        ModelProviderConfigService.loadChatModelGroups(refresh: false),
        SceneModelConfigService.getSceneCatalog(),
      ]);
      if (!mounted) {
        return false;
      }

      final groups = results[0] as List<ProviderModelGroup>;
      final catalog = results[1] as List<SceneCatalogItem>;
      final profiles = groups.map((group) => group.profile).toList();
      final source = <String, List<ProviderModelOption>>{
        for (final group in groups)
          group.profile.id: List<ProviderModelOption>.from(group.models),
      };
      final hasConfiguredModel = _hasConfiguredNormalChatProviderModel(
        profiles: profiles,
        modelOptionsByProfileId: source,
        sceneCatalog: catalog,
      );

      setState(() {
        _modelProviderProfiles = profiles;
        _modelOptionsByProfileId = source;
        _sceneCatalog = catalog;
      });
      if (hasConfiguredModel) {
        return true;
      }
    } catch (e) {
      debugPrint('检查聊天模型配置失败: $e');
    } finally {
      _isCheckingSendModelConfiguration = false;
    }

    if (mounted) {
      showToast(
        LegacyTextLocalizer.localize('请先配置ai服务商和模型'),
        type: ToastType.warning,
      );
    }
    return false;
  }

  @override
  Future<void> _sendMessage({
    String? text,
    bool waitForBootstrap = true,
    int? expectedTarget,
  }) async {
    // A Harness switch changes both the native ACP adapter and the visible
    // conversation runtime. Let a user submit queue behind that atomic
    // transition instead of registering it against the old target.
    final submittedText = text ?? _messageController.text;
    final submittedAttachments = List<ChatInputAttachment>.of(
      _pendingAttachments,
    );
    if (waitForBootstrap) {
      final switched = await _harnessSwitchSendBarrier.waitUntilIdle();
      // A failed switch must not deliver the queued prompt to the old Agent.
      // The preserved composer remains editable for the user to send later.
      if (!mounted || !switched) return;
    }
    // Acquire the per-target submit lock immediately after the transition
    // barrier. Two queued UI submit paths wake in the same microtask turn, so
    // only the first may continue into bootstrap/model loading.
    // The target request id changes whenever the page moves to another
    // conversation, allowing independent ACP sessions to send concurrently.
    final sendTargetId = _conversationTargetRequestId;
    if (expectedTarget != null && !_canSendSpeechDraft(expectedTarget)) return;
    if (!_sendMessageInFlightTargetIds.add(sendTargetId)) return;
    try {
      // The chat surface is rendered before the asynchronous conversation
      // bootstrap finishes. Wait for it before inserting the optimistic user
      // row; otherwise bootstrap can restore/reset the target immediately after
      // this method and make the row flash and disappear.
      final bootstrapFuture = _conversationBootstrapFuture;
      // _sendInitialMessageIfNeeded is called from inside this very bootstrap
      // future. Waiting for it here would await the current Future forever,
      // leaving enhancement/replay prompts with no user message or request.
      if (waitForBootstrap && bootstrapFuture != null) {
        await bootstrapFuture;
      }
      // A panel may still be preparing the draft's official session when the
      // user submits. Reuse that request before freezing the prompt target.
      final configurationSession = _configurationSessionCreation;
      if (configurationSession != null &&
          _configurationSessionCreationTarget == sendTargetId) {
        try {
          await configurationSession;
        } catch (_) {
          // A failed settings read owns no turn. Normal send admission still
          // reports its own canonical session/prompt result.
        }
      }
      if (!_isConversationTargetRequestCurrent(sendTargetId)) return;
      // ACP owns admission for both new and existing conversations. Optional
      // terminal capabilities prepare their environment when a tool uses them.
      final unavailableMessage = _activeAgentUnavailableMessage;
      if (unavailableMessage != null) {
        showToast(unavailableMessage, type: ToastType.error);
        return;
      }
      final messageText = submittedText.trim();
      final inputAttachments = submittedAttachments;
      final hasAttachments = inputAttachments.isNotEmpty;
      if ((messageText.isEmpty && !hasAttachments) || _isAiResponding) return;
      if (!hasAttachments &&
          ManualRecordingFlowController.isCommand(messageText)) {
        await _startManualRecordingCommand(messageText);
        return;
      }
      if (!await _ensureNormalChatModelConfigurationForSend()) return;
      if (!_isConversationTargetRequestCurrent(sendTargetId)) return;
      if (expectedTarget != null && !_canSendSpeechDraft(expectedTarget)) {
        return;
      }

      final attachments = inputAttachments.map((item) => item.toMap()).toList();
      await _dispatchUserMessage(
        messageText,
        attachments: attachments,
        runSlashCommand: true,
        restoreInputValue: _messageController.text != submittedText
            ? _messageController.value
            : null,
      );
    } finally {
      _sendMessageInFlightTargetIds.remove(sendTargetId);
    }
  }

  @override
  Future<void> _startManualRecordingCommand(String messageText) async {
    await ManualRecordingFlowController.start(
      context: context,
      inputFocusNode: _inputFocusNode,
      userMessageText: messageText,
      recordDebugScreenshots: true,
      isMounted: () => mounted,
      addUserMessage: (text) {
        final ids = addUserMessage(text);
        return ManualRecordingFlowMessageIds(
          userMessageId: ids.userMessageId,
          aiMessageId: ids.aiMessageId,
        );
      },
      afterUserMessageAdded: (_) => saveConversation(),
      insertResultMessage: (messageId, result) {
        if (!mounted) return;
        final succeeded = result['success'] == true;
        final text = succeeded
            ? hasOmniFlowRegisteredFunction(result)
                  ? '手动录制完成，复用指令已保存'
                  : '手动录制完成，RunLog 已保存；复用指令生成失败'
            : ((result['error_message'] ?? '').toString().trim().isEmpty
                  ? '手动录制失败'
                  : '手动录制失败：${result['error_message']}');
        final card = buildManualRecordingResultCard(
          messageId: messageId,
          result: result,
          summary: text,
        );
        final index = _messages.indexWhere(
          (message) => message.id == messageId,
        );
        setState(() {
          if (index == -1) {
            _messages.insert(0, card);
          } else {
            _messages[index] = card;
          }
        });
        unawaited(saveConversation());
      },
      onFinally: () async {
        if (!mounted) return;
        setState(() => _isAiResponding = false);
        await saveConversation();
      },
    );
  }

  @override
  Future<void> _retryUserMessageText(
    String text, {
    List<Map<String, dynamic>> attachments = const [],
    String? retainedUserMessageId,
  }) async {
    final messageText = text.trim();
    if (messageText.isEmpty && attachments.isEmpty) return;

    // A manual retry is a fresh user send, not a request to replace a live
    // prompt.  ACP cancellation is asynchronous and the active turn remains
    // authoritative until its official PromptResponse arrives.
    if (_isAiResponding) return;

    await _dispatchUserMessage(
      messageText,
      attachments: attachments,
      runSlashCommand: false,
      restoreInputValue: _messageController.value,
      retainedUserMessageId: retainedUserMessageId,
    );
  }

  Future<void> _dispatchUserMessage(
    String messageText, {
    required List<Map<String, dynamic>> attachments,
    required bool runSlashCommand,
    TextEditingValue? restoreInputValue,
    String? retainedUserMessageId,
  }) async {
    final generation = _conversationTargetRequestId;
    bool isCurrent() => mounted && generation == _conversationTargetRequestId;
    if ((messageText.isEmpty && attachments.isEmpty) || _isAiResponding) {
      return;
    }

    if (runSlashCommand) {
      final handledSlash = await _tryHandleSlashCommand(
        messageText,
        attachments: attachments,
      );
      if (!isCurrent() || handledSlash) return;
    }

    if (_isOpenClawSurface && _openClawBaseUrl.trim().isEmpty) {
      _showSnackBar('请先使用 /openclaw 完成配置');
      _showOpenClawCommandPanel(expand: true);
      return;
    }
    if (!await _ensureNormalChatModelConfigurationForSend()) return;
    if (!isCurrent()) return;

    _inputFocusNode.unfocus();
    final retainedUserMessageIndex = retainedUserMessageId == null
        ? -1
        : _messages.indexWhere(
            (message) =>
                message.id == retainedUserMessageId && message.user == 1,
          );
    final ({String userMessageId, String aiMessageId, int userCreatedAtMillis})
    messageIds;
    if (retainedUserMessageIndex >= 0) {
      final retainedUserMessage = _messages[retainedUserMessageIndex];
      final dispatchTimestamp = DateTime.now().millisecondsSinceEpoch;
      setState(() {
        _isAiResponding = true;
      });
      messageIds = (
        userMessageId: retainedUserMessage.id,
        aiMessageId: '$dispatchTimestamp-ai',
        userCreatedAtMillis:
            retainedUserMessage.createAt.millisecondsSinceEpoch,
      );
    } else {
      messageIds = addUserMessage(messageText, attachments: attachments);
      setState(() {
        _modeState(_activeMode).consumeMessageAttachments(attachments);
      });
      _syncUserMessageLinkPreviews(messageIds.userMessageId);
    }
    if (restoreInputValue != null && mounted) {
      _messageController.value = restoreInputValue;
    }

    if (_isOpenClawSurface) {
      await _sendLocalChatPrompt(
        messageIds.aiMessageId,
        messageText,
        attachments,
      );
      return;
    }

    if (_activeConversationMode == ChatPageMode.agent &&
        _resolvedThreadTarget?.isRemoteCodexSessionTarget != true &&
        _resolvedThreadTarget?.agentRuntime?.trim().toLowerCase() != 'remote' &&
        _activeAcpAgentId != _kRemoteCodexModeAgentId) {
      try {
        await _ensureActiveConversationReadyForStreaming();
        if (!isCurrent()) return;
        final admittedConversationId = _currentConversationId!;
        final admittedMode = _modeKey(_activeMode);
        _runtimeCoordinator.beginAcpTurn(
          taskId: messageIds.aiMessageId,
          conversationId: admittedConversationId,
          mode: admittedMode,
        );
        await _runtimeCoordinator.persistRuntimeConversation(
          conversationId: admittedConversationId,
          mode: admittedMode,
          persistMessages: true,
        );
        if (!isCurrent()) {
          _runtimeCoordinator.unregisterTask(
            messageIds.aiMessageId,
            conversationId: admittedConversationId,
            mode: admittedMode,
          );
          return;
        }
      } catch (error) {
        if (isCurrent()) {
          handleAgentError('Conversation setup failed. Please retry. $error');
        }
        return;
      }
    }

    if (!isCurrent()) return;
    if (_activeConversationMode == ChatPageMode.agent) {
      await _sendAgentMessage(
        messageIds.aiMessageId,
        messageText,
        userMessageId: messageIds.userMessageId,
        attachments: attachments,
      );
      return;
    }

    try {
      await _ensureActiveConversationReadyForStreaming();
    } catch (error) {
      if (isCurrent()) {
        handleAgentError('Conversation setup failed. Please retry. $error');
      }
      return;
    }
    if (!isCurrent()) return;
    await _sendLocalChatPrompt(
      messageIds.aiMessageId,
      messageText,
      attachments,
    );
  }

  Future<void> _syncUserMessageLinkPreviews(String messageId) {
    final startingId = _currentConversationId;
    final mode = activeConversationModeValue;
    final targetRequestId = _conversationTargetRequestId;
    return syncChatLinkPreviews(
      messageId: messageId,
      currentMessages: () =>
          mounted &&
              (startingId == null || startingId == _currentConversationId) &&
              _isConversationTargetRequestCurrent(targetRequestId) &&
              activeConversationModeValue == mode
          ? _messages
          : null,
      replace: (index, message) => setState(() => _messages[index] = message),
      persist: () async {
        final id = _currentConversationId;
        if (id == null || isEphemeralConversation(id, mode)) return;
        await _runtimeCoordinator.persistConversationMessageSnapshot(
          conversationId: id,
          mode: _modeKey(_activeMode),
          messages: _messages,
          conversation: _currentConversation,
        );
      },
    );
  }

  /// Capture the visible conversation once. The session reservation, prompt
  /// and terminal response must stay bound to it across asynchronous work.
  Future<void> _sendLocalChatPrompt(
    String aiMessageId,
    String text,
    List<Map<String, dynamic>> attachments,
  ) async {
    final dispatchTargetGeneration = _conversationTargetRequestId;
    final dispatchMode = _activeMode;
    final dispatchModeKey = _modeKey(dispatchMode);
    final dispatchConversationMode = activeConversationModeValue;
    final dispatchTarget = _resolvedThreadTarget;
    final dispatchConversationId =
        _currentConversationId ?? dispatchTarget?.conversationId;
    final dispatchSessionId =
        _normalAcpSessionConversationId == dispatchConversationId
        ? _normalAcpSessionId
        : null;
    final dispatchPermissionMode = _agentPermissionMode;
    final dispatchReasoningEffort = _activeConversationReasoningEffort;
    final useWorkspace =
        !_isOpenClawSurface &&
        dispatchConversationMode != ConversationMode.chatOnly;
    final prompt = buildChatPromptContent(
      text,
      attachments,
      includeWorkspaceReferences: useWorkspace,
    );
    final dispatchSelection = useWorkspace
        ? _activeDispatchSceneSelection
        : _activeConversationModelOverrideSelection ??
              _activeDispatchSceneSelection;
    final dispatchTerminalEnvironment = _buildAgentTerminalEnvironmentPayload();
    bool isDispatchTargetCurrent() =>
        mounted && dispatchTargetGeneration == _conversationTargetRequestId;

    var conversationId = dispatchConversationId;
    if (conversationId == null) {
      if (!isDispatchTargetCurrent()) return;
      try {
        await _ensureActiveConversationReadyForStreaming();
      } catch (error) {
        if (isDispatchTargetCurrent()) {
          handleAgentError('Conversation setup failed. Please retry. $error');
        }
        return;
      }
      if (!isDispatchTargetCurrent()) return;
      conversationId = _currentConversationId;
    }
    if (conversationId == null) {
      if (isDispatchTargetCurrent()) {
        handleAgentError('Conversation setup failed. Please retry.');
      }
      return;
    }
    if (!isDispatchTargetCurrent()) return;

    final resolvedConversationId = conversationId;
    final submittedMessages = _messages;
    _runtimeCoordinator.beginAcpTurn(
      taskId: aiMessageId,
      conversationId: resolvedConversationId,
      mode: dispatchModeKey,
    );
    try {
      // During bootstrap the draft can still be the visible list. Only
      // merge that list if admission really handed it to a different owner.
      if (useWorkspace &&
          isDispatchTargetCurrent() &&
          !identical(submittedMessages, _activeRuntime?.messages)) {
        _syncRuntimeSnapshotForMode(dispatchMode, messages: submittedMessages);
      }
      // Only persist admission here. The coordinator owns all newer items.
      await _runtimeCoordinator.persistRuntimeConversation(
        conversationId: resolvedConversationId,
        mode: dispatchModeKey,
        persistMessages: true,
      );
      final wasPreparedForFirstPrompt =
          _unboundConfigurationSessions[dispatchMode]?.sessionId ==
              dispatchSessionId &&
          _unboundConfigurationSessions[dispatchMode]?.agentId ==
              _kXiaowanAcpAgentId &&
          dispatchSessionId != null;
      final acpSessionId = await _prepareAcpSessionForTurn(
        runtimeCoordinator: _runtimeCoordinator,
        taskId: aiMessageId,
        conversationId: resolvedConversationId,
        mode: dispatchModeKey,
        agentId: _kXiaowanAcpAgentId,
        existingSessionId: dispatchSessionId,
        preparedForFirstPrompt: wasPreparedForFirstPrompt,
        isTargetCurrent: isDispatchTargetCurrent,
        model: dispatchSelection?.modelId,
        effort: dispatchReasoningEffort,
        conversationMode: dispatchConversationMode.storageValue,
      );
      if (acpSessionId == null) {
        _runtimeCoordinator.unregisterTask(
          aiMessageId,
          conversationId: resolvedConversationId,
          mode: dispatchModeKey,
        );
        return;
      }
      _unboundConfigurationSessions.remove(dispatchMode);
      _normalAcpSessionId = acpSessionId;
      _normalAcpSessionConversationId = resolvedConversationId;
      if ((useWorkspace || !wasPreparedForFirstPrompt) &&
          isDispatchTargetCurrent()) {
        unawaited(_refreshAgentRuntimeStatus());
      }
      final response = await AgentRuntimeService.promptSession(
        conversationId: resolvedConversationId,
        sessionId: acpSessionId,
        // A transport retry keeps this id. A manual retry is a fresh send.
        requestId: aiMessageId,
        agentId: _kXiaowanAcpAgentId,
        text: prompt.text,
        attachments: prompt.attachments,
        approvalPolicy: dispatchPermissionMode.approvalPolicy,
        approvalsReviewer: dispatchPermissionMode.approvalsReviewer,
        sandboxPolicy: dispatchPermissionMode.sandboxPolicy,
        model: dispatchSelection?.modelId,
        effort: dispatchReasoningEffort,
        conversationMode: dispatchConversationMode.storageValue,
        terminalEnvironment: dispatchTerminalEnvironment,
      );
      final responseSessionId =
          _asAgentString(response['sessionId']) ??
          _asAgentString(response['threadId']);
      final responseTurnId =
          _asAgentString(response['promptId']) ??
          _asAgentString(response['turnId']);
      _runtimeCoordinator.applyAcpPromptResponse(
        taskId: aiMessageId,
        conversationId: resolvedConversationId,
        mode: dispatchModeKey,
        sessionId: responseSessionId ?? acpSessionId,
        turnId: responseTurnId,
        stopReason:
            _asAgentString(response['stopReason']) ??
            _asAgentString(response['status']),
        error: _asAgentString(response['error']),
      );
      if (isDispatchTargetCurrent()) {
        _normalAcpSessionId = responseSessionId ?? acpSessionId;
        if (_normalAcpSessionId != null) {
          _normalAcpSessionConversationId = resolvedConversationId;
        }
        _normalAcpTurnId = responseTurnId;
      }
    } catch (error) {
      if (!useWorkspace) {
        _runtimeCoordinator.clearTaskThinkingPresentation(
          taskId: aiMessageId,
          conversationId: resolvedConversationId,
          mode: dispatchModeKey,
        );
      }
      final runtime = _runtimeCoordinator.runtimeFor(
        conversationId: resolvedConversationId,
        mode: dispatchModeKey,
      );
      // The request owner handles failure once, including background requests
      // and late errors after cancellation. The page does not infer lifecycle.
      _runtimeCoordinator.applyAcpPromptResponse(
        taskId: aiMessageId,
        conversationId: resolvedConversationId,
        mode: dispatchModeKey,
        sessionId: runtime?.activeAcpSessionId ?? dispatchSessionId,
        turnId: runtime?.activeAcpTurnId,
        stopReason: 'error',
        error: formatAgentRuntimeErrorForUser(error),
      );
    }
  }

  @override
  void _onCancelTask() {
    try {
      if (_activeConversationMode == ChatPageMode.agent) {
        // ACP owns the terminal transition. Do not unregister the task or
        // manufacture a cancelled message here: doing so makes the event
        // reducer reject the real turn/completed notification and leaves the
        // native turn running behind a reset Flutter projection.
        unawaited(_interruptAgentTurn());
        return;
      }
      if (_activeConversationMode == ChatPageMode.normal &&
          activeConversationModeValue != ConversationMode.chatOnly &&
          (_currentDispatchTurnId != null || _normalAcpTurnId != null)) {
        // Keep the host reservation alive until the official cancel result.
        // The shared reducer then finalizes cards, history, and the spinner
        // exactly once.
        unawaited(
          cancelAcpPromptForMode(
            mode: ChatPageMode.normal,
            sessionId: _normalAcpSessionId,
            turnId: _normalAcpTurnId,
          ),
        );
        return;
      }
      if (_currentDispatchTurnId != null ||
          _activeRuntime?.lastAgentTurnId != null ||
          _isExecutingTask) {
        _cancelDispatchTask();
      } else {
        unawaited(
          cancelAcpPromptForMode(
            mode: ChatPageMode.normal,
            sessionId: _normalAcpSessionId,
            turnId: _normalAcpTurnId,
          ),
        );
      }

      setState(() {
        _isAiResponding = false;
        _isContextCompressing = false;
        _isExecutingTask = false;
        _isInputAreaVisible = true;
        _messages.removeWhere(
          (msg) => msg.isLoading || _isOpenClawWaitingCardMessage(msg),
        );
      });

      debugPrint('Task cancelled, all states reset');
    } catch (e) {
      debugPrint('onCancelTask error: $e');
    }
  }

  void _cancelDispatchTask() {
    final taskId = _currentDispatchTurnId ?? _activeRuntime?.lastAgentTurnId;
    final runtimeIdentity = _activeRuntime?.activeRunIdentity;
    final agentSessionId =
        runtimeIdentity?.normalizedSessionId ?? _activeAgentThreadId?.trim();
    final agentTurnId =
        runtimeIdentity?.normalizedTurnId ?? _activeAgentTurnId?.trim();
    final normalSessionId =
        _runtimeForMode(ChatPageMode.normal)
            ?.activeRunIdentity
            ?.normalizedSessionId ??
        _normalAcpSessionId?.trim();
    final normalTurnId =
        _runtimeForMode(ChatPageMode.normal)
            ?.activeRunIdentity
            ?.normalizedTurnId ??
        _normalAcpTurnId?.trim();
    if (_activeConversationMode == ChatPageMode.normal &&
        activeConversationModeValue != ConversationMode.chatOnly) {
      unawaited(
        cancelAcpPromptForMode(
          mode: ChatPageMode.normal,
          sessionId: normalSessionId,
          turnId: normalTurnId,
        ),
      );
      return;
    }
    if (_activeConversationMode == ChatPageMode.agent) {
      // The official ACP cancel result is the only authority allowed to end a
      // new Agent turn. This method is also used by card-level stop actions.
      unawaited(_interruptAgentTurn());
      return;
    }
    interruptActiveToolCard();
    if (!(_activeConversationMode == ChatPageMode.normal &&
        activeConversationModeValue != ConversationMode.chatOnly)) {
      unawaited(
        cancelAcpPromptForMode(
          mode: _activeConversationMode,
          sessionId: agentSessionId,
          turnId: agentTurnId,
        ),
      );
    }
    if (taskId != null) {
      _updateThinkingCardToCancelled(taskId);
      _upsertCancelledAgentRunMessage(taskId);
      _runtimeCoordinator.unregisterTask(
        taskId,
        conversationId: _currentConversationId,
        mode: _modeKey(_activeConversationMode),
      );
    }
    if (_activeConversationMode != ChatPageMode.agent) {
      clearAgentStreamSessionState();
      resetDispatchState();
    }
  }

  @override
  void _onCancelTaskFromCard(String taskId) {
    try {
      final runtimeIdentity = _activeRuntime?.activeRunIdentity;
      final agentSessionId =
          runtimeIdentity?.normalizedSessionId ?? _activeAgentThreadId?.trim();
      final agentTurnId =
          runtimeIdentity?.normalizedTurnId ?? _activeAgentTurnId?.trim();
      final normalIdentity = _runtimeForMode(ChatPageMode.normal)
          ?.activeRunIdentity;
      final normalSessionId =
          normalIdentity?.normalizedSessionId ?? _normalAcpSessionId?.trim();
      final normalTurnId =
          normalIdentity?.normalizedTurnId ?? _normalAcpTurnId?.trim();
      final isAcpMode =
          _activeConversationMode == ChatPageMode.agent ||
          (_activeConversationMode == ChatPageMode.normal &&
              activeConversationModeValue != ConversationMode.chatOnly);
      final activeConversationId = _currentConversationId;
      if (isAcpMode &&
          (activeConversationId == null ||
              !_runtimeCoordinator.isTaskActive(
                taskId: taskId,
                conversationId: activeConversationId,
                mode: _modeKey(_activeConversationMode),
              ))) {
        // A card from an older turn must not cancel the currently active ACP
        // turn. Its terminal event is already fenced by the shared runtime.
        return;
      }
      if (_activeConversationMode == ChatPageMode.normal &&
          activeConversationModeValue != ConversationMode.chatOnly) {
        unawaited(
          cancelAcpPromptForMode(
            mode: ChatPageMode.normal,
            sessionId: normalSessionId,
            turnId: normalTurnId,
          ),
        );
        return;
      }
      if (_activeConversationMode == ChatPageMode.agent) {
        unawaited(_interruptAgentTurn());
        return;
      }
      interruptActiveToolCard();
      if (!(_activeConversationMode == ChatPageMode.normal &&
          activeConversationModeValue != ConversationMode.chatOnly)) {
        unawaited(
          cancelAcpPromptForMode(
            mode: _activeConversationMode,
            sessionId: agentSessionId,
            turnId: agentTurnId,
          ),
        );
      }
      _runtimeCoordinator.unregisterTask(
        taskId,
        conversationId: _currentConversationId,
        mode: _modeKey(_activeConversationMode),
      );
      _updateThinkingCardToCancelled(taskId);
      _upsertCancelledAgentRunMessage(taskId);
      if (_activeConversationMode != ChatPageMode.agent) {
        clearAgentStreamSessionState();
        resetDispatchState();
      }
      setState(() {
        _messages.removeWhere(
          (msg) => msg.isLoading || _isOpenClawWaitingCardMessage(msg),
        );
      });
    } catch (e) {
      debugPrint('onCancelTaskFromCard error: $e');
    }
  }

  void _updateThinkingCardToCancelled(String taskId) {
    final thinkingCard = resolveAgentThinkingCardForTask(
      _messages,
      taskId: taskId,
      preferredCardId: _activeRuntime?.activeThinkingCardId,
    );
    if (thinkingCard == null) return;
    final thinkingCardId = thinkingCard.id;
    final index = _messages.indexWhere((msg) => msg.id == thinkingCardId);
    if (index == -1) return;

    final cardData = Map<String, dynamic>.from(thinkingCard.cardData ?? {});
    cardData['stage'] = 5;
    cardData['isLoading'] = false;
    cardData['endTime'] = DateTime.now().millisecondsSinceEpoch;

    setState(() {
      _messages[index] = ChatMessageModel(
        id: thinkingCardId,
        type: 2,
        user: 3,
        content: {'cardData': cardData, 'id': thinkingCardId},
        createAt: thinkingCard.createAt,
      );
    });
    _persistDeepThinkingCardIfNeeded(_messages[index]);
  }

  void _upsertCancelledAgentRunMessage(String taskId) {
    final normalizedTaskId = taskId.trim();
    if (normalizedTaskId.isEmpty) {
      return;
    }
    final messageId = '$normalizedTaskId-cancelled';
    final text = LegacyTextLocalizer.localize('任务已取消');
    final streamMeta = ensureAgentStreamMessageMeta(
      null,
      seq: 1000000000,
      roundIndex: 1000000000,
      kind: 'text_snapshot',
      parentTaskId: normalizedTaskId,
      entryId: messageId,
      isFinal: true,
    );
    final content = <String, dynamic>{
      'text': text,
      'id': messageId,
      'renderMarkdown': false,
    };
    final existingIndex = _messages.indexWhere(
      (message) => message.id == messageId,
    );
    setState(() {
      if (existingIndex == -1) {
        _messages.insert(
          0,
          ChatMessageModel(
            id: messageId,
            type: 1,
            user: 2,
            content: content,
            streamMeta: streamMeta,
          ),
        );
      } else {
        _messages[existingIndex] = _messages[existingIndex].copyWith(
          content: content,
          isLoading: false,
          isError: false,
          streamMeta: streamMeta,
        );
      }
    });
    if (_currentConversationId != null) {
      _syncRuntimeSnapshotForMode(_activeMode);
    }
    unawaited(saveConversation());
  }

  @override
  void _onPopupVisibilityChanged(bool visible) {
    setState(() {
      _isPopupVisible = visible;
    });
  }

  @override
  Future<void> _requestAuthorizeForExecution(
    List<String> requiredPermissionIds,
  ) async {
    if (_isAwaitingAuthorizeResult) return;

    _isAwaitingAuthorizeResult = true;
    try {
      await GoRouterManager.pushForResult<bool>(
        '/home/authorize',
        extra: AuthorizePageArgs(
          requiredPermissionIds: requiredPermissionIds.isEmpty
              ? kTaskExecutionRequiredPermissionIds
              : requiredPermissionIds,
        ),
      );
      // Granting a device permission changes only that permission. It is not
      // a new user prompt, and must not delete/recreate the visible turn or
      // silently replay its actions. The retained user message provides the
      // explicit retry affordance if the user wants to continue.
    } finally {
      _isAwaitingAuthorizeResult = false;
    }
  }
}
