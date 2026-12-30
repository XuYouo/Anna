import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ui/desktop/bridge/phone_bridge.dart';
import 'package:ui/desktop/bridge/tailnet_sidecar.dart';

/// Full integration: PhoneBridge starts the real loopback BridgeServer plus a
/// fake omni-tailnet binary (NDJSON contract), reaches the ready state with a
/// QR payload the phone parser accepts, and cleans everything up on dispose.
void main() {
  late Directory tempDir;
  late Directory workspace;
  late String fakeSidecarBinary;

  setUp(() async {
    final temp = await Directory.systemTemp.createTemp('phone_bridge_test_');
    tempDir = Directory(temp.resolveSymbolicLinksSync());
    final tempWorkspace = await Directory('${tempDir.path}/workspace').create();
    workspace = Directory(tempWorkspace.resolveSymbolicLinksSync());
    fakeSidecarBinary =
        '${Directory.current.path}/test/desktop/bridge/fake_tailnet_sidecar.sh';
  });

  tearDown(() async {
    await tempDir.delete(recursive: true);
  });

  test(
    'silent startup times out, releases the loopback server and supports retry',
    () async {
      final helper = File('${tempDir.path}/silent');
      await helper.writeAsString('#!/bin/sh\nexec cat > /dev/null\n');
      await Process.run('chmod', ['+x', helper.path]);
      final bridge = PhoneBridge(
        tailnetBinaryPath: helper.path,
        tailnetStateDir: '${tempDir.path}/state',
        startupTimeout: const Duration(milliseconds: 350),
      );
      addTearDown(bridge.dispose);
      await bridge.start(
        cwd: workspace.path,
        executable: 'agent',
        args: const [],
      );
      final error = await _waitForPhase(bridge, PhoneBridgePhase.error);
      expect(error.error, contains('网络和系统代理'));
      expect(bridge.debugServerPort, isNull);
      expect(bridge.running, isFalse);

      await helper.writeAsString(
        '#!/bin/sh\nexec "$fakeSidecarBinary" --events=login\n',
      );
      await bridge.start(
        cwd: workspace.path,
        executable: 'agent',
        args: const [],
      );
      await _waitForPhase(bridge, PhoneBridgePhase.login);
      await Future<void>.delayed(const Duration(milliseconds: 460));
      expect(bridge.status.phase, PhoneBridgePhase.login);
      expect(bridge.running, isTrue);
      await bridge.stop();
    },
  );

  test(
    'start reaches ready with a scannable payload; dispose cleans up',
    () async {
      final bridge = PhoneBridge(
        tailnetBinaryPath: fakeSidecarBinary,
        tailnetStateDir: '${tempDir.path}/state',
      );
      final phases = <PhoneBridgePhase>[];
      bridge.addListener(() => phases.add(bridge.status.phase));

      await bridge.start(
        cwd: workspace.path,
        executable:
            '${Directory.current.path}/test/desktop/bridge/fake_acp_agent.sh',
        args: const <String>[],
        hostname: 'anna-mac',
      );

      final ready = await _waitForPhase(bridge, PhoneBridgePhase.ready);
      expect(ready.tailnetIp, '100.100.10.10');
      expect(ready.tailnetPort, 17321);
      expect(ready.bridgeUrl, 'ws://100.100.10.10:17321/codex');
      expect(ready.token, isNotEmpty);
      expect(ready.token!.length, 64);
      expect(ready.cwd, workspace.path);
      expect(bridge.running, isTrue);
      expect(phases, contains(PhoneBridgePhase.login));

      // The QR payload matches the phone-side quick-connect contract.
      final uri = Uri.parse(ready.qrPayload!);
      expect(uri.scheme, 'omnibot');
      expect(uri.host, 'codex-bridge');
      expect(
        uri.queryParameters['bridgeUrl'],
        'ws://100.100.10.10:17321/codex',
      );
      expect(uri.queryParameters['cwd'], workspace.path);
      expect(uri.queryParameters['token'], ready.token);

      // The loopback bridge answers /health with the same token.
      final client = HttpClient();
      final request = await client.getUrl(
        Uri.parse('http://127.0.0.1:${bridge.debugServerPort!}/health'),
      );
      request.headers.set(
        HttpHeaders.authorizationHeader,
        'Bearer ${ready.token}',
      );
      final response = await request.close();
      final body = await response
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .first;
      expect(jsonDecode(body)['ok'], isTrue);
      client.close(force: true);

      await bridge.stop();
      expect(bridge.running, isFalse);
      expect(bridge.status.phase, PhoneBridgePhase.idle);
      bridge.dispose();
    },
  );

  test('stop during a mid-flight start leaves nothing behind', () async {
    final gate = Completer<void>();
    final bridge = PhoneBridge(
      tailnetBinaryPath: fakeSidecarBinary,
      tailnetStateDir: '${tempDir.path}/state-gate',
      debugStartGate: () => gate.future,
    );
    final started = bridge.start(
      cwd: workspace.path,
      executable:
          '${Directory.current.path}/test/desktop/bridge/fake_acp_agent.sh',
      args: const <String>[],
    );
    // Wait until the server is bound but the sidecar has not started yet.
    final bound = await _waitFor(() => bridge.debugServerPort != null);
    final port = bridge.debugServerPort!;
    expect(bound, isTrue);

    final stopped = bridge.stop();
    gate.complete();
    await started;
    await stopped;

    expect(bridge.status.phase, PhoneBridgePhase.idle);
    expect(bridge.running, isFalse);
    expect(bridge.debugServerPort, isNull);
    expect(await _portOpen(port), isFalse, reason: 'no server may leak');
    expect(bridge.debugGeneration, greaterThan(1));
  });

  test('a superseded start cannot tear down its replacement', () async {
    final gate = Completer<void>();
    var attempts = 0;
    final bridge = PhoneBridge(
      tailnetBinaryPath: fakeSidecarBinary,
      tailnetStateDir: '${tempDir.path}/overlap',
      debugStartGate: () => ++attempts == 1 ? gate.future : Future.value(),
    );
    addTearDown(bridge.dispose);
    Future<void> start() => bridge.start(
      cwd: workspace.path,
      executable:
          '${Directory.current.path}/test/desktop/bridge/fake_acp_agent.sh',
      args: const [],
    );
    final firstStart = start();
    expect(await _waitFor(() => attempts == 1), isTrue);
    await start();
    final ready = await _waitForPhase(bridge, PhoneBridgePhase.ready);
    final port = bridge.debugServerPort!;
    gate.complete();
    await firstStart;
    expect(bridge.status.token, ready.token);
    expect(bridge.debugServerPort, port);
    expect(await _portOpen(port), isTrue);
    await bridge.stop();
  });

  test(
    'consecutive start tears down the old session and rotates the token',
    () async {
      final bridge = PhoneBridge(
        tailnetBinaryPath: fakeSidecarBinary,
        tailnetStateDir: '${tempDir.path}/state-rotate',
      );
      await bridge.start(
        cwd: workspace.path,
        executable:
            '${Directory.current.path}/test/desktop/bridge/fake_acp_agent.sh',
        args: const <String>[],
      );
      final ready1 = await _waitForPhase(bridge, PhoneBridgePhase.ready);
      final port1 = bridge.debugServerPort!;
      final token1 = ready1.token!;

      // Restart without an explicit stop.
      await bridge.start(
        cwd: workspace.path,
        executable:
            '${Directory.current.path}/test/desktop/bridge/fake_acp_agent.sh',
        args: const <String>[],
      );
      final ready2 = await _waitForPhase(bridge, PhoneBridgePhase.ready);

      expect(
        ready2.token,
        isNot(token1),
        reason: 'every session gets a fresh token',
      );
      expect(bridge.debugServerPort, isNot(port1));
      expect(
        await _portOpen(port1),
        isFalse,
        reason: 'the old server must be gone',
      );
      expect(await _portOpen(bridge.debugServerPort!), isTrue);
      expect(bridge.running, isTrue);

      await bridge.stop();
      bridge.dispose();
    },
  );

  test('stale sidecar events never overwrite the live status', () async {
    final bridge = PhoneBridge(
      tailnetBinaryPath: fakeSidecarBinary,
      tailnetStateDir: '${tempDir.path}/state-stale',
    );
    await bridge.start(
      cwd: workspace.path,
      executable:
          '${Directory.current.path}/test/desktop/bridge/fake_acp_agent.sh',
      args: const <String>[],
    );
    await _waitForPhase(bridge, PhoneBridgePhase.ready);
    final port = bridge.debugServerPort!;
    final liveGeneration = bridge.debugGeneration;

    // Events from a superseded generation must be dropped.
    bridge.debugInjectSidecarEvent(
      liveGeneration - 1,
      const TailnetSidecarEvent(
        phase: TailnetSidecarPhase.exited,
        exitCode: 9,
        message: 'stale exit',
      ),
    );
    bridge.debugInjectSidecarEvent(
      liveGeneration - 1,
      const TailnetSidecarEvent(
        phase: TailnetSidecarPhase.error,
        message: 'stale error',
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(bridge.status.phase, PhoneBridgePhase.ready);
    expect(bridge.debugServerPort, port);
    expect(bridge.running, isTrue);

    // A live-generation failure still tears the session down.
    bridge.debugInjectSidecarEvent(
      liveGeneration,
      const TailnetSidecarEvent(
        phase: TailnetSidecarPhase.error,
        message: 'live boom',
      ),
    );
    await _waitForPhase(bridge, PhoneBridgePhase.error);
    expect(bridge.running, isFalse);
    expect(bridge.debugServerPort, isNull);
    expect(await _portOpen(port), isFalse);
  });

  test('a failed sidecar start cleans its subscription and can restart', () async {
    // Fail on the first invocation, succeed afterwards.
    final counter = File('${tempDir.path}/invocations');
    final wrapper = File('${tempDir.path}/flaky-omni-tailnet.sh');
    await wrapper.writeAsString(
      '#!/bin/bash\n'
      'n=\$(cat "${counter.path}" 2>/dev/null || echo 0); n=\$((n+1)); echo "\$n" > "${counter.path}"\n'
      'if [ "\$n" = "1" ]; then exit 9; fi\n'
      'exec "$fakeSidecarBinary" "\$@"\n',
    );
    await Process.run('chmod', <String>['+x', wrapper.path]);
    final bridge = PhoneBridge(
      tailnetBinaryPath: wrapper.path,
      tailnetStateDir: '${tempDir.path}/state-flaky',
    );
    await bridge.start(
      cwd: workspace.path,
      executable:
          '${Directory.current.path}/test/desktop/bridge/fake_acp_agent.sh',
      args: const <String>[],
    );
    // First session dies with the sidecar: error + full cleanup.
    await _waitForPhase(bridge, PhoneBridgePhase.error);
    expect(bridge.running, isFalse);
    expect(bridge.debugServerPort, isNull);

    // Second start on the same instance reaches ready again.
    await bridge.start(
      cwd: workspace.path,
      executable:
          '${Directory.current.path}/test/desktop/bridge/fake_acp_agent.sh',
      args: const <String>[],
    );
    final ready = await _waitForPhase(bridge, PhoneBridgePhase.ready);
    expect(ready.token, isNotEmpty);
    expect(bridge.running, isTrue);
    expect(await _portOpen(bridge.debugServerPort!), isTrue);

    await bridge.stop();
    bridge.dispose();
  });
}

Future<bool> _portOpen(int port) async {
  try {
    final socket = await Socket.connect(
      '127.0.0.1',
      port,
      timeout: const Duration(milliseconds: 500),
    );
    socket.destroy();
    return true;
  } catch (_) {
    return false;
  }
}

Future<bool> _waitFor(bool Function() test) async {
  final deadline = DateTime.now().add(const Duration(seconds: 10));
  while (!test()) {
    if (DateTime.now().isAfter(deadline)) {
      return false;
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  return true;
}

Future<PhoneBridgeStatus> _waitForPhase(
  PhoneBridge bridge,
  PhoneBridgePhase phase,
) async {
  final deadline = DateTime.now().add(const Duration(seconds: 15));
  while (bridge.status.phase != phase) {
    if (DateTime.now().isAfter(deadline)) {
      fail(
        'timed out waiting for $phase, current: ${bridge.status.phase} '
        '(${bridge.status.error})',
      );
    }
    await Future<void>.delayed(const Duration(milliseconds: 30));
  }
  return bridge.status;
}
