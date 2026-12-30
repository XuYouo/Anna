import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ui/desktop/bridge/tailnet_sidecar.dart';

final String fakeSidecar =
    '${Directory.current.path}/test/desktop/bridge/fake_tailnet_sidecar.sh';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;

  setUp(() async {
    final temp = await Directory.systemTemp.createTemp('tailnet_sidecar_test_');
    tempDir = Directory(temp.resolveSymbolicLinksSync());
  });

  tearDown(() async {
    await tempDir.delete(recursive: true);
  });

  test('default macOS state path is passed to the helper as one absolute argument', () async {
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final support =
        '${tempDir.path}/Library/Application Support/com.xuyouo.anna.macos';
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'getApplicationSupportDirectory');
      return support;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final helper = File('${tempDir.path}/capture arguments');
    await helper.writeAsString(r"""#!/bin/sh
printf '%s\n' "$@" > "$0.args"
echo '{"state":"ready","ip":"100.100.10.10","port":17321}'
cat >/dev/null
""");
    await Process.run('chmod', ['+x', helper.path]);
    final sidecar = TailnetSidecar(binaryPath: helper.path);
    addTearDown(sidecar.stop);
    final event = sidecar.events.first;
    await sidecar.start(targetPort: 45678, hostname: 'anna-mac');
    expect(
      (await event.timeout(const Duration(seconds: 5))).phase,
      TailnetSidecarPhase.ready,
    );
    final args = await File('${helper.path}.args').readAsLines();
    final index = args.indexOf('--state-dir');
    expect(index, greaterThanOrEqualTo(0));
    expect(args[index + 1], '$support/omni-tailnet');
    expect(args[index + 2], '--hostname');
  });

  test('parses login and ready NDJSON states in order', () async {
    final sidecar = TailnetSidecar(
      binaryPath: fakeSidecar,
      stateDir: tempDir.path,
    );
    final events = <TailnetSidecarEvent>[];
    final sub = sidecar.events.listen(events.add);
    await sidecar.start(targetPort: 45678, hostname: 'anna-mac');

    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while (events.length < 2) {
      if (DateTime.now().isAfter(deadline)) {
        fail('expected login and ready events, got ${events.length}');
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    await sub.cancel();

    expect(events[0].phase, TailnetSidecarPhase.login);
    expect(events[0].url, 'https://login.example.com/tailscale');
    expect(events[1].phase, TailnetSidecarPhase.ready);
    expect(events[1].ip, '100.100.10.10');
    expect(events[1].port, 17321);
    expect(sidecar.phase, TailnetSidecarPhase.ready);
    expect(sidecar.running, isTrue);

    // stdin stays open: no exit event arrives while the process runs.
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(sidecar.running, isTrue);

    await sidecar.stop();
    expect(sidecar.running, isFalse);
  });

  test('surfaces error state lines', () async {
    // The fake binary emits `error:...` events from argv.
    final failing = Directory.systemTemp
        .createTempSync('tailnet_sidecar_err_')
        .resolveSymbolicLinksSync();
    final wrapper = File('$failing/error-sidecar.sh');
    await wrapper.writeAsString(
      '#!/bin/bash\n'
      'exec "$fakeSidecar" --events=error:No\\ Tailscale\\ daemon "\$@"\n',
    );
    await Process.run('chmod', <String>['+x', wrapper.path]);
    final sidecar = TailnetSidecar(
      binaryPath: wrapper.path,
      stateDir: tempDir.path,
    );
    final events = <TailnetSidecarEvent>[];
    final sub = sidecar.events.listen(events.add);
    await sidecar.start(targetPort: 45678, hostname: 'anna-mac');

    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while (events.isEmpty) {
      if (DateTime.now().isAfter(deadline)) {
        fail('expected an error event');
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    await sub.cancel();

    expect(events.first.phase, TailnetSidecarPhase.error);
    expect(events.first.message, 'No Tailscale daemon');
    await sidecar.stop();
    await Directory(failing).delete(recursive: true);
  });

  test('reports an exited phase when the sidecar dies', () async {
    // A wrapper that exits immediately instead of holding stdin open.
    final wrapper = File('${tempDir.path}/dying-omni-tailnet.sh');
    await wrapper.writeAsString('#!/bin/bash\nexit 9\n');
    await Process.run('chmod', <String>['+x', wrapper.path]);
    final sidecar = TailnetSidecar(
      binaryPath: wrapper.path,
      stateDir: tempDir.path,
    );
    final events = <TailnetSidecarEvent>[];
    final sub = sidecar.events.listen(events.add);
    await sidecar.start(targetPort: 45678, hostname: 'anna-mac');

    final deadline = DateTime.now().add(const Duration(seconds: 10));
    TailnetSidecarEvent? exited;
    while (exited == null) {
      if (DateTime.now().isAfter(deadline)) {
        fail('expected an exited event, got: ${events.map((e) => e.phase)}');
      }
      for (final event in events) {
        if (event.phase == TailnetSidecarPhase.exited) exited = event;
      }
      if (exited == null) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    }
    await sub.cancel();
    expect(exited.exitCode, 9);
    expect(sidecar.running, isFalse);
  });

  test('resolveBinaryPath falls back to null without a helper', () {
    final sidecar = TailnetSidecar(stateDir: tempDir.path);
    // In a test VM there is no .app bundle next to the test executable, and
    // OMNI_TAILNET_BIN is not set, so resolution must come up empty.
    expect(sidecar.resolveBinaryPath(), isNull);
  });

  test('stop during a slow spawn reaps the late process silently', () async {
    final sidecar = TailnetSidecar(
      binaryPath: fakeSidecar,
      stateDir: tempDir.path,
      debugSpawnDelay: const Duration(milliseconds: 300),
    );
    final events = <TailnetSidecarEvent>[];
    final sub = sidecar.events.listen(events.add);
    final started = sidecar.start(targetPort: 45678, hostname: 'anna-mac');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(sidecar.running, isFalse, reason: 'spawn has not landed yet');

    await sidecar.stop();
    await started;
    // Give the late spawn time to land after the stop.
    await Future<void>.delayed(const Duration(milliseconds: 400));

    expect(sidecar.running, isFalse, reason: 'the late process must be reaped');
    expect(sidecar.phase, TailnetSidecarPhase.idle);
    expect(
      events,
      isEmpty,
      reason: 'no session events may come from a stale spawn',
    );
    await sub.cancel();
  });

  test('stop is idempotent and safe while idle', () async {
    final sidecar = TailnetSidecar(
      binaryPath: fakeSidecar,
      stateDir: tempDir.path,
    );
    await sidecar.stop();
    await sidecar.stop();
    expect(sidecar.running, isFalse);
    expect(sidecar.phase, TailnetSidecarPhase.idle);
  });

  test('restart after stop emits a fresh login and ready sequence', () async {
    final sidecar = TailnetSidecar(
      binaryPath: fakeSidecar,
      stateDir: tempDir.path,
    );
    final events = <TailnetSidecarEvent>[];
    final sub = sidecar.events.listen(events.add);

    await sidecar.start(targetPort: 45678, hostname: 'anna-mac');
    await _waitForEvents(events, 2);
    await sidecar.stop();

    await sidecar.start(targetPort: 45679, hostname: 'anna-mac');
    await _waitForEvents(events, 4);
    await sub.cancel();

    final phases = events.map((e) => e.phase).toList();
    expect(phases, <TailnetSidecarPhase>[
      TailnetSidecarPhase.login,
      TailnetSidecarPhase.ready,
      TailnetSidecarPhase.login,
      TailnetSidecarPhase.ready,
    ], reason: 'a killed session may not leak events into the restart');
    expect(sidecar.running, isTrue);
    await sidecar.stop();
  });
}

Future<void> _waitForEvents(List<TailnetSidecarEvent> events, int count) async {
  final deadline = DateTime.now().add(const Duration(seconds: 10));
  while (events.length < count) {
    if (DateTime.now().isAfter(deadline)) {
      fail('expected $count events, got ${events.length}');
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}
