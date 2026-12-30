import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:ui/desktop/bridge/bridge_server.dart';
import 'package:ui/desktop/bridge/tailnet_sidecar.dart';
import 'package:ui/desktop/runtime/desktop_runtime.dart' show startDesktopAgent;

export 'bridge_server.dart' show StartDesktopAgentFn;

export 'package:ui/desktop/bridge/phone_bridge_page.dart'
    show PhoneBridgePage, showPhoneBridge;

/// Which phase the phone pairing service is in.
enum PhoneBridgePhase { idle, starting, login, ready, error }

/// Snapshot of the pairing service state, read by the pairing page.
class PhoneBridgeStatus {
  const PhoneBridgeStatus({
    required this.phase,
    this.loginUrl,
    this.bridgeUrl,
    this.qrPayload,
    this.tailnetIp,
    this.tailnetPort,
    this.token,
    this.cwd,
    this.error,
  });

  final PhoneBridgePhase phase;

  /// Tailscale login URL while [PhoneBridgePhase.login].
  final String? loginUrl;

  /// `ws://<tailnet-ip>:<port>/codex` while [PhoneBridgePhase.ready].
  final String? bridgeUrl;

  /// Full `omnibot://codex-bridge?...` payload rendered as the QR code.
  final String? qrPayload;

  final String? tailnetIp;
  final int? tailnetPort;
  final String? token;
  final String? cwd;
  final String? error;

  bool get running => phase != PhoneBridgePhase.idle;
}

/// Owns the macOS phone-pairing service: the loopback bridge server plus the
/// omni-tailnet sidecar that exposes it over Tailscale.
///
/// The instance is a [ChangeNotifier]; the pairing page listens for status
/// changes. [dispose] stops the service and kills any ACP agent children.
///
/// Lifecycle is guarded by a generation counter: every async step of
/// [start] re-checks it and aborts with full cleanup when a newer
/// [start]/[stop]/[dispose] superseded it, so overlapping start/stop calls
/// can never leak a bound server, a live sidecar, or an event subscription,
/// and events from a stale session can never overwrite the current status.
class PhoneBridge extends ChangeNotifier {
  PhoneBridge({
    String? tailnetBinaryPath,
    String? tailnetStateDir,
    this.startupTimeout = const Duration(seconds: 45),
    this.proxyEnvironment,
    @visibleForTesting Future<void> Function()? debugStartGate,
  }) : _tailnetBinaryPath = tailnetBinaryPath,
       _tailnetStateDir = tailnetStateDir,
       _debugStartGate = debugStartGate;

  final String? _tailnetBinaryPath;
  final String? _tailnetStateDir;
  final Future<Map<String, String>> Function()? proxyEnvironment;
  final Duration startupTimeout;
  Timer? _startupTimer;

  /// Test-only: awaited between the server and sidecar startup so lifecycle
  /// races can be exercised deterministically.
  final Future<void> Function()? _debugStartGate;

  BridgeServer? _server;
  TailnetSidecar? _sidecar;
  StreamSubscription<TailnetSidecarEvent>? _sidecarEvents;

  /// Bumped by every start/stop/dispose; the live generation owns the status.
  int _generation = 0;

  PhoneBridgeStatus _status = const PhoneBridgeStatus(
    phase: PhoneBridgePhase.idle,
  );
  PhoneBridgeStatus get status => _status;

  /// True while the bridge service (server + sidecar) is up.
  bool get running =>
      (_server?.running ?? false) && (_sidecar?.running ?? false);

  /// Bound loopback port of the bridge server; null while not running.
  /// Exposed for diagnostics and tests.
  int? get debugServerPort => _server?.port;

  /// Current lifecycle generation; only for tests.
  @visibleForTesting
  int get debugGeneration => _generation;

  /// Authorized directory of the current or last session, kept so the UI can
  /// show what is being shared.
  String? _cwd;
  List<String>? _args;
  String? _providerId;
  String? get providerId => running ? _providerId : null;

  Future<void> start({
    required String cwd,
    required String executable,
    required List<String> args,
    String hostname = 'anna-mac',
    StartDesktopAgentFn? spawnAgent,
    String? providerId,
  }) async {
    if (_disposed) return;
    final generation = ++_generation;
    await _teardown();
    if (generation != _generation) return;
    _cwd = cwd;
    _providerId = providerId;
    _args = List<String>.of(args);
    _setStatus(PhoneBridgeStatus(phase: PhoneBridgePhase.starting, cwd: cwd));

    final token = generateBridgeToken();
    final BridgeServer server;
    try {
      final instance = BridgeServer(
        token: token,
        cwd: cwd,
        executable: executable,
        args: _args!,
        spawnAgent: spawnAgent ?? startDesktopAgent,
      );
      await instance.start();
      server = instance;
    } catch (error) {
      if (generation != _generation) return;
      _setStatus(
        PhoneBridgeStatus(
          phase: PhoneBridgePhase.error,
          token: token,
          cwd: cwd,
          error: '本机服务启动失败：$error',
        ),
      );
      return;
    }
    if (generation != _generation) {
      // A stop/dispose/newer start superseded this one mid-flight; never
      // leave the just-bound server behind.
      await server.stop();
      return;
    }
    _server = server;

    if (_debugStartGate != null) {
      await _debugStartGate();
      if (generation != _generation) return;
    }

    final sidecar = TailnetSidecar(
      binaryPath: _tailnetBinaryPath,
      stateDir: _tailnetStateDir,
      proxyEnvironment: proxyEnvironment,
    );
    // The subscription is registered before the sidecar exists and carries
    // this start's generation; a failed sidecar start tears it down again.
    _sidecarEvents = sidecar.events.listen(
      (event) => _onSidecarEvent(generation, event),
    );
    _sidecar = sidecar;
    _startupTimer = Timer(startupTimeout, () {
      if (generation != _generation ||
          _status.phase != PhoneBridgePhase.starting) {
        return;
      }
      _onSidecarEvent(
        generation,
        const TailnetSidecarEvent(
          phase: TailnetSidecarPhase.error,
          message: '连接 Tailscale 超时，请检查网络和系统代理后重试。',
        ),
      );
    });
    try {
      await sidecar.start(targetPort: server.port, hostname: hostname);
    } catch (error) {
      // Full teardown here too: the event subscription must not survive a
      // failed sidecar start.
      if (generation != _generation) return;
      await _teardown();
      if (generation != _generation) return;
      _setStatus(
        PhoneBridgeStatus(
          phase: PhoneBridgePhase.error,
          token: token,
          cwd: cwd,
          error: 'Tailscale 服务启动失败：$error',
        ),
      );
      return;
    }
    if (generation != _generation) return;
    _notify();
  }

  Future<void> stop() async {
    final generation = ++_generation;
    await _teardown();
    if (generation != _generation) return;
    if (_status.phase != PhoneBridgePhase.idle) {
      _setStatus(const PhoneBridgeStatus(phase: PhoneBridgePhase.idle));
    }
  }

  /// Tears down whatever session objects are currently registered. Safe to
  /// call concurrently and repeatedly: every field is nulled before its
  /// async close so a racing teardown sees nothing left to do.
  Future<void> _teardown() async {
    _startupTimer?.cancel();
    _startupTimer = null;
    final events = _sidecarEvents;
    _sidecarEvents = null;
    final sidecar = _sidecar;
    _sidecar = null;
    final server = _server;
    _server = null;
    await Future.wait<void>([
      if (events != null) events.cancel(),
      if (server != null) server.stop(),
      if (sidecar != null) sidecar.stop(),
    ]);
    _notify();
  }

  /// Sidecar events for the generation that registered them. Events from a
  /// stale session are dropped here, so an old sidecar's exit/error can
  /// never overwrite a newer session's status.
  void _onSidecarEvent(int generation, TailnetSidecarEvent event) {
    if (generation != _generation) return;
    final server = _server;
    switch (event.phase) {
      case TailnetSidecarPhase.login:
        _setStatus(
          PhoneBridgeStatus(
            phase: PhoneBridgePhase.login,
            loginUrl: event.url,
            token: server?.token,
            cwd: server?.authorizedCwd ?? _cwd,
          ),
        );
        return;
      case TailnetSidecarPhase.ready:
        final ip = event.ip ?? '';
        final port = event.port ?? server?.port ?? 0;
        final bridgeUrl = 'ws://$ip:$port/codex';
        _setStatus(
          PhoneBridgeStatus(
            phase: PhoneBridgePhase.ready,
            bridgeUrl: bridgeUrl,
            qrPayload: buildPairingPayload(
              bridgeUrl: bridgeUrl,
              cwd: server?.authorizedCwd ?? _cwd ?? '',
              token: server?.token ?? '',
            ),
            tailnetIp: ip,
            tailnetPort: port,
            token: server?.token,
            cwd: server?.authorizedCwd ?? _cwd,
          ),
        );
        return;
      case TailnetSidecarPhase.error:
      case TailnetSidecarPhase.exited:
        // The sidecar failed or died: tear the whole session down (event
        // subscription included) and surface the failure once.
        unawaited(() async {
          await _teardown();
          if (generation != _generation) return;
          _setStatus(
            PhoneBridgeStatus(
              phase: PhoneBridgePhase.error,
              error:
                  event.message ??
                  (event.phase == TailnetSidecarPhase.exited
                      ? 'Tailscale 服务已退出'
                      : 'Tailscale 服务出错'),
              token: server?.token,
              cwd: server?.authorizedCwd ?? _cwd,
            ),
          );
        }());
        return;
      case TailnetSidecarPhase.idle:
      case TailnetSidecarPhase.starting:
        _notify();
        return;
    }
  }

  void _setStatus(PhoneBridgeStatus status) {
    if (status.phase != PhoneBridgePhase.starting) {
      _startupTimer?.cancel();
      _startupTimer = null;
    }
    _status = status;
    _notify();
  }

  void _notify() {
    // Teardown may run after dispose(); never notify a disposed notifier.
    if (_disposed || !hasListeners) {
      return;
    }
    notifyListeners();
  }

  bool _disposed = false;

  @override
  void dispose() {
    _generation++;
    _disposed = true;
    unawaited(_teardown());
    super.dispose();
  }

  /// Test-only: delivers a sidecar event as if it came from [generation]'s
  /// subscription, so stale-event filtering can be asserted directly.
  @visibleForTesting
  void debugInjectSidecarEvent(int generation, TailnetSidecarEvent event) {
    _onSidecarEvent(generation, event);
  }
}

/// 256-bit random token, hex encoded.
String generateBridgeToken() {
  final random = Random.secure();
  final bytes = List<int>.generate(32, (_) => random.nextInt(256));
  return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}

/// Quick-connect payload scanned by the phone app:
/// `omnibot://codex-bridge?bridgeUrl=ws://...&cwd=...&token=...`
/// (parsed by CodexBridgeQrScanResult.tryParse on the phone side).
String buildPairingPayload({
  required String bridgeUrl,
  required String cwd,
  required String token,
}) {
  String encode(String value) => Uri.encodeComponent(value);
  final query = <String>[
    'bridgeUrl=${encode(bridgeUrl)}',
    'cwd=${encode(cwd)}',
    if (token.isNotEmpty) 'token=${encode(token)}',
  ].join('&');
  return 'omnibot://codex-bridge?$query';
}
