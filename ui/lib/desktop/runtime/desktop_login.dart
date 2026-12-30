part of 'desktop_runtime.dart';

/// Only display fields of the active account are kept. Never retain a raw
/// authentication response, auth environment, token or authorization URL.
class DesktopAuthStatus {
  const DesktopAuthStatus({
    this.state = 'unknown',
    this.label = '',
    this.email = '',
  });
  final String state;
  final String label;
  final String email;

  factory DesktopAuthStatus.fromJson(Map json) {
    final accounts = json['accounts'];
    final all = accounts is List ? accounts.whereType<Map>() : const <Map>[];
    final account =
        all.where((item) => item['active'] == true).firstOrNull ??
        (all.length == 1 && all.first['active'] != false ? all.first : null);
    String clean(Object? s) => s is String && s.length <= 256 ? s.trim() : '';
    final state = switch (json['state']) {
      'authenticated' => 'authenticated',
      'unauthenticated' => 'unauthenticated',
      'not_required' => 'not_required',
      _ => 'unknown',
    };
    if (state != 'authenticated') return DesktopAuthStatus(state: state);
    return DesktopAuthStatus(
      state: state,
      label: clean(account?['label']),
      email: clean(account?['email']),
    );
  }

  Map<String, dynamic> toJson() => {
    'state': state,
    if (state == 'authenticated')
      'accounts': [
        {
          'active': true,
          if (label.isNotEmpty) 'label': label,
          if (email.isNotEmpty) 'email': email,
        },
      ],
  };
}

/// A login is a standalone ACP connection. It cannot receive a prompt or
/// affect an open session. The agent owns its login credentials.
class DesktopAgentLogin {
  DesktopAgentLogin._(
    this._connection,
    this.command,
    this.methods,
    this.supportsLogout,
    this._environment,
  );
  final bool supportsLogout;
  final Map<String, String> _environment;
  DesktopAuthStatus get status => _connection.status;
  bool acceptsKey(String methodId) => methods.any(
    (m) => m.id == methodId && m.id == 'api-key' && m.meta?['api-key'] is Map,
  );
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
      environment: preset.launchEnvironment,
      cwd:
          directory ??
          Platform.environment['HOME'] ??
          Directory.systemTemp.path,
    );
    try {
      final data = await connection.initialize(login: true);
      final response = acp.InitializeResponse.fromJson(data);
      await connection.readStatus(data);
      final auth = _normalizeStringKeyMap(data['agentCapabilities'])?['auth'];
      final methods = response.authMethods
          .where(
            (item) =>
                item.id.isNotEmpty &&
                const {null, 'agent', 'terminal'}.contains(item.type),
          )
          .toList();
      return DesktopAgentLogin._(
        connection,
        [executable, ...preset.args],
        List.unmodifiable(methods),
        auth is Map && auth['logout'] is Map,
        preset.launchEnvironment,
      );
    } catch (_) {
      await connection.terminate();
      rethrow;
    }
  }

  Future<void> logout() async {
    if (!supportsLogout || _pending || _closed || _connection.exited) {
      throw StateError('当前智能体不支持退出登录');
    }
    _pending = true;
    try {
      await _connection.request('logout', {});
    } finally {
      _pending = false;
    }
  }

  Future<bool> authenticate(
    String methodId, {
    String? apiKey,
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
        return await terminal(
          [...command, ...?method.args],
          {..._environment, ...env},
        );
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
      final key = apiKey?.trim() ?? '';
      if (acceptsKey(methodId) && key.isEmpty) {
        throw StateError('请输入 API Key');
      }
      if (key.isNotEmpty) {
        if (!acceptsKey(methodId)) throw StateError('此登录方式不接受 API Key');
        _connection._secrets.add(key);
      }
      try {
        await _connection.request(
          'authenticate',
          acp.AuthenticateRequest(
            methodId: method.id,
            meta: key.isEmpty
                ? null
                : {
                    'api-key': {'apiKey': key},
                  },
          ).toJson(),
        );
      } catch (_) {
        if (key.isNotEmpty) throw StateError('密钥登录失败，请检查密钥和账号配置');
        rethrow;
      }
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
