import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// Lifecycle states reported by the omni-tailnet sidecar over stdout NDJSON.
enum TailnetSidecarPhase { idle, starting, login, ready, error, exited }

/// One sidecar state change, mirroring the NDJSON contract:
/// - `{"state":"login","url":"https://..."}` — the tailnet needs a browser login.
/// - `{"state":"ready","ip":"100.x.y.z","port":17321}` — tailnet is serving.
/// - `{"state":"error","message":"..."}` — the sidecar failed.
class TailnetSidecarEvent {
  const TailnetSidecarEvent({
    required this.phase,
    this.url,
    this.ip,
    this.port,
    this.exitCode,
    this.message,
  });

  final TailnetSidecarPhase phase;
  final String? url;
  final String? ip;
  final int? port;
  final int? exitCode;
  final String? message;
}

/// Manages the Mac helper binary `.app/Contents/Helpers/omni-tailnet`.
///
/// The sidecar is spawned with `--mode serve --state-dir STATE_DIR --hostname
/// anna-mac --target 127.0.0.1:PORT`; its stdin is kept open for the whole
/// lifetime and each stdout line is parsed as NDJSON.
class TailnetSidecar {
  TailnetSidecar({
    String? binaryPath,
    String? stateDir,
    this.onLog,
    this.proxyEnvironment,
    @visibleForTesting this.debugSpawnDelay,
  }) : _explicitBinaryPath = binaryPath,
       _explicitStateDir = stateDir;

  final String? _explicitBinaryPath;
  final String? _explicitStateDir;
  final Future<Map<String, String>> Function()? proxyEnvironment;
  final void Function(String message)? onLog;

  /// Test-only: awaited just before spawning so start/stop races can be
  /// exercised deterministically.
  final Duration? debugSpawnDelay;

  Process? _process;
  StreamSubscription<String>? _stdoutSub;
  StreamSubscription<String>? _stderrSub;
  StreamSubscription<void>? _doneSub;

  /// Bumped by every start/stop; the live generation owns the process, the
  /// subscriptions and the event stream. A stale process is killed as soon
  /// as its spawn lands, and its late output can never reach [events].
  int _generation = 0;

  bool get running => _process != null;
  TailnetSidecarPhase phase = TailnetSidecarPhase.idle;

  final StreamController<TailnetSidecarEvent> _events =
      StreamController<TailnetSidecarEvent>.broadcast();
  Stream<TailnetSidecarEvent> get events => _events.stream;

  /// Starts the sidecar and forwards it to [targetPort] on loopback.
  Future<void> start({
    required int targetPort,
    required String hostname,
  }) async {
    if (_process != null) return;
    final generation = ++_generation;
    phase = TailnetSidecarPhase.starting;
    final binary = resolveBinaryPath();
    if (generation != _generation) return;
    if (binary == null) {
      phase = TailnetSidecarPhase.error;
      _events.add(
        TailnetSidecarEvent(
          phase: TailnetSidecarPhase.error,
          message: '未找到 omni-tailnet 辅助程序',
        ),
      );
      return;
    }
    final stateDir = await resolveStateDir();
    if (generation != _generation) return;
    if (debugSpawnDelay != null) {
      await Future<void>.delayed(debugSpawnDelay!);
      if (generation != _generation) return;
    }
    final environment = await proxyEnvironment?.call();
    if (generation != _generation) return;
    final process = await Process.start(binary, <String>[
      '--mode',
      'serve',
      '--state-dir',
      stateDir,
      '--hostname',
      hostname,
      '--target',
      '127.0.0.1:$targetPort',
    ], environment: environment);
    if (generation != _generation) {
      // A stop() raced the spawn: reap the late process instead of leaking
      // it, and emit nothing.
      await _terminate(process);
      return;
    }
    _process = process;
    // stdin is intentionally kept open for the whole session: the sidecar
    // treats a closed stdin as a shutdown signal, so it is never written to
    // and never closed until stop().

    _stdoutSub = process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) {
          if (generation != _generation) return;
          _handleLine(line);
        });
    _stderrSub = process.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) {
          if (line.trim().isNotEmpty) onLog?.call('omni-tailnet: $line');
        });
    _doneSub = process.exitCode.asStream().listen((code) {
      // A stop() already tore this process down; its exit is a reaping
      // detail, not a session event.
      if (generation != _generation) return;
      _process = null;
      _stdoutSub?.cancel();
      _stderrSub?.cancel();
      phase = TailnetSidecarPhase.exited;
      _events.add(
        TailnetSidecarEvent(
          phase: TailnetSidecarPhase.exited,
          exitCode: code,
          message: code == 0 ? null : 'omni-tailnet 已退出（退出码 $code）',
        ),
      );
    });
  }

  Future<void> stop() async {
    final generation = ++_generation;
    final process = _process;
    _process = null;
    final subscriptions = [
      _stdoutSub?.cancel(),
      _stderrSub?.cancel(),
      _doneSub?.cancel(),
    ];
    _stdoutSub = null;
    _stderrSub = null;
    _doneSub = null;
    await Future.wait<void>([
      ...subscriptions.nonNulls,
      if (process != null) _terminate(process),
    ]);
    if (generation == _generation) phase = TailnetSidecarPhase.idle;
  }

  // Wait for the node to release the persistent state and listening port
  // before a user-initiated restart. Both EOF and SIGTERM request shutdown.
  Future<void> _terminate(Process process) async {
    process.stdin.close().ignore();
    process.kill();
    try {
      await process.exitCode.timeout(const Duration(seconds: 2));
    } on TimeoutException {
      process.kill(ProcessSignal.sigkill);
      await process.exitCode.timeout(
        const Duration(milliseconds: 500),
        onTimeout: () => -1,
      );
    }
  }

  void _handleLine(String line) {
    final trimmed = line.trim();
    if (trimmed.isEmpty) return;
    Object? decoded;
    try {
      decoded = jsonDecode(trimmed);
    } on FormatException {
      onLog?.call('omni-tailnet: 未知输出 "$trimmed"');
      return;
    }
    if (decoded is! Map) return;
    final state = decoded['state']?.toString();
    switch (state) {
      case 'login':
        phase = TailnetSidecarPhase.login;
        _events.add(
          TailnetSidecarEvent(
            phase: TailnetSidecarPhase.login,
            url: decoded['url']?.toString(),
          ),
        );
        return;
      case 'ready':
        final port = int.tryParse(decoded['port']?.toString() ?? '');
        phase = TailnetSidecarPhase.ready;
        _events.add(
          TailnetSidecarEvent(
            phase: TailnetSidecarPhase.ready,
            ip: decoded['ip']?.toString(),
            port: port,
          ),
        );
        return;
      case 'error':
        phase = TailnetSidecarPhase.error;
        _events.add(
          TailnetSidecarEvent(
            phase: TailnetSidecarPhase.error,
            message: decoded['message']?.toString() ?? 'omni-tailnet 报错',
          ),
        );
        return;
      default:
        onLog?.call('omni-tailnet: 未知状态 "$state"');
    }
  }

  /// Resolution order: explicit path, `OMNI_TAILNET_BIN`, the macOS app
  /// bundle helpers directory.
  String? resolveBinaryPath() {
    final explicit =
        _explicitBinaryPath ?? Platform.environment['OMNI_TAILNET_BIN'] ?? '';
    if (explicit.isNotEmpty && File(explicit).existsSync()) return explicit;
    final executable = Platform.resolvedExecutable;
    final exeDir = File(executable).parent.path;
    // <...>/App.app/Contents/MacOS/<binary> -> <...>/App.app/Contents/Helpers
    final contentsIndex = exeDir.lastIndexOf('/Contents/');
    if (contentsIndex > 0) {
      final candidate =
          '${exeDir.substring(0, contentsIndex)}/Contents/Helpers/omni-tailnet';
      if (File(candidate).existsSync()) return candidate;
    }
    return null;
  }

  /// The state directory must be private and persistent; the explicit value
  /// wins, otherwise the app's Application Support directory is used.
  Future<String> resolveStateDir() async {
    final explicit = _explicitStateDir;
    if (explicit != null && explicit.isNotEmpty) return explicit;
    final supportDir = await getApplicationSupportDirectory();
    return '${supportDir.absolute.path}/omni-tailnet';
  }
}
