part of 'desktop_runtime.dart';

/// The app ships the locked adapter packages. Only an actual launch of one
/// of those adapters needs Node. Discovery never installs anything.
class DesktopNodeArtifact {
  const DesktopNodeArtifact({
    required this.arch,
    required this.bytes,
    required this.archiveHash,
    required this.executableHash,
  });

  static const version = '22.24.0';
  static const arm64 = DesktopNodeArtifact(
    arch: 'arm64',
    bytes: 50034294,
    archiveHash:
        '3c50870c74752340f1413be9b5005f1b1d71dbbe8e1a890a9425568614a75b5b',
    executableHash:
        '4f84c06153e97c218e58201e9730761b0b7490aabc7eb176b3c358eca045ea92',
  );
  static const x64 = DesktopNodeArtifact(
    arch: 'x64',
    bytes: 51311203,
    archiveHash:
        'c31d8e8e0312aa534472f9bbc08745cc00df11ec32038a29a52c34a486478741',
    executableHash:
        '87ba859040228b40d4c9ed4d909a7eab498480c1eb731b4f2eb8f1576221469e',
  );

  static DesktopNodeArtifact get current => switch (Abi.current()) {
    Abi.macosX64 => x64,
    _ when Platform.isMacOS => arm64,
    _ => throw UnsupportedError('此平台没有适用的 Node.js 下载包'),
  };

  final String arch;
  final int bytes;
  final String archiveHash;
  final String executableHash;
  String get name => 'node-v$version-darwin-$arch';
  Uri get url => Uri.https('nodejs.org', '/dist/v$version/$name.tar.gz');
}

typedef DesktopNodeInfo = ({String path, String version, bool managed});

enum DesktopNodePhase {
  idle,
  detecting,
  downloading,
  verifying,
  installing,
  ready,
  failed,
}

Future<String> _nodeDigest(String path) async =>
    (await sha256.bind(File(path).openRead()).single).toString();

class DesktopNodeRuntime extends ChangeNotifier {
  DesktopNodeRuntime._();

  @visibleForTesting
  DesktopNodeRuntime.forTesting({
    required List<String> this._directories,
    required Directory this._root,
    this._artifact,
    this._downloadUrl,
  });

  static final shared = DesktopNodeRuntime._();
  static const minimumVersion = '22.19.0';

  List<String>? _directories;
  Directory? _root;
  DesktopNodeArtifact? _artifact;
  Uri? _downloadUrl;
  DesktopNodeArtifact get artifact => _artifact ?? DesktopNodeArtifact.current;
  Directory get _base {
    if (_root != null) return _root!;
    final home = Platform.environment['HOME'];
    if (home == null || !home.startsWith('/')) {
      throw StateError('找不到用户目录，请在本机安装 Node.js $minimumVersion 或更新版');
    }
    return Directory(
      '$home/Library/Application Support/com.omnimind.omnibot.macos/Runtimes',
    );
  }

  String get _nodePath => '${_base.path}/${artifact.name}/bin/node';

  DesktopNodePhase _phase = DesktopNodePhase.idle;
  DesktopNodePhase get phase => _phase;
  DesktopNodeInfo? _selected;
  DesktopNodeInfo? get selected => _selected;
  String? _error;
  String? get error => _error;
  int _received = 0;
  int get received => _received;
  bool get preparing =>
      _phase == DesktopNodePhase.downloading ||
      _phase == DesktopNodePhase.verifying ||
      _phase == DesktopNodePhase.installing;
  double? get progress => _phase == DesktopNodePhase.downloading
      ? (_received / artifact.bytes).clamp(0, 1)
      : null;
  String get status => switch (_phase) {
    DesktopNodePhase.detecting => '正在检查本机 Node.js…',
    DesktopNodePhase.downloading =>
      '正在下载 Node.js · ${(_received / 1e6).toStringAsFixed(1)} / ${(artifact.bytes / 1e6).toStringAsFixed(1)} MB',
    DesktopNodePhase.verifying => '正在校验 Node.js 安装包…',
    DesktopNodePhase.installing => '正在为当前用户准备 Node.js…',
    DesktopNodePhase.ready =>
      '${_selected!.managed ? '应用专用' : '系统'} Node.js · ${_selected!.version}',
    DesktopNodePhase.failed => _error ?? 'Node.js 准备失败',
    DesktopNodePhase.idle => '优先使用本机 Node.js ≥ $minimumVersion，缺少时按需下载',
  };
  void _publish(DesktopNodePhase value) {
    _phase = value;
    notifyListeners();
  }

  Future<DesktopNodeInfo?>? _detecting;
  Future<DesktopNodeInfo>? _preparing;
  HttpClient? _client;
  bool _cancelled = false;
  FileStat? _verified;

  static bool compatible(String version) {
    final match = RegExp(r'^v?(\d+)\.(\d+)\.(\d+)$').firstMatch(version.trim());
    if (match == null) return false;
    final major = int.tryParse(match[1]!) ?? 0;
    final minor = int.tryParse(match[2]!) ?? 0;
    return major > 22 || major == 22 && minor >= 19;
  }

  /// A bad shim must not hold up the rest of the search indefinitely.
  Future<String?> _version(String path) async {
    Process? probe;
    try {
      final stat = await File(path).stat();
      if (stat.type != FileSystemEntityType.file || stat.mode & 73 == 0) {
        return null;
      }
      probe = await Process.start(
        path,
        const ['--version'],
        workingDirectory: Platform.environment['HOME'] ?? '/',
        environment: const {'NODE_OPTIONS': '', 'NODE_PATH': ''},
      );
      final bytes = BytesBuilder(copy: false);
      final out = probe.stdout.forEach((chunk) {
        if (bytes.length < 128) bytes.add(chunk);
      });
      final err = probe.stderr.drain<void>();
      final code = await probe.exitCode.timeout(const Duration(seconds: 3));
      await Future.wait([out, err]).timeout(const Duration(seconds: 1));
      if (code != 0 || bytes.length > 128) return null;
      final version = utf8
          .decode(bytes.takeBytes(), allowMalformed: true)
          .trim();
      if (compatible(version)) return version;
    } on TimeoutException {
      probe?.kill(ProcessSignal.sigkill);
    } on IOException {
      return null;
    }
    return null;
  }

  /// A fresh system lookup wins even when the app already has its own copy.
  Future<DesktopNodeInfo?> inspect() => _preparing ?? _inspect();
  Future<DesktopNodeInfo?> _inspect() =>
      _detecting ??= Future.microtask(_find).whenComplete(() {
        _detecting = null;
      });

  Future<DesktopNodeInfo?> _find() async {
    _error = null;
    _publish(DesktopNodePhase.detecting);
    _selected = null;
    try {
      final directories = _directories ?? desktopAgentSearchDirectories();
      for (final dir in directories.toSet()) {
        if (!dir.startsWith('/')) continue;
        final path = '$dir/node';
        final version = await _version(path);
        if (version != null) {
          _selected = (path: path, version: version, managed: false);
          return _selected;
        }
      }
      final path = _nodePath;
      if (await FileSystemEntity.type(path, followLinks: false) !=
          FileSystemEntityType.file) {
        return null;
      }
      final stat = await File(path).stat();
      if (_verified?.changed != stat.changed ||
          _verified?.size != stat.size ||
          _verified?.modified != stat.modified) {
        if (await compute(_nodeDigest, path) != artifact.executableHash) {
          return null;
        }
        _verified = stat;
      }
      final version = await _version(path);
      if (version == 'v${DesktopNodeArtifact.version}') {
        _selected = (path: path, version: version!, managed: true);
      }
      return _selected;
    } finally {
      _publish(
        _selected == null ? DesktopNodePhase.idle : DesktopNodePhase.ready,
      );
    }
  }

  /// Simultaneous chats, connection checks and the bridge share one transfer.
  Future<DesktopNodeInfo> ensureReady() =>
      _preparing ??= Future.microtask(_prepare).whenComplete(() {
        _preparing = null;
      });

  void cancelDownload() {
    if (!preparing) return;
    _cancelled = true;
    _client?.close(force: true);
  }

  void _checkCancelled() {
    if (_cancelled) throw StateError('已取消 Node.js 下载');
  }

  Future<DesktopNodeInfo> _prepare() async {
    Directory? staging;
    _cancelled = false;
    _received = 0;
    try {
      final installed = await _inspect();
      if (installed != null) return installed;
      final root = _base;
      await root.create(recursive: true);
      staging = await root.createTemp('.node-');
      final archive = File('${staging.path}/node.tar.gz');
      await _download(archive);
      _checkCancelled();
      _publish(DesktopNodePhase.verifying);
      if (await compute(_nodeDigest, archive.path) != artifact.archiveHash) {
        throw StateError('Node.js 安装包校验失败');
      }
      _checkCancelled();
      _publish(DesktopNodePhase.installing);
      final folder = artifact.name;
      final extraction = await Process.run(
        '/usr/bin/tar',
        [
          '-xzf',
          archive.path,
          '-C',
          staging.path,
          '$folder/bin/node',
          '$folder/LICENSE',
        ],
        includeParentEnvironment: false,
        environment: const {'PATH': '/usr/bin:/bin'},
      );
      if (extraction.exitCode != 0) throw StateError('Node.js 解压失败');
      final unpacked = Directory('${staging.path}/$folder');
      final binary = File('${unpacked.path}/bin/node');
      if (await compute(_nodeDigest, binary.path) != artifact.executableHash) {
        throw StateError('Node.js 可执行文件校验失败');
      }
      _checkCancelled();
      if (await _version(binary.path) != 'v${DesktopNodeArtifact.version}') {
        throw StateError('无法在这台 Mac 上运行下载的 Node.js');
      }
      _checkCancelled();
      final target = File(_nodePath);
      await target.parent.create(recursive: true);
      await File('${unpacked.path}/LICENSE')
          .rename('${target.parent.parent.path}/LICENSE');
      await binary.rename(target.path);
      _verified = await target.stat();
      final result = (
        path: target.path,
        version: 'v${DesktopNodeArtifact.version}',
        managed: true,
      );
      _selected = result;
      _publish(DesktopNodePhase.ready);
      return result;
    } catch (e) {
      _error = _cancelled
          ? '已取消 Node.js 下载'
          : e is StateError
          ? e.message
          : 'Node.js 下载失败，请检查网络或安装 $minimumVersion 及以上版本';
      _publish(DesktopNodePhase.failed);
      throw StateError(_error!);
    } finally {
      _client?.close(force: true);
      _client = null;
      try {
        await staging?.delete(recursive: true);
      } on FileSystemException {
        // A failed cleanup cannot turn a valid installation into a failure.
      }
    }
  }

  Future<void> _download(File archive) async {
    final client = _client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15)
      ..autoUncompress = false
      ..findProxy = HttpClient.findProxyFromEnvironment;
    _publish(DesktopNodePhase.downloading);
    final request = await client.getUrl(_downloadUrl ?? artifact.url);
    request.followRedirects = false;
    request.headers.set('accept-encoding', 'identity');
    final response = await request.close().timeout(const Duration(seconds: 30));
    if (response.statusCode != HttpStatus.ok) {
      throw StateError('Node.js 下载失败（HTTP ${response.statusCode}）');
    }
    if (response.contentLength >= 0 &&
        response.contentLength != artifact.bytes) {
      throw StateError('Node.js 安装包大小异常');
    }
    final sink = archive.openWrite();
    var last = 0;
    try {
      await sink.addStream(
        response.timeout(const Duration(seconds: 45)).map((chunk) {
          _checkCancelled();
          _received += chunk.length;
          if (_received > artifact.bytes) throw StateError('Node.js 安装包大小异常');
          if (_received - last >= 256 * 1024 || _received == artifact.bytes) {
            last = _received;
            notifyListeners();
          }
          return chunk;
        }),
      );
    } finally {
      await sink.close();
    }
    if (_received != artifact.bytes) throw StateError('Node.js 下载不完整');
  }
}
