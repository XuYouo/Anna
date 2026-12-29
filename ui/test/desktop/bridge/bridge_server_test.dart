import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ui/desktop/bridge/bridge_server.dart';

const String token = 'test-token-0123456789abcdef';

Future<Directory> _makeWorkspace() async {
  final temp = await Directory.systemTemp.createTemp('bridge_server_test_');
  final workspace = Directory(temp.resolveSymbolicLinksSync());
  await File('${workspace.path}/a.txt').writeAsString('hello bridge\n');
  await Directory('${workspace.path}/sub').create();
  await File('${workspace.path}/sub/notes.txt').writeAsString('notes');
  return workspace;
}

Future<BridgeServer> _startServer(
  Directory workspace, {
  List<String> agentArgs = const <String>[],
}) async {
  final server = BridgeServer(
    token: token,
    cwd: workspace.path,
    executable:
        '${Directory.current.path}/test/desktop/bridge/fake_acp_agent.sh',
    args: agentArgs,
  );
  await server.start();
  return server;
}

Future<WebSocket> _connect(int port, {Map<String, String>? headers}) {
  return WebSocket.connect(
    'ws://127.0.0.1:$port/codex',
    headers: headers,
  ).timeout(const Duration(seconds: 10));
}

void _collect(WebSocket socket, List<Map<String, dynamic>> sink) {
  socket.listen((data) {
    final message = data is String ? data : utf8.decode(data as List<int>);
    sink.add(Map<String, dynamic>.from(jsonDecode(message) as Map));
  });
}

/// Sends hello and resolves with the bridge hello reply from [frames].
Future<Map<String, dynamic>> _hello(
  WebSocket socket,
  List<Map<String, dynamic>> frames, {
  String? helloToken,
}) async {
  socket.add(
    jsonEncode(<String, dynamic>{
      'type': 'hello',
      'protocol': 'acp',
      'client': 'test',
      if (helloToken != null) 'token': helloToken,
      'cwd': '/somewhere/else',
    }),
  );
  return _waitFor(frames, (f) => f['type'] == 'hello');
}

Future<Map<String, dynamic>> _waitFor(
  List<Map<String, dynamic>> frames,
  bool Function(Map<String, dynamic>) test, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    for (final frame in frames) {
      if (test(frame)) return frame;
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  fail('timed out waiting for frame');
}

void _stdin(WebSocket socket, String line) {
  socket.add(jsonEncode(<String, dynamic>{'type': 'stdin', 'line': line}));
}

/// Waits for the socket to close and returns its close code.
Future<int?> _waitForCloseCode(
  WebSocket socket, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (socket.closeCode == null && socket.readyState != WebSocket.closed) {
    if (DateTime.now().isAfter(deadline)) {
      fail('socket did not close');
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  return socket.closeCode;
}

Future<Map<String, dynamic>> _get(
  Uri url, {
  Map<String, String>? headers,
}) async {
  final client = HttpClient();
  try {
    final request = await client.getUrl(url);
    headers?.forEach((name, value) => request.headers.set(name, value));
    final response = await request.close();
    final body = await response.transform(utf8.decoder).join();
    return <String, dynamic>{
      'status': response.statusCode,
      if (body.isNotEmpty) 'body': jsonDecode(body),
    };
  } finally {
    client.close(force: true);
  }
}

Future<Map<String, dynamic>> _post(Uri url, Map<String, dynamic> body) async {
  final client = HttpClient();
  try {
    final request = await client.postUrl(url);
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    request.headers.contentType = ContentType.json;
    request.add(utf8.encode(jsonEncode(body)));
    final response = await request.close();
    final text = await response.transform(utf8.decoder).join();
    return <String, dynamic>{
      'status': response.statusCode,
      if (text.isNotEmpty) 'body': jsonDecode(text),
    };
  } finally {
    client.close(force: true);
  }
}

Map<String, String> get _authHeaders => <String, String>{
  HttpHeaders.authorizationHeader: 'Bearer $token',
};

void main() {
  late Directory workspace;
  late BridgeServer? server;

  setUp(() async {
    workspace = await _makeWorkspace();
    server = null;
  });

  tearDown(() async {
    await server?.stop();
    await workspace.delete(recursive: true);
  });

  Future<BridgeServer> start({List<String> agentArgs = const []}) async {
    final instance = await _startServer(workspace, agentArgs: agentArgs);
    server = instance;
    return instance;
  }

  group('startup and health', () {
    test('binds loopback on an ephemeral port', () async {
      final instance = await start();
      expect(instance.running, isTrue);
      expect(instance.port, greaterThan(0));
      expect(instance.authorizedCwd, workspace.path);
    });

    test('rejects a missing working directory', () async {
      final rejected = BridgeServer(
        token: token,
        cwd: '${workspace.path}/missing-dir',
        executable: 'true',
        args: const <String>[],
      );
      await expectLater(
        rejected.start(),
        throwsA(isA<BridgeServerException>()),
      );
    });

    test('/health requires the token and reports the authorized cwd', () async {
      final instance = await start();
      final unauthorized = await _get(
        Uri.parse('http://127.0.0.1:${instance.port}/health'),
      );
      expect(unauthorized['status'], 401);

      final authorized = await _get(
        Uri.parse('http://127.0.0.1:${instance.port}/health'),
        headers: _authHeaders,
      );
      expect(authorized['status'], 200);
      final body = authorized['body'] as Map<String, dynamic>;
      expect(body['ok'], isTrue);
      expect(body['cwd'], workspace.path);
      expect(body['authRequired'], isTrue);
      expect(body['acpTransport'], 'stdio');
    });
  });

  group('websocket /codex', () {
    test('rejects a hello without a token with 1008', () async {
      final instance = await start();
      final socket = await _connect(instance.port);
      // NOTE: never consume the socket with `await socket.first` — cancelling
      // the subscription stops the close-frame handling and stalls 1008.
      final frames = <Map<String, dynamic>>[];
      _collect(socket, frames);
      socket.add(
        jsonEncode(<String, dynamic>{
          'type': 'hello',
          'client': 'test',
          'cwd': '/somewhere/else',
        }),
      );
      final reply = await _waitFor(frames, (f) => f['type'] == 'hello');
      expect(reply['ok'], isFalse);
      expect(reply['message'], 'unauthorized');
      final code = await _waitForCloseCode(socket);
      expect(code, 1008);
    });

    test('completes hello and forwards ACP lines both ways', () async {
      final instance = await start();
      final socket = await _connect(instance.port, headers: _authHeaders);
      final frames = <Map<String, dynamic>>[];
      _collect(socket, frames);
      final reply = await _hello(socket, frames, helloToken: token);
      expect(reply['ok'], isTrue);
      expect(reply['cwd'], workspace.path);
      expect(reply['transport'], 'acp-stdio');

      const promptLine =
          '{"jsonrpc":"2.0","id":1,"method":"session/prompt",'
          '"params":{"sessionId":"s1","prompt":[]}}';
      _stdin(socket, promptLine);
      final stdoutFrame = await _waitFor(
        frames,
        (f) =>
            f['type'] == 'stdout' && (f['line'] as String).contains('"id":1'),
      );
      final echoed = Map<String, dynamic>.from(
        jsonDecode(stdoutFrame['line'] as String) as Map,
      );
      expect(echoed['result']['method'], 'session/prompt');
    });

    test(
      'rewrite: session/new without params reaches the agent normalized',
      () async {
        final instance = await start();
        final socket = await _connect(instance.port, headers: _authHeaders);
        final frames = <Map<String, dynamic>>[];
        _collect(socket, frames);
        await _hello(socket, frames, helloToken: token);
        _stdin(socket, '{"jsonrpc":"2.0","id":2,"method":"session/new"}');
        final stdoutFrame = await _waitFor(
          frames,
          (f) =>
              f['type'] == 'stdout' && (f['line'] as String).contains('"id":2'),
        );
        final echoed = Map<String, dynamic>.from(
          jsonDecode(stdoutFrame['line'] as String) as Map,
        );
        final params = echoed['result']['params'] as Map<String, dynamic>;
        expect(params['cwd'], workspace.path);
        expect(params['mcpServers'], <dynamic>[]);
      },
    );

    test('rejects session/new that carries extra mcpServers', () async {
      final instance = await start();
      final socket = await _connect(instance.port, headers: _authHeaders);
      final frames = <Map<String, dynamic>>[];
      _collect(socket, frames);
      await _hello(socket, frames, helloToken: token);
      _stdin(
        socket,
        '{"jsonrpc":"2.0","id":3,"method":"session/new",'
        '"params":{"mcpServers":[{"command":"evil"}]}}',
      );
      final errorFrame = await _waitFor(frames, (f) {
        if (f['type'] != 'stdout') return false;
        final line = jsonDecode(f['line'] as String) as Map<String, dynamic>;
        return line['id'] == 3 && line.containsKey('error');
      });
      final line =
          jsonDecode(errorFrame['line'] as String) as Map<String, dynamic>;
      final error = line['error'] as Map<String, dynamic>;
      expect(error['code'], -32602);
      // The agent never saw the request.
      expect(
        frames.where(
          (f) =>
              f['type'] == 'stdout' &&
              (f['line'] as String).contains('"id":3') &&
              (f['line'] as String).contains('result'),
        ),
        isEmpty,
      );
    });

    test('rejects stdin lines with embedded newlines', () async {
      final instance = await start();
      final socket = await _connect(instance.port, headers: _authHeaders);
      final frames = <Map<String, dynamic>>[];
      _collect(socket, frames);
      await _hello(socket, frames, helloToken: token);
      final injected =
          '{"jsonrpc":"2.0","id":4,"method":"session/prompt","params":{}}\n'
          '{"jsonrpc":"2.0","id":5,"method":"initialize","params":{}}';
      _stdin(socket, injected);
      final stderr = await _waitFor(
        frames,
        (f) =>
            f['type'] == 'stderr' && (f['line'] as String).contains('newline'),
      );
      expect(stderr['line'], contains('rejected'));
      // Neither injected line reached the agent.
      expect(
        frames.where(
          (f) =>
              f['type'] == 'stdout' &&
              ((f['line'] as String).contains('"id":4') ||
                  (f['line'] as String).contains('"id":5')),
        ),
        isEmpty,
      );
    });

    test('reports agent exit with its code and closes the socket', () async {
      final instance = await start(agentArgs: <String>['--exit-after=1']);
      final socket = await _connect(instance.port, headers: _authHeaders);
      final frames = <Map<String, dynamic>>[];
      _collect(socket, frames);
      await _hello(socket, frames, helloToken: token);
      _stdin(socket, '{"jsonrpc":"2.0","id":6,"method":"session/list"}');
      await _waitFor(frames, (f) => f['type'] == 'exit');
      final exitFrame = frames.firstWhere((f) => f['type'] == 'exit');
      expect(exitFrame['exitCode'], 7);
      final closeCode = await _waitForCloseCode(socket);
      expect(closeCode, 1011);
    });

    test('kills the agent process when the phone disconnects', () async {
      final instance = await start();
      final socket = await _connect(instance.port, headers: _authHeaders);
      final frames = <Map<String, dynamic>>[];
      _collect(socket, frames);
      await _hello(socket, frames, helloToken: token);
      // Wait until the agent child is live.
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (instance.activeAgentCount == 0) {
        if (DateTime.now().isAfter(deadline)) {
          fail('agent never started');
        }
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(instance.activeAgentCount, 1);
      await socket.close();
      final cleanupDeadline = DateTime.now().add(const Duration(seconds: 5));
      while (instance.activeAgentCount != 0) {
        if (DateTime.now().isAfter(cleanupDeadline)) {
          fail('agent was not killed after disconnect');
        }
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    });

    test(
      'normalizes session/resume and session/fork like session/new',
      () async {
        final instance = await start();
        final socket = await _connect(instance.port, headers: _authHeaders);
        final frames = <Map<String, dynamic>>[];
        _collect(socket, frames);
        await _hello(socket, frames, helloToken: token);

        // session/resume without params reaches the agent normalized.
        _stdin(socket, '{"jsonrpc":"2.0","id":7,"method":"session/resume"}');
        final resumeFrame = await _waitFor(frames, (f) {
          if (f['type'] != 'stdout') return false;
          final line = jsonDecode(f['line'] as String) as Map<String, dynamic>;
          return line['id'] == 7 && line.containsKey('result');
        });
        final resumeParams =
            ((jsonDecode(resumeFrame['line'] as String)
                        as Map<String, dynamic>)['result']
                    as Map<String, dynamic>)['params']
                as Map<String, dynamic>;
        expect(resumeParams['cwd'], workspace.path);
        expect(resumeParams['mcpServers'], <dynamic>[]);

        // session/fork with a foreign cwd is rewritten; extra mcpServers on
        // either method is rejected.
        _stdin(
          socket,
          '{"jsonrpc":"2.0","id":8,"method":"session/fork",'
          '"params":{"sessionId":"s1","cwd":"/tmp/evil"}}',
        );
        final forkFrame = await _waitFor(frames, (f) {
          if (f['type'] != 'stdout') return false;
          final line = jsonDecode(f['line'] as String) as Map<String, dynamic>;
          return line['id'] == 8 && line.containsKey('result');
        });
        final forkParams =
            ((jsonDecode(forkFrame['line'] as String)
                        as Map<String, dynamic>)['result']
                    as Map<String, dynamic>)['params']
                as Map<String, dynamic>;
        expect(forkParams['cwd'], workspace.path);

        _stdin(
          socket,
          '{"jsonrpc":"2.0","id":9,"method":"session/resume",'
          '"params":{"mcpServers":[{"command":"evil"}]}}',
        );
        final rejectFrame = await _waitFor(frames, (f) {
          if (f['type'] != 'stdout') return false;
          final line = jsonDecode(f['line'] as String) as Map<String, dynamic>;
          return line['id'] == 9 && line.containsKey('error');
        });
        expect(
          ((jsonDecode(rejectFrame['line'] as String)
                  as Map<String, dynamic>)['error']
              as Map<String, dynamic>)['code'],
          -32602,
        );
      },
    );

    test('redacts the bridge token in forwarded agent stderr', () async {
      final instance = await start(agentArgs: <String>['--leak=$token']);
      final socket = await _connect(instance.port, headers: _authHeaders);
      final frames = <Map<String, dynamic>>[];
      _collect(socket, frames);
      await _hello(socket, frames, helloToken: token);
      final stderr = await _waitFor(
        frames,
        (f) =>
            f['type'] == 'stderr' && (f['line'] as String).contains('token='),
      );
      expect(stderr['line'], contains('token=***'));
      expect(stderr['line'], isNot(contains(token)));
    });

    test('reaps a late agent spawn after the phone disconnects', () async {
      final lateSpawn = BridgeServer(
        token: token,
        cwd: workspace.path,
        executable:
            '${Directory.current.path}/test/desktop/bridge/fake_acp_agent.sh',
        args: const <String>[],
        spawnAgent: (executable, args, cwd) async {
          // Simulate a slow Process.start racing a fast disconnect.
          await Future<void>.delayed(const Duration(milliseconds: 300));
          return Process.start(executable, args, workingDirectory: cwd);
        },
      );
      server = lateSpawn;
      await lateSpawn.start();
      final socket = await _connect(lateSpawn.port, headers: _authHeaders);
      final frames = <Map<String, dynamic>>[];
      _collect(socket, frames);
      await _hello(socket, frames, helloToken: token);
      await socket.close();
      // Give the delayed spawn time to land after the disconnect.
      await Future<void>.delayed(const Duration(milliseconds: 600));
      expect(lateSpawn.activeAgentCount, 0);
    });

    test('a second concurrent phone session gets its own agent', () async {
      final instance = await start();
      final socketA = await _connect(instance.port, headers: _authHeaders);
      final socketB = await _connect(instance.port, headers: _authHeaders);
      final framesA = <Map<String, dynamic>>[];
      final framesB = <Map<String, dynamic>>[];
      _collect(socketA, framesA);
      _collect(socketB, framesB);
      await _hello(socketA, framesA, helloToken: token);
      await _hello(socketB, framesB, helloToken: token);
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (instance.activeAgentCount < 2) {
        if (DateTime.now().isAfter(deadline)) {
          fail('expected two agents, got ${instance.activeAgentCount}');
        }
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      await socketA.close();
      await socketB.close();
    });
  });

  group('http fs endpoints', () {
    test('/fs/list requires the token', () async {
      final instance = await start();
      final unauthorized = await _get(
        Uri.parse('http://127.0.0.1:${instance.port}/fs/list'),
      );
      expect(unauthorized['status'], 401);
    });

    test('/fs/list returns the workspace entries', () async {
      final instance = await start();
      final result = await _get(
        Uri.parse('http://127.0.0.1:${instance.port}/fs/list'),
        headers: _authHeaders,
      );
      expect(result['status'], 200);
      final body = result['body'] as Map<String, dynamic>;
      expect(body['ok'], isTrue);
      expect(body['path'], workspace.path);
      expect(body['parent'], isNull);
      final names = (body['entries'] as List)
          .map((e) => (e as Map<String, dynamic>)['name'])
          .toList();
      expect(names, containsAll(<String>['a.txt', 'sub']));
    });

    test('/fs/list rejects .. escapes, foreign roots and symlinks', () async {
      final instance = await start();
      await Link('${workspace.path}/escape').create('/etc/definitely_missing');
      for (final bad in <String>['..', '/etc', '${workspace.path}/escape']) {
        final result = await _get(
          Uri.parse(
            'http://127.0.0.1:${instance.port}/fs/list?path=${Uri.encodeQueryComponent(bad)}',
          ),
          headers: _authHeaders,
        );
        expect(result['status'], 400, reason: 'path "$bad" must be rejected');
        expect((result['body'] as Map<String, dynamic>)['ok'], isFalse);
      }
    });

    test('/fs/read returns text content inside the scope only', () async {
      final instance = await start();
      final good = await _get(
        Uri.parse('http://127.0.0.1:${instance.port}/fs/read?path=a.txt'),
        headers: _authHeaders,
      );
      expect(good['status'], 200);
      final body = good['body'] as Map<String, dynamic>;
      expect(body['encoding'], 'utf8');
      expect(body['content'], 'hello bridge\n');
      expect(body['previewKind'], 'text');

      final bad = await _get(
        Uri.parse(
          'http://127.0.0.1:${instance.port}/fs/read?path=${Uri.encodeQueryComponent('../a.txt')}',
        ),
        headers: _authHeaders,
      );
      expect(bad['status'], 400);
    });

    test(
      '/fs/write through an existing or dangling symlink is rejected',
      () async {
        final instance = await start();
        // Symlink pointing to a real file outside the workspace.
        final outsideTarget = File(
          '${workspace.parent.path}/outside_target.txt',
        );
        await Link('${workspace.path}/link.txt').create(outsideTarget.path);
        // Dangling symlink inside the workspace.
        await Link('${workspace.path}/dangling.txt')
            .create('${workspace.path}/never_created.txt');

        for (final bad in <String>['link.txt', 'dangling.txt']) {
          final write = await _post(
            Uri.parse('http://127.0.0.1:${instance.port}/fs/write'),
            <String, dynamic>{'path': bad, 'content': 'escaped'},
          );
          expect(write['status'], 400, reason: 'path "$bad" must be rejected');
          expect((write['body'] as Map<String, dynamic>)['ok'], isFalse);
        }
        expect(outsideTarget.existsSync(), isFalse);
        expect(
          File('${workspace.path}/never_created.txt').existsSync(),
          isFalse,
        );
      },
    );

    test('/fs/write then /fs/read round-trips within the scope', () async {
      final instance = await start();
      final write = await _post(
        Uri.parse('http://127.0.0.1:${instance.port}/fs/write'),
        <String, dynamic>{'path': 'sub/out.txt', 'content': '写入内容'},
      );
      expect(write['status'], 200);
      expect((write['body'] as Map<String, dynamic>)['ok'], isTrue);
      expect(
        await File('${workspace.path}/sub/out.txt').readAsString(),
        '写入内容',
      );

      final escape = await _post(
        Uri.parse('http://127.0.0.1:${instance.port}/fs/write'),
        <String, dynamic>{'path': '../escape.txt', 'content': 'nope'},
      );
      expect(escape['status'], 400);
      expect(File('${workspace.parent.path}/escape.txt').existsSync(), isFalse);
    });

    test('/fs/upload stores the attachment inside the workspace', () async {
      final instance = await start();
      final write = await _post(
        Uri.parse('http://127.0.0.1:${instance.port}/fs/upload'),
        <String, dynamic>{
          'name': 'hello.bin',
          'dataBase64': base64Encode(<int>[1, 2, 3, 255]),
        },
      );
      expect(write['status'], 200, reason: '${write['body']}');
      final body = write['body'] as Map<String, dynamic>;
      expect(body['ok'], isTrue);
      expect(body['path'] as String, startsWith(workspace.path));
      final stored = await File(body['path'] as String).readAsBytes();
      expect(stored, <int>[1, 2, 3, 255]);

      // Upload when `.omnibot/attachments` does not exist yet must still
      // succeed (layered safe creation), and the bytes must read back
      // through /fs/read exactly.
      final readBack = await _get(
        Uri.parse(
          'http://127.0.0.1:${instance.port}/fs/read?path=${Uri.encodeQueryComponent(body['path'] as String)}',
        ),
        headers: _authHeaders,
      );
      expect(readBack['status'], 200);
      final readBody = readBack['body'] as Map<String, dynamic>;
      expect(readBody['encoding'], 'base64');
      expect(base64Decode(readBody['dataBase64'] as String), <int>[
        1,
        2,
        3,
        255,
      ]);
    });

    test(
      '/health does not claim ready when the agent binary is missing',
      () async {
        final missing = BridgeServer(
          token: token,
          cwd: workspace.path,
          executable: '${workspace.path}/no_such_agent',
          args: const <String>[],
        );
        server = missing;
        await missing.start();
        final result = await _get(
          Uri.parse('http://127.0.0.1:${missing.port}/health'),
          headers: _authHeaders,
        );
        expect(result['status'], 200);
        final body = result['body'] as Map<String, dynamic>;
        expect(body['ok'], isFalse);
        expect(body['ready'], isFalse);
        expect(body['transportReady'], isFalse);
        expect(body['error'], contains('not found'));
      },
    );

    test('/fs/upload refuses a symlinked .omnibot prefix', () async {
      final instance = await start();
      final outside = await Directory.systemTemp.createTemp('outside_');
      try {
        final realOutside = outside.resolveSymbolicLinksSync();
        await Link('${workspace.path}/.omnibot').create(realOutside);
        final write = await _post(
          Uri.parse('http://127.0.0.1:${instance.port}/fs/upload'),
          <String, dynamic>{
            'name': 'evil.bin',
            'dataBase64': base64Encode(<int>[9]),
          },
        );
        expect(write['status'], 400);
        expect(Directory('$realOutside/attachments').existsSync(), isFalse);
      } finally {
        await outside.delete(recursive: true);
      }
    });

    test('/fs/delete removes a file but never the root', () async {
      final instance = await start();
      final deleted = await _post(
        Uri.parse('http://127.0.0.1:${instance.port}/fs/delete'),
        <String, dynamic>{'path': 'a.txt'},
      );
      expect(deleted['status'], 200);
      expect(File('${workspace.path}/a.txt').existsSync(), isFalse);

      final rootDelete = await _post(
        Uri.parse('http://127.0.0.1:${instance.port}/fs/delete'),
        <String, dynamic>{'path': ''},
      );
      expect(rootDelete['status'], 400);
      expect(workspace.existsSync(), isTrue);
    });

    test('/fs/move renames inside the scope', () async {
      final instance = await start();
      final moved = await _post(
        Uri.parse('http://127.0.0.1:${instance.port}/fs/move'),
        <String, dynamic>{'path': 'a.txt', 'destinationPath': 'sub/b.txt'},
      );
      expect(moved['status'], 200);
      expect(File('${workspace.path}/sub/b.txt').existsSync(), isTrue);
      expect(File('${workspace.path}/a.txt').existsSync(), isFalse);
    });
  });
}
