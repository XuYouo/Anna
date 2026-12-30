part of 'desktop_runtime.dart';

/// Keep NDJSON framing, request IDs, response matching, bidirectional requests
/// and request-scoped cancellation in the ACP SDK. The host owns process
/// lifetime and projects only session/update + PromptResponse into chat.
class DesktopAcpConnection {
  DesktopAcpConnection._(this.process, Map<String, String> environment) {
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
    _transport = acp.ndJsonStream(process.stdout, process.stdin);
    _rpc = acp.Connection(
      (method, params) => _dispatch(method, params, null),
      (method, params) async {
        if (method == 'session/update' && params is Map) {
          onNotification?.call({'method': method, 'params': params});
        }
      },
      _transport,
      requestContextHandler: _dispatch,
    );
    process.stderr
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
        process.kill();
      }),
    );
    unawaited(
      process.exitCode.then((code) async {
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
  );

  final Process process;
  late final acp.AcpStream _transport;
  late final acp.Connection _rpc;
  final _stderr = <String>[];
  late final List<String> _secrets;
  int? _exitCode;
  bool _disposed = false;
  bool get exited => _disposed || _rpc.isClosed;
  void Function(Map<String, dynamic> message)? onNotification;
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
    return handler(method, _normalizeStringKeyMap(params) ?? {}, context);
  }

  Future<Map<String, dynamic>> initialize({bool login = false}) async {
    final response = _normalizeStringKeyMap(
      await request(
        'initialize',
        acp.InitializeRequest(
          protocolVersion: acp.acpProtocolVersion,
          clientInfo: acp.Implementation(
            name: 'omnibot',
            title: 'OmniBot',
            version: '1.0.0',
          ),
          clientCapabilities: acp.ClientCapabilities(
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
      throw StateError('此 Agent 不支持当前版本的 ACP，请检查程序和启动参数');
    }
    return response;
  }

  Future<void> terminate() async {
    dispose();
    process.kill();
    try {
      await process.exitCode.timeout(const Duration(milliseconds: 500));
    } on TimeoutException {
      process.kill(ProcessSignal.sigkill);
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
      final detail = data is Map
          ? data['details'] ?? data['message']
          : data is String
          ? data
          : null;
      final message = error.code == -32000
          ? 'Agent 尚未登录，请在「模型提供商」中完成登录。'
          : '${error.message}${detail == null ? '' : ' · $detail'}';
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
    onNotification = null;
    onRequest = null;
    onClosed = null;
    _rpc.close();
    _endInput();
  }
}
