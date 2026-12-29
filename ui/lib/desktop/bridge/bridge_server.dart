import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:ui/desktop/bridge/acp_request_guard.dart';
import 'package:ui/desktop/bridge/fs_scope.dart';
import 'package:ui/desktop/runtime/desktop_runtime.dart';

/// Spawner seam so tests can substitute the agent binary.
typedef StartDesktopAgentFn = Future<Process> Function(
  String executable,
  List<String> args,
  String cwd,
);

const int _kMaxReadBytes = 2 * 1024 * 1024;
const int _kMaxUploadBytes = 8 * 1024 * 1024;
const int _kMaxBodyBytes = 12 * 1024 * 1024;

/// Loopback-only HTTP + WebSocket bridge that the phone pairs with through
/// the omni-tailnet sidecar.
///
/// Wire compatibility with `tools/codex-bridge/server.mjs` and the Android
/// client:
/// - WS `/codex`: first frame must be `{type:'hello', token, cwd?}`; the
///   answer is `{type:'hello', ok:true, cwd, transport:'acp-stdio'}` or
///   `{type:'hello', ok:false, message}` followed by close 1008.
/// - `{type:'stdin', line}` forwards one JSON-RPC line to the agent process;
///   agent stdout/stderr lines come back as `{type:'stdout'|'stderr', line}`,
///   process death as `{type:'exit', exitCode}`, spawn failure as
///   `{type:'error', message}`.
/// - HTTP `/health`, `/fs/list`, `/fs/read`, `/fs/write`, `/fs/upload`,
///   `/fs/delete`, `/fs/move` with `Authorization: Bearer <token>` or
///   `X-Omnibot-Bridge-Token`.
///
/// Deviations forced by the desktop security contract: the server binds to
/// 127.0.0.1 only, the token is mandatory, every filesystem operation is
/// confined to the authorized directory with symlinks rejected, and the ACP
/// agent always runs in the authorized directory regardless of the hello cwd.
class BridgeServer {
  BridgeServer({
    required this.token,
    required String cwd,
    required this.executable,
    required this.args,
    StartDesktopAgentFn spawnAgent = startDesktopAgent,
  }) : _spawnAgent = spawnAgent,
       _requestedCwd = cwd;

  final String token;
  final String executable;
  final List<String> args;
  final StartDesktopAgentFn _spawnAgent;
  final String _requestedCwd;

  HttpServer? _server;
  FsScope? _scope;
  final Set<Process> _agents = <Process>{};
  final Set<WebSocket> _sockets = <WebSocket>{};
  int activeConnections = 0;
  final DateTime startedAt = DateTime.now();

  bool get running => _server != null;
  int get port => _server?.port ?? 0;
  String get authorizedCwd => _scope?.root ?? _requestedCwd;

  /// Number of live ACP agent child processes (exposed for tests).
  int get activeAgentCount => _agents.length;

  String? _agentProbeError;

  Future<void> start() async {
    if (_server != null) return;
    final rootType = FileSystemEntity.typeSync(_requestedCwd);
    if (rootType == FileSystemEntityType.notFound) {
      throw BridgeServerException('working directory does not exist');
    }
    if (rootType != FileSystemEntityType.directory) {
      throw BridgeServerException('working directory is not a directory');
    }
    final String root;
    try {
      root = Directory(_requestedCwd).resolveSymbolicLinksSync();
    } on FileSystemException {
      throw BridgeServerException('working directory cannot be resolved');
    }
    final scope = FsScope(root);
    _scope = scope;
    // Readiness probe: an agent binary that does not exist can never speak
    // ACP, so /health must not claim ready. (Existence is checked here; the
    // process itself is only spawned per phone session.)
    if (!File(executable).existsSync()) {
      _agentProbeError = 'ACP agent executable not found: $executable';
    }
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server = server;
    server.listen(
      _handleRequest,
      onError: (Object error) {
        // Keep serving; the failure is surfaced per-request instead.
        assert(() {
          // ignore: avoid_print
          print('bridge server error: $error');
          return true;
        }());
      },
      cancelOnError: false,
    );
  }

  Future<void> stop() async {
    final server = _server;
    _server = null;
    _scope = null;
    _agentProbeError = null;
    for (final socket in List<WebSocket>.of(_sockets)) {
      try {
        await socket.close(1001, 'bridge stopped');
      } catch (_) {}
    }
    _sockets.clear();
    for (final agent in List<Process>.of(_agents)) {
      _killAgent(agent);
    }
    _agents.clear();
    activeConnections = 0;
    await server?.close(force: true);
  }

  void _killAgent(Process agent) {
    try {
      agent.kill();
    } catch (_) {}
  }

  // ---------------------------------------------------------------- request

  Future<void> _handleRequest(HttpRequest request) async {
    final path = request.uri.path;
    try {
      if (WebSocketTransformer.isUpgradeRequest(request)) {
        if (path != '/codex') {
          _respondJson(request, HttpStatus.notFound, {
            'ok': false,
            'error': 'not_found',
          });
          return;
        }
        final socket = await WebSocketTransformer.upgrade(request);
        await _handleSocket(socket);
        return;
      }
      switch (path) {
        case '/health':
          if (!_httpAuthorized(request)) return _unauthorized(request);
          await _handleHealth(request);
          return;
        case '/fs/list':
          if (!_httpAuthorized(request)) return _unauthorized(request);
          await _fsGuarded(request, () async {
            final entries = await _requireScope().listEntries(
              request.uri.queryParameters['path'] ?? '',
            );
            final real = await _requireScope().resolveInside(
              request.uri.queryParameters['path'] ?? '',
            );
            return _directoryPayload(real, entries);
          });
          return;
        case '/fs/read':
          if (!_httpAuthorized(request)) return _unauthorized(request);
          await _fsGuarded(
            request,
            () => _readFilePayload(request.uri.queryParameters['path'] ?? ''),
          );
          return;
        case '/fs/write':
          if (!_httpAuthorized(request)) return _unauthorized(request);
          await _fsPostGuarded(request, (body) async {
            return _writeFilePayload(
              (body['path'] ?? '') as String,
              (body['content'] ?? '') as String,
            );
          });
          return;
        case '/fs/upload':
          if (!_httpAuthorized(request)) return _unauthorized(request);
          await _fsPostGuarded(request, (body) async {
            return _uploadPayload(
              (body['name'] ?? '') as String,
              (body['dataBase64'] ?? '') as String,
            );
          });
          return;
        case '/fs/delete':
          if (!_httpAuthorized(request)) return _unauthorized(request);
          await _fsPostGuarded(request, (body) async {
            return _deletePayload(
              (body['path'] ?? '') as String,
              body['recursive'] == true,
            );
          });
          return;
        case '/fs/move':
          if (!_httpAuthorized(request)) return _unauthorized(request);
          await _fsPostGuarded(request, (body) async {
            return _movePayload(
              (body['path'] ?? '') as String,
              (body['destinationPath'] ?? '') as String,
            );
          });
          return;
        default:
          _respondJson(request, HttpStatus.notFound, {
            'ok': false,
            'error': 'not_found',
          });
      }
    } catch (error) {
      _respondJson(request, HttpStatus.internalServerError, {
        'ok': false,
        'error': error.toString(),
      });
    }
  }

  FsScope _requireScope() {
    final scope = _scope;
    if (scope == null) {
      throw FsScopeException('bridge is not running', status: 503);
    }
    return scope;
  }

  Map<String, dynamic> _directoryPayload(
    String real,
    List<Map<String, dynamic>> entries,
  ) {
    final isRoot = real == _requireScope().root;
    return <String, dynamic>{
      'ok': true,
      'path': real,
      'parent': isRoot ? null : real.substring(0, real.lastIndexOf('/')),
      'cwd': _requireScope().root,
      'home': _requireScope().home,
      'entries': entries,
    };
  }

  bool _httpAuthorized(HttpRequest request) {
    final header = request.headers.value(HttpHeaders.authorizationHeader) ?? '';
    final bearer = header.startsWith('Bearer ')
        ? header.substring('Bearer '.length).trim()
        : '';
    final custom = (request.headers.value('x-omnibot-bridge-token') ?? '')
        .trim();
    return _tokenEquals(bearer) || _tokenEquals(custom);
  }

  bool _tokenEquals(String candidate) {
    if (candidate.isEmpty) return false;
    if (candidate.length != token.length) return false;
    var diff = 0;
    for (var i = 0; i < token.length; i++) {
      diff |= token.codeUnitAt(i) ^ candidate.codeUnitAt(i);
    }
    return diff == 0;
  }

  void _unauthorized(HttpRequest request) {
    _respondJson(request, HttpStatus.unauthorized, {
      'ok': false,
      'error': 'unauthorized',
    });
  }

  void _respondJson(
    HttpRequest request,
    int status,
    Map<String, dynamic> body,
  ) {
    final payload = utf8.encode(jsonEncode(body));
    request.response.statusCode = status;
    request.response.headers.contentType = ContentType.json;
    request.response.headers.set(
      HttpHeaders.contentLengthHeader,
      payload.length,
    );
    request.response.add(payload);
    request.response.close();
  }

  Future<void> _handleHealth(HttpRequest request) async {
    final agentReady = _agentProbeError == null;
    _respondJson(request, HttpStatus.ok, <String, dynamic>{
      'ok': agentReady,
      'ready': agentReady,
      'bridgeVersion': null,
      'acpTransport': 'stdio',
      'transportReady': agentReady,
      'executable': executable,
      'cwd': _requireScope().root,
      'authRequired': true,
      'activeConnections': activeConnections,
      'uptimeMs': DateTime.now().difference(startedAt).inMilliseconds,
      'platform': Platform.operatingSystem,
      'error': _agentProbeError,
    });
  }

  Future<void> _fsGuarded(
    HttpRequest request,
    Future<Map<String, dynamic>> Function() body,
  ) async {
    try {
      _respondJson(request, HttpStatus.ok, await body());
    } on FsScopeException catch (error) {
      _respondJson(request, error.status, <String, dynamic>{
        'ok': false,
        'error': error.message,
        'path': request.uri.queryParameters['path'] ?? '',
        'cwd': _requireScope().root,
      });
    } on FileSystemException catch (error) {
      _respondJson(request, HttpStatus.internalServerError, {
        'ok': false,
        'error': error.message,
      });
    }
  }

  Future<void> _fsPostGuarded(
    HttpRequest request,
    Future<Map<String, dynamic>> Function(Map<String, dynamic>) body,
  ) async {
    if (request.method != 'POST') {
      _respondJson(request, HttpStatus.methodNotAllowed, {
        'ok': false,
        'error': 'method not allowed',
      });
      return;
    }
    Map<String, dynamic> parsed;
    try {
      parsed = await _readJsonBody(request);
    } on FormatException {
      _respondJson(request, HttpStatus.badRequest, {
        'ok': false,
        'error': 'invalid JSON body',
      });
      return;
    }
    await _fsGuarded(request, () => body(parsed));
  }

  Future<Map<String, dynamic>> _readJsonBody(HttpRequest request) async {
    final chunks = BytesBuilder(copy: false);
    var total = 0;
    await for (final chunk in request) {
      total += chunk.length;
      if (total > _kMaxBodyBytes) {
        throw FsScopeException('request body is too large', status: 413);
      }
      chunks.add(chunk);
    }
    final decoded = jsonDecode(utf8.decode(chunks.takeBytes()));
    if (decoded is! Map) {
      throw const FormatException('body is not a JSON object');
    }
    return decoded.map((key, value) => MapEntry(key.toString(), value));
  }

  // ------------------------------------------------------------- fs helpers

  Future<Map<String, dynamic>> _readFilePayload(String rawPath) async {
    final scope = _requireScope();
    final real = await scope.resolveInside(rawPath);
    final type = FileSystemEntity.typeSync(real);
    if (type != FileSystemEntityType.file) {
      throw FsScopeException('path is not a file');
    }
    final stat = File(real).statSync();
    final name = real.split('/').last;
    final mimeType = mimeTypeForPath(real);
    if (stat.size > _kMaxReadBytes) {
      return <String, dynamic>{
        'ok': true,
        'path': real,
        'name': name,
        'type': 'file',
        'size': stat.size,
        'mtimeMs': stat.modified.millisecondsSinceEpoch,
        'mimeType': mimeType,
        'previewKind': previewKindForPath(real, mimeType),
        'truncated': true,
        'error': 'file is larger than the bridge read limit',
      };
    }
    final bytes = await File(real).readAsBytes();
    final previewKind = previewKindForPath(real, mimeType);
    final textLike =
        _isProbablyText(bytes) ||
        previewKind == 'text' ||
        previewKind == 'code';
    final effectiveKind = textLike && previewKind == 'file'
        ? 'text'
        : previewKind;
    return <String, dynamic>{
      'ok': true,
      'path': real,
      'name': name,
      'type': 'file',
      'size': stat.size,
      'mtimeMs': stat.modified.millisecondsSinceEpoch,
      'mimeType': mimeType,
      'previewKind': effectiveKind,
      'encoding': textLike ? 'utf8' : 'base64',
      if (textLike) 'content': utf8.decode(bytes, allowMalformed: true),
      if (!textLike) 'dataBase64': base64Encode(bytes),
    };
  }

  Future<Map<String, dynamic>> _writeFilePayload(
    String rawPath,
    String content,
  ) async {
    final scope = _requireScope();
    final target = await scope.resolveForCreate(rawPath);
    await File(target).writeAsString(content, flush: true);
    final stat = File(target).statSync();
    return <String, dynamic>{
      'ok': true,
      'path': target,
      'name': target.split('/').last,
      'type': 'file',
      'size': stat.size,
      'mtimeMs': stat.modified.millisecondsSinceEpoch,
    };
  }

  Future<Map<String, dynamic>> _uploadPayload(
    String rawName,
    String rawDataBase64,
  ) async {
    final name = rawName.trim().isEmpty ? 'attachment' : rawName.trim();
    final sanitized = name
        .split(RegExp(r'[/\\]'))
        .last
        .replaceAll(RegExp(r'[<>:"|?*\x00-\x1f]'), '_');
    final data = rawDataBase64.replaceAll(RegExp(r'\s'), '');
    if (data.isEmpty) {
      throw FsScopeException('attachment data is required');
    }
    final List<int> bytes;
    try {
      bytes = base64Decode(data);
    } on FormatException {
      throw FsScopeException('attachment data is not valid base64');
    }
    if (bytes.length > _kMaxUploadBytes) {
      throw FsScopeException(
        'attachment is larger than the bridge upload limit',
        status: 413,
      );
    }
    final scope = _requireScope();
    await scope.ensureDir('.omnibot/attachments');
    final target = await scope.resolveForCreate(
      '.omnibot/attachments/${DateTime.now().millisecondsSinceEpoch}'
      '_${_randomSuffix()}_$sanitized',
    );
    await File(target).writeAsBytes(bytes, flush: true);
    final stat = File(target).statSync();
    return <String, dynamic>{
      'ok': true,
      'path': target,
      'name': sanitized,
      'type': 'file',
      'size': stat.size,
      'mtimeMs': stat.modified.millisecondsSinceEpoch,
    };
  }

  Future<Map<String, dynamic>> _deletePayload(
    String rawPath,
    bool recursive,
  ) async {
    final scope = _requireScope();
    final real = await scope.resolveInside(rawPath);
    if (real == scope.root) {
      throw FsScopeException('the shared directory itself cannot be deleted');
    }
    final type = FileSystemEntity.typeSync(real);
    if (type == FileSystemEntityType.directory) {
      await Directory(real).delete(recursive: recursive);
    } else {
      await File(real).delete();
    }
    return <String, dynamic>{
      'ok': true,
      'path': real,
      'type': type == FileSystemEntityType.directory ? 'directory' : 'file',
    };
  }

  Future<Map<String, dynamic>> _movePayload(
    String rawSource,
    String rawDestination,
  ) async {
    final scope = _requireScope();
    final source = await scope.resolveInside(rawSource);
    if (source == scope.root) {
      throw FsScopeException('the shared directory itself cannot be moved');
    }
    final destination = await scope.resolveForCreate(rawDestination);
    await File(source).rename(destination);
    final stat = File(destination).statSync();
    return <String, dynamic>{
      'ok': true,
      'path': destination,
      'name': destination.split('/').last,
      'type':
          FileSystemEntity.typeSync(destination) ==
              FileSystemEntityType.directory
          ? 'directory'
          : 'file',
      'mtimeMs': stat.modified.millisecondsSinceEpoch,
    };
  }

  String _randomSuffix() {
    final random = Random.secure();
    final values = List<int>.generate(8, (_) => random.nextInt(256));
    return base64Url.encode(values).replaceAll('=', '').toLowerCase();
  }

  // ------------------------------------------------------------ websocket

  Future<void> _handleSocket(WebSocket socket) async {
    _sockets.add(socket);
    socket.pingInterval = const Duration(seconds: 20);
    var helloDone = false;
    var socketClosed = false;
    Process? agent;

    /// Agent stderr/stdout can echo environment or command lines; never let
    /// the bridge token reach the phone through any forwarded frame.
    String redact(String text) =>
        token.isEmpty ? text : text.replaceAll(token, '***');

    void send(String type, [Map<String, dynamic>? extra]) {
      if (socket.readyState != WebSocket.open) return;
      final redacted = extra?.map(
        (key, value) => MapEntry(key, value is String ? redact(value) : value),
      );
      try {
        socket.add(jsonEncode(<String, dynamic>{'type': type, ...?redacted}));
      } on StateError {
        // The sink closed between the readyState check and the write (e.g.
        // the exit frame racing a bridge-initiated close); nothing to do.
      }
    }

    Future<void> shutdown() async {
      socketClosed = true;
      _sockets.remove(socket);
      final currentAgent = agent;
      if (currentAgent != null) {
        _killAgent(currentAgent);
        _agents.remove(currentAgent);
        agent = null;
        activeConnections = activeConnections > 0 ? activeConnections - 1 : 0;
      }
    }

    Future<void> startAgent(String sessionCwd) async {
      try {
        final process = await _spawnAgent(executable, args, sessionCwd);
        // The socket may have closed while Process.start was still running;
        // reap the late agent instead of leaking it.
        if (socketClosed) {
          _killAgent(process);
          return;
        }
        agent = process;
        _agents.add(process);
        activeConnections += 1;
        send('hello', <String, dynamic>{
          'ok': true,
          'cwd': sessionCwd,
          'executable': executable,
          'transport': 'acp-stdio',
        });
        process.stdout
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .listen((line) {
              if (line.trim().isEmpty) return;
              send('stdout', {'line': line});
            });
        process.stderr
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .listen((line) {
              if (line.trim().isEmpty) return;
              send('stderr', {'line': line});
            });
        process.exitCode.then((code) {
          _agents.remove(process);
          if (agent == process) {
            agent = null;
            activeConnections = activeConnections > 0
                ? activeConnections - 1
                : 0;
          }
          send('exit', {'exitCode': code});
          try {
            socket.close(1011, 'agent exited');
          } on StateError {
            // Socket already closed; the exit frame was best-effort.
          }
        });
      } catch (error) {
        send('error', {'message': error.toString()});
        try {
          socket.close(1011, 'agent failed');
        } on StateError {
          // Socket already closed; the error frame was best-effort.
        }
      }
    }

    socket.listen(
      (data) {
        final message = data is String ? data : utf8.decode(data as List<int>);
        Map<String, dynamic>? parsed;
        try {
          final decoded = jsonDecode(message);
          if (decoded is Map) {
            parsed = decoded.map((k, v) => MapEntry(k.toString(), v));
          }
        } on FormatException {
          parsed = null;
        }
        if (parsed == null) {
          send('error', {'message': 'invalid JSON frame'});
          return;
        }

        if (!helloDone) {
          if (parsed['type'] != 'hello') {
            send('error', {'message': 'hello is required before stdin'});
            socket.close(1008, 'hello required');
            return;
          }
          final helloToken = (parsed['token'] ?? '').toString().trim();
          if (!_tokenEquals(helloToken)) {
            send('hello', {'ok': false, 'message': 'unauthorized'});
            socket.close(1008, 'unauthorized');
            return;
          }
          helloDone = true;
          unawaited(startAgent(_requireScope().root));
          return;
        }

        final type = parsed['type'];
        if (type == 'stdin') {
          if (agent == null) {
            send('error', {'message': 'ACP agent is not running'});
            return;
          }
          final line = (parsed['line'] ?? '').toString();
          final guard = guardAcpLine(line, _requireScope().root);
          if (!guard.allowed) {
            if (guard.errorResponse != null) {
              send('stdout', {'line': guard.errorResponse});
            }
            send('stderr', {'line': 'bridge rejected: ${guard.reason}'});
            return;
          }
          agent!.stdin.writeln(guard.line);
          return;
        }
        if (type == 'close') {
          socket.close(1000, 'client close');
        }
      },
      onDone: () async {
        await shutdown();
      },
      onError: (Object error) async {
        await shutdown();
        try {
          await socket.close(1011, 'socket error');
        } catch (_) {}
      },
    );
  }
}

class BridgeServerException implements Exception {
  BridgeServerException(this.message);
  final String message;
  @override
  String toString() => message;
}

const _kTextExtensions = <String>{
  '.txt',
  '.md',
  '.log',
  '.csv',
  '.json',
  '.xml',
  '.yaml',
  '.yml',
  '.toml',
  '.html',
  '.css',
  '.js',
  '.mjs',
  '.ts',
  '.tsx',
  '.jsx',
  '.dart',
  '.go',
  '.py',
  '.rs',
  '.java',
  '.kt',
  '.kts',
  '.swift',
  '.sh',
  '.c',
  '.h',
  '.cc',
  '.cpp',
  '.sql',
  '.properties',
  '.conf',
  '.ini',
  '.gradle',
  '.plist',
};

const _kCodeExtensions = <String>{
  '.dart',
  '.go',
  '.py',
  '.rs',
  '.java',
  '.kt',
  '.kts',
  '.swift',
  '.js',
  '.mjs',
  '.ts',
  '.tsx',
  '.jsx',
  '.c',
  '.h',
  '.cc',
  '.cpp',
  '.sql',
  '.sh',
};

const _kMimeByExtension = <String, String>{
  '.png': 'image/png',
  '.jpg': 'image/jpeg',
  '.jpeg': 'image/jpeg',
  '.gif': 'image/gif',
  '.webp': 'image/webp',
  '.svg': 'image/svg+xml',
  '.bmp': 'image/bmp',
  '.pdf': 'application/pdf',
  '.mp4': 'video/mp4',
  '.mov': 'video/quicktime',
  '.webm': 'video/webm',
  '.mkv': 'video/x-matroska',
  '.mp3': 'audio/mpeg',
  '.wav': 'audio/wav',
  '.aac': 'audio/aac',
  '.flac': 'audio/flac',
  '.ogg': 'audio/ogg',
  '.m4a': 'audio/mp4',
  '.json': 'application/json',
  '.xml': 'application/xml',
  '.html': 'text/html',
  '.css': 'text/css',
  '.md': 'text/markdown',
  '.csv': 'text/csv',
  '.zip': 'application/zip',
  '.dart': 'text/x-dart',
  '.yaml': 'text/x-yaml',
  '.yml': 'text/x-yaml',
};

String mimeTypeForPath(String path) {
  final dot = path.lastIndexOf('.');
  if (dot < 0) return 'application/octet-stream';
  return _kMimeByExtension[path.substring(dot).toLowerCase()] ??
      'application/octet-stream';
}

String previewKindForPath(String path, String mimeType) {
  if (mimeType.startsWith('image/')) return 'image';
  if (mimeType.startsWith('video/')) return 'video';
  if (mimeType.startsWith('audio/')) return 'audio';
  if (mimeType == 'application/pdf') return 'pdf';
  final dot = path.lastIndexOf('.');
  final extension = dot < 0 ? '' : path.substring(dot).toLowerCase();
  if (_kCodeExtensions.contains(extension)) return 'code';
  if (_kTextExtensions.contains(extension)) return 'text';
  if (mimeType.startsWith('text/')) return 'text';
  return 'file';
}

bool _isProbablyText(List<int> bytes) {
  if (bytes.isEmpty) return true;
  final sampleLength = bytes.length > 4096 ? 4096 : bytes.length;
  var suspicious = 0;
  for (var i = 0; i < sampleLength; i++) {
    final byte = bytes[i];
    if (byte == 0) return false;
    if (byte < 7 || (byte > 14 && byte < 32)) suspicious += 1;
  }
  return suspicious / sampleLength < 0.02;
}
