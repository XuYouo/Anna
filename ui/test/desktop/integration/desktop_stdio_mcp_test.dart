import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ui/desktop/tools/desktop_mcp.dart';

void main() {
  final helper = Platform.environment['OMNI_DESKTOP_MCP_STDIO'];
  test('打包的 stdio 传输协商 MCP，等待子任务不阻塞并发取消，关闭后授权失效', () async {
    final waiting = Completer<void>();
    final cancelled = Completer<void>();
    final host = DesktopMcpHost((name, args) async {
      if (name == 'task_wait') {
        waiting.complete();
        await cancelled.future;
      } else if (name == 'task_cancel') {
        cancelled.complete();
      }
      return {'name': name, 'args': args};
    });
    addTearDown(host.close);
    final server = await host.open(stdioCommand: helper);
    expect(server.containsKey('url'), isFalse);
    expect(server['args'], isEmpty);
    final process = await Process.start(
      server['command'],
      [],
      environment: {
        for (final v in server['env'])
          v['name'] as String: v['value'] as String,
        'HTTP_PROXY': 'http://localhost:1',
      },
      includeParentEnvironment: false,
    );
    addTearDown(() => process.kill());
    final pending = <int, Completer<Map>>{};
    final errors = process.stderr.transform(utf8.decoder).join();
    process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) {
          final response = jsonDecode(line) as Map;
          pending.remove(response['id'])!.complete(response);
        });
    Future<Map> send(int id, String method, Map params) {
      final completion = pending[id] = Completer<Map>();
      process.stdin.writeln(
        jsonEncode({
          'jsonrpc': '2.0',
          'id': id,
          'method': method,
          'params': params,
        }),
      );
      return completion.future.timeout(const Duration(seconds: 5));
    }

    final hello = await send(1, 'initialize', {
      'protocolVersion': '2025-11-25',
      'capabilities': {},
      'clientInfo': {'name': 'local-test', 'version': '1'},
    });
    expect(hello['result']?['serverInfo']?['name'], 'omni', reason: '$hello');
    process.stdin.writeln(
      jsonEncode({'jsonrpc': '2.0', 'method': 'notifications/initialized'}),
    );
    final tools = await send(2, 'tools/list', {});
    expect(
      (tools['result']['tools'] as List).map((t) => t['name']),
      containsAll([
        'delegate_task',
        'orchestrator_capabilities',
        'task_status',
        'task_read',
        'task_send',
        'task_wait',
        'task_cancel',
      ]),
    );
    final args = {
      'task': '只读检查',
      'target': {
        'providerInstanceId': 'other',
        'options': [
          {'id': 'effort', 'value': 'high'},
        ],
      },
    };
    final spawn = await send(3, 'tools/call', {
      'name': 'delegate_task',
      'arguments': args,
    });
    expect(
      spawn['result']?['structuredContent']?['args'],
      args,
      reason: '$spawn',
    );
    final wait = send(4, 'tools/call', {
      'name': 'task_wait',
      'arguments': {'taskId': 'a'},
    });
    await waiting.future.timeout(const Duration(seconds: 4));
    final cancel = await send(5, 'tools/call', {
      'name': 'task_cancel',
      'arguments': {'taskId': 'a'},
    });
    expect(cancel['result']?['structuredContent']?['name'], 'task_cancel');
    expect((await wait)['result']?['structuredContent']?['name'], 'task_wait');
    await host.close();
    expect((await send(6, 'tools/list', {}))['error'], isNotNull);
    await process.stdin.close();
    expect(await process.exitCode.timeout(const Duration(seconds: 3)), 0);
    expect(await errors, isEmpty);
  }, skip: helper == null);
}
