import 'dart:convert';
import 'dart:io';

/// A request observed by the loopback OpenAI-compatible mock Provider.
class MockOpenCodeRequest {
  final String path;
  final Map<String, dynamic> body;
  final List<Map<String, dynamic>> messages;
  final String? systemPrompt;

  const MockOpenCodeRequest({
    required this.path,
    required this.body,
    required this.messages,
    required this.systemPrompt,
  });

  String get model => body['model']?.toString() ?? '';

  bool get isTitleRequest {
    final system = systemPrompt ?? '';
    return system.contains('You name conversations') ||
        lastUserText?.startsWith('You name conversations.') == true ||
        system.contains('Reply with a title');
  }

  String? get lastUserText {
    for (final message in messages.reversed) {
      if (message['role']?.toString() != 'user') continue;
      return _contentText(message['content']);
    }
    return null;
  }

  List<String> get userTexts {
    final result = <String>[];
    for (final message in messages) {
      if (message['role']?.toString() != 'user') continue;
      final text = _contentText(message['content']);
      if (text != null && text.isNotEmpty) result.add(text);
    }
    return result;
  }

  static String? _contentText(Object? content) {
    if (content == null) return null;
    if (content is String) return content;
    if (content is List) {
      final buffer = StringBuffer();
      for (final part in content) {
        if (part is Map) {
          final text = part['text'];
          if (text != null) buffer.write(text);
        } else if (part is String) {
          buffer.write(part);
        }
      }
      return buffer.toString();
    }
    return content.toString();
  }
}

/// In-test OpenAI-compatible Provider bound to loopback only.
///
/// It never talks to a real model, needs no credential, and answers both
/// streamed and non-streamed chat completions. The reply deliberately streamed
/// in two text chunks so the test proves real ACP streaming projection rather
/// than a single canned payload.
class MockOpenCodeProvider {
  static const String replyPrefix = 'MOCK_ACP_REPLY';
  static const String titleReply = 'Mock E2E Session';

  final HttpServer _server;
  final List<MockOpenCodeRequest> requests = <MockOpenCodeRequest>[];
  int _replyCounter = 0;
  ({String text, int inputTokens}) Function(int index)? chatReply;
  ({String name, Map<String, dynamic> input})? Function(
    MockOpenCodeRequest request,
  )?
  toolRequest;
  Object? _handlerError;

  MockOpenCodeProvider._(this._server);

  static Future<MockOpenCodeProvider> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final provider = MockOpenCodeProvider._(server);
    server.listen(
      provider._handle,
      onError: (Object error) {
        provider._handlerError = error;
      },
    );
    return provider;
  }

  Uri get baseUri => Uri.parse('http://127.0.0.1:${_server.port}/v1');

  int get port => _server.port;

  List<MockOpenCodeRequest> get chatRequests =>
      requests.where((request) => !request.isTitleRequest).toList();

  List<MockOpenCodeRequest> get titleRequests =>
      requests.where((request) => request.isTitleRequest).toList();

  Object? get handlerError => _handlerError;

  Future<void> close() async {
    await _server.close(force: true);
  }

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    try {
      final path = request.uri.path;
      final isChatCompletion =
          request.method == 'POST' && path.endsWith('/chat/completions');
      if (!isChatCompletion) {
        response.statusCode = HttpStatus.notFound;
        response.headers.contentType = ContentType.json;
        response.write(
          jsonEncode(<String, Object?>{
            'error': <String, Object?>{
              'message':
                  'Mock Provider does not handle ${request.method} $path',
            },
          }),
        );
        await response.close();
        return;
      }

      final rawBody = await utf8.decoder.bind(request).join();
      final decoded = jsonDecode(rawBody);
      final body = decoded is Map
          ? decoded.map((key, value) => MapEntry(key.toString(), value))
          : <String, dynamic>{};

      final messages = <Map<String, dynamic>>[
        for (final item in (body['messages'] as List?) ?? const <Object?>[])
          if (item is Map)
            item.map((key, value) => MapEntry(key.toString(), value)),
      ];
      final systemPrompt = _systemPromptOf(messages);
      final record = MockOpenCodeRequest(
        path: path,
        body: body,
        messages: messages,
        systemPrompt: systemPrompt,
      );
      requests.add(record);
      final tool = record.isTitleRequest ? null : toolRequest?.call(record);
      if (tool != null) {
        final delta = {
          'role': 'assistant',
          'tool_calls': [
            {
              'index': 0,
              'id': 'call_${requests.length}',
              'type': 'function',
              'function': {
                'name': tool.name,
                'arguments': jsonEncode(tool.input),
              },
            },
          ],
        };
        final chunks = [
          for (final last in [false, true])
            {
              'id': 'mock-action-${requests.length}',
              'object': 'chat.completion.chunk',
              'created': 1,
              'model': record.model,
              'choices': [
                {
                  'index': 0,
                  'delta': last ? {} : delta,
                  'finish_reason': last ? 'tool_calls' : null,
                },
              ],
            },
        ];
        response.statusCode = 200;
        response.headers.set(
          HttpHeaders.contentTypeHeader,
          'text/event-stream',
        );
        for (final chunk in chunks) {
          response.write('data: ${jsonEncode(chunk)}\n\n');
        }
        response.write('data: [DONE]\n\n');
        await response.close();
        return;
      }

      final String text;
      var inputTokens = 2;
      if (record.isTitleRequest) {
        text = titleReply;
      } else {
        _replyCounter += 1;
        final prompt = (record.lastUserText ?? '').trim();
        final reply = chatReply?.call(_replyCounter);
        inputTokens = reply?.inputTokens ?? inputTokens;
        text = reply?.text ?? '$replyPrefix #$_replyCounter: $prompt';
      }

      final model = record.model.isEmpty ? 'mock-model' : record.model;
      if (body['stream'] == true) {
        await _writeStreamingReply(
          response,
          model: model,
          text: text,
          inputTokens: inputTokens,
        );
      } else {
        await _writeJsonReply(
          response,
          model: model,
          text: text,
          inputTokens: inputTokens,
        );
      }
    } catch (error, stackTrace) {
      _handlerError = '$error\n$stackTrace';
      try {
        response.statusCode = HttpStatus.internalServerError;
        response.headers.contentType = ContentType.json;
        response.write(
          jsonEncode(<String, Object?>{
            'error': <String, Object?>{
              'message': 'Mock Provider failed: $error',
            },
          }),
        );
        await response.close();
      } catch (_) {
        // The client may already have disconnected.
      }
    }
  }

  Future<void> _writeJsonReply(
    HttpResponse response, {
    required String model,
    required String text,
    required int inputTokens,
  }) async {
    final payload = <String, Object?>{
      'id': 'chatcmpl-mock',
      'object': 'chat.completion',
      'created': 1,
      'model': model,
      'choices': <Object?>[
        <String, Object?>{
          'index': 0,
          'message': <String, Object?>{'role': 'assistant', 'content': text},
          'finish_reason': 'stop',
        },
      ],
      'usage': <String, Object?>{
        'prompt_tokens': inputTokens,
        'completion_tokens': 2,
        'total_tokens': inputTokens + 2,
      },
    };
    final bytes = utf8.encode(jsonEncode(payload));
    response.statusCode = HttpStatus.ok;
    response.headers.contentType = ContentType.json;
    response.headers.contentLength = bytes.length;
    response.add(bytes);
    await response.close();
  }

  Future<void> _writeStreamingReply(
    HttpResponse response, {
    required String model,
    required String text,
    required int inputTokens,
  }) async {
    final splitAt = text.length <= 1 ? text.length : (text.length / 2).ceil();
    final first = text.substring(0, splitAt);
    final second = text.substring(splitAt);
    final chunks = <Map<String, Object?>>[
      <String, Object?>{
        'id': 'chatcmpl-mock',
        'object': 'chat.completion.chunk',
        'created': 1,
        'model': model,
        'choices': <Object?>[
          <String, Object?>{
            'index': 0,
            'delta': <String, Object?>{'role': 'assistant', 'content': first},
            'finish_reason': null,
          },
        ],
      },
      if (second.isNotEmpty)
        <String, Object?>{
          'id': 'chatcmpl-mock',
          'object': 'chat.completion.chunk',
          'created': 1,
          'model': model,
          'choices': <Object?>[
            <String, Object?>{
              'index': 0,
              'delta': <String, Object?>{'content': second},
              'finish_reason': null,
            },
          ],
        },
      <String, Object?>{
        'id': 'chatcmpl-mock',
        'object': 'chat.completion.chunk',
        'created': 1,
        'model': model,
        'choices': <Object?>[
          <String, Object?>{
            'index': 0,
            'delta': <String, Object?>{},
            'finish_reason': 'stop',
          },
        ],
        'usage': <String, Object?>{
          'prompt_tokens': inputTokens,
          'completion_tokens': 2,
          'total_tokens': inputTokens + 2,
        },
      },
    ];

    final buffer = StringBuffer();
    for (final chunk in chunks) {
      buffer
        ..write('data: ')
        ..write(jsonEncode(chunk))
        ..write('\n\n');
    }
    buffer.write('data: [DONE]\n\n');
    final bytes = utf8.encode(buffer.toString());
    response.statusCode = HttpStatus.ok;
    response.headers.set(HttpHeaders.contentTypeHeader, 'text/event-stream');
    response.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
    response.headers.contentLength = bytes.length;
    response.add(bytes);
    await response.close();
  }

  static String? _systemPromptOf(List<Map<String, dynamic>> messages) {
    for (final message in messages) {
      if (message['role']?.toString() != 'system') continue;
      final content = message['content'];
      if (content is String) return content;
      if (content is List) {
        return content
            .whereType<Map>()
            .map((part) => part['text']?.toString() ?? '')
            .join();
      }
      return content?.toString();
    }
    return null;
  }
}
