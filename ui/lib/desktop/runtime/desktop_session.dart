part of 'desktop_runtime.dart';

class _DesktopPendingPermission {
  const _DesktopPendingPermission({
    required this.request,
    required this.completer,
  });

  final DesktopPermissionRequest request;
  final Completer<Map<String, dynamic>> completer;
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

  /// The shared coordinator's conversation id this session projects into.
  final int hostConversationId;

  final ChatConversationRuntimeState _runtime;
  final DesktopRuntime _owner;

  DesktopAcpConnection? _connection;
  String? _sessionId;
  bool _busy = false;
  bool _closed = false;
  bool _ready = false;
  bool _replaying = false;
  bool _failed = false;
  String? _error;
  String? _activeTaskId;
  Map<String, dynamic> _agentCapabilities = <String, dynamic>{};

  _DesktopPendingPermission? _pendingPermission;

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
  }) async {
    try {
      final connection = await DesktopAcpConnection.start(
        executable: executable,
        args: args,
        cwd: cwd,
      );
      _connection = connection;
      // The owning window can close before Process.start completes.
      if (_closed) {
        await _kill();
        return;
      }
      connection.onNotification = (message) =>
          _owner._handleAgentNotification(this, message);
      connection.onRequest = (method, params) =>
          _owner._handleAgentRequest(this, method, params);
      connection.onClosed = (error) =>
          _owner._handleConnectionClosed(this, error);

      final initResult = await connection.request(
        'initialize',
        <String, dynamic>{
          'protocolVersion': 1,
          // No fs, no terminal: the Agent manages project files itself; this
          // host never reads or writes arbitrary filesystem paths on its
          // behalf, so the capability is simply not advertised.
          'clientCapabilities': <String, dynamic>{},
          'clientInfo': <String, dynamic>{
            'name': 'OmnibotApp Desktop',
            'title': 'Omnibot Desktop',
            'version': '1.0.0',
          },
        },
      );
      _applyInitializeResult(initResult);
      if (!_acceptsInitializeResult(initResult)) {
        throw StateError(
          'This Agent speaks an ACP protocol version this client does not '
          'support; the connection was closed.',
        );
      }

      final setupParams = <String, dynamic>{
        'cwd': cwd,
        'mcpServers': <Map<String, dynamic>>[],
      };
      if (requestedSessionId != null && requestedSessionId.isNotEmpty) {
        final loadSupported = _agentCapabilities['loadSession'] == true;
        final sessionCapabilities = _normalizeStringKeyMap(
          _agentCapabilities['sessionCapabilities'],
        );
        final resumeSupported =
            sessionCapabilities?.containsKey('resume') ?? false;
        if (!loadSupported && !resumeSupported) {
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
        _sessionId = requestedSessionId;
        await _loadSession(
          connection: connection,
          method: loadSupported ? 'session/load' : 'session/resume',
          sessionId: requestedSessionId,
          setupParams: setupParams,
        );
      } else {
        final result = await connection.request('session/new', setupParams);
        _applySessionSetup(result);
      }
      _ready = !_closed && !_failed;
    } on Object catch (error) {
      // The session never secured its identity: stop claiming the requested
      // id so the dead session cannot be mistaken for a live connection.
      _sessionId = null;
      _fail(error);
      await _kill();
    }
  }

  /// This client speaks ACP v1 exactly. An Agent that answered with another
  /// version cannot be driven by this runtime.
  bool _acceptsInitializeResult(Object? result) {
    final version = _normalizeStringKeyMap(result)?['protocolVersion'];
    return version is num && version.toInt() == 1;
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
    _replaying = true;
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
    final capabilities = _normalizeStringKeyMap(map['agentCapabilities']);
    _agentCapabilities = capabilities ?? <String, dynamic>{};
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
      final parsed = _parseConfigChoices(modesObject['availableModes']);
      if (parsed.isNotEmpty) _modes = parsed;
      final current = modesObject['currentModeId']?.toString().trim() ?? '';
      if (current.isNotEmpty) _currentModeId = current;
    }
    final modelsObject = _normalizeStringKeyMap(map['models']);
    if (modelsObject != null) {
      final parsed = _parseConfigChoices(modelsObject['availableModels']);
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

  void _absorbConfigOptions(List<Map<String, dynamic>> options) {
    for (final option in options) {
      final category = (option['category']?.toString() ?? '')
          .toLowerCase()
          .trim();
      final rawChoices = option['options'];
      if (rawChoices is! List) continue;
      final parsed = _parseConfigChoices(rawChoices);
      if (parsed.isEmpty) continue;
      final rawCurrent = option['currentValue'];
      final currentId = rawCurrent is Map
          ? ((rawCurrent['value'] ?? rawCurrent['id'])?.toString().trim() ?? '')
          : (rawCurrent?.toString().trim() ?? '');
      if (category == 'mode') {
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

  static List<DesktopConfigChoice> _parseConfigChoices(Object? rawChoices) {
    if (rawChoices is! List) return const <DesktopConfigChoice>[];
    final choices = <DesktopConfigChoice>[];
    for (final rawChoice in rawChoices) {
      if (rawChoice is! Map) continue;
      final choice = rawChoice.map(
        (key, value) => MapEntry(key.toString(), value),
      );
      final id = (choice['value'] ?? choice['id'] ?? choice['modelId'])
          ?.toString()
          .trim();
      if (id == null || id.isEmpty) continue;
      choices.add(
        DesktopConfigChoice(
          id: id,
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

  Future<void> _send(String text) async {
    if (text.trim().isEmpty) {
      throw ArgumentError.value(text, 'text', 'Prompt text is empty.');
    }
    if (_closed) {
      throw StateError('This desktop Agent session is closed.');
    }
    if (_busy) {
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

    final baseId =
        'desktop-$hostConversationId-${DateTime.now().microsecondsSinceEpoch}';
    final taskId = '$baseId-ai';
    final userMessageId = '$baseId-user';
    _activeTaskId = taskId;
    _busy = true;
    _error = null;
    final coordinator = _owner._coordinator;
    // The host commits the user message before the official turn starts;
    // live ACP echoes converge on it through the shared reducer's
    // dispatch-id rule (`<base>-ai` -> `<base>-user`).
    _runtime.messages.insert(
      0,
      ChatMessageModel(
        id: userMessageId,
        type: 1,
        user: 1,
        content: <String, dynamic>{'id': userMessageId, 'text': text},
      ),
    );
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
        <String, dynamic>{
          'sessionId': sessionId,
          'prompt': <Map<String, dynamic>>[
            <String, dynamic>{'type': 'text', 'text': text},
          ],
        },
      );
      final resultMap = _normalizeStringKeyMap(result);
      stopReason = resultMap?['stopReason']?.toString();
    } on Object catch (error) {
      failure = error;
    }
    // A process failure may already have applied this turn's terminal via
    // `_fail`, which clears `_activeTaskId`. Ownership of the local turn id
    // is the guard: only the first terminal for this logical turn is ever
    // applied, never a duplicate.
    final stillOwnsTurn = identical(_activeTaskId, taskId);
    if (!_closed && stillOwnsTurn) {
      if (failure != null) {
        _error = formatAgentRuntimeErrorForUser(failure);
      }
      // One logical turn, one terminal: the official PromptResponse (or its
      // transport terminal) goes through the same reducer path as phone.
      coordinator.applyDesktopAcpPromptResponse(
        taskId: taskId,
        conversationId: hostConversationId,
        sessionId: sessionId,
        stopReason: failure == null ? stopReason : null,
        error: failure == null ? null : _error,
      );
      _busy = false;
      _activeTaskId = null;
      _owner._notifyDesktopChanged();
    }
  }

  Future<void> _cancel() async {
    // Official cancellation contract: answer every pending
    // session/request_permission with the cancelled outcome, then notify
    // session/cancel. The terminal remains the official prompt response.
    _resolvePermission(<String, dynamic>{
      'outcome': <String, dynamic>{'outcome': 'cancelled'},
    });
    final connection = _connection;
    final sessionId = _sessionId;
    if (connection != null && sessionId != null && !connection.exited) {
      connection.notify('session/cancel', <String, dynamic>{
        'sessionId': sessionId,
      });
    }
    _owner._notifyDesktopChanged();
  }

  Future<void> _reply(String optionId) async {
    final pending = _pendingPermission;
    if (pending == null) {
      throw StateError(
        'Conversation "$conversationId" has no pending permission request.',
      );
    }
    final normalized = optionId.trim();
    final match = pending.request.options
        .where((option) => option.optionId == normalized)
        .firstOrNull;
    if (match == null) {
      throw ArgumentError.value(
        optionId,
        'optionId',
        'Not one of the pending permission options.',
      );
    }
    _resolvePermission(<String, dynamic>{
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
    await connection.request('session/set_mode', <String, dynamic>{
      'sessionId': sessionId,
      'modeId': normalized,
    });
    // current_mode_update keeps the shared runtime authoritative; set the
    // view only if the Agent did not project the change itself.
    if (_runtime.currentAcpModeId == null) _currentModeId = normalized;
    _owner._notifyDesktopChanged();
  }

  Future<void> _setModel(String modelId) async {
    final connection = _connection;
    final sessionId = _sessionId;
    if (!_ready || connection == null || sessionId == null || _closed) {
      throw StateError('The desktop Agent session is not open.');
    }
    final normalized = modelId.trim();
    if (_models.isNotEmpty &&
        !_models.any((choice) => choice.id == normalized)) {
      throw ArgumentError.value(modelId, 'modelId', 'Unknown model.');
    }
    await connection.request('session/set_config_option', <String, dynamic>{
      'sessionId': sessionId,
      'configId': _modelConfigId ?? 'model',
      'value': normalized,
    });
    if (_currentModelId != null) _currentModelId = normalized;
    _owner._notifyDesktopChanged();
  }

  Future<Map<String, dynamic>> _openPermissionRequest(
    Map<String, dynamic> params,
  ) {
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
    final completer = Completer<Map<String, dynamic>>();
    _pendingPermission = _DesktopPendingPermission(
      request: DesktopPermissionRequest(
        options: options,
        toolCallId: toolCall?['toolCallId']?.toString(),
        toolTitle: toolCall?['title']?.toString(),
        toolKind: toolCall?['kind']?.toString(),
      ),
      completer: completer,
    );
    _owner._notifyDesktopChanged();
    return completer.future;
  }

  void _resolvePermission(Map<String, dynamic> outcome) {
    final pending = _pendingPermission;
    if (pending == null) return;
    _pendingPermission = null;
    if (!pending.completer.isCompleted) {
      pending.completer.complete(outcome);
    }
    _owner._notifyDesktopChanged();
  }

  void _failPendingPermission(Object error) {
    final pending = _pendingPermission;
    if (pending == null) return;
    _pendingPermission = null;
    if (!pending.completer.isCompleted) {
      pending.completer.completeError(error);
    }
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
    _error = formatAgentRuntimeErrorForUser(error);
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
    _failPendingPermission(StateError('The ACP agent process has exited.'));
    _owner._notifyDesktopChanged();
  }

  Future<void> _teardown() async {
    if (_closed) return;
    _closed = true;
    _owner._sessions.remove(conversationId);
    _resolvePermission(<String, dynamic>{
      'outcome': <String, dynamic>{'outcome': 'cancelled'},
    });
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
    connection.dispose();
    final process = connection.process;
    process.kill();
    try {
      await process.exitCode.timeout(const Duration(milliseconds: 500));
    } on TimeoutException {
      process.kill(ProcessSignal.sigkill);
      // Do not wait out a wedged child; the process is detached.
      unawaited(process.exitCode);
    }
  }
}

Map<String, dynamic>? _normalizeStringKeyMap(Object? value) {
  if (value is! Map) return null;
  return value.map((key, item) => MapEntry(key.toString(), item));
}
