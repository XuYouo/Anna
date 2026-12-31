import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ui/chat/cards/agent_tool_summary_card.dart';
import 'package:ui/chat/cards/agent_tool_transcript.dart';
import 'package:ui/l10n/legacy_text_localizer.dart';
import 'package:ui/models/chat_message_model.dart';

void main() {
  setUp(() => LegacyTextLocalizer.setResolvedLocale(const Locale('zh')));
  tearDown(LegacyTextLocalizer.clearResolvedLocale);

  Future<void> open(
    WidgetTester tester,
    List<ChatMessageModel> messages,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              for (final message in messages)
                AgentToolSummaryCard(cardData: message.cardData!),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final firstCard = find.byType(AgentToolSummaryCard).first;
    final title = find.descendant(
      of: firstCard,
      matching: find.byKey(const ValueKey('inline-file-diff-title-toggle')),
    );
    await tester.tap(
      title.evaluate().isNotEmpty
          ? title
          : find
                .descendant(of: firstCard, matching: find.byType(InkWell))
                .first,
    );
    await tester.pumpAndSettle();
  }

  testWidgets('tool card opens only its own transcript', (tester) async {
    final messages = [
      ChatMessageModel.cardMessage({
        'type': 'agent_tool_summary',
        'status': 'success',
        'toolType': 'terminal',
        'toolName': 'terminal_execute',
        'toolTitle': '查看日志',
        'summary': '终端执行完成',
        'argsJson': jsonEncode({
          'command': 'tail -n 2 app.log',
          'workingDirectory': '/workspace',
        }),
        'terminalOutput': 'line 1\nline 2',
      }),
      ChatMessageModel.cardMessage({
        'type': 'agent_tool_summary',
        'status': 'success',
        'toolType': 'browser',
        'toolName': 'browser_use',
        'toolTitle': '打开官网',
        'summary': '页面已加载',
        'argsJson': jsonEncode({'url': 'https://omnimind.ai'}),
      }),
    ];

    await open(tester, messages);
    final sheet = find.byKey(kAgentToolDetailSheetKey);

    expect(
      find.descendant(of: sheet, matching: find.text('查看日志')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: sheet,
        matching: find.textContaining('tail -n 2 app.log', findRichText: true),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: sheet,
        matching: find.textContaining('line 2', findRichText: true),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(of: sheet, matching: find.text('打开官网')),
      findsNothing,
    );
    expect(
      find.descendant(of: sheet, matching: find.text('页面已加载')),
      findsNothing,
    );
    expect(find.byIcon(Icons.close_rounded), findsNothing);
    expect(
      find.descendant(of: sheet, matching: find.text('终端')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: sheet, matching: find.text('成功')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: sheet, matching: find.textContaining('终端 · 成功')),
      findsNothing,
    );
  });

  testWidgets('Claude tool detail hides legacy Codex command namespace', (
    tester,
  ) async {
    final messages = [
      ChatMessageModel.cardMessage({
        'type': 'agent_tool_summary',
        'uiStyle': 'codex_tool',
        'agentId': 'claude-code-acp',
        'agentName': 'Claude Code',
        'status': 'success',
        'toolType': 'workspace',
        'toolName': 'codex.tool',
        'toolTitle': 'Read settings.json',
        'summary': '读取完成',
        'argsJson': jsonEncode({
          'id': 'tool-call-42',
          'path': '/root/.claude/settings.json',
        }),
        'resultPreviewJson': jsonEncode({'status': 'ok'}),
      }),
    ];

    await open(tester, messages);
    final sheet = find.byKey(kAgentToolDetailSheetKey);
    expect(sheet, findsOneWidget);
    expect(
      find.descendant(
        of: sheet,
        matching: find.textContaining(
          'Claude Code · Read settings.json',
          findRichText: true,
        ),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: sheet,
        matching: find.textContaining('codex.tool', findRichText: true),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: sheet,
        matching: find.textContaining('--id', findRichText: true),
      ),
      findsNothing,
    );
  });

  testWidgets('timeout detail sheet render dedicated status', (tester) async {
    final messages = [
      ChatMessageModel.cardMessage({
        'type': 'agent_tool_summary',
        'status': 'timeout',
        'toolType': 'terminal',
        'toolName': 'terminal_execute',
        'toolTitle': '等待超时',
        'summary': '终端命令等待超时，可能仍在后台继续运行。',
        'argsJson': jsonEncode({
          'command': 'sleep 10',
          'workingDirectory': '/workspace',
        }),
        'terminalOutput': 'still running',
      }),
    ];

    await open(tester, messages);
    final sheet = find.byKey(kAgentToolDetailSheetKey);

    expect(
      find.descendant(of: sheet, matching: find.text('超时')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: sheet,
        matching: find.textContaining('sleep 10', findRichText: true),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: sheet,
        matching: find.textContaining('still running', findRichText: true),
      ),
      findsOneWidget,
    );
  });
}
