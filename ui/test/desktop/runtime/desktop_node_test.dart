import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ui/desktop/runtime/desktop_runtime.dart';

Future<File> _shim(Directory folder, String version) async {
  await folder.create(recursive: true);
  final node = File('${folder.path}/node');
  await node.writeAsString("#!/bin/sh\nprintf '%s\\n' '$version'\n");
  expect((await Process.run('/bin/chmod', ['755', node.path])).exitCode, 0);
  return node;
}

void main() {
  late Directory root;
  late Directory cache;
  late Directory bin;
  late File archive;
  late DesktopNodeArtifact release;
  late HttpServer server;
  late Uri url;
  var hits = 0;
  late Future<void> Function(HttpRequest request) serve;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('node 安装 ');
    cache = Directory('${root.path}/应用 目录');
    bin = Directory('${root.path}/本地/bin');
    final name = DesktopNodeArtifact.arm64.name;
    final executable = await _shim(
      Directory('${root.path}/$name/bin'),
      'v${DesktopNodeArtifact.version}',
    );
    await File('${root.path}/$name/LICENSE').writeAsString('license');
    archive = File('${root.path}/release.tar.gz');
    final tar = await Process.run('/usr/bin/tar', [
      '-czf',
      archive.path,
      '-C',
      root.path,
      name,
    ]);
    expect(tar.exitCode, 0);
    release = DesktopNodeArtifact(
      arch: 'arm64',
      bytes: await archive.length(),
      archiveHash: sha256.convert(await archive.readAsBytes()).toString(),
      executableHash: sha256.convert(await executable.readAsBytes()).toString(),
    );
    hits = 0;
    serve = (request) async {
      request.response.contentLength = await archive.length();
      await request.response.addStream(archive.openRead());
    };
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      hits++;
      try {
        await serve(request);
        await request.response.close();
      } on IOException {
        /* cancelled */
      }
    });
    url = Uri.parse('http://127.0.0.1:${server.port}/node.tar.gz');
  });
  tearDown(() async {
    await server.close(force: true);
    await root.delete(recursive: true);
  });

  DesktopNodeRuntime manager({
    List<String>? paths,
    DesktopNodeArtifact? artifact,
  }) => DesktopNodeRuntime.forTesting(
    directories: paths ?? [bin.path],
    root: cache,
    artifact: artifact ?? release,
    downloadUrl: url,
  );

  test('production artifacts have fixed macOS targets and version bounds', () {
    expect(
      DesktopNodeArtifact.arm64.url.toString(),
      'https://nodejs.org/dist/v22.24.0/node-v22.24.0-darwin-arm64.tar.gz',
    );
    expect(DesktopNodeArtifact.x64.url.path, endsWith('-darwin-x64.tar.gz'));
    expect(
      DesktopNodeArtifact.x64.archiveHash,
      isNot(DesktopNodeArtifact.arm64.archiveHash),
    );
    for (final v in ['v22.19.0', '24.0.0', 'v25.3.0']) {
      expect(DesktopNodeRuntime.compatible(v), isTrue);
    }
    for (final v in [
      'v20.99.0',
      'v22.18.1',
      'v24.0.0-beta.4',
      'yarn version 26.0.0',
      '',
    ]) {
      expect(DesktopNodeRuntime.compatible(v), isFalse);
    }
    expect(desktopAgentNeedsNode('/usr/bin/opencode'), isFalse);
    expect(desktopAgentNeedsNode('/other/node_modules/codex-acp'), isFalse);
  });
  test(
    'earlier old shims and relative paths cannot shadow compatible system Node',
    () async {
      final old = Directory('${root.path}/v20');
      await _shim(old, 'v20.0.1');
      final node = await _shim(bin, 'v24.5.0');
      final m = manager(paths: ['.', old.path, bin.path]);
      final chosen = await m.ensureReady();
      expect(chosen.managed, isFalse);
      expect(chosen.path, node.path);
      expect(hits, 0);
      expect(await cache.exists(), isFalse);
    },
  );
  test('discovery is offline, first concurrent use installs once and works offline after restart', () async {
    final m = manager();
    expect(await m.inspect(), isNull);
    expect(hits, 0);
    expect(await cache.exists(), isFalse);
    final phases = <DesktopNodePhase>{};
    m.addListener(() => phases.add(m.phase));
    final nodes = await Future.wait(List.generate(7, (_) => m.ensureReady()));
    expect(hits, 1);
    expect(nodes.toSet(), hasLength(1));
    expect(nodes.first.managed, isTrue);
    expect(
      phases,
      containsAll([
        DesktopNodePhase.downloading,
        DesktopNodePhase.verifying,
        DesktopNodePhase.installing,
        DesktopNodePhase.ready,
      ]),
    );
    expect(
      await File('${cache.path}/${release.name}/LICENSE').readAsString(),
      'license',
    );
    expect((await cache.list().toList()).length, 1);
    expect(await manager().ensureReady(), nodes.first);
    final system = await _shim(bin, 'v22.22.0');
    expect((await m.ensureReady()).path, system.path);
    expect(hits, 1);
  });
  test(
    'older Node triggers install, changed cache is never executed',
    () async {
      await _shim(bin, 'v20.5.0');
      final managed = await manager().ensureReady();
      final sentinel = '${root.path}/failed';
      await File(managed.path)
          .writeAsString('#!/bin/sh\ntouch "$sentinel"\necho v22.24.0\n');
      final replacement = await manager().ensureReady();
      expect(replacement, managed);
      expect(hits, 2);
      expect(await File(sentinel).exists(), isFalse);
    },
  );
  test('invalid archives and redirects never publish a runtime or follow a redirect', () async {
    final m = manager();
    final original = serve;
    serve = (r) async {
      r.response.statusCode = 302;
      r.response.headers.set('location', '/elsewhere');
    };
    await expectLater(m.ensureReady(), throwsStateError);
    expect(hits, 1);
    serve = (r) async => r.response.add(List.filled(release.bytes, 33));
    await expectLater(
      m.ensureReady(),
      throwsA(
        isA<StateError>().having((e) => e.message, 'message', contains('校验')),
      ),
    );
    expect(await cache.list().toList(), isEmpty);
    serve = original;
    final bad = manager(
      artifact: DesktopNodeArtifact(
        arch: 'arm64',
        bytes: release.bytes,
        archiveHash: release.archiveHash,
        executableHash: 'invalid',
      ),
    );
    await expectLater(bad.ensureReady(), throwsStateError);
    expect(await cache.list().toList(), isEmpty);
    expect((await m.ensureReady()).managed, isTrue);
  });
  test(
    'cancel interrupts the transfer, removes staging and permits manual retry',
    () async {
      final started = Completer<void>();
      final finish = Completer<void>();
      final original = serve;
      serve = (r) async {
        r.response.add([1, 2]);
        await r.response.flush();
        started.complete();
        await finish.future;
      };
      final m = manager();
      final task = expectLater(
        m.ensureReady(),
        throwsA(
          isA<StateError>().having((e) => e.message, 'message', contains('取消')),
        ),
      );
      await started.future;
      m.cancelDownload();
      finish.complete();
      await task;
      expect(m.phase, DesktopNodePhase.failed);
      expect(await cache.list().toList(), isEmpty);
      serve = original;
      expect((await m.ensureReady()).managed, isTrue);
    },
  );
  test(
    'official per-architecture fallback bootstraps the packaged ACP agent without system Node',
    () async {
      final launcher = Platform.environment['OMNI_DESKTOP_PI_BIN']!;
      final m = DesktopNodeRuntime.forTesting(
        directories: const [],
        root: cache,
      );
      final downloaded = await m.ensureReady();
      expect(downloaded.managed, isTrue);
      final result = await Process.run(
        launcher,
        ['--health'],
        environment: {
          'OMNI_AGENT_NODE': downloaded.path,
          'PATH': '/usr/bin:/bin',
          'HOME': root.path,
        },
        includeParentEnvironment: false,
      );
      expect(result.exitCode, 0, reason: result.stderr.toString());
      expect(result.stdout, contains('omnibot-pi-acp'));
      expect(
        await DesktopNodeRuntime.forTesting(
          directories: const [],
          root: cache,
        ).inspect(),
        downloaded,
      );
    },
    skip:
        Platform.isMacOS &&
            Platform.environment['OMNI_NODE_DOWNLOAD_E2E'] == '1' &&
            Platform.environment.containsKey('OMNI_DESKTOP_PI_BIN')
        ? false
        : 'Set OMNI_NODE_DOWNLOAD_E2E=1 and OMNI_DESKTOP_PI_BIN to test nodejs.org',
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
