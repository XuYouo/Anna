// Local-only fake ACP agent for cross-layer dispatch tests.
// Speaks newline-delimited JSON-RPC 2.0 (ACP v1) over stdio and appends a JSONL
// audit log to the file given in argv[0]. Never touches network or real accounts.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

void main(List<String> args) {
  if (args.isEmpty) exit(64);
  final fixture = _FixtureAgent(File(args.first));
  fixture.run();
}

class _FixtureAgent {
  _FixtureAgent(this.logFile);

  final File logFile;
  int _nextRequestId = 500;
  int _promptCounter = 0;
  String? _sessionId;
  bool _cancelRequested = false;
  final Map<int, Completer<Map<String, dynamic>>> _pending = {};
  Future<void> _writeChain = Future<void>.value();

  void run() {
    _log(<String, dynamic>{
      'event': 'process_start',
      'pid': pid,
      'processCwd': Directory.current.path,
    });
    stdin
        .transform(const Utf8Decoder())
        .transform(const LineSplitter())
        .listen(_handleLine, onDone: () => exit(0));
  }

  void _log(Map<String, dynamic> entry) {
    entry['pid'] = pid;
    logFile.writeAsStringSync(
      '${jsonEncode(entry)}\n',
      mode: FileMode.append,
      flush: true,
    );
  }

  void _send(Map<String, dynamic> message) {
    final data = '${jsonEncode(message)}\n';
    _writeChain = _writeChain.then((_) async {
      stdout.write(data);
      await stdout.flush();
    });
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

  void _sendChunk(String text, String messageId) {
    _sendUpdate(<String, dynamic>{
      'sessionUpdate': 'agent_message_chunk',
      'messageId': messageId,
      'content': <String, dynamic>{'type': 'text', 'text': text},
    });
  }

  Future<Map<String, dynamic>> _request(
    String method,
    Map<String, dynamic> params,
  ) {
    final id = ++_nextRequestId;
    final completer = Completer<Map<String, dynamic>>();
    _pending[id] = completer;
    _send(<String, dynamic>{
      'jsonrpc': '2.0',
      'id': id,
      'method': method,
      'params': params,
    });
    return completer.future;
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
    final message = decoded.map((k, v) => MapEntry(k.toString(), v));
    final method = message['method'];
    final id = message['id'];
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
      if (pending == null || pending.isCompleted) return;
      final error = message['error'];
      if (error is Map) {
        pending.completeError(StateError(error.toString()));
      } else {
        final result = message['result'];
        pending.complete(
          result is Map
              ? result.map((k, v) => MapEntry(k.toString(), v))
              : <String, dynamic>{},
        );
      }
    }
  }

  void _handleNotification(String method, Object? rawParams) {
    if (method == 'session/cancel') {
      _cancelRequested = true;
      final params = rawParams is Map
          ? rawParams.map((k, v) => MapEntry(k.toString(), v))
          : <String, dynamic>{};
      _log(<String, dynamic>{
        'event': 'session_cancel',
        'sessionId': params['sessionId'],
      });
    }
  }

  Future<void> _handleRequest(
    Object id,
    String method,
    Object? rawParams,
  ) async {
    final params = rawParams is Map
        ? rawParams.map((k, v) => MapEntry(k.toString(), v))
        : <String, dynamic>{};
    switch (method) {
      case 'initialize':
        _respond(id, <String, dynamic>{
          'protocolVersion': 1,
          'agentCapabilities': <String, dynamic>{
            'sessionCapabilities': <String, dynamic>{
              'close': <String, dynamic>{},
            },
          },
          'agentInfo': <String, dynamic>{
            'name': 'dispatch-fixture-agent',
            'version': '1.0',
          },
        });
        return;
      case 'session/new':
        _sessionId = 'fixture-sess-$pid';
        _log(<String, dynamic>{
          'event': 'session_new',
          'sessionId': _sessionId,
          'sessionNewCwd': params['cwd'],
          'processCwd': Directory.current.path,
        });
        _respond(id, <String, dynamic>{'sessionId': _sessionId});
        return;
      case 'session/close':
        _log(<String, dynamic>{
          'event': 'session_close',
          'sessionId': params['sessionId'],
        });
        _respond(id, <String, dynamic>{});
        return;
      case 'session/prompt':
        await _handlePrompt(id, params);
        return;
      default:
        _respondError(id, -32601, 'Method not found: $method');
    }
  }

  Future<void> _handlePrompt(Object id, Map<String, dynamic> params) async {
    final rawPrompt = params['prompt'];
    final promptText = rawPrompt is List && rawPrompt.isNotEmpty
        ? ((rawPrompt.first as Map?)?['text']?.toString() ?? '')
        : '';
    final count = ++_promptCounter;
    _log(<String, dynamic>{
      'event': 'session_prompt',
      'sessionId': params['sessionId'],
      'promptIndex': count,
      'prompt': promptText,
    });

    final messageId = 'fixture-msg-$pid-$count';

    if (promptText.contains('[CRASH]')) {
      stderr.writeln('fixture crashing intentionally');
      exit(4);
    }

    if (promptText.contains('[RPC_ERROR]')) {
      _sendChunk('RPC_ERROR_BEFORE_FAIL', messageId);
      _respondError(id, -32000, '模拟 Agent 业务失败');
      _log(<String, dynamic>{
        'event': 'prompt_done',
        'sessionId': _sessionId,
        'outcome': 'rpc_error',
      });
      return;
    }

    if (promptText.contains('[PERMISSION]')) {
      final toolCallId = 'call-$pid-$count';
      _sendUpdate(<String, dynamic>{
        'sessionUpdate': 'tool_call',
        'toolCallId': toolCallId,
        'title': '审批-$promptText',
        'kind': 'execute',
        'status': 'pending',
      });
      final outcome =
          await _request('session/request_permission', <String, dynamic>{
            'sessionId': _sessionId,
            'toolCall': <String, dynamic>{
              'toolCallId': toolCallId,
              'title': '审批-$promptText',
              'kind': 'execute',
            },
            'options': <Map<String, dynamic>>[
              <String, dynamic>{
                'optionId': 'allow-once',
                'name': '允许一次',
                'kind': 'allow_once',
              },
              <String, dynamic>{
                'optionId': 'reject-once',
                'name': '拒绝一次',
                'kind': 'reject_once',
              },
            ],
          }).timeout(
            const Duration(seconds: 25),
            onTimeout: () => <String, dynamic>{
              'outcome': <String, dynamic>{'outcome': 'cancelled'},
            },
          );
      final outcomeMap = outcome['outcome'] is Map
          ? (outcome['outcome'] as Map).map((k, v) => MapEntry(k.toString(), v))
          : <String, dynamic>{};
      final tag = outcomeMap['outcome'] == 'selected'
          ? outcomeMap['optionId'].toString()
          : 'cancelled';
      _log(<String, dynamic>{
        'event': 'permission_outcome',
        'sessionId': _sessionId,
        'result': tag,
      });
      _sendChunk('PERMISSION_RESULT:$tag', messageId);
      final stopReason = tag == 'allow-once' ? 'end_turn' : 'cancelled';
      _respond(id, <String, dynamic>{'stopReason': stopReason});
      _log(<String, dynamic>{
        'event': 'prompt_done',
        'sessionId': _sessionId,
        'outcome': stopReason,
      });
      return;
    }

    if (promptText.contains('[HOLD]')) {
      _sendChunk('HOLD_STARTED', messageId);
      final deadline = DateTime.now().add(const Duration(seconds: 25));
      while (!_cancelRequested && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      final stopReason = _cancelRequested ? 'cancelled' : 'end_turn';
      _sendChunk('HOLD_ENDED:$stopReason', messageId);
      _respond(id, <String, dynamic>{'stopReason': stopReason});
      _log(<String, dynamic>{
        'event': 'prompt_done',
        'sessionId': _sessionId,
        'outcome': stopReason,
      });
      return;
    }

    _sendChunk('ECHO_CWD=${Directory.current.path}\n$promptText', messageId);
    await Future<void>.delayed(const Duration(milliseconds: 220));
    _respond(id, <String, dynamic>{'stopReason': 'end_turn'});
    _log(<String, dynamic>{
      'event': 'prompt_done',
      'sessionId': _sessionId,
      'outcome': 'end_turn',
    });
  }
}
