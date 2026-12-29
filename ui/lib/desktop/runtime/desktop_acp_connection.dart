part of 'desktop_runtime.dart';

/// A JSON-RPC error carried across the ACP boundary.
class DesktopAcpRpcError implements Exception {
  const DesktopAcpRpcError({
    required this.code,
    required this.message,
    this.data,
  });

  factory DesktopAcpRpcError.fromMap(Map<String, dynamic> error) {
    return DesktopAcpRpcError(
      code: error['code'] is num ? (error['code'] as num).toInt() : -32603,
      message: error['message']?.toString() ?? 'Unknown ACP error',
      data: error['data'],
    );
  }

  final int code;
  final String message;
  final Object? data;

  Map<String, dynamic> toMap() => <String, dynamic>{
    'code': code,
    'message': message,
    if (data != null) 'data': data,
  };

  @override
  String toString() => 'ACP error $code: $message';
}

class _DesktopPendingRequest {
  final int id;
  final Completer<Object?> completer;

  _DesktopPendingRequest(this.id, this.completer);
}

/// One ACP stdio transport: newline-delimited JSON-RPC 2.0 over the spawned
/// Agent process, exactly as the official ACP transports page defines it.
///
/// The connection multiplexes three directions on one process:
/// - client -> Agent requests and notifications ([request] / [notify]),
/// - Agent -> client notifications ([onNotification]),
/// - Agent -> client requests ([onRequest]) whose result is written back
///   once the returned future resolves.
class DesktopAcpConnection {
  DesktopAcpConnection._(this._process) {
    _process.stdout
        .transform(const Utf8Decoder())
        .transform(const LineSplitter())
        .listen(_handleLine, cancelOnError: false);
    _process.stderr
        .transform(const Utf8Decoder())
        .transform(const LineSplitter())
        .listen(_recordStderrLine, cancelOnError: false);
    unawaited(_process.exitCode.then(_finalizeExit));
  }

  static Future<DesktopAcpConnection> start({
    required String executable,
    required List<String> args,
    required String cwd,
  }) async {
    final process = await startDesktopAgent(executable, args, cwd);
    return DesktopAcpConnection._(process);
  }

  final Process _process;
  final Map<int, _DesktopPendingRequest> _pending =
      <int, _DesktopPendingRequest>{};
  final List<String> _stderrTail = <String>[];
  int _nextRequestId = 0;
  bool _exited = false;
  int? _exitCode;

  /// Agent -> client notification (an official `session/update`, an ACP
  /// extension method, ...).
  void Function(Map<String, dynamic> message)? onNotification;

  /// Agent -> client request. The returned value is written back as the
  /// JSON-RPC result; throwing a [DesktopAcpRpcError] writes a typed error,
  /// throwing anything else writes `-32603`.
  Future<Object?> Function(String method, Map<String, dynamic> params)?
  onRequest;

  /// The process exited. [error] is null for a clean exit (code 0).
  void Function(Object? error)? onClosed;

  /// The underlying process, for bridge consumers that multiplex stdio.
  Process get process => _process;

  bool get exited => _exited;

  int? get exitCode => _exitCode;

  /// Last stderr lines, for diagnostics when the Agent fails to start.
  List<String> get stderrTail => List.unmodifiable(_stderrTail);

  Future<Object?> request(String method, [Map<String, dynamic>? params]) {
    if (_exited) {
      return Future.error(
        StateError('The ACP agent process has exited; "$method" was not sent.'),
      );
    }
    final id = ++_nextRequestId;
    final completer = Completer<Object?>();
    _pending[id] = _DesktopPendingRequest(id, completer);
    _write(<String, dynamic>{
      'jsonrpc': '2.0',
      'id': id,
      'method': method,
      if (params != null) 'params': params,
    });
    return completer.future;
  }

  void notify(String method, [Map<String, dynamic>? params]) {
    _write(<String, dynamic>{
      'jsonrpc': '2.0',
      'method': method,
      if (params != null) 'params': params,
    });
  }

  /// Serialization tail for stdin writes. `flush()` binds the stdin sink
  /// while it drains, so a concurrent `writeln` would throw
  /// `StreamSink is bound to a stream` and silently drop protocol traffic.
  /// Every write is queued so each flush completes before the next writeln.
  Future<void> _writeTail = Future<void>.value();

  void _write(Map<String, dynamic> message) {
    if (_exited) return;
    final encoded = jsonEncode(message);
    _writeTail = _writeTail.then((_) async {
      if (_exited) return;
      try {
        _process.stdin.writeln(encoded);
        await _process.stdin.flush();
      } on StateError {
        // The process closed its stdin concurrently; the exit handler owns
        // the resulting terminal for pending requests.
      } on FileSystemException {
        // Same: a dead pipe surfaces through exitCode, not through writes.
      } on ArgumentError {
        // stdin already detached from the dead child.
      }
    });
  }

  void _handleLine(String line) {
    if (line.trim().isEmpty) return;
    final Object? decoded;
    try {
      decoded = jsonDecode(line);
    } on FormatException {
      // Agents legitimately print banners or warnings on stdout; only valid
      // JSON-RPC frames are protocol traffic.
      return;
    }
    if (decoded is! Map) return;
    final message = decoded.map(
      (key, value) => MapEntry(key.toString(), value),
    );
    final method = message['method'];
    if (method is String && method.isNotEmpty) {
      if (message.containsKey('id') && message['id'] != null) {
        unawaited(_handleServerRequest(message));
      } else {
        onNotification?.call(message);
      }
      return;
    }
    // A response to one of our requests.
    final id = message['id'];
    if (id is! num) return;
    final pending = _pending.remove(id.toInt());
    if (pending == null || pending.completer.isCompleted) return;
    if (message.containsKey('result')) {
      pending.completer.complete(message['result']);
    } else if (message['error'] is Map) {
      pending.completer.completeError(
        DesktopAcpRpcError.fromMap(
          (message['error'] as Map).map(
            (key, value) => MapEntry(key.toString(), value),
          ),
        ),
      );
    } else {
      pending.completer.completeError(
        DesktopAcpRpcError(code: -32603, message: 'Malformed ACP response.'),
      );
    }
  }

  Future<void> _handleServerRequest(Map<String, dynamic> message) async {
    final id = message['id'];
    final method = message['method'] as String;
    final rawParams = message['params'];
    final params = rawParams is Map
        ? rawParams.map((key, value) => MapEntry(key.toString(), value))
        : <String, dynamic>{};
    try {
      final handler = onRequest;
      final handled = handler == null
          ? Future<Object?>.value(null)
          : handler(method, params);
      final result = await handled;
      _write(<String, dynamic>{
        'jsonrpc': '2.0',
        'id': id,
        'result': result ?? <String, dynamic>{},
      });
    } on DesktopAcpRpcError catch (error) {
      _write(<String, dynamic>{
        'jsonrpc': '2.0',
        'id': id,
        'error': error.toMap(),
      });
    } on Object catch (_) {
      _write(<String, dynamic>{
        'jsonrpc': '2.0',
        'id': id,
        'error': <String, dynamic>{
          'code': -32603,
          'message': 'Internal error handling "$method".',
        },
      });
    }
  }

  void _recordStderrLine(String line) {
    _stderrTail.add(line);
    while (_stderrTail.length > 8) {
      _stderrTail.removeAt(0);
    }
  }

  void _finalizeExit(int code) {
    if (_exited) return;
    _exited = true;
    _exitCode = code;
    final failure = StateError(
      'ACP agent process exited with code $code'
      '${_stderrTail.isEmpty ? '' : ': ${_stderrTail.join(' | ')}'}.',
    );
    for (final pending in _pending.values) {
      if (!pending.completer.isCompleted) {
        pending.completer.completeError(failure);
      }
    }
    _pending.clear();
    try {
      _process.stdin.close();
    } on Object {
      // Already closed by the dead child.
    }
    onClosed?.call(code == 0 ? null : failure);
  }

  /// Detaches every handler and fails all pending work. Used by a deliberate
  /// close so a dead process can never complete a caller's future.
  void dispose() {
    onNotification = null;
    onRequest = null;
    onClosed = null;
    if (!_exited) {
      _exited = true;
    }
    final failure = StateError('The ACP connection was closed.');
    for (final pending in _pending.values) {
      if (!pending.completer.isCompleted) {
        pending.completer.completeError(failure);
      }
    }
    _pending.clear();
  }
}
