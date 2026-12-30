import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ui/desktop/desktop_models.dart';
import 'package:ui/desktop/providers/agent_registry.dart';
import 'package:ui/desktop/runtime/desktop_runtime.dart';

RegistryAgent agent(Map<String, dynamic> d) => RegistryAgent.parse({
  'version': '1.0.0',
  'agents': [
    {'id': 'example', 'name': 'Example', 'version': '1.2.3', 'distribution': d},
  ],
}, platform: 'darwin-aarch64').single;

RegistryAgent binary({
  String? sha,
  String cmd = './bin/test-runner',
  String url = 'https://acp.example/test.tar.gz',
}) => agent({
  'binary': {
    'darwin-aarch64': {'cmd': cmd, 'archive': url, 'sha256': sha ?? '1' * 64},
  },
});

void main() {
  late Directory dir;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('acp 检查 ');
  });
  tearDown(() async {
    await dir.delete(recursive: true);
  });

  test('versioned packages and public switches survive round trips, commands are literal arguments', () async {
    final entry = agent({
      'uvx': {
        'package': 'app-agent@1.2.0',
        'args': ['--mode', 'a; echo 2'],
        'env': {'FAST_AGENT_MODEL': 'example'},
      },
    });
    final registry = DesktopAgentRegistry(
      directory: dir.path,
      findCommand: (s) => '/tmp/path with spaces/$s',
    );
    final preset = await registry.install(entry);
    final restored = AgentCliPreset.fromJson(preset.toJson());
    expect(restored.args, [
      '--from',
      'app-agent==1.2.0',
      'app-agent',
      '--mode',
      'a; echo 2',
    ]);
    expect(restored.executable, '/tmp/path with spaces/uvx');
    expect(restored.registryFlags, {'FAST_AGENT_MODEL': 'example'});
    expect(restored.copyWith(executable: 'other').registryFlags, isEmpty);
    registry.close();
    await expectLater(registry.install(entry), throwsStateError);
  });

  test('unversioned packages, path traversal and arbitrary environment are not executable', () {
    expect(
      () => RegistryAgent.parse({}, platform: 'darwin-aarch64'),
      throwsFormatException,
    );
    for (final candidate in [
      '../evil',
      'a/../../test',
      './bin/..',
      '/usr/bin/test',
      '-C',
      './#',
      'a|b',
    ]) {
      expect(binary(cmd: candidate).kind, AgentDistribution.unsupported);
    }
    for (final v in [
      '@org/pkg',
      'test@latest',
      'file:path',
      'a@1.2.3 https://attack',
      '--version@1.2.3',
    ]) {
      expect(
        agent({
          'npx': {'package': v},
        }).kind,
        AgentDistribution.unsupported,
      );
    }
    expect(
      agent({
        'npx': {
          'package': '@org/pkg@1.2.3',
          'env': {'NODE_OPTIONS': '--invalid'},
        },
      }).kind,
      AgentDistribution.unsupported,
    );
    expect(binary(sha: '1').kind, AgentDistribution.unsupported);
    expect(
      binary(url: 'http://test.example/').kind,
      AgentDistribution.unsupported,
    );
    expect(
      binary(url: 'https://bob@host.test/').kind,
      AgentDistribution.unsupported,
    );
    expect(
      agent({
        'npx': {
          'package': '@org/pkg@1.2.3',
          'args': ['--acp'],
        },
      }).install,
      '@org/pkg@1.2.3',
    );
  });

  test('reads only the declared file in verified zip/tar and rejects an incorrect SHA or missing entry', () async {
    final payload = await Directory('${dir.path}/payload/bin')
        .create(recursive: true);
    await File('${payload.path}/test-runner')
        .writeAsString('inert test payload');
    await File('${payload.path}/extra').writeAsString('should not appear');
    for (final ext in ['tar.gz', 'zip']) {
      final archive = File('${dir.path}/test.$ext');
      final tar = await Process.run('/usr/bin/tar', [
        '-acf',
        archive.path,
        '-C',
        payload.parent.path,
        'bin',
      ]);
      expect(tar.exitCode, 0, reason: tar.stderr.toString());
      final hash = sha256.convert(await archive.readAsBytes()).toString();
      final out = File('${dir.path}/result-$ext');
      final url = 'https://test.example/test.$ext';
      await expectLater(
        DesktopAgentRegistry.extract(binary(url: url), archive, out),
        throwsStateError,
      );
      expect(await out.exists(), isFalse);
      await expectLater(
        DesktopAgentRegistry.extract(
          binary(sha: hash, url: url, cmd: 'other'),
          archive,
          out,
        ),
        throwsStateError,
      );
      await DesktopAgentRegistry.extract(
        binary(sha: hash, url: url),
        archive,
        out,
      );
      expect(await out.readAsString(), 'inert test payload');
      expect(await File('${dir.path}/bin/extra').exists(), isFalse);
    }
  }, skip: !Platform.isMacOS);

  final fixture = Platform.environment['OMNI_ACP_REGISTRY_FIXTURE'];
  test('official registry resolves platform specific binaries and package adapters', () async {
    final raw = jsonDecode(await File(fixture!).readAsString());
    for (final target in ['darwin-x86_64', 'darwin-aarch64']) {
      final agents = RegistryAgent.parse(raw, platform: target);
      expect(agents.length, greaterThanOrEqualTo(40));
      final byId = {for (final item in agents) item.id: item};
      expect(byId['codex-acp']?.kind, AgentDistribution.npm);
      expect(byId['opencode']?.kind, AgentDistribution.binary);
      expect(byId['fast-agent']?.kind, AgentDistribution.uvx);
    }
  }, skip: fixture == null);

  test(
    'downloaded npm installs a pinned official adapter without system npm and without invoking agent code',
    () async {
      final registry = DesktopAgentRegistry(
        directory: dir.path,
        findCommand: (_) => null,
      );
      addTearDown(registry.close);
      final entries = await registry.list();
      expect(entries.any((e) => e.id == 'codex-acp'), isTrue);
      final entry = agent({
        'npx': {'package': '@agentclientprotocol/codex-acp@2.18.0'},
      });
      final preset = await registry.install(entry);
      expect(preset.executable, startsWith(dir.path));
      expect(
        preset.executable,
        endsWith('/@agentclientprotocol/codex-acp/dist/index.js'),
      );
      expect(await File(preset.executable).exists(), isTrue);
      expect(Directory(dir.path).listSync().whereType<Directory>().length, 1);
      final reuse = await dir.createTemp();
      final npm = await registry.prepareNpm(reuse);
      final node = await DesktopNodeRuntime.shared.ensureReady();
      final result = await Process.run(node.path, [
        npm,
        '--version',
      ], workingDirectory: reuse.path);
      expect(result.exitCode, 0, reason: result.stderr.toString());
      expect(result.stdout.toString().trim(), '11.21.3');
    },
    skip: Platform.environment['OMNI_REGISTRY_E2E'] != '1',
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
