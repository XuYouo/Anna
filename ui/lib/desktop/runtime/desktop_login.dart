part of 'desktop_runtime.dart';

/// A login is a standalone ACP connection. It cannot receive a prompt or
/// affect an open session. The agent owns its login credentials.
class DesktopAgentLogin {
  DesktopAgentLogin._(this._connection, this.command, this.methods);
  final DesktopAcpConnection _connection;
  final List<String> command;
  final List<acp.AuthMethod> methods;
  bool _pending = false;
  bool _closed = false;

  static Future<DesktopAgentLogin> discover(
    AgentCliPreset preset, {
    String? directory,
  }) async {
    final executable = resolveDesktopAgentExecutable(preset.executable);
    if (executable == null) throw StateError('未找到 ${preset.name}');
    final connection = await DesktopAcpConnection.start(
      executable: executable,
      args: preset.args,
      environment: preset.registryFlags,
      cwd:
          directory ??
          Platform.environment['HOME'] ??
          Directory.systemTemp.path,
    );
    try {
      final data = await connection.initialize(login: true);
      final response = acp.InitializeResponse.fromJson(data);
      final methods = response.authMethods
          .where(
            (item) =>
                item.id.isNotEmpty &&
                const {null, 'agent', 'terminal'}.contains(item.type),
          )
          .toList();
      return DesktopAgentLogin._(connection, [
        executable,
        ...preset.args,
      ], List.unmodifiable(methods));
    } catch (_) {
      await connection.terminate();
      rethrow;
    }
  }

  Future<bool> authenticate(
    String methodId, {
    required Future<bool> Function(Uri, String) authorize,
    required Future<bool> Function(List<String>, Map<String, String>) terminal,
  }) async {
    final method = methods.where((m) => m.id == methodId).firstOrNull;
    if (method == null || _pending || _closed || _connection.exited) {
      throw StateError('登录方式已不可用，请重新连接');
    }
    _pending = true;
    try {
      if (method.type == 'terminal') {
        final env = method.env ?? const <String, String>{};
        if (env.keys.any(
          (k) => !RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(k),
        )) {
          throw StateError('Agent 登录环境无效');
        }
        return await terminal([...command, ...?method.args], env);
      }
      // One request is active on this dedicated connection. The web flow
      // opens only on the user's action and never returns browser tokens.
      _connection.onRequest = (method, params, context) async {
        if (method != 'elicitation/create') {
          throw acp.RequestError.methodNotFound(method);
        }
        if (_closed ||
            !_pending ||
            context?.isCancelled == true ||
            params['mode'] != 'url' ||
            !params.containsKey('requestId') ||
            params.containsKey('sessionId')) {
          return acp.CreateElicitationResponse.cancel().toJson();
        }
        final request = acp.CreateElicitationRequest.fromJson(params);
        final url = Uri.tryParse(request.url!);
        final trustedTransport =
            url != null &&
            url.host.isNotEmpty &&
            url.userInfo.isEmpty &&
            (url.scheme == 'https' ||
                url.scheme == 'http' &&
                    const {'127.0.0.1', '::1', 'localhost'}.contains(url.host));
        if (!trustedTransport) {
          return acp.CreateElicitationResponse.decline().toJson();
        }
        final accepted = await authorize(url, request.message);
        if (_closed || !_pending || context?.isCancelled == true) {
          return acp.CreateElicitationResponse.cancel().toJson();
        }
        return accepted
            ? acp.CreateElicitationResponse.accept().toJson()
            : acp.CreateElicitationResponse.decline().toJson();
      };
      await _connection.request(
        'authenticate',
        acp.AuthenticateRequest(methodId: method.id).toJson(),
      );
      return true;
    } finally {
      _connection.onRequest = null;
      _pending = false;
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _connection.terminate();
  }
}
