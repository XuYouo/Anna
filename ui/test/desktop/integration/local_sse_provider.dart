import 'dart:convert';
import 'dart:io';

/// A loopback model endpoint. Only model responses are simulated; the host,
/// adapter, CLI, session files and stdio transport are all exercised as shipped.
class LocalSseProvider {
  LocalSseProvider._(this.server) {
    server.listen(_respond);
  }
  static Future<LocalSseProvider> start() async => LocalSseProvider._(
    await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
  );

  final HttpServer server;
  final requests = <({String path, Map<String, dynamic> body, String? auth})>[];
  String get address => 'http://127.0.0.1:${server.port}';
  static const answer = 'test-reply-来自本机';
  static const title = '本机会话验证';
  static const suggestion = '运行测试并汇总结果';
  bool reject = false;
  Future<void> Function(Map<String, dynamic> body)? beforeResponse;
  ({String name, Map<String, dynamic> arguments})? Function(
    Map<String, dynamic> body,
  )?
  toolCall;
  Future<void> close() => server.close(force: true);

  Future<void> _respond(HttpRequest request) async {
    final path = request.uri.path;
    final output = request.response;
    try {
      final raw = await utf8.decoder.bind(request).join();
      final body = raw.isNotEmpty
          ? jsonDecode(raw) as Map<String, dynamic>
          : <String, dynamic>{};
      final auth =
          request.headers.value('x-api-key') ??
          request.headers.value('authorization');
      requests.add((path: path, body: body, auth: auth));
      output.headers.contentType = ContentType.json;
      final index = requests.length;
      final model = body['model'] ?? 'local';
      await beforeResponse?.call(body);
      if (reject) {
        output.statusCode = 401;
        output.write(
          jsonEncode({
            'error': {
              'message': 'Local test rejected',
              'type': 'authentication_error',
            },
          }),
        );
        return;
      }
      if (path.endsWith('/models')) {
        output.write(
          jsonEncode({
            'object': 'list',
            'data': [
              {'id': 'local', 'object': 'model'},
            ],
          }),
        );
      } else if (path.endsWith('/count_tokens')) {
        output.write('{"input_tokens": 19}');
      } else if (path.endsWith('/messages')) {
        final initial = {
          'id': 'msg_$index',
          'type': 'message',
          'role': 'assistant',
          'model': model,
          'content': [],
          'stop_reason': null,
          'stop_sequence': null,
          'usage': {
            'input_tokens': 19,
            'output_tokens': 0,
            'cache_creation_input_tokens': 1,
            'cache_read_input_tokens': 0,
            'cache_creation': {
              'ephemeral_5m_input_tokens': 1,
              'ephemeral_1h_input_tokens': 0,
            },
          },
        };
        if (body['stream'] != true) {
          output.write(
            jsonEncode({
              ...initial,
              'content': [
                {'type': 'text', 'text': answer},
              ],
              'stop_reason': 'end_turn',
              'usage': {'input_tokens': 19, 'output_tokens': 8},
            }),
          );
          return;
        }
        output.headers.contentType = ContentType(
          'text',
          'event-stream',
          charset: 'utf-8',
        );
        final emit = _emitter(output);
        final call = toolCall?.call(body);
        emit('message_start', {'message': initial});
        emit('content_block_start', {
          'index': 0,
          'content_block': call == null
              ? {'type': 'text', 'text': ''}
              : {
                  'type': 'tool_use',
                  'id': 'toolu_$index',
                  'name': call.name,
                  'input': {},
                },
        });
        if (call != null) {
          emit('content_block_delta', {
            'index': 0,
            'delta': {
              'type': 'input_json_delta',
              'partial_json': jsonEncode(call.arguments),
            },
          });
        } else {
          for (final part in ['test-reply-', '来自本机']) {
            emit('content_block_delta', {
              'index': 0,
              'delta': {'type': 'text_delta', 'text': part},
            });
            await output.flush();
          }
        }
        emit('content_block_stop', {'index': 0});
        emit('message_delta', {
          'delta': {
            'stop_reason': call == null ? 'end_turn' : 'tool_use',
            'stop_sequence': null,
          },
          'usage': {'output_tokens': 8},
        });
        emit('message_stop', {});
      } else if (path.endsWith('/responses')) {
        final reply = switch (raw) {
          _ when raw.contains('suggested next user message') => jsonEncode({
            'suggestion': suggestion,
          }),
          _ when raw.contains('very short title for a conversation') =>
            jsonEncode({'title': title}),
          _ => answer,
        };
        output.headers.contentType = ContentType(
          'text',
          'event-stream',
          charset: 'utf-8',
        );
        final emit = _emitter(output, sequence: true);
        final initial = {
          'id': 'resp_$index',
          'object': 'response',
          'model': model,
          'created_at': 1700000000,
          'status': 'in_progress',
          'output': [],
          'error': null,
          'incomplete_details': null,
        };
        final message = {
          'id': 'msg_$index',
          'role': 'assistant',
          'type': 'message',
          'content': [],
          'status': 'in_progress',
        };
        final part = {'type': 'output_text', 'text': '', 'annotations': []};
        final routing = {
          'item_id': 'msg_$index',
          'output_index': 0,
          'content_index': 0,
        };
        final finished = {
          ...message,
          'content': [
            {...part, 'text': reply},
          ],
          'status': 'completed',
        };
        emit('response.created', {'response': initial});
        emit('response.in_progress', {'response': initial});
        final call = reply == answer ? toolCall?.call(body) : null;
        if (call != null) {
          final args = jsonEncode(call.arguments);
          final item = {
            'type': 'function_call',
            'id': 'fc_$index',
            'call_id': 'call_$index',
            'name': call.name.split('.').last,
            if (call.name.contains('.'))
              'namespace': call.name.split('.').first,
            'arguments': '',
            'status': 'in_progress',
          };
          final addr = {'item_id': 'fc_$index', 'output_index': 0};
          final done = {...item, 'status': 'completed', 'arguments': args};
          emit('response.output_item.added', {'output_index': 0, 'item': item});
          emit('response.function_call_arguments.delta', {
            ...addr,
            'delta': args,
          });
          emit('response.function_call_arguments.done', {
            ...addr,
            'arguments': args,
            'name': call.name,
          });
          emit('response.output_item.done', {'output_index': 0, 'item': done});
          emit('response.completed', {
            'response': {
              ...initial,
              'status': 'completed',
              'output': [done],
            },
          });
          return;
        }
        emit('response.output_item.added', {
          'output_index': 0,
          'item': message,
        });
        emit('response.content_part.added', {...routing, 'part': part});
        for (final text
            in reply == answer ? ['test-reply-', '来自本机'] : [reply]) {
          emit('response.output_text.delta', {...routing, 'delta': text});
          await output.flush();
        }
        emit('response.output_text.done', {...routing, 'text': reply});
        emit('response.content_part.done', {
          ...routing,
          'part': {...part, 'text': reply},
        });
        emit('response.output_item.done', {
          'output_index': 0,
          'item': finished,
        });
        emit('response.completed', {
          'response': {
            ...initial,
            'status': 'completed',
            'output': [finished],
            'usage': {
              'input_tokens': 19,
              'output_tokens': 8,
              'total_tokens': 27,
              'input_tokens_details': {'cached_tokens': 0},
              'output_tokens_details': {'reasoning_tokens': 0},
            },
          },
        });
      } else {
        output.statusCode = 404;
        output.write('{"error":{"message":"Unhandled test request"}}');
      }
    } on SocketException {
      // A cancellation can abort the response mid-stream.
    } finally {
      await output.close();
    }
  }

  void Function(String, Map<String, dynamic>) _emitter(
    HttpResponse output, {
    bool sequence = false,
  }) {
    var n = 0;
    return (name, fields) {
      final data = {
        'type': name,
        if (sequence) 'sequence_number': n++,
        ...fields,
      };
      output.write('event: $name\ndata: ${jsonEncode(data)}\n\n');
    };
  }
}
