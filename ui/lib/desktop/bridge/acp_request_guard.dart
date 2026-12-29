import 'dart:convert';

/// Result of screening one raw stdin line coming from the phone.
class AcpRequestGuardResult {
  const AcpRequestGuardResult._({
    required this.allowed,
    this.line,
    this.errorResponse,
    this.reason,
  });

  final bool allowed;

  /// The (possibly rewritten) JSON-RPC line to forward to the agent.
  final String? line;

  /// A bridge-generated JSON-RPC error response to hand back to the phone on
  /// the stdout channel when the request carries an `id`. Notifications that
  /// violate the policy are silently dropped.
  final String? errorResponse;

  final String? reason;
}

const int _kInvalidParamsCode = -32602;

/// Screens one client->agent JSON-RPC line for the phone bridge.
///
/// Policy:
/// - A frame must be exactly one JSON object; embedded CR/LF is rejected so a
///   single `stdin` frame can never inject a second JSON-RPC message.
/// - `session/new` / `session/load` are normalized: `cwd` is forced to the
///   authorized directory and `mcpServers` is forced to `[]`.
/// - `session/list` is normalized to carry only the authorized `cwd`.
/// - `additionalDirectories` is rejected for every method.
/// - `mcpServers` on any other method is rejected.
/// - Responses and notifications without a forbidden field pass unchanged.
AcpRequestGuardResult guardAcpLine(String rawLine, String authorizedCwd) {
  if (rawLine.contains('\n') || rawLine.contains('\r')) {
    return _rejected(
      id: null,
      reason: 'line contains a newline and was rejected',
    );
  }
  final trimmed = rawLine.trim();
  if (trimmed.isEmpty) {
    return _rejected(id: null, reason: 'empty line');
  }

  Object? decoded;
  try {
    decoded = jsonDecode(trimmed);
  } on FormatException {
    return _rejected(id: null, reason: 'line is not valid JSON');
  }
  if (decoded is! Map) {
    return _rejected(id: null, reason: 'line is not a JSON object');
  }
  final request = Map<String, dynamic>.from(decoded);

  final id = request['id'];
  final method = request['method'];
  if (method is! String || method.isEmpty) {
    // Response (has id + result/error) or unrelated frame: no directory or
    // MCP surface, forward unchanged.
    return AcpRequestGuardResult._(allowed: true, line: trimmed);
  }

  final params = decoded['params'];
  if (params != null && params is! Map) {
    return _rejected(id: id, reason: 'params must be an object');
  }
  final paramMap = params == null
      ? null
      : (params is Map<String, dynamic>
            ? params
            : params.map((k, v) => MapEntry(k.toString(), v)));

  if (paramMap != null && paramMap.containsKey('additionalDirectories')) {
    return _rejected(
      id: id,
      reason: 'additionalDirectories is not allowed over the phone bridge',
    );
  }

  // Session-opening calls: the bridge normalizes cwd and mcpServers so a
  // resumed/forked/new session can never widen the authorized directory.
  // `session/load` and `session/resume` are the same ACP call under two
  // names; `session/fork` must inherit the same confinement.
  const sessionOpenMethods = <String>{
    'session/new',
    'session/load',
    'session/resume',
    'session/fork',
  };
  final isSessionOpen = sessionOpenMethods.contains(method);
  final isSessionList = method == 'session/list';

  if (!isSessionOpen &&
      paramMap != null &&
      paramMap.containsKey('mcpServers')) {
    return _rejected(
      id: id,
      reason: 'mcpServers is only allowed on session/new and session/load',
    );
  }

  if (!isSessionOpen && !isSessionList) {
    return AcpRequestGuardResult._(allowed: true, line: trimmed);
  }

  // Normalize the session lifecycle calls.
  if (isSessionOpen) {
    if (paramMap != null && paramMap.containsKey('mcpServers')) {
      final servers = paramMap['mcpServers'];
      if (servers is List && servers.isNotEmpty) {
        return _rejected(
          id: id,
          reason: 'mcpServers must be empty over the phone bridge',
        );
      }
      if (servers is! List) {
        return _rejected(id: id, reason: 'mcpServers must be a list');
      }
    }
    final rewritten = <String, dynamic>{
      ...?paramMap,
      'cwd': authorizedCwd,
      'mcpServers': <dynamic>[],
    };
    return _forwardRewritten(request, rewritten);
  }

  // session/list: cwd only, nothing else is normalized away silently.
  final rewritten = <String, dynamic>{...?paramMap, 'cwd': authorizedCwd};
  return _forwardRewritten(request, rewritten);
}

AcpRequestGuardResult _forwardRewritten(
  Map<String, dynamic> request,
  Map<String, dynamic> params,
) {
  final rewritten = <String, dynamic>{...request, 'params': params};
  return AcpRequestGuardResult._(allowed: true, line: jsonEncode(rewritten));
}

AcpRequestGuardResult _rejected({required Object? id, required String reason}) {
  String? errorResponse;
  if (id != null) {
    errorResponse = jsonEncode(<String, dynamic>{
      'jsonrpc': '2.0',
      'id': id,
      'error': <String, dynamic>{
        'code': _kInvalidParamsCode,
        'message': 'Omnibot phone bridge rejected the request: $reason',
      },
    });
  }
  return AcpRequestGuardResult._(
    allowed: false,
    errorResponse: errorResponse,
    reason: reason,
  );
}
