import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ui/desktop/bridge/tailnet_sidecar.dart';
import 'package:ui/desktop/bridge/bridge_server.dart';
import 'package:ui/desktop/bridge/phone_bridge.dart'
    show buildPairingPayload, generateBridgeToken;
import 'package:ui/desktop/runtime/desktop_runtime.dart'
    show
        DesktopBridgeEndpoint,
        DesktopBridgeLaunch,
        DesktopRuntime,
        startDesktopAgent;
import 'package:ui/features/home/pages/agent/codex_bridge_qr_scanner_page.dart'
    show CodexBridgeQrScanResult;

// Only the local tunnel client needs real sockets. The test binding used for
// path_provider otherwise replaces all HTTP responses with HTTP 400.
class _TunnelClient extends HttpOverrides {}

const String _optInEnvironmentVariable = 'OMNI_BRIDGE_TAILNET_E2E';
const String _handoffFileEnvironmentVariable = 'OMNI_BRIDGE_E2E_HANDOFF';

final bool _enabled = Platform.environment[_optInEnvironmentVariable] == '1';

const String _fixtureSessionId = 'fixture-session-e2e-1';
const String _fixtureSource = r'''
import 'dart:convert';
import 'dart:io';

void main(List<String> args) {
  final expectedCwd = args.isNotEmpty ? args[0] : '';
  const sessionId = 'fixture-session-e2e-1';

  void send(Map<String, dynamic> message) {
    stdout.writeln(jsonEncode(message));
  }

  void reply(Object? id, Map<String, dynamic> result) {
    send(<String, dynamic>{'jsonrpc': '2.0', 'id': id, 'result': result});
  }

  void failRpc(Object? id, int code, String message) {
    send(<String, dynamic>{
      'jsonrpc': '2.0',
      'id': id,
      'error': <String, dynamic>{'code': code, 'message': message},
    });
  }

  stdin
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .listen((line) {
    final trimmed = line.trim();
    if (trimmed.isEmpty) return;
    final decoded = jsonDecode(trimmed) as Map<String, dynamic>;
    final method = decoded['method'];
    final id = decoded['id'];
    final rawParams = decoded['params'];
    final params =
        rawParams is Map<String, dynamic> ? rawParams : <String, dynamic>{};

    switch (method) {
      case 'initialize':
        if (params['protocolVersion'] != 1) {
          failRpc(id, -32602, 'fixture expects protocolVersion 1');
          return;
        }
        reply(id, <String, dynamic>{
          'protocolVersion': 1,
          'agentCapabilities': <String, dynamic>{
            'loadSession': false,
            'promptCapabilities': <String, dynamic>{
              'image': false,
              'audio': false,
              'embeddedContext': false,
            },
          },
          'agentInfo': <String, dynamic>{
            'name': 'omni-bridge-fixture',
            'title': 'Omni Bridge Fixture',
            'version': '1.0.0',
          },
          'authMethods': <dynamic>[],
        });
        return;
      case 'session/new':
        final cwd = params['cwd']?.toString() ?? '';
        final mcp = params['mcpServers'];
        final realCwd =
            cwd.isEmpty ? '' : Directory(cwd).resolveSymbolicLinksSync();
        if (realCwd != expectedCwd || mcp is! List || mcp.isNotEmpty) {
          failRpc(
            id,
            -32602,
            'fixture session/new scope mismatch: cwd=$cwd mcpServers=$mcp',
          );
          return;
        }
        reply(id, <String, dynamic>{'sessionId': sessionId});
        return;
      case 'session/prompt':
        if (params['sessionId']?.toString() != sessionId) {
          failRpc(id, -32602, 'fixture session/prompt sessionId mismatch');
          return;
        }
        final promptList = (params['prompt'] as List?) ?? const <dynamic>[];
        final buffer = StringBuffer();
        for (final block in promptList) {
          if (block is Map && block['type'] == 'text') {
            buffer.write(block['text']?.toString() ?? '');
          }
        }
        final promptText = buffer.toString();
        for (final chunk in <String>[
          'fixture-chunk-1:',
          'fixture-chunk-2:$promptText',
        ]) {
          send(<String, dynamic>{
            'jsonrpc': '2.0',
            'method': 'session/update',
            'params': <String, dynamic>{
              'sessionId': sessionId,
              'update': <String, dynamic>{
                'sessionUpdate': 'agent_message_chunk',
                'content': <String, dynamic>{'type': 'text', 'text': chunk},
              },
            },
          });
        }
        reply(id, <String, dynamic>{'stopReason': 'end_turn'});
        return;
      case 'session/cancel':
        if (id != null) reply(id, const <String, dynamic>{});
        return;
      default:
        if (id != null) {
          failRpc(id, -32601, 'fixture method not found: $method');
        }
    }
  });
}
''';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'desktop BridgeServer pairing, auth and ACP turn traverse real tsnet nodes',
    () async {
      final handoffPath =
          Platform.environment[_handoffFileEnvironmentVariable] ?? '';
      expect(
        handoffPath,
        isNotEmpty,
        reason: 'Go side must stage the handoff file before launching flutter.',
      );
      // Read-once handoff config written by Go before process start. Never polled.
      final handoff = jsonDecode(
        await File(handoffPath).readAsString(),
      ) as Map<String, dynamic>;
      // Exercise the application-support path used by the shipping helper.
      const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(pathChannel, (call) async {
        expect(call.method, 'getApplicationSupportDirectory');
        return '${File(handoffPath).parent.path}/Library/Application Support/com.xuyouo.anna.macos';
      });
      addTearDown(() => messenger.setMockMethodCallHandler(pathChannel, null));
      final stateDir = await TailnetSidecar().resolveStateDir();
      final controlAddr = handoff['controlAddr'] as String;
      final controlToken = handoff['controlToken'] as String;
      final controlUri = Uri.parse('tcp://$controlAddr');

      Socket? cleanupControlSocket;
      HttpClient? httpClient;
      BridgeServer? server;
      final spawnedAgents = <Process>[];
      final tempRoot = await Directory.systemTemp.createTemp(
        'omni-bridge-interconnect-',
      );

      addTearDown(() async {
        try {
          await cleanupControlSocket?.close();
        } catch (_) {}
        await server?.stop();
        for (final process in spawnedAgents) {
          try {
            process.kill();
          } catch (_) {}
        }
        httpClient?.close(force: true);
        try {
          if (await tempRoot.exists()) {
            await tempRoot.delete(recursive: true);
          }
        } catch (_) {}
      });

      final ctrlSocket = await Socket.connect(
        controlUri.host,
        controlUri.port,
        timeout: const Duration(seconds: 20),
      );
      cleanupControlSocket = ctrlSocket;
      final ctrlLines = _StreamInbox<String>(
        ctrlSocket
            .cast<List<int>>()
            .transform(utf8.decoder)
            .transform(const LineSplitter()),
      );

      Future<Map<String, dynamic>> nextControlJson() async {
        final line = await ctrlLines.next(
          test: (line) => line.trim().isNotEmpty,
          timeout: const Duration(seconds: 60),
          description: 'control socket json line',
        );
        return jsonDecode(line) as Map<String, dynamic>;
      }

      Future<void> sendControl(Map<String, dynamic> message) async {
        ctrlSocket.writeln(jsonEncode(message));
        await ctrlSocket.flush();
      }

      final workspaceDir = Directory('${tempRoot.path}/workspace')
        ..createSync();
      final workspaceReal = workspaceDir.resolveSymbolicLinksSync();
      final notesDir = Directory('$workspaceReal/notes')..createSync();
      await File('${notesDir.path}/hello.txt').writeAsString('bridge hello');

      final fixtureFile = File('${tempRoot.path}/fixture_agent.dart')
        ..writeAsStringSync(_fixtureSource);
      final dartBinary =
          Platform.environment['OMNI_BRIDGE_DART_BIN'] ??
          '${Platform.environment['HOME'] ?? ''}/.local/share/flutter/bin/cache/dart-sdk/bin/dart';
      expect(File(dartBinary).existsSync(), isTrue, reason: dartBinary);

      final token = generateBridgeToken();
      final bridge = BridgeServer(
        token: token,
        cwd: workspaceReal,
        executable: dartBinary,
        args: <String>[fixtureFile.path, workspaceReal],
        spawnAgent: (executable, args, cwd) async {
          final process = await startDesktopAgent(executable, args, cwd);
          spawnedAgents.add(process);
          return process;
        },
      );
      server = bridge;
      await bridge.start();

      await sendControl(<String, dynamic>{
        'type': 'hello_from_dart',
        'controlToken': controlToken,
        'bridgePort': bridge.port,
        'stateDir': stateDir,
        'token': token,
        'authorizedCwd': bridge.authorizedCwd,
      });

      final tunnelReady = await nextControlJson();
      expect(tunnelReady['type'], 'tunnel_ready', reason: '$tunnelReady');
      final serveIp = tunnelReady['serveIp'] as String;
      final servePort = tunnelReady['servePort'] as int;
      final dialPort = tunnelReady['dialPort'] as int;

      final http = _TunnelClient().createHttpClient(null)
        ..connectionTimeout = const Duration(seconds: 10);
      http.findProxy = (uri) => 'DIRECT';
      httpClient = http;

      try {
        // 1. Desktop buildPairingPayload -> phone CodexBridgeQrScanResult.tryParse.
        final tailnetBridgeUrl = 'ws://$serveIp:$servePort/codex';
        final qrPayload = buildPairingPayload(
          bridgeUrl: tailnetBridgeUrl,
          cwd: bridge.authorizedCwd,
          token: token,
        );
        final scan = CodexBridgeQrScanResult.tryParse(qrPayload);
        expect(scan, isNotNull, reason: 'QR payload: $qrPayload');
        expect(scan!.token, token);
        expect(scan.cwd, bridge.authorizedCwd);
        expect(scan.bridgeUrl, tailnetBridgeUrl);

        // Mirror Android TailnetProtocol.parseTailnetTarget +
        // rewriteBridgeUrlThroughTunnel using only what the QR scan produced.
        final scannedUri = Uri.parse(scan.bridgeUrl);
        expect(scannedUri.scheme, 'ws');
        expect(_isTailnetIpv4(scannedUri.host), isTrue, reason: scan.bridgeUrl);
        final tailnetPort = scannedUri.port > 0 ? scannedUri.port : 17321;
        expect(tailnetPort, 17321);
        final path = scannedUri.path.isNotEmpty ? scannedUri.path : '/codex';
        final tunnelWsUrl = 'ws://127.0.0.1:$dialPort$path';
        final tunnelHttpBase = 'http://127.0.0.1:$dialPort';

        // 2. /health and /fs/list require the token over the tunnel.
        final healthNoToken = await _httpRequest(
          http,
          'GET',
          '$tunnelHttpBase/health',
        );
        expect(healthNoToken.status, HttpStatus.unauthorized);
        expect(healthNoToken.body['ok'], isFalse);
        expect(healthNoToken.body['error'], 'unauthorized');

        final healthWrongToken = await _httpRequest(
          http,
          'GET',
          '$tunnelHttpBase/health',
          bearer: 'wrong-${token.substring(0, 16)}',
        );
        expect(healthWrongToken.status, HttpStatus.unauthorized);

        final healthBearer = await _httpRequest(
          http,
          'GET',
          '$tunnelHttpBase/health',
          bearer: token,
        );
        expect(
          healthBearer.status,
          HttpStatus.ok,
          reason: '${healthBearer.body}',
        );
        expect(healthBearer.body['ok'], isTrue);
        expect(healthBearer.body['ready'], isTrue);
        expect(healthBearer.body['authRequired'], isTrue);
        expect(healthBearer.body['acpTransport'], 'stdio');
        expect(healthBearer.body['cwd'], bridge.authorizedCwd);

        final healthCustomHeader = await _httpRequest(
          http,
          'GET',
          '$tunnelHttpBase/health',
          customToken: token,
        );
        expect(healthCustomHeader.status, HttpStatus.ok);

        final fsNoToken = await _httpRequest(
          http,
          'GET',
          '$tunnelHttpBase/fs/list',
        );
        expect(fsNoToken.status, HttpStatus.unauthorized);
        expect(fsNoToken.body['error'], 'unauthorized');

        final fsWrongToken = await _httpRequest(
          http,
          'GET',
          '$tunnelHttpBase/fs/list',
          customToken: 'bad-token',
        );
        expect(fsWrongToken.status, HttpStatus.unauthorized);

        final fsRoot = await _httpRequest(
          http,
          'GET',
          '$tunnelHttpBase/fs/list',
          bearer: token,
        );
        expect(fsRoot.status, HttpStatus.ok, reason: '${fsRoot.body}');
        expect(fsRoot.body['ok'], isTrue);
        expect(fsRoot.body['cwd'], bridge.authorizedCwd);
        final rootEntries = (fsRoot.body['entries'] as List).cast<Map>();
        expect(
          rootEntries.any(
            (e) => e['name'] == 'notes' && e['type'] == 'directory',
          ),
          isTrue,
        );

        final fsNotes = await _httpRequest(
          http,
          'GET',
          '$tunnelHttpBase/fs/list?path=notes',
          customToken: token,
        );
        expect(fsNotes.status, HttpStatus.ok);
        expect(
          ((fsNotes.body['entries'] as List).cast<Map>()).any(
            (e) => e['name'] == 'hello.txt',
          ),
          isTrue,
        );

        // 3. WebSocket unauthorized attempts are rejected and closed with 1008.
        {
          final ws = await WebSocket.connect(
            tunnelWsUrl,
            headers: <String, dynamic>{'Authorization': 'Bearer wrong'},
            customClient: http,
          );
          final inbox = _WsInbox(ws);
          ws.add(
            jsonEncode(<String, dynamic>{
              'type': 'hello',
              'protocol': 'acp',
              'client': 'omnibot_android',
              'token': 'definitely-wrong-token',
              'cwd': scan.cwd,
            }),
          );
          final reply = await inbox.nextEnvelope(
            test: (m) => m['type'] == 'hello',
            description: 'unauthorized hello response',
          );
          expect(reply['ok'], isFalse);
          expect(reply['message'], 'unauthorized');
          await _expectClosedWithCode(inbox, 1008);
        }

        {
          final ws = await WebSocket.connect(tunnelWsUrl, customClient: http);
          final inbox = _WsInbox(ws);
          ws.add(
            jsonEncode(<String, dynamic>{
              'type': 'stdin',
              'line': jsonEncode(<String, dynamic>{
                'jsonrpc': '2.0',
                'id': 77,
                'method': 'initialize',
                'params': <String, dynamic>{'protocolVersion': 1},
              }),
            }),
          );
          final errorFrame = await inbox.nextEnvelope(
            test: (m) => m['type'] == 'error',
            description: 'stdin-before-hello error frame',
          );
          expect(errorFrame['message'], contains('hello'));
          await _expectClosedWithCode(inbox, 1008);
        }

        {
          final ws = await WebSocket.connect(tunnelWsUrl, customClient: http);
          final inbox = _WsInbox(ws);
          ws.add(
            jsonEncode(<String, dynamic>{
              'type': 'hello',
              'client': 'omnibot_android',
              'cwd': scan.cwd,
            }),
          );
          final reply = await inbox.nextEnvelope(
            test: (m) => m['type'] == 'hello',
            description: 'missing-token hello response',
          );
          expect(reply['ok'], isFalse);
          await _expectClosedWithCode(inbox, 1008);
        }
        expect(bridge.activeConnections, 0);

        // 4. Legitimate Android hello/stdin/stdout flow: ACP initialize -> new ->
        // prompt with session/update notifications and official terminal.
        final ws = await WebSocket.connect(
          tunnelWsUrl,
          headers: <String, dynamic>{
            'Authorization': 'Bearer $token',
            'X-Omnibot-Bridge-Token': token,
          },
          customClient: http,
        );
        final inbox = _WsInbox(ws);
        try {
          ws.add(
            jsonEncode(<String, dynamic>{
              'type': 'hello',
              'protocol': 'acp',
              'client': 'omnibot_android',
              'token': token,
              'cwd': scan.cwd,
            }),
          );
          final helloReply = await inbox.nextEnvelope(
            test: (m) => m['type'] == 'hello',
            description: 'valid hello response',
          );
          expect(helloReply['ok'], isTrue, reason: '$helloReply');
          expect(helloReply['transport'], 'acp-stdio');
          expect(helloReply['cwd'], bridge.authorizedCwd);
          await _waitUntil(
            () => bridge.activeConnections == 1,
            description: 'activeConnections == 1',
          );

          var nextRpcId = 1;
          Future<Map<String, dynamic>> acpRpc(
            String method,
            Map<String, dynamic> params,
          ) async {
            final id = nextRpcId++;
            ws.add(
              jsonEncode(<String, dynamic>{
                'type': 'stdin',
                'line': jsonEncode(<String, dynamic>{
                  'jsonrpc': '2.0',
                  'id': id,
                  'method': method,
                  'params': params,
                }),
              }),
            );
            final envelope = await inbox.nextEnvelope(
              test: (m) {
                if (m['type'] == 'exit') {
                  throw StateError(
                    'ACP agent exited mid-RPC: ${m['exitCode']} stderr=${inbox.stderrLines} envelopes=${inbox.envelopes.map((e) => e['type'] == 'stdout' ? e['line'] : e).toList()}',
                  );
                }
                if (m['type'] == 'error') {
                  throw StateError('Bridge error frame: ${m['message']}');
                }
                if (m['type'] != 'stdout') return false;
                final decoded = _tryDecodeJsonObject(
                  m['line']?.toString() ?? '',
                );
                return decoded != null && decoded['id'] == id;
              },
              description: '$method (id=$id) response',
            );
            final response =
                jsonDecode(envelope['line'] as String) as Map<String, dynamic>;
            expect(
              response.containsKey('error'),
              isFalse,
              reason: '$method returned JSON-RPC error: $response',
            );
            return response['result'] as Map<String, dynamic>;
          }

          final initResult = await acpRpc('initialize', <String, dynamic>{
            'protocolVersion': 1,
            'clientCapabilities': <String, dynamic>{
              'fs': <String, dynamic>{
                'readTextFile': true,
                'writeTextFile': true,
              },
            },
            'clientInfo': <String, dynamic>{
              'name': 'omnibot_android',
              'title': 'Omnibot Android',
            },
          });
          expect(initResult['protocolVersion'], 1);
          final agentInfo = initResult['agentInfo'] as Map;
          expect(agentInfo['name'], 'omni-bridge-fixture');

          final newResult = await acpRpc('session/new', <String, dynamic>{
            'cwd': scan.cwd,
            'mcpServers': <dynamic>[],
          });
          final sessionId = newResult['sessionId'] as String;
          expect(sessionId, _fixtureSessionId);

          const promptText = 'ping from phone through tsnet';
          final timelineStart = inbox.acpMessages.length;
          final promptResult = await acpRpc('session/prompt', <String, dynamic>{
            'sessionId': sessionId,
            'prompt': <Map<String, dynamic>>[
              <String, dynamic>{'type': 'text', 'text': promptText},
            ],
          });
          expect(promptResult['stopReason'], 'end_turn');

          final turnEvents = inbox.acpMessages.sublist(timelineStart);
          final updateIndices = <int>[];
          final updateTexts = <String>[];
          for (var i = 0; i < turnEvents.length; i++) {
            final event = turnEvents[i];
            if (event['method'] == 'session/update') {
              final params = event['params'] as Map<String, dynamic>;
              expect(params['sessionId'], sessionId);
              final update = params['update'] as Map<String, dynamic>;
              if (update['sessionUpdate'] == 'agent_message_chunk') {
                updateIndices.add(i);
                final content = update['content'] as Map<String, dynamic>;
                updateTexts.add(content['text'] as String);
              }
            }
          }
          expect(
            updateIndices.length,
            2,
            reason: 'expected 2 agent_message_chunk updates, got $turnEvents',
          );
          final promptResponseIndex = turnEvents.indexWhere(
            (e) => e['id'] == nextRpcId - 1 && e.containsKey('result'),
          );
          expect(promptResponseIndex, greaterThanOrEqualTo(0));
          for (final idx in updateIndices) {
            expect(
              idx,
              lessThan(promptResponseIndex),
              reason: 'session/update must arrive before PromptResponse',
            );
          }
          expect(
            updateTexts.join(),
            'fixture-chunk-1:fixture-chunk-2:$promptText',
          );
          expect(
            inbox.envelopes.any((m) => m['type'] == 'exit'),
            isFalse,
            reason: 'agent must not exit during a healthy ACP turn',
          );
        } finally {
          try {
            await ws.close(1000, 'client close');
          } catch (_) {}
          await ws.done.timeout(const Duration(seconds: 10), onTimeout: () {});
        }

        await _waitUntil(
          () => bridge.activeConnections == 0,
          description: 'bridge activeConnections drained after close',
        );
        expect(spawnedAgents, hasLength(1));
        final agentExitCode = await spawnedAgents.single.exitCode.timeout(
          const Duration(seconds: 10),
        );
        expect(agentExitCode, isA<int>());

        // Use the same paired launcher through the two live tunnel nodes.
        // The fixture rejects any attempt to forward a local MCP grant.
        await HttpOverrides.runWithHttpOverrides(() async {
          final runtime = DesktopRuntime();
          const id = 'paired-child';
          try {
            await DesktopBridgeEndpoint.verify(
              buildPairingPayload(
                bridgeUrl: tunnelWsUrl,
                cwd: scan.cwd,
                token: token,
              ),
              tempRoot.path,
              save: (endpoint, grant) async {
                await runtime.open(
                  conversationId: id,
                  cwd: endpoint.cwd,
                  executable: endpoint.executable,
                  args: const [],
                  resources: DesktopBridgeLaunch(endpoint, grant),
                );
              },
            );
            final session = runtime.lookup(id)!;
            expect(session.isReady, isTrue, reason: session.error);
            await runtime.send(id, 'desktop-child');
            expect(session.lastStopReason, 'end_turn', reason: session.error);
            expect(
              session.messages.first.text,
              'fixture-chunk-1:fixture-chunk-2:desktop-child',
            );
          } finally {
            await runtime.disposeAll();
            runtime.dispose();
          }
        }, _TunnelClient());
        await _waitUntil(
          () => bridge.activeConnections == 0 && bridge.activeAgentCount == 0,
          description: 'paired desktop releases its remote session',
        );
        expect(spawnedAgents, hasLength(2));
      } finally {
        // Tell Go the tunnel traffic is finished and release the control channel
        // so the Go test can stop the sidecars and wait for flutter exit.
        try {
          await sendControl(<String, dynamic>{'type': 'dart_client_done'});
        } catch (_) {}
        try {
          await ctrlSocket.close();
        } catch (_) {}
      }
    },
    timeout: const Timeout(Duration(seconds: 150)),
    skip: _enabled
        ? false
        : 'opt-in only: set $_optInEnvironmentVariable=1 and run via bridge_integration_test.go',
  );
}

bool _isTailnetIpv4(String host) {
  final parts = host.split('.');
  if (parts.length != 4) return false;
  final octets = parts.map(int.tryParse).toList();
  if (octets.any((v) => v == null || v < 0 || v > 255)) return false;
  return octets[0] == 100 && octets[1]! >= 64 && octets[1]! <= 127;
}

Map<String, dynamic>? _tryDecodeJsonObject(String raw) {
  try {
    final decoded = jsonDecode(raw);
    return decoded is Map<String, dynamic> ? decoded : null;
  } on FormatException {
    return null;
  }
}

Future<void> _expectClosedWithCode(_WsInbox inbox, int expectedCode) async {
  await inbox.closed.future.timeout(
    const Duration(seconds: 15),
    onTimeout: () => throw TimeoutException(
      'websocket did not close (closeCode=${inbox.closeCode})',
    ),
  );
  expect(
    inbox.closeCode,
    expectedCode,
    reason: 'unexpected websocket close code',
  );
}

Future<void> _waitUntil(
  bool Function() condition, {
  required String description,
  Duration timeout = const Duration(seconds: 10),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('timed out waiting for $description');
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

Future<({int status, Map<String, dynamic> body})> _httpRequest(
  HttpClient client,
  String method,
  String url, {
  String? bearer,
  String? customToken,
}) async {
  final request = await client
      .openUrl(method, Uri.parse(url))
      .timeout(const Duration(seconds: 15));
  if (bearer != null) {
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $bearer');
  }
  if (customToken != null) {
    request.headers.set('X-Omnibot-Bridge-Token', customToken);
  }
  final response = await request.close().timeout(const Duration(seconds: 15));
  final text = await utf8.decoder
      .bind(response)
      .join()
      .timeout(const Duration(seconds: 15));
  final decoded = text.isEmpty
      ? <String, dynamic>{}
      : jsonDecode(text) as Map<String, dynamic>;
  return (status: response.statusCode, body: decoded);
}

class _StreamInbox<T> {
  _StreamInbox(Stream<T> source) {
    _subscription = source.listen(
      (event) {
        _items.add(event);
        _wake();
      },
      onDone: () {
        _done = true;
        _wake();
      },
      onError: (Object error) {
        _error = error;
        _done = true;
        _wake();
      },
    );
  }

  late final StreamSubscription<T> _subscription;
  final List<T> _items = <T>[];
  int _cursor = 0;
  bool _done = false;
  Object? _error;
  Completer<void> _changed = Completer<void>();

  void _wake() {
    if (!_changed.isCompleted) _changed.complete();
    _changed = Completer<void>();
  }

  Future<T> next({
    required bool Function(T item) test,
    required Duration timeout,
    required String description,
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (true) {
      while (_cursor < _items.length) {
        final candidate = _items[_cursor++];
        if (test(candidate)) return candidate;
      }
      if (_done) {
        throw StateError(
          'stream closed while waiting for $description (error=$_error)',
        );
      }
      final remaining = deadline.difference(DateTime.now());
      if (remaining <= Duration.zero) {
        throw TimeoutException('timed out waiting for $description');
      }
      await _changed.future.timeout(
        remaining,
        onTimeout: () =>
            throw TimeoutException('timed out waiting for $description'),
      );
    }
  }

  Future<void> cancel() => _subscription.cancel();
}

class _WsInbox {
  _WsInbox(this.socket) {
    socket.listen(
      (data) {
        final raw = data is String ? data : utf8.decode(data as List<int>);
        final map = _tryDecodeJsonObject(raw);
        if (map == null) return;
        envelopes.add(map);
        if (map['type'] == 'stderr') {
          stderrLines.add(map['line']?.toString() ?? '');
        }
        if (map['type'] == 'stdout') {
          final line = map['line']?.toString() ?? '';
          final acp = _tryDecodeJsonObject(line);
          if (acp != null) acpMessages.add(acp);
        }
        _wake();
      },
      onDone: () {
        closeCode = socket.closeCode;
        if (!closed.isCompleted) closed.complete();
        _done = true;
        _wake();
      },
      onError: (Object error) {
        _error = error;
        if (!closed.isCompleted) closed.complete();
        _done = true;
        _wake();
      },
    );
  }

  final WebSocket socket;
  final List<Map<String, dynamic>> envelopes = <Map<String, dynamic>>[];
  final List<Map<String, dynamic>> acpMessages = <Map<String, dynamic>>[];
  final List<String> stderrLines = <String>[];
  final Completer<void> closed = Completer<void>();
  int? closeCode;
  int _cursor = 0;
  bool _done = false;
  Object? _error;
  Completer<void> _changed = Completer<void>();

  void _wake() {
    if (!_changed.isCompleted) _changed.complete();
    _changed = Completer<void>();
  }

  Future<Map<String, dynamic>> nextEnvelope({
    required bool Function(Map<String, dynamic> message) test,
    required String description,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (true) {
      while (_cursor < envelopes.length) {
        final candidate = envelopes[_cursor++];
        if (test(candidate)) return candidate;
      }
      if (_done) {
        throw StateError(
          'websocket closed while waiting for $description '
          '(closeCode=$closeCode, error=$_error, '
          'stderr=${envelopes.where((m) => m['type'] == 'stderr').map((m) => m['line']).toList()})',
        );
      }
      final remaining = deadline.difference(DateTime.now());
      if (remaining <= Duration.zero) {
        throw TimeoutException('timed out waiting for $description');
      }
      await _changed.future.timeout(
        remaining,
        onTimeout: () =>
            throw TimeoutException('timed out waiting for $description'),
      );
    }
  }
}
