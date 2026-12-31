part of 'desktop_runtime.dart';

/// Only app-owned messages are safe to show verbatim in a conversation.
/// Third-party stderr and RPC details still go through the shared formatter.
class _DesktopAgentProblem extends StateError {
  _DesktopAgentProblem(super.message);
  _DesktopAgentProblem.login() : super('请在「模型提供商」中登录此智能体，再返回会话发送。');
}

class _MissingNativeSession extends _DesktopAgentProblem {
  _MissingNativeSession() : super('Agent 已找不到原会话');
}

String _desktopProblem(Object error) => error is _DesktopAgentProblem
    ? error.message
    : formatAgentRuntimeErrorForUser(error);

/// Keep NDJSON framing, request IDs, response matching, bidirectional requests
/// and request-scoped cancellation in the ACP SDK. The host owns process
/// lifetime and projects only session/update + PromptResponse into chat.
class DesktopAcpConnection {
  DesktopAcpConnection._(
    this.process,
    Map<String, String> environment,
    this._codex, {
    DesktopBridgeLaunch? bridge,
  }) {
    _secrets = environment.entries
        .where(
          (e) => RegExp(
            'KEY|TOKEN|SECRET|PASSWORD|HEADERS',
            caseSensitive: false,
          ).hasMatch(e.key),
        )
        .map((e) => e.value)
        .where((v) => v.isNotEmpty)
        .toList();
    _transport = acp.ndJsonStream(
      bridge?._output.stream ?? process!.stdout,
      bridge == null ? process!.stdin : IOSink(bridge._input),
    );
    _rpc = acp.Connection(
      (method, params) => _dispatch(method, params, null),
      (method, params) async {
        if (method == 'auth/status_update' && params is Map) {
          _acceptStatus(params);
        } else if (params is Map) {
          _receiveUpdate(method, params);
        }
      },
      _transport,
      requestContextHandler: _dispatch,
    );
    (bridge?._error.stream ?? process!.stderr)
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen((line) {
          if (line.trim().isEmpty) return;
          final safeLine = _redact(line);
          _stderr.add(safeLine.substring(0, safeLine.length.clamp(0, 384)));
          if (_stderr.length > 4) _stderr.removeAt(0);
        }, onError: (Object _) {});
    unawaited(
      _rpc.closed.then((_) {
        if (_disposed) return;
        _disposed = true;
        _endInput();
        onClosed?.call(_exitError());
        // A broken stdout is a transport failure even if the CLI is still alive.
        process?.kill();
        unawaited(bridge?.close());
      }),
    );
    unawaited(
      (bridge?._exit.future ?? process!.exitCode).then((code) async {
        _exitCode = code;
        // Drain trailing output (a final response may already be in the pipe).
        if (!_rpc.isClosed) {
          await _rpc.closed.timeout(
            const Duration(milliseconds: 500),
            onTimeout: () => _rpc.close(_exitError()),
          );
        }
      }),
    );
  }

  static Future<DesktopAcpConnection> start({
    required String executable,
    required List<String> args,
    required String cwd,
    Map<String, String> environment = const {},
    bool Function()? canStart,
  }) async => DesktopAcpConnection._(
    await startDesktopAgent(
      executable,
      args,
      cwd,
      environment: environment,
      canStart: canStart,
    ),
    environment,
    isCodexAdapter(executable, args),
  );

  static Future<DesktopAcpConnection> _linked(
    DesktopBridgeLaunch bridge,
  ) async {
    await bridge._connect();
    return DesktopAcpConnection._(
      null,
      const {},
      isCodexAdapter(bridge.endpoint.executable),
      bridge: bridge,
    );
  }

  final Process? process;
  final bool _codex;
  DesktopAuthStatus? _status;
  final _knownStatus = Completer<void>();
  DesktopAuthStatus get status => _status ?? const DesktopAuthStatus();

  void _acceptStatus(Map raw) {
    final next = DesktopAuthStatus.fromJson(raw);
    if (next.state == 'unknown' && _status?.state != null) return;
    _status = next;
    if (next.state != 'unknown' && !_knownStatus.isCompleted) {
      _knownStatus.complete();
    }
  }

  Future<void> readStatus(Map<String, dynamic> init) async {
    final auth = _normalizeStringKeyMap(init['agentCapabilities'])?['auth'];
    if (auth is! Map || auth['status'] is! Map) return;
    final response = await request('auth/status', {});
    if (response is Map) _acceptStatus(response);
    // Slow agents return unknown immediately and publish the result later.
    if (status.state == 'unknown') {
      await _knownStatus.future.timeout(
        const Duration(milliseconds: 900),
        onTimeout: () {},
      );
    }
  }

  late final acp.AcpStream _transport;
  late final acp.Connection _rpc;
  final _stderr = <String>[];
  late final List<String> _secrets;
  int? _exitCode;
  bool _disposed = false;
  bool get exited => _disposed || _rpc.isClosed;

  // External releases may negotiate the older child notifications when
  // per-model metadata is enabled. Normalize them only at the adapter edge.
  static Map _normalizeCodexChild(Map params) {
    final value = params['update'];
    if (value is! Map || value['subagentSessionId'] is! String) return params;
    final spawn = value['sessionUpdate'] == 'subagent_spawned';
    if (!spawn && value['sessionUpdate'] != 'subagent_state_update') {
      return params;
    }
    final reason = switch (value['state']) {
      'completed' => 'end_turn',
      'cancelled' => 'cancelled',
      'failed' => 'error',
      _ => null,
    };
    return {
      ...params,
      'update': {
        'sessionUpdate': 'subagent_update',
        'sessionId': value['subagentSessionId'],
        if (spawn) ...{
          'title': value['name'],
          'description': value['task'],
          'capabilities': value['capabilities'],
          'state': {'state': 'running'},
        } else if (reason != null)
          'state': {'state': 'idle', 'stopReason': reason},
      },
    };
  }

  DesktopSession? _session;
  static const _childUpdates = 'opencode/child-session-updates';
  static const _childMetadata = 'opencode/child-session';

  static bool _supportsChildUpdates(DesktopSession session) =>
      _normalizeStringKeyMap(
        session._agentCapabilities['_meta'],
      )?[_childUpdates] ==
      true;

  // The negotiated extension wraps an ordinary SessionUpdate, or names
  // the association and reports its status. Unwrap it before the runtime
  // sees the notification. Never infer a status from the spawning tool.
  void _receiveUpdate(String method, Map params) {
    final session = _session;
    if (session == null) return;
    final Map? update = switch (method) {
      'session/update' => _codex ? _normalizeCodexChild(params) : params,
      'opencode/session/child_update' when _supportsChildUpdates(session) =>
        _normalizeChildEnvelope(session, params),
      _ => null,
    };
    if (update != null) {
      session._owner._handleAgentNotification(session, {
        'method': 'session/update',
        'params': update,
      });
    }
  }

  Map? _normalizeChildEnvelope(DesktopSession session, Map data) {
    final root = session.sessionId;
    final child = data['childSessionId'];
    final parent = data['parentSessionId'];
    if (root == null ||
        data['rootSessionId'] != root ||
        child is! String ||
        child.isEmpty ||
        child == root ||
        parent is! String ||
        parent == child ||
        parent != root && session.subagents[parent]?.rootSessionId != root) {
      return null;
    }
    final known = session.subagents[child];
    if (known != null && known.parentSessionId != parent) return null;
    if (data['type'] == 'update') {
      final item = data['update'];
      if (known == null || item is! Map) return null;
      return {'sessionId': child, 'update': item};
    }
    if (data['type'] != 'status') return null;
    final status = data['status'];
    final stop = switch (status) {
      'completed' => 'end_turn',
      'failed' => 'error',
      'interrupted' => 'interrupted',
      _ => null,
    };
    if (stop == null && status != 'created' && status != 'running') return null;
    final detail = _normalizeStringKeyMap(data['error'])?['message'];
    return {
      'sessionId': parent,
      'update': {
        'sessionUpdate': 'subagent_update',
        'sessionId': child,
        if (data['title'] is String) 'title': data['title'],
        if (status == 'running') 'state': {'state': 'running'},
        if (stop != null)
          'state': {
            'state': 'idle',
            'stopReason': stop,
            if (stop == 'error' && detail is String)
              'error': {'message': _redact(detail)},
          },
      },
    };
  }

  // Permission responses keep the original JSON-RPC request ID. Route
  // their display only to the exact association already announced here.
  Map<String, dynamic> _requestSource(Map<String, dynamic> params) {
    final session = _session;
    if (session == null || !_supportsChildUpdates(session)) return params;
    final tool = _normalizeStringKeyMap(params['toolCall']);
    final raw =
        _normalizeStringKeyMap(tool?['_meta'])?[_childMetadata] ??
        _normalizeStringKeyMap(params['_meta'])?[_childMetadata];
    if (raw == null) return params;
    final metadata = _normalizeStringKeyMap(raw);
    final child = session.subagents[metadata?['id']];
    if (child == null ||
        child.rootSessionId != session.sessionId ||
        child.parentSessionId != metadata?['parentID'] ||
        (params['sessionId'] != session.sessionId &&
            params['sessionId'] != child.sessionId)) {
      throw acp.RequestError.invalidParams('Unknown ACP child session');
    }
    return {...params, 'sessionId': child.sessionId};
  }

  Future<Object?> Function(
    String method,
    Map<String, dynamic> params,
    acp.RequestContext? context,
  )?
  onRequest;
  void Function(Object? error)? onClosed;

  String _redact(String value) {
    for (final secret in _secrets) {
      value = value.replaceAll(secret, '••••');
    }
    return value.replaceAll(
      RegExp(r'(?:sk-|Bearer )[\w.-]{8,}', caseSensitive: false),
      '••••',
    );
  }

  StateError _exitError() => StateError(
    'ACP 连接已断开${_exitCode == null ? '' : '（进程退出码 $_exitCode）'}${_stderr.isEmpty ? '' : '\n${_stderr.join('\n')}'}',
  );

  Future<Object?> _dispatch(
    String method,
    dynamic params,
    acp.RequestContext? context,
  ) async {
    final handler = onRequest;
    if (handler == null) throw acp.RequestError.methodNotFound(method);
    final request = _normalizeStringKeyMap(params) ?? {};
    return handler(method, _requestSource(request), context);
  }

  Future<Map<String, dynamic>> initialize({bool login = false}) async {
    final response = _normalizeStringKeyMap(
      await request(
        'initialize',
        acp.InitializeRequest(
          protocolVersion: acp.acpProtocolVersion,
          clientInfo: acp.Implementation(
            name: 'anna',
            title: 'Anna',
            version: '1.0.0',
          ),
          clientCapabilities: acp.ClientCapabilities(
            session: login
                ? null
                : acp.ClientSessionCapabilities(
                    compaction: acp.CompactionCapabilities(),
                  ),
            subagents: login ? null : const acp.SubagentCapabilities(),
            // Versioned metadata for per-model effort and prompt suggestions.
            // All messages and configuration changes still use standard ACP.
            meta: {
              if (!login) _childUpdates: true,
              if (_codex)
                'jetbrains': {
                  'air': {'version': 1},
                },
            },
            auth: login ? acp.AuthCapabilities(terminal: true) : null,
            elicitation: login
                ? acp.ElicitationCapabilities(
                    url: acp.ElicitationUrlCapabilities(),
                  )
                : acp.ElicitationCapabilities(
                    form: acp.ElicitationFormCapabilities(),
                  ),
          ),
        ).toJson(),
      ),
    );
    if (response == null ||
        response['protocolVersion'] != acp.acpProtocolVersion) {
      throw _DesktopAgentProblem('此智能体不支持当前版本的 ACP，请检查程序和启动参数。');
    }
    return response;
  }

  Future<void>? _terminating;

  Future<void> terminate() => _terminating ??= _terminate();

  Future<void> _terminate() async {
    dispose();
    final process = this.process;
    if (process == null) return;
    // EOF lets a launcher stop its own child and finish writing account state.
    // Codex supervises the app server for two seconds before signalling it.
    if (await _waitForExit(_codex ? 2500 : 300)) return;
    process.kill();
    if (await _waitForExit(500)) return;
    process.kill(ProcessSignal.sigkill);
    await _waitForExit(500);
  }

  Future<bool> _waitForExit(int milliseconds) async {
    try {
      await process!.exitCode.timeout(Duration(milliseconds: milliseconds));
      return true;
    } on TimeoutException {
      return false;
    }
  }

  Future<Object?> request(String method, [Map<String, dynamic>? params]) async {
    try {
      final result = _rpc.sendRequest<Object?>(method, params);
      // A prompt may legitimately spend hours executing or awaiting approval.
      if (method == 'session/prompt' || method == 'authenticate') {
        return await result;
      }
      return await result.timeout(
        const Duration(seconds: 60),
        onTimeout: () {
          final error = TimeoutException('Agent 未响应 $method');
          _rpc.close(error);
          throw error;
        },
      );
    } on acp.RequestError catch (error) {
      final data = error.data;
      if ((method == 'session/load' || method == 'session/resume') &&
          error.code == acp.RequestError.resourceNotFoundCode &&
          data is Map &&
          params?['sessionId'] is String &&
          (data['sessionId'] ?? data['uri']) == params!['sessionId']) {
        throw _MissingNativeSession();
      }
      final detail = data is Map
          ? data['details'] ?? data['message']
          : data is String
          ? data
          : null;
      if (error.code == -32000) {
        _acceptStatus({'state': 'unauthenticated'});
        throw _DesktopAgentProblem.login();
      }
      final message = '${error.message}${detail == null ? '' : ' · $detail'}';
      if (method == 'session/prompt' && error.code == -32600) {
        throw _DesktopAgentProblem(formatAgentRuntimeErrorForUser(message));
      }
      throw StateError(_redact(message));
    } on StateError {
      if (_rpc.isClosed) throw _exitError();
      rethrow;
    }
  }

  void notify(String method, [Map<String, dynamic>? params]) {
    if (!exited) {
      unawaited(
        _rpc
            .sendNotification(method, params)
            .catchError((Object error) => _rpc.close(error)),
      );
    }
  }

  void _endInput() {
    unawaited(_transport.writable.close().catchError((Object _) {}));
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _session = null;
    onRequest = null;
    onClosed = null;
    _rpc.close();
    _endInput();
  }
}
