part of 'desktop_runtime.dart';

/// A paired desktop exposes one ACP launcher and one authorized checkout.
/// Local executable paths, MCP grants and model credentials never cross it.
class DesktopBridgeEndpoint {
  DesktopBridgeEndpoint._(
    this.url,
    this.cwd,
    this.executable,
    this.localProject,
  );
  final Uri url;
  final String cwd;
  final String executable;
  final String localProject;
  String get id =>
      'linked-${sha256.convert(utf8.encode(jsonEncode(toJson()))).toString().substring(0, 24)}';
  String get credentialId => 'provider-$id';

  Map<String, dynamic> toJson() => {
    'url': url.toString(),
    'cwd': cwd,
    'agent': executable,
    'localProject': localProject,
  };
  factory DesktopBridgeEndpoint.fromJson(Map value) => DesktopBridgeEndpoint._(
    _address(value['url'] as String),
    value['cwd'] as String,
    value['agent'] as String,
    value['localProject'] as String,
  );

  static Uri _address(String value) {
    final uri = Uri.tryParse(value);
    final ip = uri == null ? null : InternetAddress.tryParse(uri.host);
    final bytes = ip?.rawAddress;
    if (uri == null ||
        uri.scheme != 'ws' ||
        uri.path != '/codex' ||
        !uri.hasPort ||
        uri.port < 1 ||
        uri.port > 65535 ||
        uri.hasQuery ||
        uri.hasFragment ||
        uri.userInfo.isNotEmpty ||
        bytes == null ||
        bytes.length != 4 ||
        !(ip!.isLoopback ||
            bytes[0] == 100 && bytes[1] >= 64 && bytes[1] <= 127)) {
      throw const FormatException('请使用另一台电脑通过内网桥接生成的配对信息');
    }
    return uri;
  }

  HttpClient _directClient() => HttpClient()
    ..connectionTimeout = const Duration(seconds: 6)
    ..findProxy = ((_) => 'DIRECT')
    ..connectionFactory = (uri, host, port) {
      if (uri.host != url.host || uri.port != url.port || host != null) {
        throw const SocketException('配对地址已改变');
      }
      return Socket.startConnect(InternetAddress(url.host), url.port);
    };

  static Future<DesktopBridgeEndpoint> verify(
    String payload,
    String project, {
    required Future<void> Function(DesktopBridgeEndpoint endpoint, String grant)
    save,
  }) async {
    final pairing = Uri.tryParse(payload.trim());
    if (pairing == null ||
        pairing.scheme != 'omnibot' ||
        pairing.host != 'codex-bridge') {
      throw const FormatException('无法识别配对信息');
    }
    final url = _address(pairing.queryParameters['bridgeUrl'] ?? '');
    final token = pairing.queryParameters['token'] ?? '';
    final cwd = pairing.queryParameters['cwd'] ?? '';
    if (!RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(token) ||
        !cwd.startsWith('/') ||
        project.isEmpty) {
      throw const FormatException('授权目录或配对信息不完整');
    }
    final client = DesktopBridgeEndpoint._(
      url,
      cwd,
      '',
      project,
    )._directClient();
    try {
      final request = await client.getUrl(
        url.replace(scheme: 'http', path: '/health'),
      );
      request.followRedirects = false;
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      final reply = await request.close().timeout(const Duration(seconds: 8));
      if (reply.statusCode != HttpStatus.ok) throw StateError('配对失效，请重新复制配对信息');
      final body = await utf8.decoder
          .bind(reply)
          .join()
          .timeout(const Duration(seconds: 6));
      final health = jsonDecode(body);
      if (health is! Map ||
          health['ready'] != true ||
          health['cwd'] != cwd ||
          health['acpTransport'] != 'stdio' ||
          health['executable'] is! String) {
        throw StateError('远端 Agent 未就绪或已更换项目');
      }
      final endpoint = DesktopBridgeEndpoint._(
        url,
        cwd,
        health['executable'],
        project,
      );
      await save(endpoint, token);
      return endpoint;
    } on SocketException {
      throw StateError('连接失败，请确认两台电脑的内网已连通');
    } on FormatException {
      throw StateError('远端服务没有返回可用的 ACP 信息');
    } finally {
      client.close(force: true);
    }
  }
}

class DesktopBridgeLaunch implements DesktopProcessResources {
  DesktopBridgeLaunch(this.endpoint, this._token);
  final DesktopBridgeEndpoint endpoint;
  final String _token;
  final _input = StreamController<List<int>>();
  final _output = StreamController<List<int>>();
  final _error = StreamController<List<int>>();
  final _exit = Completer<int>();
  WebSocket? _socket;
  bool _closed = false;

  Future<void> _connect() async {
    final client = endpoint._directClient();
    final ready = Completer<void>();
    try {
      final socket = _socket = await WebSocket.connect(
        endpoint.url.toString(),
        customClient: client,
        compression: CompressionOptions.compressionOff,
      ).timeout(const Duration(seconds: 8));
      if (_closed) {
        await socket.close();
        throw StateError('连接已关闭');
      }
      socket.pingInterval = const Duration(seconds: 20);
      void finish(int code) {
        if (!ready.isCompleted) ready.completeError(StateError('远端桥接未能启动会话'));
        if (!_exit.isCompleted) _exit.complete(code);
        unawaited(close());
      }

      socket.listen(
        (data) {
          if (_closed) return;
          try {
            final frame = jsonDecode(data as String) as Map;
            if (!ready.isCompleted) {
              if (frame['type'] != 'hello' ||
                  frame['ok'] != true ||
                  frame['transport'] != 'acp-stdio' ||
                  frame['cwd'] != endpoint.cwd ||
                  frame['executable'] != endpoint.executable) {
                ready.completeError(StateError('远端授权、项目或智能体已改变，请重新配对'));
                finish(1);
                return;
              }
              ready.complete();
              return;
            }
            switch (frame['type']) {
              case 'stdout':
              case 'stderr':
                final line = (frame['line'] as String).replaceAll(
                  _token,
                  '••••',
                );
                if (line.contains('\n') || line.contains('\r')) {
                  finish(1);
                  return;
                }
                (frame['type'] == 'stdout' ? _output : _error).add(
                  utf8.encode('$line\n'),
                );
              case 'exit':
                finish(frame['exitCode'] as int? ?? 1);
              case 'error':
                finish(1);
            }
          } on Object {
            finish(1);
          }
        },
        onError: (Object _) => finish(1),
        onDone: () => finish(1),
      );
      socket.add(
        jsonEncode({'type': 'hello', 'token': _token, 'cwd': endpoint.cwd}),
      );
      await ready.future.timeout(const Duration(seconds: 12));
      _input.stream
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(
            (line) {
              if (!_closed && socket.readyState == WebSocket.open) {
                socket.add(jsonEncode({'type': 'stdin', 'line': line}));
              }
            },
            onError: (Object _) => finish(1),
            onDone: () => finish(0),
          );
    } on Object {
      await close();
      rethrow;
    } finally {
      client.close(force: true);
    }
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    if (!_exit.isCompleted) _exit.complete(0);
    unawaited(_output.close());
    unawaited(_error.close());
    // The ACP writer owns _input through its IOSink. Closing _output ends
    // the RPC stream and lets that writer finish its in-flight addStream.
    try {
      await _socket?.close().timeout(const Duration(seconds: 2));
    } on Object {
      // The bridge may already have dropped the connection.
    }
  }
}
