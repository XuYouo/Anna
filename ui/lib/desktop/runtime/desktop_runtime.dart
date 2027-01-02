/// Real macOS/desktop multi-ACP stdio Agent runtime.
///
/// This library speaks the official ACP (Agent Client Protocol) surface over
/// newline-delimited JSON-RPC 2.0 on a spawned Agent process's stdio:
/// `initialize`, `session/new`, `session/load` / `session/resume`,
/// `session/prompt`, `session/update`, `session/cancel`, and `session/close`
/// where the negotiated Agent capability supports them, plus the
/// Agent->Client `session/request_permission` request.
///
/// The client advertises no `fs` and no `terminal` capability: the Agent
/// manages project files itself, so the host never reads or writes arbitrary
/// filesystem paths on an Agent's behalf. Unadvertised Agent->Client methods
/// are answered with the official `-32601`, never improvised.
///
/// Every lifecycle transition is projected by the one shared
/// [AgentEventReducer] into the [ChatConversationRuntimeCoordinator] state
/// that the rest of the app already consumes; this library owns transport and
/// host bookkeeping only. There is deliberately no retry, no auto-resend, and
/// no second event protocol: a user send is one logical turn that ends at the
/// official `session/prompt` response (or its transport terminal).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

import 'package:acp_dart/acp_dart.dart' as acp;
import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/foundation.dart';
import 'package:ui/desktop/desktop_identity.dart';
import 'package:ui/desktop/conversations/thread_context.dart';
import 'package:ui/desktop/desktop_models.dart';
import 'package:ui/desktop/tools/desktop_mcp.dart';
import 'package:ui/desktop/bridge/fs_scope.dart';
import 'package:ui/models/conversation_model.dart';
import 'package:ui/chat/messages/observable_chat_message_list.dart';
import 'package:ui/chat/runtime/chat_conversation_runtime_coordinator.dart';
import 'package:ui/models/chat_message_model.dart';
import 'package:ui/services/agent_runtime_service.dart';
import 'package:ui/services/agent_tool_call_parser.dart' show isAgentCompactionTool;
import 'package:ui/services/agent_event_reducer.dart' show AcpSubagentSession;

export 'package:ui/services/agent_event_reducer.dart' show AcpSubagentSession;

part 'desktop_agent_process.dart';
part 'desktop_node.dart';
part 'desktop_acp_connection.dart';
part 'desktop_bridge.dart';
part 'desktop_session.dart';
part 'desktop_prompt.dart';
part 'desktop_question.dart';
part 'desktop_login.dart';

/// Content consumed directly by the mounted timeline and child previews.
/// Composer requests, usage and compaction also have workbench-level UI.
extension DesktopTranscriptUpdates on ObservableChatMessageList {
  bool get changedOnlyTranscript {
    final id = lastContentMessageId;
    if (id == null || lastMutationAffectsPageChrome) return false;
    final item = messageById(id);
    if (item == null) return false;
    if (item.type == 1) return item.user == 2;
    final card = item.cardData;
    return card?['type'] == 'deep_thinking' ||
        (card?['type'] == 'agent_tool_summary' && !isAgentCompactionTool(card!));
  }
}

/// Resources scoped to the lifetime of exactly one agent process.
abstract interface class DesktopProcessResources {
  Future<void> close();
}

/// One desktop conversation's live ACP Agent process.
///
/// Sessions are independent and parallel: each [open] spawns its own process
/// and its own stdio JSON-RPC connection, keyed by the caller's conversation
/// id. Switching between conversations never cross-streams because events are
/// attributed through the shared coordinator by the host conversation id and
/// the ACP session identity this runtime explicitly opened.
class DesktopRuntime extends ChangeNotifier {
  final ChatConversationRuntimeCoordinator _coordinator =
      ChatConversationRuntimeCoordinator.instance;

  final Map<String, DesktopSession> _sessions = <String, DesktopSession>{};

  /// Maps the caller's string conversation ids to the shared coordinator's
  /// int conversation ids. Numeric ids keep their value; other id formats get
  /// a stable synthetic negative id that can never collide with a database
  /// conversation id.
  final Map<String, int> _hostConversationIds = <String, int>{};
  static int _nextSyntheticHostId = -1;

  /// Confirmed item identities per shared conversation: ACP item id
  /// (`messageId` / `toolCallId`) -> the local turn that streamed it live.
  /// A `session/load` replay may re-attribute an item only through this
  /// existing identity — never through a fabricated turn id — so replayed
  /// history merges into the entries this host already committed, and
  /// items nobody streamed live are ignored when local history exists.
  final Map<int, Map<String, String>> _hostItemTurns =
      <int, Map<String, String>>{};

  /// Upper bound per conversation so a long-lived session cannot grow the
  /// identity map without limit; oldest entries drop first.
  static const int _kMaxHostItemTurnsPerConversation = 2048;

  DesktopRuntime() : _inspect = false;

  /// Use the very same session parser, without creating durable chat history.
  DesktopRuntime.inspection() : _inspect = true;
  final bool _inspect;

  /// Spawns one Agent process and opens its official ACP session.
  ///
  /// With [sessionId] the runtime restores an existing ACP session through
  /// `session/load` (official replay) or `session/resume` (no replay),
  /// choosing whichever the Agent advertised in `initialize`. Without one it
  /// performs `session/new`.
  ///
  /// The shared projection is never cleared here. Locally committed messages
  /// keep their real identities across `session/new`, `session/load`, and
  /// `session/resume`. A `session/load` replay is confirmed only against the
  /// item identities this host streamed live (ACP v1 has no wire turn id and
  /// a replay has no host reservation, so nothing is fabricated): confirmed
  /// items merge into their original entries, unconfirmed items are ignored
  /// when local history already exists, and replay never becomes an active
  /// prompt.
  ///
  /// [initialMessages] is the cold-recovery seed: when the caller (e.g. the
  /// desktop window controller) owns durable history for a conversation that
  /// has no live projection yet, pass it here and it becomes the shared
  /// runtime's starting list with its real message ids preserved. The seed
  /// is applied only when the projection is still empty — a warm reopen
  /// keeps its existing messages, and a following `session/load` replay
  /// merges against the seeded identities instead of duplicating them.
  ///
  /// Failures never throw for agent-level problems: the returned session's
  /// [DesktopSession.error] carries a user-readable terminal and stays
  /// observable through [notifyListeners]. Only invalid arguments throw.
  Future<void> open({
    required String conversationId,
    required String cwd,
    required String executable,
    required List<String> args,
    String? sessionId,
    List<ChatMessageModel>? initialMessages,
    bool importHistory = false,
    bool recoverMissingSession = false,
    DesktopToolHandler? toolHandler,
    DesktopProcessResources? resources,
    Map<String, String> environment = const {},
    List<Map<String, dynamic>> mcpServers = const [],
    DesktopPermissionPolicy permissionPolicy = DesktopPermissionPolicy.ask,
  }) async {
    final normalizedId = conversationId.trim();
    if (normalizedId.isEmpty) {
      throw ArgumentError.value(conversationId, 'conversationId');
    }
    final normalizedCwd = cwd.trim();
    if (normalizedCwd.isEmpty) {
      throw ArgumentError.value(cwd, 'cwd');
    }
    final existing = _sessions[normalizedId];
    if (existing != null) {
      await close(normalizedId);
    }
    final hostConversationId = _hostConversationId(normalizedId);
    final runtime = _coordinator.ensureDesktopAcpRuntime(
      conversationId: hostConversationId,
    );
    if (initialMessages != null && initialMessages.isEmpty) {
      // Null means reuse the coordinator. Only an explicit empty seed
      // discards obsolete projections, never a load or reconnect.
      runtime.messages.replaceAllMessages(const []);
      _hostItemTurns.remove(hostConversationId);
    } else if (initialMessages != null && runtime.messages.isEmpty) {
      runtime.messages.replaceAllMessages(initialMessages);
    }
    // Only a conversation's messages survive a provider switch. Capabilities,
    // model selection, usage and commands are scoped to the new ACP session.
    final now = DateTime.now().millisecondsSinceEpoch;
    runtime.conversation = ConversationModel(
      id: hostConversationId,
      agentCwd: normalizedCwd,
      title: '',
      status: 0,
      messageCount: runtime.messages.length,
      createdAt: now,
      updatedAt: now,
    );
    runtime.acpConfigOptions = [];
    runtime.availableAcpCommands = [];
    runtime.lastAcpCompaction = null;
    runtime.acpAutoCompactThreshold = null;
    runtime.acpIdleCompactionAllowed = false;
    runtime.acpPromptCacheTtlMs = null;
    runtime.currentAcpModeId = null;
    runtime.acpSessionInfo = {};
    runtime.clearAcpSubagents();
    final session = DesktopSession._(
      conversationId: normalizedId,
      hostConversationId: hostConversationId,
      runtime: runtime,
      owner: this,
    );
    session._resources = resources;
    if (importHistory && runtime.messages.isEmpty && sessionId != null) {
      session._importHistory = [];
    }
    if (toolHandler != null) session._tools = DesktopMcpHost(toolHandler);
    session.permissionPolicy = permissionPolicy;
    _sessions[normalizedId] = session;
    notifyListeners();
    await session._start(
      cwd: normalizedCwd,
      executable: executable,
      args: args,
      requestedSessionId: sessionId?.trim(),
      recoverMissingSession:
          recoverMissingSession &&
          !importHistory &&
          runtime.messages.isNotEmpty,
      environment: environment,
      mcpServers: mcpServers,
    );
    if (identical(_sessions[normalizedId], session)) notifyListeners();
  }

  /// Sends one user prompt as one logical ACP turn.
  ///
  /// There is no queue and no auto-resend: sending while a turn is active
  /// throws, and a failed turn stays failed until the user sends again.
  Future<void> send(
    String conversationId,
    String text, {
    String? context,
    List<DesktopAttachment> attachments = const [],
    String? promptId,
  }) async {
    final session = _requireSession(conversationId);
    await session._send(
      text,
      context: context,
      attachments: attachments,
      promptId: promptId,
    );
  }

  Future<bool> steer(
    String conversationId, {
    required String expectedTurnId,
    required String requestId,
    required String text,
  }) => _requireSession(conversationId)
      ._steer(expectedTurnId: expectedTurnId, requestId: requestId, text: text);

  Future<void> setConfig(
    String conversationId,
    String optionId,
    Object value,
  ) => _requireSession(conversationId)._setConfig(optionId, value);

  Future<List<Map<String, dynamic>>> listSessions(
    String conversationId,
    String cwd,
  ) => _requireSession(conversationId)._listSessions(cwd);

  Future<void> deleteRemoteSession(String conversationId, String sessionId) =>
      _requireSession(conversationId)._deleteRemoteSession(sessionId);

  /// Cancels the active turn: pending permission requests are answered with
  /// the official `cancelled` outcome and a `session/cancel` notification is
  /// sent. The turn still ends at the official `session/prompt` response
  /// (`stopReason: cancelled`), which this runtime feeds through the shared
  /// reducer.
  Future<void> cancel(String conversationId) async {
    final session = _requireSession(conversationId);
    await session._cancel();
  }

  void cancelSubagent(String conversationId, AcpSubagentSession child) {
    final owner = _requireSession(conversationId);
    if (!owner.isReady ||
        owner._closed ||
        owner._failed ||
        !identical(owner.subagents[child.sessionId], child) ||
        !child.canCancel) {
      throw StateError('当前无法单独停止这个子智能体');
    }
    owner._cancelPermissions(child: child.sessionId);
    owner._connection!.notify(
      'session/cancel',
      acp.CancelNotification(sessionId: child.sessionId).toJson(),
    );
    _notifyDesktopChanged();
  }

  /// Closes the live session: pending permissions are cancelled,
  /// `session/close` is issued when the Agent advertised the capability, and
  /// the process is killed. The shared projection of this conversation stays
  /// owned by the coordinator until the next [open] resets it.
  Future<void> close(String conversationId) async {
    final session = _sessions[conversationId.trim()];
    if (session == null) return;
    await session._teardown();
    if (_inspect) {
      _coordinator.discardConversationRuntime(
        conversationId: session.hostConversationId,
        mode: kChatRuntimeModeAgent,
      );
    }
    notifyListeners();
  }

  void answerQuestion(
    String conversationId,
    DesktopPermissionRequest request, {
    Map<String, dynamic>? content,
    bool declined = false,
    bool allowCustomChoices = false,
  }) {
    final session = _requireSession(conversationId);
    final question = request.question;
    if (question == null || !session.pendingPermissions.contains(request)) {
      throw StateError('此问题已失效');
    }
    final response = content != null
        ? acp.CreateElicitationResponse.accept(
            content: question.validate(
              content,
              allowCustomChoices: allowCustomChoices,
            ),
          )
        : declined
        ? acp.CreateElicitationResponse.decline()
        : acp.CreateElicitationResponse.cancel();
    session._resolvePermission(request, response.toJson());
  }

  /// Answers a pending `session/request_permission` with the user's choice.
  Future<void> reply(
    String conversationId,
    String optionId, {
    DesktopPermissionRequest? request,
  }) async {
    final session = _requireSession(conversationId);
    await session._reply(optionId, request);
  }

  /// Switches the session mode (`session/set_mode`) when the Agent supports
  /// modes. The resulting `current_mode_update` keeps the shared runtime as
  /// the source of truth for the UI view.
  Future<void> setMode(String conversationId, String modeId) async {
    final session = _requireSession(conversationId);
    await session._setMode(modeId);
  }

  /// Switches the model through `session/set_config_option` using the
  /// config id the Agent advertised for the model category.
  Future<void> setModel(String conversationId, String modelId) async {
    final session = _requireSession(conversationId);
    await session._setModel(modelId);
  }

  /// Returns the live session for a conversation, or null.
  DesktopSession? lookup(String conversationId) =>
      _sessions[conversationId.trim()];

  /// All live sessions, keyed by conversation id.
  Map<String, DesktopSession> get sessions => Map.unmodifiable(_sessions);

  /// Closes every live session.
  Future<void> disposeAll() async {
    await Future.wait([
      for (final session in _sessions.values.toList()) session._teardown(),
    ]);
    notifyListeners();
  }

  void _notifyDesktopChanged() => notifyListeners();

  int _hostConversationId(String conversationId) {
    final existing = _hostConversationIds[conversationId];
    if (existing != null) return existing;
    final parsed = int.tryParse(conversationId);
    final hostId = parsed ?? _nextSyntheticHostId--;
    _hostConversationIds[conversationId] = hostId;
    return hostId;
  }

  void _rememberHostItemTurn(
    int hostConversationId,
    String itemId,
    String turnId,
  ) {
    final items = _hostItemTurns.putIfAbsent(
      hostConversationId,
      () => <String, String>{},
    );
    if (items.length >= _kMaxHostItemTurnsPerConversation &&
        !items.containsKey(itemId)) {
      items.remove(items.keys.first);
    }
    items[itemId] = turnId;
  }

  String? _hostTurnIdForAcpItem(int hostConversationId, String? itemId) {
    if (itemId == null || itemId.isEmpty) return null;
    return _hostItemTurns[hostConversationId]?[itemId];
  }

  /// Session-level `session/update` variants. They are explicitly allowed to
  /// arrive while no turn is active (usage, config, mode, session metadata).
  static const Set<String> _kSessionScopedUpdates = <String>{
    'current_mode_update',
    'config_option_update',
    'session_info_update',
    'available_commands_update',
    'usage_update',
    'compaction_update',
    'compaction_summary_chunk',
    'subagent_update',
    'session_message',
    'session_message_chunk',
  };

  /// Routes one Agent notification through the shared reducer.
  ///
  /// The host metadata is earned, not guessed: the desktop runtime opened
  /// this exact session via `session/new` / `session/load` / `session/resume`,
  /// so its events may admit themselves into the reserved runtime, and
  /// updates observed while a `session/load` is in flight are tagged as
  /// official replay.
  ///
  /// Turn-scoped updates without a wire turn id are attributed explicitly to
  /// the active host prompt reservation ([DesktopSession] `_activeTaskId`) —
  /// never to a text snapshot or timing guess. The same rule fences the
  /// opposite direction: turn-scoped traffic that arrives while no prompt is
  /// active and no replay is running (idle, foreign session, or after close)
  /// is dropped, so a delayed `session/update` can never re-introduce a turn
  /// on the shared runtime.
  void _handleAgentNotification(
    DesktopSession session,
    Map<String, dynamic> message,
  ) {
    // A torn-down or failed session is a stale connection by definition:
    // reject everything it emits from here on, including updates that carry
    // a wire turn id.
    if (session._closed || session._failed) return;
    final method = message['method'];
    if (method is! String || method.isEmpty) return;
    final rawParams = message['params'];
    final params = rawParams is Map
        ? rawParams.map((key, value) => MapEntry(key.toString(), value))
        : <String, dynamic>{};
    final eventSessionId = params['sessionId']?.toString().trim() ?? '';
    if (session.sessionId == null &&
        !session._ready &&
        method == 'session/update') {
      final update = params['update'];
      if (update is Map &&
          _kSessionScopedUpdates.contains(update['sessionUpdate']) &&
          session._setupUpdates.length < 64) {
        session._setupUpdates.add(message);
      }
      return;
    }
    final rootId = session.sessionId;
    if (rootId == null || eventSessionId.isEmpty) return;
    final rawUpdate = params['update'];
    final update = rawUpdate is Map
        ? rawUpdate.map((key, value) => MapEntry(key.toString(), value))
        : null;
    final sessionUpdate = update?['sessionUpdate']?.toString().trim();
    if (eventSessionId != rootId ||
        const {
          'subagent_update',
          'session_message',
          'session_message_chunk',
        }.contains(sessionUpdate)) {
      if (_inspect || method != 'session/update') return;
      final result = _coordinator.applyDesktopAcpEvent(
        conversationId: session.hostConversationId,
        rootSessionId: rootId,
        hostPromptId: session.activePromptId,
        event: {
          'method': method,
          'params': params,
          if (session._replaying) 'replay': true,
        },
      );
      if (result.handled) {
        if (!session._replaying &&
            sessionUpdate == 'subagent_update' &&
            update?.containsKey('state') == true) {
          final child = session.subagents[update?['sessionId']];
          if (child != null &&
              child.parentSessionId == eventSessionId &&
              child.state == 'idle' &&
              child.stopReason == 'cancelled') {
            session._cancelPermissions(child: child.sessionId);
          }
        }
        notifyListeners();
      }
      return;
    }
    final isSessionScoped = _kSessionScopedUpdates.contains(sessionUpdate);
    final wireTurnId = _firstNonEmpty([
      update?['turnId'],
      update?['turn_id'],
      params['turnId'],
      params['turn_id'],
    ]);
    final turnScopedWithoutWireId = wireTurnId == null && !isSessionScoped;
    final acpItemId = _firstNonEmpty([
      update?['messageId'],
      update?['message_id'],
      update?['toolCallId'],
      update?['tool_call_id'],
      update?['entryId'],
      update?['entry_id'],
    ]);
    final compaction =
        sessionUpdate == 'compaction_update' ||
        sessionUpdate == 'compaction_summary_chunk';
    if (session._replaying &&
        session._importHistory != null &&
        (!isSessionScoped || compaction)) {
      if (update != null) session._importHistory!.add(update);
      return;
    }
    if (compaction &&
        !session._replaying &&
        session._activeTaskId != null &&
        wireTurnId == null) {
      params['turnId'] = session._activeTaskId;
    }
    if (session._replaying && turnScopedWithoutWireId) {
      // Official `session/load` replay. ACP v1 gives no wire turn id and a
      // replay has no host prompt reservation, so attribution may come only
      // from an existing item identity: the item this host streamed live.
      // Confirmed items merge into their original entries (idempotent, no
      // duplicate inserts); unconfirmed items are ignored because the local
      // history already owns this conversation. History is never treated as
      // an active prompt and never fabricates a turn id.
      final confirmedTurnId = _hostTurnIdForAcpItem(
        session.hostConversationId,
        acpItemId == null ? null : jsonEncode([rootId, acpItemId]),
      );
      if (confirmedTurnId == null) {
        return;
      }
      params['turnId'] = confirmedTurnId;
    } else if (turnScopedWithoutWireId && session._busy) {
      if (session._activeTaskId == null) return;
      // Explicit host prompt reservation: this is the attribution boundary
      // for updates ACP v1 delivers without a wire turn id. Remember the
      // item identity so a later replay of the same item can confirm into
      // this exact turn.
      params['turnId'] = session._activeTaskId;
      if (acpItemId != null) {
        _rememberHostItemTurn(
          session.hostConversationId,
          jsonEncode([rootId, acpItemId]),
          session._activeTaskId!,
        );
      }
    } else if (turnScopedWithoutWireId && !session._busy) {
      // Idle traffic on a live process. The connection is dead after a
      // close; this guard covers turn-scoped updates while no prompt is
      // active, which must not resurrect a turn.
      return;
    }
    if (!session._busy &&
        !session._replaying &&
        wireTurnId != null &&
        !isSessionScoped) {
      // Idle traffic with a wire turn id may only flow for a turn identity
      // this runtime actually admitted. An ended turn is fenced by the
      // shared runtime's completed-turn tombstones; a never-seen turn id
      // cannot create a turn while no prompt is active.
      final runtime = session._runtime;
      final knownTurnId =
          runtime.activeAcpTurnId == wireTurnId ||
          runtime.completedAcpTurnIds.contains(wireTurnId) ||
          runtime.completedAgentTurnIds.contains(wireTurnId) ||
          runtime.acpTurnToRunIds.containsKey(wireTurnId) ||
          runtime.acpTurnToRunIds.keys.any(
            (key) => key == wireTurnId || key.endsWith(':$wireTurnId'),
          );
      if (!knownTurnId) return;
    }
    final event = <String, dynamic>{
      'method': method,
      'params': params,
      'allowImplicitTurnAdmission': true,
      if (session._replaying) 'replay': true,
    };
    final messages = session.messages;
    final revision = messages.lastMutationRevision;
    final result = _coordinator.applyDesktopAcpEvent(
      conversationId: session.hostConversationId,
      event: event,
    );
    if (method == 'session/update') {
      if (sessionUpdate == 'available_commands_update' &&
          !session._commandsReceived.isCompleted) {
        session._commandsReceived.complete();
      }
      if (sessionUpdate == 'config_option_update' ||
          sessionUpdate == 'current_mode_update') {
        session._refreshConfigFromRuntime();
      }
      if (sessionUpdate == 'session_info_update' &&
          result.handled &&
          !session._replaying) {
        session._readSessionInfo();
      }
    }
    // The observable transcript has already delivered a single-item delta.
    // Structural, multi-item, replay and session changes still notify the host.
    final rowUpdate = result.handled &&
        session.busy &&
        !session._replaying &&
        method == 'session/update' &&
        const {'agent_message_chunk', 'agent_thought_chunk', 'tool_call_update'}.contains(sessionUpdate) &&
        messages.lastMutationRevision == revision + 1 &&
        messages.changedOnlyTranscript;
    if (!rowUpdate) notifyListeners();
    if (!result.handled && !session._replaying) {
      debugPrint(
        '[DesktopRuntime] unhandled $method ($sessionUpdate) for conversation '
        '${session.conversationId}',
      );
    } else if (result.compatibilityWarning != null) {
      debugPrint(
        '[DesktopRuntime] $method quarantined by the shared reducer '
        '(conversation ${session.conversationId}): '
        '${result.compatibilityWarning}',
      );
    }
  }

  /// Answers Agent -> client requests. Only the officially advertised client
  /// capabilities are implemented here; anything else — including `fs/*` and
  /// `terminal/*`, which this client never advertises — is a typed `-32601`,
  /// so the host never touches arbitrary paths on an Agent's behalf.
  Future<Object?> _handleAgentRequest(
    DesktopSession session,
    String method,
    Map<String, dynamic> params,
    acp.RequestContext? request,
  ) async {
    if (session._closed || session._failed) {
      throw acp.RequestError.resourceNotFound();
    }
    final source = params['sessionId'];
    final valid =
        source is String &&
        (source == session.sessionId
            ? session.busy
            : session.subagents.containsKey(source));
    if (method == 'elicitation/create') {
      if (!valid || params['mode'] != 'form') {
        return acp.CreateElicitationResponse.cancel().toJson();
      }
      return session._ask(params, request);
    }
    if (method != 'session/request_permission') {
      throw acp.RequestError.methodNotFound(method);
    }
    if (!valid) {
      return {
        'outcome': {'outcome': 'cancelled'},
      };
    }
    return session._openPermissionRequest(params, request);
  }

  /// Terminal path when the process dies without an official close: the
  /// desktop host surfaces the transport terminal through the same shared
  /// reducer path, and never resurrects the process on its own.
  void _handleConnectionClosed(DesktopSession session, Object? error) {
    if (session._closed) return;
    session._connection = null;
    session._fail(error ?? StateError('The ACP agent process exited.'));
  }

  DesktopSession _requireSession(String conversationId) {
    final session = _sessions[conversationId.trim()];
    if (session == null) {
      throw StateError(
        'No desktop Agent session for conversation "$conversationId". '
        'Open it first.',
      );
    }
    return session;
  }
}

String? _firstNonEmpty(List<Object?> values) {
  for (final value in values) {
    final text = value?.toString().trim() ?? '';
    if (text.isNotEmpty) return text;
  }
  return null;
}

/// One selectable choice in a session's mode or model list.
class DesktopConfigChoice {
  const DesktopConfigChoice({
    required this.id,
    required this.name,
    this.description = '',
    this.efforts = const [],
    this.recommendedEffort,
  });

  final String id;
  final String name;
  final String description;
  final List<String> efforts;
  final String? recommendedEffort;

  @override
  String toString() => 'DesktopConfigChoice($id, $name)';
}

/// One option of a pending `session/request_permission`.
class DesktopPermissionOption {
  const DesktopPermissionOption({
    required this.optionId,
    required this.name,
    this.kind,
    this.description = '',
  });

  final String optionId;
  final String name;

  /// The ACP kind hint (`allow_once`, `allow_always`, `reject_once`,
  /// `reject_always`) when the Agent provided one.
  final String? kind;
  final String description;
}

/// An active, session-scoped ACP request for approval or form input.
class DesktopPermissionRequest {
  const DesktopPermissionRequest({
    required this.options,
    this.childSessionId,
    this.toolCallId,
    this.toolTitle,
    this.toolKind,
    this.detail = '',
    this.requestId,
    this.question,
  });

  final DesktopQuestion? question;
  final String? childSessionId;
  final String detail;
  final String? requestId;
  final List<DesktopPermissionOption> options;

  /// Identity of the tool call this request belongs to, when provided.
  final String? toolCallId;
  final String? toolTitle;
  final String? toolKind;
}
