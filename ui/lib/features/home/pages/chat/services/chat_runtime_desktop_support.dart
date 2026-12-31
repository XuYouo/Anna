part of 'chat_conversation_runtime_coordinator.dart';

/// Injection seam for the desktop stdio ACP runtime.
///
/// A desktop process has no Android MethodChannel bridge, so it feeds the
/// official ACP traffic it observes straight into the one shared reducer and
/// the runtime state this coordinator already owns. This is the production
/// surface consumed by `ui/lib/desktop/runtime/desktop_runtime.dart`; it adds
/// no second lifecycle, no second reducer, and no page-specific bus. Events
/// remain attributed by the host session the desktop runtime opened, and
/// every terminal still goes through the official `session/prompt` response.
extension DesktopAcpRuntimeInjection on ChatConversationRuntimeCoordinator {
  /// Returns the shared runtime that owns this desktop conversation.
  ///
  /// Desktop conversations are ephemeral at the coordinator boundary: the
  /// desktop host owns durability for its own conversations, so the phone
  /// snapshot/persistence queue must not schedule writes behind its back.
  ChatConversationRuntimeState ensureDesktopAcpRuntime({
    required int conversationId,
  }) {
    return ensureEphemeralRuntime(
      conversationId: conversationId,
      mode: kChatRuntimeModeAgent,
    );
  }

  /// Import a successful session/load into a new local conversation only.
  /// There is no host turn reservation while reading historical items.
  void importDesktopAcpHistory({
    required int conversationId,
    required String sessionId,
    required List<Map<String, dynamic>> updates,
  }) {
    final runtime = ensureDesktopAcpRuntime(conversationId: conversationId);
    if (runtime.isAiResponding || runtime.messages.isNotEmpty) return;
    _agentEventReducer.importAcpHistory(
      runtime: runtime,
      sessionId: sessionId,
      updates: updates,
    );
    _notifyDesktopRuntimeListeners();
  }

  /// Projects one official ACP notification through the shared reducer.
  ///
  /// [event] uses the same envelope shape as the native bridge: `method`,
  /// `params`, and the host identity metadata (`allowImplicitTurnAdmission`,
  /// `replay`) that authorizes session admission for a session the desktop
  /// host itself opened through `session/new` or `session/load`.
  AgentReduceResult applyDesktopAcpEvent({
    required int conversationId,
    required Map<String, dynamic> event,
    String? rootSessionId,
    String? hostPromptId,
  }) {
    // A child shares the transport, never the parent's active turn, model
    // selection, usage, or assistant stream. The reducer validates lineage.
    if (rootSessionId != null) {
      final result = _agentEventReducer.reduce(
        runtime: ensureDesktopAcpRuntime(conversationId: conversationId),
        event: event,
        rootSessionId: rootSessionId,
        hostPromptId: hostPromptId,
      );
      if (result.handled) _notifyDesktopRuntimeListeners();
      return result;
    }
    final result = _applyAgentEvent(
      conversationId: conversationId,
      event: event,
      mode: kChatRuntimeModeAgent,
      fromDesktopHost: true,
    );
    if (result.handled) _notifyDesktopRuntimeListeners();
    return result;
  }

  /// Applies the awaited official `session/prompt` response (or its transport
  /// terminal) for a desktop turn. This is the canonical terminal boundary;
  /// the desktop runtime must not synthesize a parallel `turn/*` event.
  AgentReduceResult applyDesktopAcpPromptResponse({
    required String taskId,
    required int conversationId,
    bool compactCommand = false,
    String? sessionId,
    String? turnId,
    String? stopReason,
    String? error,
  }) {
    return applyAcpPromptResponse(
      taskId: taskId,
      conversationId: conversationId,
      compactCommand: compactCommand,
      sessionId: sessionId,
      turnId: turnId,
      stopReason: stopReason,
      error: error,
      mode: kChatRuntimeModeAgent,
      fromDesktopHost: true,
    );
  }
}
