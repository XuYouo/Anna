import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ui/desktop/shell/desktop_chat_link.dart';
import 'package:ui/features/home/pages/command_overlay/widgets/cards/agent_tool_transcript.dart';
import 'package:ui/widgets/chat_link_scope.dart';
import 'package:ui/widgets/streaming_text.dart';

import 'workbench_test_support.dart';

void main() {
  late Directory project;
  late File file;
  late List<Uri> launched;

  setUp(() {
    project = Directory(
      Directory.systemTemp
          .createTempSync('anna-link-')
          .resolveSymbolicLinksSync(),
    );
    file = File('${project.path}/测试 文件 #1.md')..writeAsStringSync('text');
    launched = [];
  });
  tearDown(() => project.deleteSync(recursive: true));

  Future<bool> launch(Uri uri) async {
    launched.add(uri);
    return true;
  }

  Widget reply(
    String text, {
    Future<void> Function(BuildContext, String)? onOpen,
  }) => MaterialApp(
    home: Scaffold(
      body: ChatLinkScope(
        onOpen:
            onOpen ??
            (context, href) => openDesktopChatLink(
              context,
              href,
              cwd: project.path,
              launch: launch,
            ),
        child: StreamingText(
          fullText: text,
          style: const TextStyle(fontSize: 14),
          enableMarkdown: true,
          selectable: true,
        ),
      ),
    ),
  );

  workbenchTest('打开应用链接展示实际路径，取消不会启动，确认才交给系统', (tester) async {
    final app = Directory('${project.path}/build/Release/Anna.app')
      ..createSync(recursive: true);
    final link = Link('${project.path}/install')..createSync(app.path);
    for (final path in [app.path, link.path]) {
      await tester.pumpWidget(reply('[打开新版 Anna.app]($path)'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('打开新版 Anna.app', findRichText: true).last);
      for (var i = 0; i < 50 && find.text('打开应用？').evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();
      expect(find.text('打开应用？'), findsOneWidget);
      expect(find.text(app.path), findsOneWidget);
      expect(launched, isEmpty);
      await tester.tap(find.text(path == app.path ? '取消' : '打开'));
      await tester.pumpAndSettle();
    }
    expect(launched, [Uri.file(app.path)]);
  });

  workbenchTest('文件、目录、相对路径和行号均按会话目录解析，支持中文和转义', (tester) async {
    await tester.pumpWidget(reply('正文'));
    final context = tester.element(find.byType(StreamingText));
    final name = Uri.encodeComponent(file.uri.pathSegments.last);
    final source = File('${project.path}/main.dart')..createSync();
    await tester.runAsync(() async {
      for (final ref in [
        './$name#L2-L3',
        '$name:12:8',
        file.uri.toString(),
        'file://localhost${file.uri.path}',
        'main.dart:88',
        project.path,
      ]) {
        await ChatLinkScope.open(context, ref);
      }
    });
    expect(launched, [
      ...List.filled(4, file.uri),
      source.uri,
      Uri.file(project.path),
    ]);
  });

  workbenchTest('普通网址、表格中的链接及代码样式的文件名均可点击', (tester) async {
    final opened = <String>[];
    for (final entry in const {
      '[官网](https://example.org/path?x=1&b=3)': '官网',
      'https://example.org/download': 'https://example.org/download',
      'http://localhost:8181/preview': 'http://localhost:8181/preview',
      'file:///tmp/file%20name.md': 'file:///tmp/file%20name.md',
      '[`main.dart`](lib/main.dart#L10)': 'main.dart',
      '[项目文件](/tmp/Anna File.md)': '项目文件',
      '[说明文件](docs/Some File.md)': '说明文件',
      '| 文件 | 操作 |\n| --- | --- |\n| 说明 | [查看](doc.md) |': '查看',
    }.entries) {
      await tester.pumpWidget(
        reply(entry.key, onOpen: (context, href) async => opened.add(href)),
      );
      await tester.pumpAndSettle();
      final finder = find.text(entry.value, findRichText: true);
      expect(finder, findsWidgets, reason: entry.key);
      final before = opened.length;
      await tester.tap(finder.last);
      await tester.pumpAndSettle();
      expect(opened.length, before + 1, reason: entry.key);
    }
    expect(opened.map(Uri.decodeFull), [
      'https://example.org/path?x=1&b=3',
      'https://example.org/download',
      'http://localhost:8181/preview',
      'file:///tmp/file name.md',
      'lib/main.dart#L10',
      '/tmp/Anna File.md',
      'docs/Some File.md',
      'doc.md',
    ]);
  });

  workbenchTest('工具详情中的文件操作保留空格和井号，沿用消息的打开方式', (tester) async {
    final opened = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ChatLinkScope(
            onOpen: (context, href) async => opened.add(href),
            child: AgentToolDetailBody(
              cardData: {
                'toolType': 'file',
                'status': 'success',
                'toolTitle': '生成报告',
                'actions': [
                  {
                    'type': 'open',
                    'label': '打开报告',
                    'payload': {'path': file.path},
                  },
                ],
              },
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开报告'));
    await tester.pumpAndSettle();
    expect(opened, [file.uri.toString()]);
  });

  workbenchTest('禁用非本机 file 和未知协议，文件丢失或系统打开失败时提供复制入口', (tester) async {
    await tester.pumpWidget(reply('内容'));
    final context = tester.element(find.byType(StreamingText));
    for (final href in [
      'javascript:alert(1)',
      'file://remote/tmp/test.md',
      'custom:run',
      '//server/foo',
      '%00.md',
    ]) {
      await ChatLinkScope.open(context, href);
      await tester.pumpAndSettle();
      expect(find.text('不支持此链接'), findsOneWidget);
    }
    await tester.runAsync(() => ChatLinkScope.open(context, 'missing.md'));
    await tester.pumpAndSettle();
    expect(find.textContaining('找不到文件'), findsOneWidget);
    expect(find.text('复制链接'), findsOneWidget);
    expect(launched, isEmpty);
    for (final fail in [false, true]) {
      await openDesktopChatLink(
        context,
        'https://example.org/',
        cwd: project.path,
        launch: (uri) async {
          if (fail) throw PlatformException(code: 'url');
          return false;
        },
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('无法打开'), findsOneWidget);
    }
  });
}
