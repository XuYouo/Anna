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

  void _sendUpdate(Map<String, dynamic> update, {String? session}) {
    _send(<String, dynamic>{
      'jsonrpc': '2.0',
      'method': 'session/update',
      'params': <String, dynamic>{
        'sessionId': session ?? _sessionId,
        'update': update,
      },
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
    if (script == 'child-envelope')
      '_meta': {'opencode/child-session-updates': true},
    if (script == 'promptCaps')
      'promptCapabilities': <String, dynamic>{
        'image': true,
        'embeddedContext': true,
      },
    if (script == 'promptNoCaps')
      'promptCapabilities': <String, dynamic>{
        'image': false,
        'embeddedContext': false,
      },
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
        if (script == 'native-compact' &&
            params['clientCapabilities']?['session']?['compaction'] is! Map) {
          _respondError(id, -32602, 'Missing client compaction support');
          return;
        }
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
        if (script == 'children' &&
            params['clientCapabilities']?['subagents'] is! Map) {
          _respondError(id, -32602, 'Missing subagents capability');
          return;
        }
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
        if (script == 'native-compact' || script == 'silent-compact') {
          await Future<void>.delayed(const Duration(milliseconds: 40));
          _sendUpdate({
            'sessionUpdate': 'available_commands_update',
            'availableCommands': [
              {'name': 'compact', 'description': 'compact'},
            ],
          });
        }
        return;
      case 'session/load':
        if (script == 'missing-session' ||
            script == 'missing-file' ||
            script == 'session-in-use') {
          _send({
            'jsonrpc': '2.0',
            'id': id,
            'error': {
              'code': script == 'session-in-use' ? -32600 : -32002,
              'message': script == 'session-in-use'
                  ? 'In use'
                  : 'Resource not found',
              'data': script == 'missing-file'
                  ? {'uri': 'file:///unknown'}
                  : {'sessionId': params['sessionId']},
            },
          });
          return;
        }
        if (!loadSupported) {
          _respondError(id, -32601, 'session/load is not supported.');
          return;
        }
        _sessionId = params['sessionId']?.toString() ?? 'fake-session-loaded';
        if (script == 'children') {
          _announce('child');
          _childText('child', 'recorded');
        }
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

  void _announce(String child, {String? parent, bool cancellable = true}) {
    _sendUpdate({
      'sessionUpdate': 'subagent_update',
      'sessionId': child,
      'title': '同名助手',
      'capabilities': {if (cancellable) 'cancel': {}},
      'state': {'state': 'running'},
    }, session: parent);
  }

  void _childText(String child, String text) {
    _sendUpdate({
      'sessionUpdate': 'agent_message_chunk',
      'messageId': 'fake-msg-1',
      'content': {'type': 'text', 'text': text},
    }, session: child);
  }

  Future<void> _handlePrompt(Object id, Map<String, dynamic> params) async {
    final rawPrompt = params['prompt'];
    final text = rawPrompt is List && rawPrompt.isNotEmpty
        ? ((rawPrompt.first as Map?)?['text']?.toString() ?? '')
        : '';
    switch (script) {
      case 'child-envelope':
        void child(Map<String, dynamic> patch) => _send({
          'jsonrpc': '2.0',
          'method': 'opencode/session/child_update',
          'params': {
            'rootSessionId': _sessionId,
            'parentSessionId': _sessionId,
            'childSessionId': 'worker',
            'type': 'status',
            'status': 'running',
            ...patch,
          },
        });
        child({'rootSessionId': 'foreign', 'childSessionId': 'other'});
        child({'parentSessionId': 'missing', 'childSessionId': 'ghost'});
        child({'title': '复核'});
        child({'childSessionId': 'peer'});
        child({'parentSessionId': 'peer', 'title': '错误父级'});
        child({
          'type': 'update',
          'update': {
            'sessionUpdate': 'agent_message_chunk',
            'messageId': 'only-child',
            'content': {'type': 'text', 'text': 'only on worker'},
          },
        });
        Future<Map<String, dynamic>> permission(String? parent) => request(
          'session/request_permission',
          {
            'sessionId': _sessionId,
            'toolCall': {
              'toolCallId': 'worker:1',
              'title': '复核子任务权限',
              '_meta': {
                'opencode/child-session': {'id': 'worker', 'parentID': parent},
              },
            },
            'options': [
              {'optionId': 'no', 'kind': 'reject_once', 'name': '拒绝'},
            ],
          },
        );
        try {
          await permission('peer');
          _respondError(id, -32603, 'mismatched request accepted');
          return;
        } on _RpcFailure catch (e) {
          if (e.code != -32602) rethrow;
        }
        final decision = await permission(_sessionId);
        child({
          'status': 'failed',
          'error': {'type': 'error', 'message': 'review failed'},
        });
        child({'childSessionId': 'peer', 'status': 'interrupted'});
        _sendChunk('decision: ${decision['outcome']['optionId']}');
        _respond(id, {'stopReason': 'end_turn'});
        return;
      case 'continued-child':
        final index = text.endsWith('one') ? '1' : '2';
        if (index == '1') _announce('child');
        final out = 'out-$index';
        final incoming = 'in-$index';
        void chunk(String messageId, String piece, {String? session}) =>
            _sendUpdate({
              'sessionUpdate': 'session_message_chunk',
              'messageId': messageId,
              'content': {'type': 'text', 'text': piece},
            }, session: session);
        chunk(out, '发起 $index');
        _sendUpdate({
          'sessionUpdate': 'session_message',
          'messageId': out,
          'senderSessionId': _sessionId,
          'recipientSessionId': 'child',
        });
        if (index == '2') _announce('child');
        if (index == '1') {
          chunk(incoming, '收到 ', session: 'child');
          chunk(incoming, index, session: 'child');
          _sendUpdate({
            'sessionUpdate': 'session_message',
            'messageId': incoming,
            'senderSessionId': _sessionId,
            'senderMessageId': out,
            'recipientSessionId': 'child',
          }, session: 'child');
          _sendUpdate({
            'sessionUpdate': 'session_message',
            'messageId': out,
            'recipientMessageId': incoming,
          });
          _sendUpdate({
            'sessionUpdate': 'session_message',
            'messageId': 'cleared',
            'content': [
              {'type': 'text', 'text': 'must disappear'},
            ],
          }, session: 'child');
          _sendUpdate({
            'sessionUpdate': 'session_message',
            'messageId': 'cleared',
            'content': null,
          }, session: 'child');
        }
        _sendUpdate({
          'sessionUpdate': 'agent_message_chunk',
          'messageId': 'reply-$index',
          'content': {'type': 'text', 'text': '答复 $index'},
        }, session: 'child');
        _sendUpdate({
          'sessionUpdate': 'subagent_update',
          'sessionId': 'child',
          'state': {'state': 'idle', 'stopReason': 'end_turn'},
        });
        _sendChunk('root $index');
        _respond(id, {'stopReason': 'end_turn'});
        return;
      case 'sibling-requests':
        _announce('left');
        _announce('right');
        final decisions = await Future.wait([
          for (final child in ['left', 'right'])
            request('session/request_permission', {
              'sessionId': child,
              'toolCall': {
                'toolCallId': 'tool-1',
                'title': '检查权限',
                'kind': 'execute',
              },
              'options': [
                {'optionId': 'yes', 'kind': 'allow_once', 'name': '允许'},
                {'optionId': 'no', 'kind': 'reject_once', 'name': '拒绝'},
              ],
            }),
          request('elicitation/create', {
            'sessionId': 'right',
            'mode': 'form',
            'message': '继续？',
            'requestedSchema': {
              'type': 'object',
              'properties': {
                'go': {'type': 'boolean'},
              },
            },
          }),
        ]);
        for (final child in ['left', 'right']) {
          _sendUpdate({
            'sessionUpdate': 'subagent_update',
            'sessionId': child,
            'state': {'state': 'idle', 'stopReason': 'end_turn'},
          });
        }
        _sendChunk(
          '${decisions[0]['outcome']['optionId']}/${decisions[1]['outcome']['optionId']}/${decisions[2]['content']['go']}',
        );
        _respond(id, {'stopReason': 'end_turn'});
        return;
      case 'children':
        _childText('child', 'foreign');
        _announce('child');
        _announce('leaf', parent: 'child', cancellable: false);
        _announce('leaf');
        _announce(_sessionId!, parent: 'leaf');
        _sendUpdate({
          'sessionUpdate': 'session_message',
          'messageId': 'outgoing',
          'senderSessionId': _sessionId,
          'recipientSessionId': 'child',
          'content': [
            {'type': 'text', 'text': '检查'},
          ],
        });
        _sendUpdate({
          'sessionUpdate': 'session_message',
          'messageId': 'incoming',
          'senderSessionId': _sessionId,
          'senderMessageId': 'outgoing',
          'recipientSessionId': 'child',
          'content': [
            {'type': 'text', 'text': '检查'},
          ],
        }, session: 'child');
        _sendUpdate({
          'sessionUpdate': 'session_message_chunk',
          'messageId': 'incoming',
          'content': {'type': 'text', 'text': '代码'},
        }, session: 'child');
        _sendUpdate({
          'sessionUpdate': 'config_option_update',
          'configOptions': [
            {
              'id': 'model',
              'category': 'model',
              'currentValue': 'leaf-model',
              'options': [],
            },
          ],
        }, session: 'leaf');
        _sendUpdate({
          'sessionUpdate': 'tool_call',
          'toolCallId': 'a',
          'title': '检查工具',
          'kind': 'read',
          'status': 'in_progress',
        }, session: 'child');
        _sendUpdate({
          'sessionUpdate': 'tool_call_update',
          'toolCallId': 'a',
          'status': 'completed',
        }, session: 'child');
        _childText('child', 'child output');
        _childText('leaf', 'nested');
        _sendChunk('root');
        _sendUpdate({
          'sessionUpdate': 'subagent_update',
          'sessionId': 'leaf',
          'state': {'state': 'requires_action'},
        }, session: 'child');
        final approval = await request('session/request_permission', {
          'sessionId': 'leaf',
          'toolCall': {'toolCallId': 'a', 'title': '检查权限'},
          'options': [
            {'optionId': 'yes', 'kind': 'allow_once', 'name': '允许'},
          ],
        });
        if (approval['outcome']?['optionId'] != 'yes') {
          _respondError(id, -32603, 'incorrect permission response');
          return;
        }
        _sendUpdate({
          'sessionUpdate': 'subagent_update',
          'sessionId': 'leaf',
          'state': {'state': 'idle', 'stopReason': 'end_turn'},
        }, session: 'child');
        _respond(id, {'stopReason': 'end_turn'});
        final answer = await request('elicitation/create', {
          'sessionId': 'child',
          'mode': 'form',
          'message': '是否继续？',
          'requestedSchema': {
            'type': 'object',
            'properties': {
              'ok': {'type': 'boolean'},
            },
          },
        });
        if (answer['content']?['ok'] == true) {
          _childText('child', ' after parent');
        }
        return;
      case 'silent-compact':
        _respond(id, {'stopReason': 'end_turn'});
        return;
      case 'native-compact':
        if (text == '/compact' && rawPrompt is List && rawPrompt.length == 1) {
          _sendUpdate({
            'sessionUpdate': 'compaction_update',
            'compactionId': 'n1',
            'status': 'in_progress',
          });
          for (final part in ['保留', '目录']) {
            _sendUpdate({
              'sessionUpdate': 'compaction_summary_chunk',
              'compactionId': 'n1',
              'content': {'type': 'text', 'text': part},
            });
          }
          _sendUpdate({
            'sessionUpdate': 'compaction_update',
            'compactionId': 'n1',
            'status': 'completed',
          });
          _sendUpdate({
            'sessionUpdate': 'usage_update',
            'size': 20000,
            'used': 888,
          });
        } else {
          _sendUpdate({
            'sessionUpdate': 'usage_update',
            'size': 20000,
            'used': 18000,
            '_meta': {'autoCompactThreshold': 19000},
          });
          _sendChunk('ordinary prompt');
        }
        _respond(id, {'stopReason': 'end_turn'});
        return;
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
      case 'promptCaps':
      case 'promptNoCaps':
        _sendUpdate(<String, dynamic>{
          'sessionUpdate': 'agent_message_chunk',
          'messageId': 'fake-prompt-blocks-${history.length + 1}',
          'content': <String, dynamic>{
            'type': 'text',
            'text': jsonEncode(rawPrompt),
          },
        });
        history.add(_HistoryEntry('user', 'u-${history.length + 1}', text));
        _respond(id, <String, dynamic>{'stopReason': 'end_turn'});
        return;
      case 'burst':
        for (var i = 0; i < 100; i++) {
          _sendUpdate({
            'sessionUpdate': 'agent_message_chunk',
            'messageId': 'one-item',
            'content': {'type': 'text', 'text': 'chunk-$i '},
          });
        }
        _respond(id, {'stopReason': 'end_turn'});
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
      if (script == 'children' &&
          rawParams is Map &&
          rawParams['sessionId'] == 'child') {
        _sendUpdate({
          'sessionUpdate': 'subagent_update',
          'sessionId': 'child',
          'state': {'state': 'idle', 'stopReason': 'cancelled'},
        });
        return;
      }
      _cancelRequested = true;
    }
  }
}
