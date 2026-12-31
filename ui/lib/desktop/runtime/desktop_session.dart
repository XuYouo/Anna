part of 'desktop_runtime.dart';

class _DesktopPendingPermission {
  const _DesktopPendingPermission({
    required this.request,
    required this.completer,
  });

  final DesktopPermissionRequest request;
  final Completer<Map<String, dynamic>> completer;

  void cancel() {
    if (!completer.isCompleted) {
      completer.complete(
        request.question == null
            ? DesktopSession._cancelled
            : acp.CreateElicitationResponse.cancel().toJson(),
      );
    }
  }
}

/// The live view of one desktop conversation's ACP session.
///
/// Every field here is a read of state the shared runtime or the stdio
/// connection already owns. `messages` is the coordinator's projected message
/// list — the exact [ObservableChatMessageList] the chat UI consumes — so a
/// desktop renderer listens on it the same way the phone chat page does.
class DesktopSession {
  DesktopSession._({
    required this.conversationId,
    required this.hostConversationId,
    required ChatConversationRuntimeState runtime,
    required DesktopRuntime owner,
  }) : _runtime = runtime,
       _owner = owner;

  /// The caller's conversation id (string form).
  final String conversationId;
  DesktopProcessResources? _resources;

  /// The shared coordinator's conversation id this session projects into.
  final int hostConversationId;

  final ChatConversationRuntimeState _runtime;
  final DesktopRuntime _owner;

  DesktopAcpConnection? _connection;
  DesktopMcpHost? _tools;
  String? _sessionId;
  bool _busy = false;
  bool _closed = false;
  bool _ready = false;
  bool _replaying = false;
  List<Map<String, dynamic>>? _importHistory;
  bool _failed = false;
  String? _error;
  String? _activeTaskId;
  Map<String, dynamic> _agentCapabilities = <String, dynamic>{};

  final List<_DesktopPendingPermission> _permissions = [];
  _DesktopPendingPermission? get _pendingPermission => _permissions.firstOrNull;
  final List<Map<String, dynamic>> _setupUpdates = [];
  DesktopPermissionPolicy permissionPolicy = DesktopPermissionPolicy.ask;
  int get pendingPermissionCount => _permissions.length;
  Map<String, AcpSubagentSession> get subagents =>
      Map.unmodifiable(_runtime.acpSubagents);
  int get subagentRevision => _runtime.acpSubagentRevision;
  List<Map<String, dynamic>> get commands =>
      List.unmodifiable(_runtime.availableAcpCommands);
  ChatMessageModel? get lastCompaction => _runtime.lastAcpCompaction;
  int? get autoCompactThreshold => _runtime.acpAutoCompactThreshold;
  bool get idleCompactionAllowed => _runtime.acpIdleCompactionAllowed;
  int? get promptCacheTtlMs => _runtime.acpPromptCacheTtlMs;
  final _commandsReceived = Completer<void>();
  Future<void> waitForCommands() => _commandsReceived.future.timeout(
    const Duration(seconds: 2),
    onTimeout: () {},
  );
  int? get contextUsed =>
      _runtime.conversation?.latestPromptTokensUpdatedAt == 0
      ? null
      : _runtime.conversation?.latestPromptTokens;
  int? get contextLimit =>
      contextUsed == null ? null : _runtime.conversation?.promptTokenThreshold;
  Map<String, dynamic> _lastUsage = const {};
  Map<String, dynamic> get lastUsage => Map.unmodifiable(_lastUsage);
  String? _lastStopReason;
  String? _suggestion;
  String? get promptSuggestion =>
      _ready && !_busy && _lastStopReason == 'end_turn' ? _suggestion : null;
  void dismissPromptSuggestion() {
    if (_suggestion == null) return;
    _suggestion = null;
    _owner._notifyDesktopChanged();
  }

  String? _sessionTitle;
  String? get sessionTitle => _sessionTitle;

  void _readSessionInfo() {
    // Each session_info_update is a patch. A later suggestion may omit title.
    final title = _runtime.acpSessionInfo['title'];
    if (_lastPromptMessageId != null &&
        title is String &&
        title.trim().isNotEmpty) {
      _sessionTitle = title.trim();
    }
    // Only read metadata admitted by the shared session reducer. It never
    // becomes a chat item or draft until the user explicitly accepts it.
    final meta = _normalizeStringKeyMap(_runtime.acpSessionInfo['_meta']);
    final hints = _normalizeStringKeyMap(
      meta?['promptSuggestions'],
    )?['suggestions'];
    if (hints is! List) return;
    _suggestion = null;
    if (!_ready || _busy || _lastStopReason != 'end_turn') return;
    for (final hint in hints) {
      final text = hint is Map ? hint['text'] : null;
      if (text is String && text.trim().isNotEmpty && text.length <= 1000) {
        _suggestion = text.trim();
        return;
      }
    }
  }

  String? _version;
  String? get agentVersion => _version;
  DesktopAuthStatus _auth = const DesktopAuthStatus();
  DesktopAuthStatus get authStatus => _connection?.status ?? _auth;
  bool get supportsLogout =>
      _normalizeStringKeyMap(_agentCapabilities['auth'])?['logout'] is Map;
  bool _supportsLogin = false;
  bool get supportsLogin => _supportsLogin;
  String? get lastStopReason => _lastStopReason;
  String? _modeConfigId;
  String? get activePromptId => _activeTaskId;

  /// Reserved by the host at admission, never inferred from the latest row.
  String? _lastPromptMessageId;
  String? get lastPromptMessageId => _lastPromptMessageId;
  bool _supportsSteering = false;
  bool get supportsSteering => _supportsSteering;
  bool get steeringInputPending => _runtime.isSteeringInputPending;
  bool get supportsLoad => _agentCapabilities['loadSession'] == true;
  bool supports(String name) =>
      _normalizeStringKeyMap(_agentCapabilities['sessionCapabilities'])
          ?.containsKey(name) ==
      true;
  bool get resumable => supportsLoad || supports('resume');

  List<DesktopConfigChoice> _modes = const <DesktopConfigChoice>[];
  List<DesktopConfigChoice> _models = const <DesktopConfigChoice>[];
  String? _currentModeId;
  String? _currentModelId;
  String? _modelConfigId;

  /// The official ACP session id once `session/new`, `session/load`, or
  /// `session/resume` returned (or accepted) it.
  String? get sessionId => _sessionId;

  /// Whether a `session/prompt` turn is currently in flight.
  bool get busy => _busy;

  /// The most recent terminal problem (setup failure, process exit, or a
  /// failed prompt), formatted for direct user display. Cleared by the next
  /// successful send.
  String? get error => _error;

  /// The shared projection message list for this conversation. Newest live
  /// assistant entries are inserted at index 0 by the reducer; every entry
  /// carries `createAt`, so renderers can order deterministically. Listen on
  /// this list and on [DesktopRuntime] for changes.
  ObservableChatMessageList get messages => _runtime.messages;

  /// The pending `session/request_permission`, if any. Options carry their
  /// ACP `optionId`, display `name`, `kind` hint, and best-effort
  /// `description`.
  DesktopPermissionRequest? get permission => _pendingPermission?.request;
  List<DesktopPermissionRequest> get pendingPermissions =>
      List.unmodifiable(_permissions.map((entry) => entry.request));

  /// Session modes the Agent advertised (structured `modes` field and/or the
  /// `mode` config option category).
  List<DesktopConfigChoice> get modes => List.unmodifiable(_modes);

  String? get currentModeId => _currentModeId;

  /// Models the Agent advertised (structured `models` field and/or the
  /// `model` config option category).
  List<DesktopConfigChoice> get models => List.unmodifiable(_models);

  String? get currentModelId => _currentModelId;

  /// The raw, UI-readable `configOptions` payload as projected into the
  /// shared runtime, for surfaces that want more than mode/model.
  List<Map<String, dynamic>> get configOptions =>
      List.unmodifiable(_runtime.acpConfigOptions);

  /// Raw `agentCapabilities` from `initialize`.
  Map<String, dynamic> get agentCapabilities =>
      Map.unmodifiable(_agentCapabilities);

  bool get isReady => _ready;

  /// The underlying process, exposed for the phone remote bridge so it can
  /// multiplex the same official stdio bytes.
  Process? get process => _connection?.process;

  Future<void> _start({
    required String cwd,
    required String executable,
    required List<String> args,
    required String? requestedSessionId,
    required bool recoverMissingSession,
    required Map<String, String> environment,
    required List<Map<String, dynamic>> mcpServers,
  }) async {
    try {
      final resources = _resources;
      final connection = resources is DesktopBridgeLaunch
          ? await DesktopAcpConnection._linked(resources)
          : await DesktopAcpConnection.start(
              canStart: () => !_closed && !_failed,
              executable: executable,
              environment: environment,
              args: args,
              cwd: cwd,
            );
      _connection = connection;
      // The owning window can close before Process.start completes.
      if (_closed) {
        await _kill();
        return;
      }
      connection._session = this;
      connection.onRequest = (method, params, request) =>
          _owner._handleAgentRequest(this, method, params, request);
      connection.onClosed = (error) =>
          _owner._handleConnectionClosed(this, error);

      final initResult = await connection.initialize(login: _owner._inspect);
      _applyInitializeResult(initResult);
      final sessionCaps = _normalizeStringKeyMap(
        _agentCapabilities['sessionCapabilities'],
      );
      final ephemeral =
          _normalizeStringKeyMap(sessionCaps?['_meta'])?['ephemeral'] is Map;
      if (_owner._inspect) {
        await connection.readStatus(initResult);
        _auth = connection.status;
        if (_auth.state == 'unauthenticated') {
          final capabilities = _airMetadata(initResult)?['capabilities'];
          if (capabilities is List && capabilities.contains('knownModels')) {
            final known = await connection.request('_providers/models', {});
            _models = parseConfigChoices(
              _normalizeStringKeyMap(known)?['knownModels'],
            );
          }
          // Authentication can be inspected before an Agent accepts session/new.
          return;
        }
      }

      final httpMcp =
          _normalizeStringKeyMap(
            _agentCapabilities['mcpCapabilities'],
          )?['http'] ==
          true;
      final tools = _tools;
      final bridge = httpMcp ? null : DesktopMcpHost.bundledStdioCommand;
      final localTools = tools != null && (httpMcp || bridge != null)
          ? await tools.open(
              stdioCommand: bridge,
              redact: connection._secrets.add,
            )
          : null;
      if (_closed || _failed) return;
      final setupParams = <String, dynamic>{
        'cwd': cwd,
        if (localTools != null && supports('systemPrompt'))
          'systemPrompt': acp.SystemPrompt(
            mode: 'append',
            content: [
              acp.TextContentBlock(text: DesktopMcpHost.delegationInstructions),
            ],
          ).toJson(),
        if (_owner._inspect && ephemeral)
          '_meta': {
            'codex': {'ephemeral': true},
          },
        'mcpServers': [
          ?localTools,
          for (final server in mcpServers)
            if (server['type'] != 'http' ||
                _normalizeStringKeyMap(
                      _agentCapabilities['mcpCapabilities'],
                    )?['http'] ==
                    true)
              server,
        ],
      };
      if (requestedSessionId != null && requestedSessionId.isNotEmpty) {
        final loadSupported = _agentCapabilities['loadSession'] == true;
        final sessionCapabilities = _normalizeStringKeyMap(
          _agentCapabilities['sessionCapabilities'],
        );
        final resumeSupported =
            sessionCapabilities?.containsKey('resume') ?? false;
        if (!loadSupported && !resumeSupported && !recoverMissingSession) {
          throw StateError(
            'This Agent does not support session/load or session/resume, '
            'so the conversation cannot be reopened with the existing '
            'session.',
          );
        }
        // Bind the requested session id BEFORE the setup request: replay
        // notifications arrive while `session/load` is still in flight, and
        // the notification router must already recognize this session as
        // host-owned instead of foreign.
        if (loadSupported || resumeSupported) {
          _sessionId = requestedSessionId;
          try {
            await _loadSession(
              connection: connection,
              method: loadSupported ? 'session/load' : 'session/resume',
              sessionId: requestedSessionId,
              setupParams: setupParams,
            );
          } on _MissingNativeSession {
            // A definitive refusal belongs to session selection. Never
            // redirect an ambiguous load, active work, or a submitted prompt.
            if (!recoverMissingSession ||
                _closed ||
                _failed ||
                _permissions.isNotEmpty ||
                subagents.isNotEmpty ||
                _commandsReceived.isCompleted ||
                contextUsed != null) {
              rethrow;
            }
            _sessionId = null;
            requestedSessionId = null;
          }
        } else {
          requestedSessionId = null;
        }
      }
      if (_sessionId == null) {
        final result = await connection.request('session/new', setupParams);
        _applySessionSetup(result);
      }
      if (_sessionId == null ||
          (requestedSessionId != null &&
              requestedSessionId.isNotEmpty &&
              _sessionId != requestedSessionId)) {
        throw StateError('Agent 返回了无效的会话标识');
      }
      _ready = !_closed && !_failed;
      if (_ready) {
        if (_importHistory != null) {
          _owner._coordinator.importDesktopAcpHistory(
            conversationId: hostConversationId,
            sessionId: _sessionId!,
            updates: _importHistory!,
          );
          _importHistory = null;
        }
        for (final update in _setupUpdates) {
          _owner._handleAgentNotification(this, update);
        }
      }
      _setupUpdates.clear();
    } on Object catch (error) {
      // The session never secured its identity: stop claiming the requested
      // id so the dead session cannot be mistaken for a live connection.
      _sessionId = null;
      _auth = authStatus;
      _fail(error);
      await _kill();
    }
  }

  Future<void> _loadSession({
    required DesktopAcpConnection connection,
    required String method,
    required String sessionId,
    required Map<String, dynamic> setupParams,
  }) async {
    // Replay is host-annotated: updates that arrive while the load request is
    // in flight are official history, and the session this host explicitly
    // opened may admit itself into the reserved runtime. Replay items merge
    // through official ACP identities only (the shared reducer owns the
    // merge); items without a confirmed identity are dropped by the runtime
    // router, and the local message list is never cleared or rewritten by
    // text heuristics.
    _replaying = method == 'session/load';
    try {
      final result = await connection.request(method, <String, dynamic>{
        ...setupParams,
        'sessionId': sessionId,
      });
      _applySessionSetup(result, requestedSessionId: sessionId);
    } finally {
      _replaying = false;
    }
  }

  void _applyInitializeResult(Object? result) {
    final map = _normalizeStringKeyMap(result);
    if (map == null) return;
    _version = _normalizeStringKeyMap(
      map['agentInfo'],
    )?['version']?.toString().trim();
    _supportsLogin =
        map['authMethods'] is List && (map['authMethods'] as List).isNotEmpty;
    final capabilities = _normalizeStringKeyMap(map['agentCapabilities']);
    _agentCapabilities = capabilities ?? <String, dynamic>{};
    final meta = _normalizeStringKeyMap(map['_meta']);
    _supportsSteering =
        _normalizeStringKeyMap(meta?['steering'])?['supported'] == true;
  }

  void _applySessionSetup(Object? result, {String? requestedSessionId}) {
    final map = _normalizeStringKeyMap(result);
    if (map != null) {
      final returned = map['sessionId']?.toString().trim() ?? '';
      if (returned.isNotEmpty) _sessionId = returned;
    }
    _sessionId ??= (requestedSessionId == null || requestedSessionId.isEmpty)
        ? null
        : requestedSessionId;
    if (map == null) return;

    final modesObject = _normalizeStringKeyMap(map['modes']);
    if (modesObject != null) {
      final parsed = parseConfigChoices(modesObject['availableModes']);
      if (parsed.isNotEmpty) _modes = parsed;
      final current = modesObject['currentModeId']?.toString().trim() ?? '';
      if (current.isNotEmpty) _currentModeId = current;
    }
    final modelsObject = _normalizeStringKeyMap(map['models']);
    if (modelsObject != null) {
      final parsed = parseConfigChoices(modelsObject['availableModels']);
      if (parsed.isNotEmpty) _models = parsed;
      final current = modelsObject['currentModelId']?.toString().trim() ?? '';
      if (current.isNotEmpty) _currentModelId = current;
    }
    final rawConfigOptions = map['configOptions'];
    if (rawConfigOptions is List) {
      final normalized = <Map<String, dynamic>>[
        for (final item in rawConfigOptions)
          if (item is Map)
            item.map((key, value) => MapEntry(key.toString(), value)),
      ];
      // Same owner as the reducer's config_option_update projection: the
      // shared runtime state stays the single source of truth.
      _runtime.acpConfigOptions = normalized;
      _absorbConfigOptions(normalized);
    }
  }

  static Object? configValue(Map<String, dynamic> option) {
    final raw = option['currentValue'];
    return raw is Map ? raw['value'] ?? raw['id'] : raw;
  }

  void _absorbConfigOptions(List<Map<String, dynamic>> options) {
    for (final option in options) {
      final category = (option['category'] ?? option['id'] ?? '')
          .toString()
          .toLowerCase()
          .trim();
      final rawChoices = option['options'];
      if (rawChoices is! List) continue;
      final parsed = parseConfigChoices(rawChoices);
      if (parsed.isEmpty) continue;
      final currentId = configValue(option)?.toString().trim() ?? '';
      if (category == 'mode') {
        _modeConfigId = option['id']?.toString();
        _modes = parsed;
        if (currentId.isNotEmpty) _currentModeId = currentId;
      } else if (category == 'model') {
        _models = parsed;
        final configId = option['id']?.toString().trim() ?? '';
        if (configId.isNotEmpty) _modelConfigId = configId;
        if (currentId.isNotEmpty) _currentModelId = currentId;
      }
    }
  }

  static Map<String, dynamic>? _airMetadata(Map<String, dynamic> map) {
    final meta = _normalizeStringKeyMap(map['_meta']);
    final extensions = _normalizeStringKeyMap(meta?['jetbrains']);
    return _normalizeStringKeyMap(extensions?['air']);
  }

  static List<DesktopConfigChoice> parseConfigChoices(Object? rawChoices) {
    if (rawChoices is! List) return const <DesktopConfigChoice>[];
    final choices = <DesktopConfigChoice>[];
    for (final rawChoice in rawChoices) {
      if (rawChoice is! Map) continue;
      final choice = rawChoice.map(
        (key, value) => MapEntry(key.toString(), value),
      );
      if (choice['options'] is List) {
        final group = (choice['name'] ?? choice['group'] ?? '')
            .toString()
            .trim();
        for (final sub in parseConfigChoices(choice['options'])) {
          choices.add(
            DesktopConfigChoice(
              id: sub.id,
              name: sub.name,
              efforts: sub.efforts,
              recommendedEffort: sub.recommendedEffort,
              description: [
                if (group.isNotEmpty) group,
                if (sub.description.isNotEmpty) sub.description,
              ].join(' · '),
            ),
          );
        }
        continue;
      }
      final id = (choice['value'] ?? choice['id'] ?? choice['modelId'])
          ?.toString()
          .trim();
      if (id == null || id.isEmpty) continue;
      final effort = _normalizeStringKeyMap(
        _airMetadata(choice)?['reasoningEfforts'],
      );
      final values = effort?['values'];
      choices.add(
        DesktopConfigChoice(
          id: id,
          efforts: values is List
              ? values.whereType<String>().toList()
              : const [],
          recommendedEffort: effort?['recommended']?.toString(),
          name: choice['name']?.toString().trim().isNotEmpty == true
              ? choice['name'].toString()
              : id,
          description: choice['description']?.toString() ?? '',
        ),
      );
    }
    return choices;
  }

  /// Re-reads mode/model/config state from the shared runtime after the
  /// reducer projected a `current_mode_update` / `config_option_update`.
  void _refreshConfigFromRuntime() {
    _currentModeId = _runtime.currentAcpModeId ?? _currentModeId;
    _absorbConfigOptions(_runtime.acpConfigOptions);
  }

  Object? _readingAttachments;

  static String promptUserId(String promptId) => '$promptId-user';
  static String promptTurnId(String promptId) => '$promptId-ai';

  // The composer can display this same message while the session opens.
  // Only _send inserts it into the conversation, after admission checks.
  static ChatMessageModel promptMessage(
    String promptId,
    String text,
    List<DesktopAttachment> attachments, {
    String? modelId,
  }) {
    final id = promptUserId(promptId);
    return ChatMessageModel(
      id: id,
      type: 1,
      user: 1,
      content: {
        'id': id,
        'text': text,
        if (attachments.isNotEmpty)
          'attachments': attachments.map((a) => a.toJson()).toList(),
        'modelId': ?modelId,
      },
    );
  }

  Future<void> _send(
    String text, {
    String? context,
    required List<DesktopAttachment> attachments,
    String? promptId,
  }) async {
    if (text.trim().isEmpty && attachments.isEmpty) {
      throw ArgumentError.value(text, 'text', 'Prompt text is empty.');
    }
    if (_closed) {
      throw StateError('This desktop Agent session is closed.');
    }
    if (_busy || _readingAttachments != null) {
      throw StateError(
        'A prompt is already active for conversation "$conversationId"; '
        'desktop runtimes never queue or auto-resend prompts.',
      );
    }
    final connection = _connection;
    final sessionId = _sessionId;
    if (!_ready || connection == null || sessionId == null) {
      throw StateError(
        'The desktop Agent session for "$conversationId" is not open yet.',
      );
    }

    final compactCommand =
        attachments.isEmpty &&
        context == null &&
        DesktopHandoff.compactFocus(text) == '';
    if (compactCommand &&
        !DesktopHandoff.supportsCommand(commands, 'compact')) {
      throw _DesktopAgentProblem('当前 Agent 未提供原生 /compact 命令');
    }
    final List<acp.ContentBlock> blocks;
    if (attachments.isEmpty && context == null) {
      blocks = [acp.TextContentBlock(text: text)];
    } else {
      final read = Object();
      _readingAttachments = read;
      try {
        blocks = await _promptBlocks(
          text: text,
          context: context,
          attachments: attachments,
          capabilities: _agentCapabilities,
        );
        if (_readingAttachments != read) throw StateError('已取消发送');
      } finally {
        if (_readingAttachments == read) _readingAttachments = null;
      }
    }
    if (_closed ||
        _busy ||
        !_ready ||
        connection != _connection ||
        sessionId != _sessionId) {
      throw StateError('会话已改变，请检查后重新发送');
    }
    final baseId =
        promptId ??
        'desktop-$hostConversationId-${DateTime.now().microsecondsSinceEpoch}';
    final taskId = promptTurnId(baseId);
    final prompt = promptMessage(
      baseId,
      text,
      attachments,
      modelId: _currentModelId,
    );
    final userMessageId = prompt.id;
    _lastPromptMessageId = userMessageId;
    _activeTaskId = taskId;
    _busy = true;
    _error = null;
    _lastStopReason = null;
    _suggestion = null;
    _lastUsage = const {};
    final coordinator = _owner._coordinator;
    // The host commits the user message before the official turn starts;
    // live ACP echoes converge on it through the shared reducer's
    // dispatch-id rule (`<base>-ai` -> `<base>-user`).
    _runtime.messages.insert(0, prompt);
    coordinator.registerTask(
      taskId: taskId,
      conversationId: hostConversationId,
      mode: kChatRuntimeModeAgent,
      fromDesktopHost: true,
    );
    coordinator.beginAcpTurn(
      taskId: taskId,
      conversationId: hostConversationId,
      mode: kChatRuntimeModeAgent,
      fromDesktopHost: true,
    );
    coordinator.bindAcpSession(
      taskId: taskId,
      conversationId: hostConversationId,
      mode: kChatRuntimeModeAgent,
      sessionId: sessionId,
    );
    _owner._notifyDesktopChanged();

    Object? failure;
    String? stopReason;
    try {
      final result = await connection.request(
        'session/prompt',
        acp.PromptRequest(sessionId: sessionId, prompt: blocks).toJson(),
      );
      final resultMap = _normalizeStringKeyMap(result);
      _lastUsage = _normalizeStringKeyMap(resultMap?['usage']) ?? const {};
      stopReason = resultMap?['stopReason']?.toString();
      if (stopReason == null || stopReason.isEmpty) {
        throw StateError('Agent 返回的 PromptResponse 缺少 stopReason');
      }
    } on Object catch (error) {
      failure = error;
      if (connection.exited && !_closed) _fail(error);
    }
    // A process failure may already have applied this turn's terminal via
    // `_fail`, which clears `_activeTaskId`. Ownership of the local turn id
    // is the guard: only the first terminal for this logical turn is ever
    // applied, never a duplicate.
    final stillOwnsTurn = identical(_activeTaskId, taskId);
    if (!_closed && stillOwnsTurn) {
      _lastStopReason = failure == null ? stopReason : null;
      final index = messages.indexWhere(
        (m) => m.id == userMessageId && m.user == 1,
      );
      if (index >= 0 && _lastUsage.isNotEmpty) {
        final counters = <String, dynamic>{
          for (final name in const [
            'inputTokens',
            'outputTokens',
            'cacheReadTokens',
            'cacheWriteTokens',
            'thoughtTokens',
            'totalTokens',
          ])
            if (_lastUsage[name] is num)
              name: (_lastUsage[name] as num).toInt(),
        };
        if (counters.isNotEmpty) {
          messages[index] = messages[index].copyWith(turnUsage: counters);
        }
      }
      // Background child requests can outlive the enclosing prompt.
      _cancelPermissions(parentOnly: true);
      if (failure != null) {
        _error = _desktopProblem(failure);
      }
      // One logical turn, one terminal: the official PromptResponse (or its
      // transport terminal) goes through the same reducer path as phone.
      coordinator.applyDesktopAcpPromptResponse(
        taskId: taskId,
        conversationId: hostConversationId,
        compactCommand: compactCommand,
        sessionId: sessionId,
        stopReason: failure == null ? stopReason : null,
        error: failure == null ? null : _error,
      );
      _busy = false;
      _activeTaskId = null;
      _owner._notifyDesktopChanged();
    }
  }

  /// This extension only inserts into the turn that owns this prompt.
  /// It must never start a new turn when the target has already finished.
  Future<bool> _steer({
    required String expectedTurnId,
    required String requestId,
    required String text,
  }) async {
    final sessionId = _sessionId;
    final connection = _connection;
    if (!supportsSteering ||
        !_busy ||
        _closed ||
        _failed ||
        sessionId == null ||
        connection == null ||
        expectedTurnId != _activeTaskId ||
        text.trim().isEmpty ||
        steeringInputPending) {
      return false;
    }
    _runtime.isSteeringInputPending = true;
    _owner._notifyDesktopChanged();
    bool echoed() =>
        messages.any((m) => m.streamMeta?['steeringRequestId'] == requestId);
    try {
      final response = _normalizeStringKeyMap(
        await connection.request(
          '_session/steering',
          AgentRuntimeService.steeringInput(
            sessionId: sessionId,
            expectedTurnId: expectedTurnId,
            requestId: requestId,
            text: text,
          ),
        ),
      );
      if (echoed()) return true;
      if (response?['outcome'] == 'promptRequired') return false;
      if (response?['outcome'] != 'injected') {
        throw StateError('Agent 未确认这条补充，已保留草稿');
      }
      // Some v1 providers only acknowledge the insertion. Keep the actual
      // user's input under the original host reservation like an initial send.
      final id = '$requestId-agent-user';
      messages.insert(
        0,
        ChatMessageModel(
          id: id,
          user: 1,
          type: 1,
          content: {'id': id, 'text': text},
          streamMeta: {
            'sessionId': sessionId,
            'turnId': expectedTurnId,
            'runId': expectedTurnId,
            'kind': 'user_message',
            'steeringRequestId': requestId,
          },
        ),
      );
      return true;
    } catch (_) {
      if (echoed()) return true;
      rethrow;
    } finally {
      _runtime.isSteeringInputPending = false;
      if (!_closed) _owner._notifyDesktopChanged();
    }
  }

  Future<void> _cancel() async {
    _readingAttachments = null;
    if (!_busy && !subagents.values.any((child) => child.active)) return;
    // Official cancellation contract: answer every pending
    // session/request_permission with the cancelled outcome, then notify
    // session/cancel. The terminal remains the official prompt response.
    _cancelPermissions(parentOnly: true);
    final connection = _connection;
    final sessionId = _sessionId;
    if (connection != null && sessionId != null && !connection.exited) {
      connection.notify(
        'session/cancel',
        acp.CancelNotification(sessionId: sessionId).toJson(),
      );
    }
    _owner._notifyDesktopChanged();
  }

  Future<void> _reply(
    String optionId,
    DesktopPermissionRequest? request,
  ) async {
    final pending = request ?? permission;
    if (pending == null || pending.question != null) {
      throw StateError(
        'Conversation "$conversationId" has no pending permission request.',
      );
    }
    final normalized = optionId.trim();
    final match = pending.options
        .where((option) => option.optionId == normalized)
        .firstOrNull;
    if (match == null) {
      throw ArgumentError.value(
        optionId,
        'optionId',
        'Not one of the pending permission options.',
      );
    }
    _resolvePermission(pending, <String, dynamic>{
      'outcome': <String, dynamic>{
        'outcome': 'selected',
        'optionId': normalized,
      },
    });
  }

  Future<void> _setMode(String modeId) async {
    final connection = _connection;
    final sessionId = _sessionId;
    if (!_ready || connection == null || sessionId == null || _closed) {
      throw StateError('The desktop Agent session is not open.');
    }
    final normalized = modeId.trim();
    if (_modes.isNotEmpty && !_modes.any((choice) => choice.id == normalized)) {
      throw ArgumentError.value(modeId, 'modeId', 'Unknown session mode.');
    }
    if (_modeConfigId != null) return _setConfig(_modeConfigId!, normalized);
    await connection.request(
      'session/set_mode',
      acp.SetSessionModeRequest(
        sessionId: sessionId,
        modeId: normalized,
      ).toJson(),
    );
    if (_closed || _failed) return;
    _runtime.currentAcpModeId = normalized;
    _currentModeId = normalized;
    _owner._notifyDesktopChanged();
  }

  Future<void> _setModel(String modelId) async {
    final old = _runtime.acpAutoCompactThreshold;
    if (modelId != currentModelId) _runtime.acpAutoCompactThreshold = null;
    try {
      await _setConfig(_modelConfigId ?? 'model', modelId.trim());
    } catch (_) {
      _runtime.acpAutoCompactThreshold ??= old;
      rethrow;
    }
  }

  Future<void> _setConfig(String configId, Object value) async {
    final connection = _connection;
    final id = _sessionId;
    if (!_ready || connection == null || id == null || _closed) {
      throw StateError('会话尚未连接');
    }
    if (_busy) throw StateError('请在本轮结束后修改模型参数');
    final result = await connection.request(
      'session/set_config_option',
      acp.SetSessionConfigOptionRequest(
        sessionId: id,
        configId: configId,
        value: value,
        type: value is bool ? 'boolean' : null,
      ).toJson(),
    );
    if (_closed || _failed || !identical(connection, _connection)) {
      throw StateError('会话已变化');
    }
    final response = _normalizeStringKeyMap(result);
    if (response?['configOptions'] is List) {
      _applySessionSetup({'configOptions': response!['configOptions']});
      final actual = configOptions
          .where((o) => o['id'] == configId)
          .firstOrNull;
      if (actual == null || configValue(actual) != value) {
        // A full option list is authoritative, even when the agent answered
        // successfully but kept a different value.
        _owner._notifyDesktopChanged();
        throw StateError('智能体未确认 ${actual?['name'] ?? configId} 的更改');
      }
    } else {
      // Some v1 agents acknowledge with {} and only send an update when a
      // dependent choice changes. A successful reply confirms this one value.
      _runtime.acpConfigOptions = [
        for (final option in _runtime.acpConfigOptions)
          if (option['id'] == configId)
            {...option, 'currentValue': value}
          else
            option,
      ];
      _absorbConfigOptions(_runtime.acpConfigOptions);
      if (configId == (_modelConfigId ?? 'model')) {
        _currentModelId = value.toString();
      }
      if (configId == _modeConfigId) _currentModeId = value.toString();
    }
    _owner._notifyDesktopChanged();
  }

  Future<List<Map<String, dynamic>>> _listSessions(String cwd) async {
    if (!isReady || !supports('list')) throw StateError('该 Agent 未提供原生会话列表');
    final items = <Map<String, dynamic>>[];
    final seen = <String>{};
    String? cursor;
    do {
      final result = _normalizeStringKeyMap(
        await _connection!.request(
          'session/list',
          acp.ListSessionsRequest(cwd: cwd, cursor: cursor).toJson(),
        ),
      );
      for (final raw in (result?['sessions'] as List? ?? const [])) {
        final item = _normalizeStringKeyMap(raw);
        if (item != null &&
            item['cwd'] == cwd &&
            item['sessionId'] is String &&
            _normalizeStringKeyMap(
                  item['_meta'],
                )?[DesktopAcpConnection._childMetadata] ==
                null &&
            !subagents.containsKey(item['sessionId']) &&
            item['sessionId'] != _sessionId) {
          items.add(item);
        }
      }
      cursor = result?['nextCursor'] as String?;
    } while (cursor != null &&
        cursor.isNotEmpty &&
        seen.add(cursor) &&
        seen.length < 20);
    return items;
  }

  Future<void> _deleteRemoteSession(String target) async {
    if (!isReady ||
        !supports('delete') ||
        subagents.containsKey(target) ||
        target == _sessionId ||
        target.isEmpty) {
      throw StateError('当前不能删除此原生会话');
    }
    await _connection!.request(
      'session/delete',
      acp.DeleteSessionRequest(sessionId: target).toJson(),
    );
  }

  Future<Map<String, dynamic>> _ask(
    Map<String, dynamic> params,
    acp.RequestContext? context,
  ) async {
    if (context == null || context.isCancelled) {
      return acp.CreateElicitationResponse.cancel().toJson();
    }
    final DesktopQuestion question;
    try {
      question = DesktopQuestion.fromRequest(
        acp.CreateElicitationRequest.fromJson(params),
      );
    } catch (_) {
      throw acp.RequestError.invalidParams('Invalid ACP form');
    }
    // Permission policy only applies to tool execution. It must never answer
    // a user's question, even for fully trusted workspaces.
    return _waitForDecision(
      _DesktopPendingPermission(
        request: DesktopPermissionRequest(
          options: const [],
          childSessionId: _childId(params),
          requestId: context.requestId.toString(),
          question: question,
          toolTitle: question.message,
          toolCallId: params['toolCallId']?.toString(),
        ),
        completer: Completer<Map<String, dynamic>>(),
      ),
      context,
    );
  }

  Future<Map<String, dynamic>> _openPermissionRequest(
    Map<String, dynamic> params,
    acp.RequestContext? context,
  ) async {
    final options = <DesktopPermissionOption>[];
    final rawOptions = params['options'];
    if (rawOptions is List) {
      for (final rawOption in rawOptions) {
        if (rawOption is! Map) continue;
        final option = rawOption.map(
          (key, value) => MapEntry(key.toString(), value),
        );
        final optionId = option['optionId']?.toString().trim() ?? '';
        if (optionId.isEmpty) continue;
        final meta = _normalizeStringKeyMap(option['_meta']);
        options.add(
          DesktopPermissionOption(
            optionId: optionId,
            name: option['name']?.toString().trim().isNotEmpty == true
                ? option['name'].toString()
                : optionId,
            kind: option['kind']?.toString(),
            description:
                option['description']?.toString() ??
                meta?['description']?.toString() ??
                '',
          ),
        );
      }
    }
    final toolCall = _normalizeStringKeyMap(params['toolCall']);
    final once = options.where((o) => o.kind == 'allow_once').firstOrNull;
    final requestedTurn = _activeTaskId;
    final childId = _childId(params);
    final allow =
        permissionPolicy == DesktopPermissionPolicy.allow ||
        (permissionPolicy == DesktopPermissionPolicy.edits &&
            await _isWorkspaceEdit(toolCall));
    if (_closed ||
        _failed ||
        (childId == null
            ? !_busy || _activeTaskId != requestedTurn
            : !subagents.containsKey(childId)) ||
        context?.isCancelled == true ||
        options.isEmpty) {
      return _cancelled;
    }
    if (allow && once != null) {
      return {
        'outcome': {'outcome': 'selected', 'optionId': once.optionId},
      };
    }
    final detail = toolCall?['rawInput'];
    final pending = _DesktopPendingPermission(
      request: DesktopPermissionRequest(
        options: options,
        childSessionId: childId,
        requestId: context?.requestId?.toString(),
        toolCallId: toolCall?['toolCallId']?.toString(),
        toolTitle: toolCall?['title']?.toString(),
        toolKind: toolCall?['kind']?.toString(),
        detail: detail == null
            ? ''
            : const JsonEncoder.withIndent('  ').convert(detail),
      ),
      completer: Completer<Map<String, dynamic>>(),
    );
    return _waitForDecision(pending, context);
  }

  Future<Map<String, dynamic>> _waitForDecision(
    _DesktopPendingPermission pending,
    acp.RequestContext? context,
  ) {
    _permissions.add(pending);
    unawaited(
      context?.cancelled.then((_) {
        if (_permissions.remove(pending)) {
          pending.cancel();
          _owner._notifyDesktopChanged();
        }
      }),
    );
    _owner._notifyDesktopChanged();
    return pending.completer.future;
  }

  Future<bool> _isWorkspaceEdit(Map<String, dynamic>? call) async {
    final cwd = _runtime.conversation?.agentCwd;
    if (cwd == null || call?['kind'] != 'edit') return false;
    final locations = call?['locations'];
    if (locations is! List || locations.isEmpty) return false;
    try {
      final scope = FsScope(await Directory(cwd).resolveSymbolicLinks());
      for (final item in locations) {
        final path = item is Map ? item['path'] : null;
        if (path is! String || path.isEmpty) return false;
        await scope.resolveForCreate(path);
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  static const _cancelled = <String, dynamic>{
    'outcome': {'outcome': 'cancelled'},
  };

  void _resolvePermission(
    DesktopPermissionRequest request,
    Map<String, dynamic> outcome,
  ) {
    final index = _permissions.indexWhere(
      (entry) => identical(entry.request, request),
    );
    if (index < 0) throw StateError('该请求已失效');
    _permissions.removeAt(index).completer.complete(outcome);
    _owner._notifyDesktopChanged();
  }

  String? _childId(Map<String, dynamic> params) =>
      params['sessionId'] == _sessionId ? null : params['sessionId'] as String?;

  void _cancelPermissions({String? child, bool parentOnly = false}) {
    _permissions.removeWhere((pending) {
      final id = pending.request.childSessionId;
      if (parentOnly && id != null) return false;
      if (child != null && child != id) return false;
      pending.cancel();
      return true;
    });
  }

  /// Terminal path for setup failures and an unexpected process exit.
  ///
  /// One-shot by design: a process that dies mid-turn applies the turn's
  /// terminal exactly once here, and the still-awaited `session/prompt`
  /// future inside `_send` must not apply a second terminal for the same
  /// logical turn afterwards.
  void _fail(Object error) {
    if (_closed || _failed) return;
    _failed = true;
    for (final child in subagents.values) {
      child.disconnect();
    }
    unawaited(_tools?.close());
    unawaited(_resources?.close());
    _error = _desktopProblem(error);
    final activeTaskId = _activeTaskId;
    if (activeTaskId != null) {
      _owner._coordinator.applyDesktopAcpPromptResponse(
        taskId: activeTaskId,
        conversationId: hostConversationId,
        sessionId: _sessionId,
        error: _error,
      );
      _activeTaskId = null;
    }
    _busy = false;
    _ready = false;
    _cancelPermissions();
    _owner._notifyDesktopChanged();
  }

  Future<void> _teardown() async {
    if (_closed) return;
    _closed = true;
    for (final child in subagents.values) {
      child.disconnect();
    }
    if (identical(_owner._sessions[conversationId], this)) {
      _owner._sessions.remove(conversationId);
    }
    await _tools?.close();
    _cancelPermissions();
    final connection = _connection;
    final sessionId = _sessionId;
    final canClose =
        ((_normalizeStringKeyMap(_agentCapabilities['sessionCapabilities'])
                ?.containsKey('close')) ==
            true) &&
        connection != null &&
        sessionId != null &&
        !connection.exited;
    if (canClose) {
      try {
        await connection
            .request('session/close', <String, dynamic>{'sessionId': sessionId})
            .timeout(const Duration(seconds: 2));
      } on Object {
        // Best effort: the process is killed below regardless, and -32002 is
        // an official success for an already-closed session anyway.
      }
    }
    await _kill();
    await _resources?.close();
    final activeTaskId = _activeTaskId;
    if (activeTaskId != null) {
      _owner._coordinator.unregisterTask(
        activeTaskId,
        conversationId: hostConversationId,
        mode: kChatRuntimeModeAgent,
      );
      _activeTaskId = null;
    }
    _busy = false;
    _ready = false;
  }

  Future<void> _kill() async {
    final connection = _connection;
    if (connection == null) return;
    _connection = null;
    await connection.terminate();
  }
}

Map<String, dynamic>? _normalizeStringKeyMap(Object? value) {
  if (value is! Map) return null;
  return value.map((key, item) => MapEntry(key.toString(), item));
}
