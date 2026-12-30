import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:ui/desktop/desktop_models.dart';
import 'package:ui/desktop/runtime/desktop_runtime.dart';

enum AgentDistribution { binary, npm, uvx, unsupported }

/// Registry metadata is untrusted. Only exact package versions or a
/// checksum-pinned macOS binary are eligible for installation.
class RegistryAgent {
  const RegistryAgent._(
    this.id,
    this.name,
    this.version,
    this.description,
    this.source,
    this.license,
    this.kind,
    this.install,
    this.args,
    this.flags,
    this.digest,
    this.command,
  );

  final String id, name, version, description, source, license;
  final AgentDistribution kind;
  final String install;
  final List<String> args;
  final Map<String, String> flags;
  final String digest, command;
  String get presetId => 'registry-$id';
  String get label => switch (kind) {
    AgentDistribution.binary => 'macOS · SHA-256',
    AgentDistribution.npm => 'npm',
    AgentDistribution.uvx => 'uvx',
    AgentDistribution.unsupported => '需手动安装',
  };

  static const _flags = {
    'AUGMENT_DISABLE_AUTO_UPDATE',
    'DROID_DISABLE_AUTO_UPDATE',
    'FACTORY_DROID_AUTO_UPDATE_ENABLED',
    'MUSE_EXPERIMENTAL_ACP',
    'VT_ACP_ENABLED',
    'VT_ACP_ZED_ENABLED',
    'FAST_AGENT_MODEL',
  };
  static final _npm = RegExp(
    r'^((?:@[a-z0-9_][a-z0-9_.-]*/)?[a-z0-9_][a-z0-9_.-]*)@(\d+\.\d+\.\d+(?:[-+][A-Za-z0-9.-]+)?)$',
  );
  static final _uv = RegExp(
    r'^([a-zA-Z0-9][a-zA-Z0-9_.-]*)(?:==|@)(\d+\.\d+\.\d+(?:[a-z0-9.]+)?)$',
  );

  static List<RegistryAgent> parse(Object? data, {required String platform}) {
    if (data is! Map ||
        data['agents'] is! List ||
        data['version']?.toString().startsWith('1.') != true) {
      throw const FormatException('不支持的 ACP 目录格式');
    }
    final entries = <String, RegistryAgent>{};
    for (final raw in (data['agents'] as List).whereType<Map>()) {
      final id = raw['id'];
      final version = raw['version'];
      final name = raw['name'];
      final d = raw['distribution'];
      if (id is! String ||
          !RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9_.-]{0,90}$').hasMatch(id) ||
          version is! String ||
          !RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9_.+-]{0,120}$').hasMatch(version) ||
          name is! String ||
          name.trim().isEmpty ||
          d is! Map) {
        continue;
      }
      final b = d['binary'] is Map ? d['binary'][platform] : null;
      final npx = d['npx'];
      final uvx = d['uvx'];
      final archive = b is Map
          ? Uri.tryParse(b['archive']?.toString() ?? '')
          : null;
      final hash = b is Map ? b['sha256']?.toString().toLowerCase() ?? '' : '';
      final cmd = b is Map
          ? b['cmd']?.toString().replaceFirst(RegExp(r'^\./'), '') ?? ''
          : '';
      final npm = npx is Map
          ? _npm.firstMatch(npx['package']?.toString() ?? '')
          : null;
      final uv = uvx is Map
          ? _uv.firstMatch(uvx['package']?.toString() ?? '')
          : null;
      var kind = AgentDistribution.unsupported;
      var install = '';
      Map spec = const {};
      if (archive != null &&
          archive.scheme == 'https' &&
          archive.host.isNotEmpty &&
          archive.userInfo.isEmpty &&
          RegExp(r'^[a-f0-9]{64}$').hasMatch(hash) &&
          cmd
              .split('/')
              .every(
                (part) =>
                    RegExp(r'^[A-Za-z0-9_][A-Za-z0-9_.+-]*$').hasMatch(part),
              )) {
        spec = b as Map;
        kind = AgentDistribution.binary;
        install = archive.toString();
      } else if (npm != null) {
        spec = npx as Map;
        kind = AgentDistribution.npm;
        install = npm[0]!;
      } else if (uv != null) {
        spec = uvx as Map;
        kind = AgentDistribution.uvx;
        install = '${uv[1]}==${uv[2]}';
      }
      final args = spec['args'] ?? const [];
      final env = spec['env'] ?? const {};
      if (args is! List ||
          args.length > 100 ||
          args.any(
            (a) => a is! String || a.contains('\x00') || a.length > 8192,
          )) {
        continue;
      }
      if (env is! Map ||
          env.entries.any(
            (e) =>
                !_flags.contains(e.key) ||
                e.value is! String ||
                e.value.length > 128,
          )) {
        kind = AgentDistribution.unsupported;
      }
      entries.putIfAbsent(
        id,
        () => RegistryAgent._(
          id,
          name,
          version,
          raw['description']?.toString() ?? '',
          raw['repository']?.toString() ?? '',
          raw['license']?.toString() ?? '',
          kind,
          install,
          List<String>.unmodifiable(args),
          kind == AgentDistribution.unsupported
              ? const {}
              : Map<String, String>.unmodifiable(env),
          hash,
          cmd,
        ),
      );
    }
    return entries.values.toList()
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  }
}

Future<String> _fileHash(String path) async =>
    (await sha256.bind(File(path).openRead()).single).toString();

/// Fetches only on opening the catalogue. Installation is a separate action.
class DesktopAgentRegistry {
  DesktopAgentRegistry({
    this.directory,
    this.createHttpClient,
    this.onStatus,
    this.findCommand = resolveDesktopAgentExecutable,
  });
  final String? Function(String) findCommand;
  final void Function(String)? onStatus;
  static final index = Uri.https(
    'cdn.agentclientprotocol.com',
    '/registry/v1/latest/registry.json',
  );
  final String? directory;
  final HttpClient Function()? createHttpClient;
  HttpClient? _active;
  Process? _process;
  bool _closed = false;

  void close() {
    _closed = true;
    _active?.close(force: true);
    _process?.kill();
  }

  void _check() {
    if (_closed) throw StateError('已取消安装');
  }

  Future<void> _get(
    Uri origin,
    int limit,
    Future<void> Function(Stream<List<int>>) consume,
  ) async {
    _check();
    final http = _active = createHttpClient?.call() ?? HttpClient();
    http.connectionTimeout = const Duration(seconds: 15);
    http.findProxy = HttpClient.findProxyFromEnvironment;
    try {
      var url = origin;
      for (var count = 0; count < 6; count++) {
        if (url.scheme != 'https' ||
            url.host.isEmpty ||
            url.userInfo.isNotEmpty) {
          throw StateError('无效的下载地址');
        }
        final req = await http.getUrl(url);
        req.followRedirects = false;
        final result = await req.close().timeout(const Duration(seconds: 30));
        if (result.isRedirect) {
          final location = result.headers.value(HttpHeaders.locationHeader);
          if (location == null) throw StateError('下载重定向缺少地址');
          await result.listen(null).cancel();
          url = url.resolve(location);
          continue;
        }
        if (result.statusCode != 200) {
          throw StateError('下载失败（HTTP ${result.statusCode}）');
        }
        if (result.contentLength > limit) throw StateError('下载文件超出大小限制');
        var received = 0;
        var last = 0;
        await consume(
          result.timeout(const Duration(seconds: 45)).map((chunk) {
            _check();
            received += chunk.length;
            if (received > limit) throw StateError('下载文件超出大小限制');
            if (received - last >= 512 * 1024) {
              last = received;
              onStatus?.call('下载中 · ${(received / 1e6).toStringAsFixed(1)} MB');
            }
            return chunk;
          }),
        );
        return;
      }
      throw StateError('下载重定向次数过多');
    } finally {
      http.close(force: true);
      _active = null;
    }
  }

  Future<List<RegistryAgent>> list() async {
    final bytes = BytesBuilder(copy: false);
    await _get(index, 4 * 1024 * 1024, (stream) => stream.forEach(bytes.add));
    final target = DesktopNodeArtifact.current.arch == 'arm64'
        ? 'darwin-aarch64'
        : 'darwin-x86_64';
    return RegistryAgent.parse(
      jsonDecode(utf8.decode(bytes.takeBytes())),
      platform: target,
    );
  }

  /// Extract only the declared executable to an output stream. In particular,
  /// archive paths, links and file modes never control filesystem writes.
  @visibleForTesting
  static Future<void> extract(
    RegistryAgent entry,
    File archive,
    File target,
  ) async {
    if (entry.kind != AgentDistribution.binary ||
        await compute(_fileHash, archive.path) != entry.digest) {
      throw StateError('智能体校验失败，已取消安装');
    }
    final path = Uri.parse(entry.install).path;
    if (!RegExp(
      r'\.(zip|tar\.gz|tgz|tar\.bz2|tar\.xz)$',
      caseSensitive: false,
    ).hasMatch(path)) {
      await archive.rename(target.path);
    } else {
      final proc = await Process.start(
        '/usr/bin/tar',
        ['-xOf', archive.path, '--', entry.command],
        environment: const {'PATH': '/usr/bin:/bin'},
        includeParentEnvironment: false,
      );
      final errors = proc.stderr.drain<void>();
      final output = target.openWrite();
      var length = 0;
      try {
        await output.addStream(
          proc.stdout.timeout(const Duration(seconds: 45)).map((chunk) {
            length += chunk.length;
            if (length > 768 * 1024 * 1024) throw StateError('智能体程序过大');
            return chunk;
          }),
        );
        await errors;
        if (await proc.exitCode != 0 || length == 0) {
          throw StateError('压缩包内找不到 ${entry.command}');
        }
      } finally {
        proc.kill();
        await output.close();
      }
    }
    if ((await Process.run('/bin/chmod', ['755', target.path])).exitCode != 0) {
      throw StateError('无法设置智能体运行权限');
    }
  }

  Future<void> _fetchFile(Uri url, File file, int limit) async {
    final sink = file.openWrite();
    try {
      await _get(url, limit, sink.addStream);
    } finally {
      await sink.close();
    }
  }

  // When the user's Node installation lacks npm, keep only a verified
  // upstream tarball between installs and unpack it in a private temp folder.
  static const _npmRelease = 'npm-11.21.3';
  static const _npmDigest =
      'ee5fc68e724c4bdba38db9d96d9c661d4e736e4be7001ae44d2fbbaa52159514';
  @visibleForTesting
  Future<String> prepareNpm(Directory stage) async {
    final cache = File('${stage.parent.path}/$_npmRelease.tgz');
    onStatus?.call('正在准备 npm…');
    if (await FileSystemEntity.type(cache.path, followLinks: false) !=
            FileSystemEntityType.file ||
        await compute(_fileHash, cache.path) != _npmDigest) {
      final file = File('${stage.path}/npm.tgz');
      await _fetchFile(
        Uri.https('registry.npmjs.org', '/npm/-/$_npmRelease.tgz'),
        file,
        3023371,
      );
      if (await compute(_fileHash, file.path) != _npmDigest) {
        throw StateError('npm 校验失败');
      }
      await file.rename(cache.path);
    }
    _check();
    final unpack = await Process.run(
      '/usr/bin/tar',
      ['-xzf', cache.path, '-C', stage.path],
      includeParentEnvironment: false,
      environment: const {'PATH': '/usr/bin:/bin'},
    );
    if (unpack.exitCode != 0) throw StateError('无法解压 npm');
    return '${stage.path}/package/bin/npm-cli.js';
  }

  Future<String> _installNpm(RegistryAgent entry, Directory stage) async {
    final node = await DesktopNodeRuntime.shared.ensureReady();
    _check();
    final npm = findCommand('npm');
    final command = npm == null ? [node.path, await prepareNpm(stage)] : [npm];
    onStatus?.call('正在安装 ${entry.install}…');
    _check();
    final proc = _process = await Process.start(
      command.first,
      [
        ...command.skip(1),
        'install',
        '--prefix',
        stage.path,
        '--ignore-scripts',
        '--no-audit',
        '--no-fund',
        '--registry=https://registry.npmjs.org/',
        '--userconfig=/dev/null',
        '--update-notifier=false',
        '--no-save',
        '--omit=dev',
        '--',
        entry.install,
      ],
      workingDirectory: stage.path,
      environment: {
        'PATH': [
          File(node.path).parent.path,
          ...desktopAgentSearchDirectories(),
        ].join(':'),
        'NODE_OPTIONS': '',
        'npm_config_global': 'false',
        'npm_config_ignore_scripts': 'true',
      },
    );
    try {
      await Future.wait([
        proc.stdout.drain<void>(),
        proc.stderr.drain<void>(),
        proc.exitCode.then((code) {
          if (code != 0) throw StateError('npm 安装失败，请检查包名或网络连接');
        }),
      ]).timeout(const Duration(minutes: 4));
    } finally {
      proc.kill();
      _process = null;
    }
    if (npm == null) {
      await Directory('${stage.path}/package').delete(recursive: true);
    }
    final match = RegistryAgent._npm.firstMatch(entry.install)!;
    final name = match[1]!;
    final pkg = Directory('${stage.path}/node_modules/$name');
    final descriptor = jsonDecode(
      await File('${pkg.path}/package.json').readAsString(),
    );
    if (descriptor['name'] != name || descriptor['version'] != match[2]) {
      throw StateError('npm 包版本不匹配');
    }
    final bin = descriptor['bin'];
    String? script;
    if (bin is String) {
      script = bin;
    } else if (bin is Map) {
      final candidate =
          bin[name.split('/').last] ??
          (bin.length == 1 ? bin.values.first : null);
      if (candidate is String) script = candidate;
    }
    if (script == null ||
        script.startsWith('/') ||
        script.split('/').contains('..')) {
      throw StateError('找不到明确的 npm 启动命令，请在「模型提供商」中选择「添加本地命令」');
    }
    final executable = await File('${pkg.path}/$script').resolveSymbolicLinks();
    final resolved = await stage.resolveSymbolicLinks();
    if (!executable.startsWith('$resolved/node_modules/$name/')) {
      throw StateError('npm 启动路径无效');
    }
    return executable.substring(resolved.length + 1);
  }

  Future<AgentCliPreset> install(RegistryAgent entry) async {
    _check();
    AgentCliPreset preset(String executable, List<String> args) =>
        AgentCliPreset(
          id: entry.presetId,
          name: entry.name,
          executable: executable,
          args: args,
          registryFlags: entry.flags,
          description: 'ACP · ${entry.version} · ${entry.label}',
        );
    if (entry.kind == AgentDistribution.uvx) {
      final uvx = findCommand('uvx');
      if (uvx == null) throw StateError('请先安装 uv，再添加此智能体');
      return preset(uvx, [
        '--from',
        entry.install,
        entry.install.split('==').first,
        ...entry.args,
      ]);
    }
    if (entry.kind == AgentDistribution.unsupported) {
      throw StateError('此版本未提供可校验的软件包');
    }
    final base = Directory(directory ?? desktopAgentRegistryDirectory);
    await base.create(recursive: true);
    final stage = await base.createTemp('.prepare-');
    try {
      final destination = Directory(
        '${base.path}/${entry.id}-${entry.version}-${DateTime.now().microsecondsSinceEpoch}',
      );
      String relative;
      if (entry.kind == AgentDistribution.npm) {
        relative = await _installNpm(entry, stage);
      } else {
        final archive = File('${stage.path}/.download');
        await _fetchFile(Uri.parse(entry.install), archive, 512 * 1024 * 1024);
        onStatus?.call('正在校验与解压…');
        _check();
        relative = entry.command.split('/').last;
        await extract(entry, archive, File('${stage.path}/$relative'));
        if (await archive.exists()) await archive.delete();
      }
      _check();
      final stat = await File('${stage.path}/$relative').stat();
      if (stat.type != FileSystemEntityType.file ||
          stat.size < 1 ||
          stat.mode & 73 == 0) {
        throw StateError('安装包中没有可执行文件');
      }
      await File('${stage.path}/.registry.json').writeAsString(
        jsonEncode({
          'id': entry.id,
          'version': entry.version,
          'path': relative,
          'source': entry.install,
          'sha256': entry.digest,
        }),
      );
      await stage.rename(destination.path);
      return preset('${destination.path}/$relative', entry.args);
    } finally {
      if (await stage.exists()) await stage.delete(recursive: true);
    }
  }
}
