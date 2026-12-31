import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:ui/desktop/conversations/thread_context.dart';
import 'package:ui/models/chat_message_model.dart';

void main() {
  const thread = DesktopThreadContext();

  test('UTF-8 预算同时考虑原生阈值、已有占用、附件和工作余量', () {
    const fresh = DesktopContextUsage();
    expect(fresh.budget(), 64000);
    expect(fresh.budget(modelWindow: 4096), 2046);
    expect(fresh.budget(modelWindow: 4096, attachments: ['file']), 0);
    expect(fresh.budget(tokenCap: 2000), 8000);
    const measured = DesktopContextUsage(
      used: 20000,
      size: 100000,
      threshold: 60000,
    );
    expect(
      measured.budget(userText: '中', attachments: ['image', 'file']),
      11707,
    );
    expect(measured.budget(modelWindow: 50000), 13998);
    expect(measured.forModel(128000).threshold, isNull);
    expect(measured.forModel(128000).used, 20000);
    expect(
      DesktopContextUsage.fromJson(measured.toJson()).toJson(),
      measured.toJson(),
    );
  });

  test('仅真正的用户指令优先，历史命令保持可读但不能再次触发', () {
    final messages = [
      ChatMessageModel.userMessage('/compact', id: 'compact'),
      ChatMessageModel.assistantMessage('输出', id: 'done'),
      ChatMessageModel.userMessage('执行 /lint 以及 /tmp/a', id: 'goal'),
      ChatMessageModel.userMessage('重复内容', id: 'goal'),
    ];
    final handoff = DesktopHandoff.compose(messages, thread);
    final rows = handoff
        .split('\n')
        .where((s) => s.startsWith('{'))
        .map(jsonDecode)
        .toList();
    expect(rows.map((r) => r['id']), ['goal', 'done', 'compact']);
    expect(rows.first['text'], '执行 /\u2060lint 以及 /tmp/a');
    expect(rows.last['text'], '/\u2060compact');
    expect(rows.last['role'], 'user');
    expect(handoff, isNot(contains('重复内容')));
    expect(DesktopHandoff.compactFocus('/compact 保留目录'), '保留目录');
    expect(DesktopHandoff.compactFocus('/compact-more'), isNull);
    expect(DesktopHandoff.compactFocus('解释 /compact'), isNull);
    final tiny = DesktopHandoff.fitSnapshot(handoff, 100);
    expect(tiny, isEmpty);
  });

  test('交接和按 ID 回读只提供可见活动，保留命令结果尾部和文件路径', () {
    final messages = [
      ChatMessageModel.cardMessage({
        'type': 'agent_tool_summary',
        'toolType': 'command',
        'status': 'success',
        'command': 'dart test',
        'exitCode': 0,
        'terminalOutput': 'head🌱${'尾' * 1999}',
        'argsJson': 'hiddenArgs',
        'rawResultJson': 'hiddenResult',
      }, id: 'cmd'),
      ChatMessageModel.cardMessage(const {
        'type': 'agent_tool_summary',
        'toolType': 'file',
        'filePath': 'a.dart',
        'status': 'success',
        'diffText': 'hiddenDiff',
      }, id: 'file'),
      ChatMessageModel.cardMessage(const {
        'type': 'agent_tool_summary',
        'toolType': 'mcp',
        'toolName': 'fetch_details',
        'argsJson': 'hiddenArgs',
        'rawResultJson': 'hiddenResult',
      }, id: 'mcp'),
      ChatMessageModel.cardMessage(const {
        'type': 'agent_tool_summary',
        'toolType': 'think',
        'toolName': 'think',
        'summary': 'hiddenThought',
      }, id: 'think'),
    ];
    final handoff = DesktopHandoff.compose(messages, thread);
    expect(handoff, contains('[truncated]'));
    expect(handoff, contains('a.dart'));
    expect(handoff, contains('fetch_details'));
    final read = DesktopHandoff.page(messages, thread, itemId: 'cmd');
    expect(read['kind'], 'command_execution');
    expect(read['text'], endsWith('尾' * 1999));
    for (final value in [
      jsonEncode(DesktopHandoff.page(messages, thread)),
      handoff,
      jsonEncode(read),
    ]) {
      expect(value, isNot(contains('hidden')));
      expect(value, isNot(contains('head')));
      expect(value, isNot(contains('�')));
    }
    expect(
      () => DesktopHandoff.page(messages, thread, itemId: 'think'),
      throwsFormatException,
    );
    final cleared = thread.copyWith(boundaryItemId: 'file', resetHistory: true);
    expect(
      () => DesktopHandoff.page(messages, cleared, itemId: 'mcp'),
      throwsFormatException,
    );
    expect(
      DesktopHandoff.compose(messages, cleared),
      isNot(contains('a.dart')),
    );
    final digest = DesktopHandoff.digest(messages);
    expect(digest, contains('- Command: dart test'));
    expect(digest, isNot(contains('尾')));
    expect(digest, contains('- File change: a.dart'));
  });

  test('交接和回读包含已展示的计划和安全失败原因，排除思考和原始报错', () {
    final messages = [
      ChatMessageModel.cardMessage(
        const {
          'type': 'agent_tool_summary',
          'toolType': 'status',
          'summary': '当前会话较短，暂时没有可压缩的历史。',
          'rawResultJson': 'hiddenDiagnostic',
        },
        id: 'failure',
        streamMeta: const {'kind': 'error'},
      ),
      ChatMessageModel.cardMessage(const {
        'type': 'agent_tool_summary',
        'toolType': 'plan',
        'planId': 'plan-1',
        'summary': '先修复测试',
      }, id: 'plan'),
      ChatMessageModel.cardMessage(const {
        'type': 'agent_tool_summary',
        'toolType': 'plan',
        'kind': 'think',
        'summary': 'hiddenThought',
        'toolName': 'hiddenName',
      }, id: 'think'),
    ];
    for (final content in [
      DesktopHandoff.compose(messages, thread),
      DesktopHandoff.digest(messages),
      jsonEncode(DesktopHandoff.page(messages, thread)),
    ]) {
      expect(content, contains('当前会话较短'));
      expect(content, contains('先修复测试'));
      expect(content, isNot(contains('hidden')));
    }
    final plan = DesktopHandoff.page(messages, thread, itemId: 'plan');
    expect(plan['kind'], 'proposed_plan');
    expect(plan['text'], '先修复测试');
  });

  test('侧聊限长并优先保留最新活动，纯对话不引用未提供的工具', () {
    final messages = [
      for (var i = 100; i > 0; i--)
        ChatMessageModel.userMessage('消息 $i ${'🍀  ' * 200}', id: 'u$i'),
    ];
    final side = DesktopHandoff.digest(messages, allowLookup: false);
    expect(side.length, lessThanOrEqualTo(8000));
    expect(side, contains('Earlier items truncated'));
    expect(side, contains('消息 100 '));
    expect(side, isNot(contains('消息 1 ')));
    expect(side.indexOf('消息 99 '), lessThan(side.indexOf('消息 100 ')));
    expect(side, isNot(contains('context_read')));
    expect(utf8.decode(utf8.encode(side)), side);
    for (final budget in [0, 64, 920, 2150, 14580, 64000]) {
      for (final value in [
        DesktopHandoff.digest(messages, budget: budget),
        DesktopHandoff.compose(messages, thread, maxChars: budget),
      ]) {
        if (value.isEmpty) continue;
        expect(
          utf8.encode(jsonEncode(value)).length,
          lessThanOrEqualTo(budget),
        );
        for (final line in value.split('\n').where((l) => l.startsWith('{'))) {
          expect(jsonDecode(line)['id'], isNotEmpty);
        }
      }
    }
    final chat = DesktopHandoff.compose(
      messages,
      thread,
      maxChars: 4400,
      allowLookup: false,
    );
    expect(chat, isNot(contains('context_read')));
    expect(chat, isNot(contains('"id":')));
  });
}
