// FAKE ACP AGENT FIXTURE — test-only, never shipped or wired into production.
//
// A pure-dart fake Agent that speaks official ACP v1 over newline-delimited
// JSON-RPC on stdio. Run with:
//   dart fake_acp_agent.dart <script>
//
// Scripts: echo | load | resumeOnly | noRestore | permission | cancelEcho |
//          crash | crashBoot | lateChunk | foreignSession | fsAgent |
//          closeCapable
import 'dart:async';
import 'dart:convert';
import 'dart:io';

void main(List<String> args) {
  final script = args.isNotEmpty ? args.first.trim() : 'echo';
  final agent = _FakeAgent(script);
  // Optional seed history for session/load: JSON list of
  // {role, messageId, text} entries, as a controller would persist.
  for (final arg in args) {
    if (arg.startsWith('--history=')) {
      try {
        final decoded = jsonDecode(arg.substring('--history='.length));
        if (decoded is List) {
          for (final entry in decoded) {
            if (entry is! Map) continue;
            final role = entry['role']?.toString() ?? 'agent';
            final messageId = entry['messageId']?.toString() ?? '';
            final text = entry['text']?.toString() ?? '';
            if (messageId.isEmpty) continue;
            agent.history.add(
              _HistoryEntry(role == 'user' ? 'user' : 'agent', messageId, text),
            );
          }
        }
      } on FormatException {
        // Malformed seed history is simply ignored.
      }
    }
  }
  agent.run();
}

class _HistoryEntry {
  const _HistoryEntry(this.role, this.messageId, this.text);
  final String role;
  final String messageId;
  final String text;
}

class _RpcFailure implements Exception {
  _RpcFailure(this.code, this.message);
  final int code;
  final String message;
}

class _FakeAgent {
  _FakeAgent(this.script);

  final String script;
  final List<_HistoryEntry> history = <_HistoryEntry>[];
  int _nextId = 100;
  String? _sessionId;
  bool _cancelRequested = false;
  String? _lastModeId;
  String? _lastConfigValue;
  final Map<int, void Function(Object? result, Object? error)> _pending = {};

  bool get loadSupported => script != 'resumeOnly' && script != 'noRestore';
  bool get resumeSupported => script == 'resumeOnly';
  bool get closeSupported => script == 'closeCapable';

  void run() {
    stdin
        .transform(const Utf8Decoder())
        .transform(const LineSplitter())
        .listen(_handleLine, onDone: () => exit(0));
  }

  /// Serializes every write: `flush()` binds the stdout sink while it drains,
  /// so a concurrent `writeln` would throw `StreamSink is bound to a stream`.
  Future<void> _writeTail = Future<void>.value();

  void _send(Object message) {
    _writeTail = _writeTail.then((_) async {
      stdout.writeln(jsonEncode(message));
      await stdout.flush();
    });
  }

  Future<Map<String, dynamic>> request(
    String method,
    Map<String, dynamic> params,
  ) {
    final id = ++_nextId;
    final completer = Completer<Map<String, dynamic>>();
    _pending[id] = (result, error) {
      if (error is Map) {
        completer.completeError(
          _RpcFailure(
            (error['code'] as num?)?.toInt() ?? -1,
            error['message']?.toString() ?? '',
          ),
        );
      } else {
        completer.complete(
          result is Map
              ? result.map((key, value) => MapEntry(key.toString(), value))
              : <String, dynamic>{},
        );
      }
    };
    _send(<String, dynamic>{
      'jsonrpc': '2.0',
      'id': id,
      'method': method,
      'params': params,
    });
    return completer.future;
  }

  void _respond(Object id, Object? result) {
    _send(<String, dynamic>{'jsonrpc': '2.0', 'id': id, 'result': result});
  }

  void _respondError(Object id, int code, String message) {
    _send(<String, dynamic>{
      'jsonrpc': '2.0',
      'id': id,
      'error': <String, dynamic>{'code': code, 'message': message},
    });
  }

  void _sendUpdate(Map<String, dynamic> update) {
    _send(<String, dynamic>{
      'jsonrpc': '2.0',
      'method': 'session/update',
      'params': <String, dynamic>{'sessionId': _sessionId, 'update': update},
    });
  }

  void _sendChunk(String text) {
    _sendUpdate(<String, dynamic>{
      'sessionUpdate': 'agent_message_chunk',
      'messageId': 'fake-msg-1',
      'content': <String, dynamic>{'type': 'text', 'text': text},
    });
  }

  void _handleLine(String line) {
    if (line.trim().isEmpty) return;
    final Object? decoded;
    try {
      decoded = jsonDecode(line);
    } on FormatException {
      return;
    }
    if (decoded is! Map) return;
    final message = decoded.map(
      (key, value) => MapEntry(key.toString(), value),
    );
    final id = message['id'];
    final method = message['method'];
    if (method is String) {
      if (id != null) {
        unawaited(_handleRequest(id, method, message['params']));
      } else {
        _handleNotification(method, message['params']);
      }
      return;
    }
    if (id is num) {
      final pending = _pending.remove(id.toInt());
      pending?.call(message['result'], message['error']);
    }
  }

  Map<String, dynamic> get _configPayload => <String, dynamic>{
    'modes': <String, dynamic>{
      'currentModeId': 'code',
      'availableModes': <Map<String, dynamic>>[
        {'id': 'code', 'name': 'Code', 'description': 'Write code'},
        {'id': 'architect', 'name': 'Architect', 'description': 'Plan work'},
      ],
    },
    'models': <String, dynamic>{
      'currentModelId': 'fake-model-a',
      'availableModels': <Map<String, dynamic>>[
        {'modelId': 'fake-model-a', 'name': 'Model A', 'description': 'fast'},
        {'modelId': 'fake-model-b', 'name': 'Model B', 'description': 'deep'},
      ],
    },
    'configOptions': <Map<String, dynamic>>[
      {
        'id': 'model',
        'category': 'model',
        'currentValue': <String, dynamic>{'value': 'fake-model-a'},
        'options': <Map<String, dynamic>>[
          {'value': 'fake-model-a', 'name': 'Model A'},
          {'value': 'fake-model-b', 'name': 'Model B'},
        ],
      },
    ],
  };

  Map<String, dynamic> get _capabilities => <String, dynamic>{
    if (loadSupported) 'loadSession': true,
    if (resumeSupported)
      'sessionCapabilities': <String, dynamic>{'resume': <String, dynamic>{}},
    if (closeSupported)
      'sessionCapabilities': <String, dynamic>{'close': <String, dynamic>{}},
  };

  String _selectedModel = 'fake-model-a';
  String _effort = 'medium';
  String _speed = 'off';
  bool _loggedIn = false;
  final _models = [
    {
      'name': 'Group',
      'options': [
        for (final id in ['a', 'b'])
          {
            'value': 'fake-model-$id',
            'name': 'Model ${id.toUpperCase()}',
            '_meta': {
              'jetbrains': {
                'air': {
                  'reasoningEfforts': {
                    'values': ['low', 'medium', if (id == 'a') 'persistent'],
                    'recommended': 'medium',
                  },
                },
              },
            },
          },
      ],
    },
  ];
  List<Map<String, dynamic>> get _options => [
    {
      'id': 'driver-model',
      'category': 'model',
      'type': 'select',
      'currentValue': _selectedModel,
      'options': _models,
    },
    {
      'id': 'thinking',
      'category': 'thought_level',
      'type': 'select',
      'currentValue': _effort,
      'options': [
        for (final v in [
          'low',
          'medium',
          if (_selectedModel.endsWith('a')) 'persistent',
        ])
          {'value': v, 'name': v},
      ],
    },
    if (_selectedModel.endsWith('a'))
      {
        'id': 'fast-mode',
        'category': 'speed',
        'type': 'select',
        'currentValue': _speed,
        'options': [
          {'value': 'off', 'name': 'Standard'},
          {'value': 'fast', 'name': 'Fast'},
        ],
      },
  ];

  void _authUpdate() {
    _send({
      'jsonrpc': '2.0',
      'method': 'auth/status_update',
      'params': {
        'state': _loggedIn ? 'authenticated' : 'unauthenticated',
        if (_loggedIn)
          'accounts': [
            {'label': 'Other', 'active': false},
            {
              'label': 'Test plan',
              'email': 'fake@example.test',
              'active': true,
              'token': 'never-store',
            },
          ],
      },
    });
  }

  Future<void> _handleRequest(
    Object id,
    String method,
    Object? rawParams,
  ) async {
    final params = rawParams is Map
        ? rawParams.map((key, value) => MapEntry(key.toString(), value))
        : <String, dynamic>{};
    switch (method) {
      case 'initialize':
        if (script == 'catalog' || script == 'account') {
          _loggedIn = script == 'catalog';
          _respond(id, {
            'protocolVersion': 1,
            'agentCapabilities': {
              'auth': {'status': {}, 'logout': {}},
              'sessionCapabilities': {
                'close': {},
                '_meta': {'ephemeral': {}},
              },
            },
            'agentInfo': {'name': 'Catalog', 'version': '1.0.2'},
            '_meta': {
              'jetbrains': {
                'air': {
                  'version': 1,
                  'capabilities': ['knownModels'],
                },
              },
            },
            'authMethods': [
              {
                'id': 'api-key',
                'name': 'API Key',
                '_meta': {
                  'api-key': {'provider': 'openai'},
                },
              },
            ],
          });
          return;
        }
        if (script == 'crashBoot') exit(3);
        if (script == 'questions' &&
            params['clientCapabilities']?['elicitation']?['form'] is! Map) {
          _respondError(id, -32602, 'Missing form capability');
          return;
        }
        if (script == 'slowInit') {
          await Future<void>.delayed(const Duration(milliseconds: 300));
        }
        _respond(id, <String, dynamic>{
          'protocolVersion': 1,
          if (script == 'login' &&
              params['clientCapabilities']?['auth']?['terminal'] == true)
            'authMethods': [
              {'id': 'browser', 'name': 'Sign in'},
              {
                'id': 'terminal-id',
                'type': 'terminal',
                'name': 'Terminal',
                'args': ['--login', 'one argument'],
                'env': {'LOGIN': 'yes'},
              },
            ],
          'agentCapabilities': _capabilities,
          'agentInfo': <String, dynamic>{
            'name': 'fake-acp-agent',
            'version': '1.0',
          },
        });
        return;
      case 'auth/status':
        _respond(id, {'state': 'unknown'});
        await Future<void>.delayed(const Duration(milliseconds: 15));
        _authUpdate();
        return;
      case 'logout':
        _loggedIn = false;
        _authUpdate();
        _respond(id, {});
        return;
      case '_providers/models':
        _respond(id, {
          'knownModels': [
            {'id': 'known', 'name': 'Known without login'},
          ],
        });
        return;
      case 'authenticate':
        if (script == 'account') {
          final key = params['_meta']?['api-key']?['apiKey'];
          if (key != 'test-key') {
            _respondError(id, -32602, 'invalid key $key');
            return;
          }
          _loggedIn = true;
          _authUpdate();
          _respond(id, {});
          return;
        }
        if (script != 'login' || params['methodId'] != 'browser') {
          _respondError(id, -32602, 'unsupported login');
          return;
        }
        Future<String> ask(String url) async {
          final answer = await request('elicitation/create', {
            'mode': 'url',
            'requestId': id,
            'message': 'Sign in',
            'elicitationId': 'abc',
            'url': url,
          });
          return answer['action'] as String;
        }
        if (await ask('file:///tmp/x') != 'decline' ||
            await ask('https://auth.example.test/authorize') != 'accept') {
          _respondError(id, -32000, 'not authenticated');
          return;
        }
        _respond(id, {});
        return;
      case 'session/new':
        _sessionId = 'fake-session-${++_nextId - 100}';
        if (script == 'catalog' || script == 'account') {
          if (!_loggedIn ||
              params['_meta']?['codex']?['ephemeral'] != true &&
                  Directory.current.path.contains('omni-catalog-')) {
            _respondError(id, -32000, 'login required');
            return;
          }
          _respond(id, {'sessionId': _sessionId, 'configOptions': _options});
          return;
        }
        _respond(id, <String, dynamic>{
          'sessionId': _sessionId,
          ..._configPayload,
        });
        return;
      case 'session/load':
        if (!loadSupported) {
          _respondError(id, -32601, 'session/load is not supported.');
          return;
        }
        _sessionId = params['sessionId']?.toString() ?? 'fake-session-loaded';
        // Official replay: history first, response last. Each entry keeps the
        // same messageId it was streamed with live.
        for (final entry in history) {
          _sendUpdate(<String, dynamic>{
            'sessionUpdate': entry.role == 'user'
                ? 'user_message_chunk'
                : 'agent_message_chunk',
            'messageId': entry.messageId,
            'content': <String, dynamic>{'type': 'text', 'text': entry.text},
          });
        }
        _respond(id, <String, dynamic>{
          'sessionId': _sessionId,
          ..._configPayload,
        });
        return;
      case 'session/resume':
        if (!resumeSupported) {
          _respondError(id, -32601, 'session/resume is not supported.');
          return;
        }
        _sessionId = params['sessionId']?.toString() ?? 'fake-session-resumed';
        _respond(id, <String, dynamic>{'sessionId': _sessionId});
        return;
      case 'session/prompt':
        await _handlePrompt(id, params);
        return;
      case 'session/set_mode':
        _lastModeId = params['modeId']?.toString();
        _sendUpdate(<String, dynamic>{
          'sessionUpdate': 'current_mode_update',
          'currentModeId': _lastModeId,
        });
        _respond(id, <String, dynamic>{});
        return;
      case 'session/set_config_option':
        if (script == 'catalog') {
          final value = params['value'] as String;
          switch (params['configId']) {
            case 'thinking':
              if (value != 'unconfirmed') _effort = value;
            case 'driver-model':
              _selectedModel = value;
              _effort = 'medium';
              _speed = 'off';
            case 'fast-mode':
              _speed = value;
            default:
              _respondError(id, -32602, 'invalid config id');
              return;
          }
          _respond(id, {'configOptions': _options});
          return;
        }
        _lastConfigValue = params['value']?.toString();
        _sendUpdate(<String, dynamic>{
          'sessionUpdate': 'config_option_update',
          'configOptions': <Map<String, dynamic>>[
            {
              'id': params['configId']?.toString() ?? 'model',
              'category': 'model',
              'currentValue': <String, dynamic>{'value': _lastConfigValue},
              'options': <Map<String, dynamic>>[
                {'value': 'fake-model-a', 'name': 'Model A'},
                {'value': 'fake-model-b', 'name': 'Model B'},
              ],
            },
          ],
        });
        _respond(id, <String, dynamic>{});
        return;
      case 'session/close':
        _respond(id, <String, dynamic>{});
        return;
      default:
        _respondError(id, -32601, 'Unknown method "$method".');
    }
  }

  Future<void> _handlePrompt(Object id, Map<String, dynamic> params) async {
    final rawPrompt = params['prompt'];
    final text = rawPrompt is List && rawPrompt.isNotEmpty
        ? ((rawPrompt.first as Map?)?['text']?.toString() ?? '')
        : '';
    switch (script) {
      case 'compact':
        const metadata = {
          'jetbrains': {
            'air': {
              'version': 1,
              'contextCompaction': {'version': 1},
            },
          },
        };
        _sendUpdate({
          'sessionUpdate': 'tool_call',
          'toolCallId': 'compact-1',
          'kind': 'think',
          'title': 'Compact conversation',
          'status': 'in_progress',
          '_meta': metadata,
        });
        _sendUpdate({
          'sessionUpdate': 'tool_call_update',
          'toolCallId': 'compact-1',
          'title': 'Compact conversation',
          'status': 'completed',
          '_meta': metadata,
        });
        _sendChunk('continued');
        _respond(id, {'stopReason': 'end_turn'});
        return;
      case 'suggest':
        if (text == 'one') {
          _sendUpdate({
            'sessionUpdate': 'session_info_update',
            'title': '首轮标题',
          });
        }
        _sendChunk('ok');
        _respond(id, {
          'stopReason': text == 'cancel' ? 'cancelled' : 'end_turn',
        });
        await Future<void>.delayed(const Duration(milliseconds: 10));
        final update = {
          'sessionUpdate': 'session_info_update',
          if (text == 'foreign') 'title': '外部标题',
          '_meta': {
            'promptSuggestions': {
              'suggestions': [
                {'text': 'Next: $text'},
              ],
            },
          },
        };
        if (text == 'foreign') {
          _send({
            'jsonrpc': '2.0',
            'method': 'session/update',
            'params': {'sessionId': 'another-session', 'update': update},
          });
        } else {
          _sendUpdate(update);
        }
        return;
      case 'catalog':
        _sendChunk('$_selectedModel/$_effort/$_speed');
        _respond(id, {'stopReason': 'end_turn'});
        return;
      case 'crash':
        exit(3);
      case 'cancelEcho':
        _sendChunk('working on: $text');
        final deadline = DateTime.now().add(const Duration(seconds: 5));
        while (!_cancelRequested && DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        _respond(id, <String, dynamic>{
          'stopReason': _cancelRequested ? 'cancelled' : 'end_turn',
        });
        return;
      case 'questions':
        Future<Map<String, dynamic>> ask(String session, String title) =>
            request('elicitation/create', {
              'sessionId': session,
              'mode': 'form',
              'message': title,
              'toolCallId': 'choice',
              'requestedSchema': {
                'type': 'object',
                'properties': {
                  'plan': {
                    'type': 'string',
                    'oneOf': [
                      {'const': 'lite', 'title': '轻量'},
                      {'const': 'full', 'title': '完整'},
                    ],
                  },
                  'dirs': {
                    'type': 'array',
                    'items': {
                      'type': 'string',
                      'enum': ['a', 'b'],
                    },
                    'minItems': 1,
                  },
                  'count': {'type': 'integer', 'minimum': 1, 'maximum': 4},
                  'save': {'type': 'boolean', 'default': true},
                },
                'required': ['plan', 'dirs', 'count'],
              },
            });
        final foreign = await ask('other', 'never');
        final answers = await Future.wait([
          ask(_sessionId!, '先选择方案'),
          ask(_sessionId!, '确认下一项'),
        ]);
        _sendChunk(jsonEncode([foreign, ...answers]));
        _respond(id, {
          'stopReason': _cancelRequested ? 'cancelled' : 'end_turn',
        });
        return;
      case 'permission':
        _sendUpdate(<String, dynamic>{
          'sessionUpdate': 'tool_call',
          'toolCallId': 'call_1',
          'title': 'Run risky command',
          'kind': 'execute',
          'status': 'pending',
        });
        final outcome = await request(
          'session/request_permission',
          <String, dynamic>{
            'sessionId': _sessionId,
            'toolCall': <String, dynamic>{
              'toolCallId': 'call_1',
              'title': 'Run risky command',
              'kind': 'execute',
            },
            'options': <Map<String, dynamic>>[
              {
                'optionId': 'allow-once',
                'name': 'Allow once',
                'kind': 'allow_once',
                'description': 'Allow this operation once',
              },
              {
                'optionId': 'reject-once',
                'name': 'Reject once',
                'kind': 'reject_once',
              },
            ],
          },
        );
        _sendChunk('permission:${jsonEncode(outcome)}');
        final outcomeValue = (outcome['outcome'] as Map?)?['outcome']
            ?.toString();
        _sendUpdate(<String, dynamic>{
          'sessionUpdate': 'tool_call_update',
          'toolCallId': 'call_1',
          'status': 'completed',
        });
        _respond(id, <String, dynamic>{
          'stopReason': outcomeValue == 'cancelled' ? 'cancelled' : 'end_turn',
        });
        return;
      case 'wireTurn':
        _sendUpdate(<String, dynamic>{
          'sessionUpdate': 'agent_message_chunk',
          'messageId': 'wire-msg',
          'turnId': 'wire-turn-1',
          'content': <String, dynamic>{'type': 'text', 'text': 'Echo: $text'},
        });
        _respond(id, <String, dynamic>{'stopReason': 'end_turn'});
        await Future<void>.delayed(const Duration(milliseconds: 50));
        // Late update carrying the ENDED wire turn id.
        _sendUpdate(<String, dynamic>{
          'sessionUpdate': 'agent_message_chunk',
          'messageId': 'wire-msg',
          'turnId': 'wire-turn-1',
          'content': <String, dynamic>{'type': 'text', 'text': 'LATE-WIRE'},
        });
        // Late update carrying a wire turn id this host never admitted.
        _sendUpdate(<String, dynamic>{
          'sessionUpdate': 'agent_message_chunk',
          'messageId': 'wire-msg-2',
          'turnId': 'wire-turn-unknown',
          'content': <String, dynamic>{'type': 'text', 'text': 'UNKNOWN-WIRE'},
        });
        return;
      case 'fsAgent':
        // The host must NOT implement fs: it never advertised the capability.
        // Expect a typed error back.
        try {
          await request('fs/read_text_file', <String, dynamic>{
            'sessionId': _sessionId,
            'path': '/tmp/omnibot-desktop-fake-agent-probe.txt',
          });
          _sendChunk('fs-implemented-unexpectedly');
        } on _RpcFailure catch (error) {
          _sendChunk('fs-refused-code:${error.code}');
        }
        _respond(id, <String, dynamic>{'stopReason': 'end_turn'});
        return;
      default:
        // echo / load / lateChunk / foreignSession / closeCapable
        final userMessageId = 'fake-msg-user-${history.length + 1}';
        final agentMessageId = 'fake-msg-${history.length + 1}';
        history.add(_HistoryEntry('user', userMessageId, text));
        _sendUpdate(<String, dynamic>{
          'sessionUpdate': 'agent_message_chunk',
          'messageId': agentMessageId,
          'content': <String, dynamic>{'type': 'text', 'text': 'Echo: $text'},
        });
        await Future<void>.delayed(const Duration(milliseconds: 120));
        _sendUpdate(<String, dynamic>{
          'sessionUpdate': 'agent_message_chunk',
          'messageId': agentMessageId,
          'content': <String, dynamic>{'type': 'text', 'text': ' (done)'},
        });
        history.add(
          _HistoryEntry('agent', agentMessageId, 'Echo: $text (done)'),
        );
        _respond(id, <String, dynamic>{
          'stopReason': 'end_turn',
          if (script == 'usage') 'usage': {'inputTokens': 73, 'outputTokens': 15},
        });
        if (script == 'lateChunk') {
          await Future<void>.delayed(const Duration(milliseconds: 50));
          _sendChunk('LATE-CHUNK');
        }
        if (script == 'foreignSession') {
          await Future<void>.delayed(const Duration(milliseconds: 50));
          _send(<String, dynamic>{
            'jsonrpc': '2.0',
            'method': 'session/update',
            'params': <String, dynamic>{
              'sessionId': 'other-session',
              'update': <String, dynamic>{
                'sessionUpdate': 'agent_message_chunk',
                'messageId': 'foreign-msg',
                'content': <String, dynamic>{'type': 'text', 'text': 'FOREIGN'},
              },
            },
          });
        }
    }
  }

  void _handleNotification(String method, Object? rawParams) {
    if (method == 'session/cancel') {
      _cancelRequested = true;
    }
  }
}
