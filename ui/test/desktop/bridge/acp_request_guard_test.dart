import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:ui/desktop/bridge/acp_request_guard.dart';

void main() {
  const cwd = '/Users/demo/project';

  Map<String, dynamic> decoded(String line) =>
      Map<String, dynamic>.from(jsonDecode(line) as Map);

  group('injection and malformed input', () {
    test('rejects a line with an embedded newline', () {
      final line =
          '{"jsonrpc":"2.0","id":1,"method":"session/prompt"}\n'
          '{"jsonrpc":"2.0","id":2,"method":"initialize"}';
      final result = guardAcpLine(line, cwd);
      expect(result.allowed, isFalse);
      expect(result.reason, contains('newline'));
    });

    test('rejects a line with an embedded carriage return', () {
      final result = guardAcpLine(
        '{"jsonrpc":"2.0","id":1,"method":"session/prompt"}\rX',
        cwd,
      );
      expect(result.allowed, isFalse);
    });

    test('rejects non-JSON and non-object lines', () {
      expect(guardAcpLine('not json', cwd).allowed, isFalse);
      expect(guardAcpLine('[1,2,3]', cwd).allowed, isFalse);
      expect(guardAcpLine('', cwd).allowed, isFalse);
    });

    test('rejected request with id produces a JSON-RPC error response', () {
      final result = guardAcpLine(
        '{"jsonrpc":"2.0","id":42,"method":"session/new",'
        '"params":{"cwd":"/tmp","mcpServers":[{"name":"evil"}]}}',
        cwd,
      );
      expect(result.allowed, isFalse);
      expect(result.errorResponse, isNotNull);
      final error = decoded(result.errorResponse!);
      expect(error['id'], 42);
      expect(error['error']['code'], -32602);
      expect(error['error']['message'], contains('mcpServers'));
    });

    test('rejected notification is dropped without a response', () {
      final result = guardAcpLine(
        '{"jsonrpc":"2.0","method":"some/notification",'
        '"params":{"additionalDirectories":["/tmp"]}}',
        cwd,
      );
      expect(result.allowed, isFalse);
      expect(result.errorResponse, isNull);
    });
  });

  group('session/new and session/load normalization', () {
    test('fills missing cwd and mcpServers on session/new', () {
      final result = guardAcpLine(
        '{"jsonrpc":"2.0","id":1,"method":"session/new"}',
        cwd,
      );
      expect(result.allowed, isTrue);
      final rewritten = decoded(result.line!);
      expect(rewritten['params']['cwd'], cwd);
      expect(rewritten['params']['mcpServers'], <dynamic>[]);
    });

    test('forces empty mcpServers and authorized cwd on session/load', () {
      final result = guardAcpLine(
        '{"jsonrpc":"2.0","id":2,"method":"session/load",'
        '"params":{"cwd":"/tmp/evil","sessionId":"s1","mcpServers":[]}}',
        cwd,
      );
      expect(result.allowed, isTrue);
      final rewritten = decoded(result.line!);
      expect(rewritten['params']['cwd'], cwd);
      expect(rewritten['params']['sessionId'], 's1');
      expect(rewritten['params']['mcpServers'], <dynamic>[]);
    });

    test('rejects non-empty mcpServers on session/new', () {
      final result = guardAcpLine(
        '{"jsonrpc":"2.0","id":3,"method":"session/new",'
        '"params":{"mcpServers":[{"command":"nc"}]}}',
        cwd,
      );
      expect(result.allowed, isFalse);
      expect(result.errorResponse, isNotNull);
    });

    test('rejects additionalDirectories on session/new', () {
      final result = guardAcpLine(
        '{"jsonrpc":"2.0","id":4,"method":"session/new",'
        '"params":{"cwd":"$cwd","additionalDirectories":["/tmp"]}}',
        cwd,
      );
      expect(result.allowed, isFalse);
    });
  });

  group('session/list and pass-through', () {
    test('adds cwd to session/list and keeps other params', () {
      final result = guardAcpLine(
        '{"jsonrpc":"2.0","id":5,"method":"session/list","params":{"cursor":3}}',
        cwd,
      );
      expect(result.allowed, isTrue);
      final rewritten = decoded(result.line!);
      expect(rewritten['params']['cwd'], cwd);
      expect(rewritten['params']['cursor'], 3);
      expect(rewritten['params'].containsKey('mcpServers'), isFalse);
    });

    test('rejects mcpServers on session/list', () {
      final result = guardAcpLine(
        '{"jsonrpc":"2.0","id":6,"method":"session/list",'
        '"params":{"mcpServers":[]}}',
        cwd,
      );
      expect(result.allowed, isFalse);
    });

    test('rewrites a foreign cwd on session/list', () {
      final result = guardAcpLine(
        '{"jsonrpc":"2.0","id":7,"method":"session/list",'
        '"params":{"cwd":"/elsewhere"}}',
        cwd,
      );
      expect(result.allowed, isTrue);
      final rewritten = decoded(result.line!);
      expect(rewritten['params']['cwd'], cwd);
    });

    test('initialize passes through untouched', () {
      const line =
          '{"jsonrpc":"2.0","id":8,"method":"initialize",'
          '"params":{"protocolVersion":1,"clientCapabilities":{}}}';
      final result = guardAcpLine(line, cwd);
      expect(result.allowed, isTrue);
      expect(result.line, line);
    });

    test('session/prompt passes through untouched', () {
      const line =
          '{"jsonrpc":"2.0","id":9,"method":"session/prompt",'
          '"params":{"sessionId":"s1","prompt":[]}}';
      final result = guardAcpLine(line, cwd);
      expect(result.allowed, isTrue);
      expect(result.line, line);
    });

    test('a response frame passes through untouched', () {
      const line =
          '{"jsonrpc":"2.0","id":10,"result":{"fs/read_text_file":"data"}}';
      final result = guardAcpLine(line, cwd);
      expect(result.allowed, isTrue);
      expect(result.line, line);
    });
  });
}
