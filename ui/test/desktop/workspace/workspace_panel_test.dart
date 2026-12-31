import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ui/desktop/workspace/workspace_panel.dart';

import 'temp_workspace.dart';

/// WorkspacePanel 组件测试。
///
/// 重要:testWidgets 运行在 FakeAsync zone 里,**不能用真实异步 IO**
/// (createTemp/write 等 Future 永远不会完成,测试会挂死)。
/// 目录与文件的准备/清理全部走同步 API;面板内部的异步加载(bootstrap、
/// git、命令执行)用 `tester.runAsync` + 轮询桥接到真实事件循环。
void main() {
  Directory createTempSync(String prefix) {
    final dir = Directory.systemTemp.createTempSync(prefix);
    addTearDown(() {
      if (dir.existsSync()) {
        dir.deleteSync(recursive: true);
      }
    });
    return dir;
  }

  /// 等待面板 bootstrap(目录规范化 + 根目录扫描,真实 IO)完成。
  /// 单次固定延时不够稳,轮询直到 [finder] 出现,上限约 5 秒。
  Future<void> pumpUntil(WidgetTester tester, Finder finder) async {
    for (var i = 0; i < 50; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      // pump 必须带时长:不带时长的 pump 不推进时钟,animateTo 的
      // 标签切换动画会永远停在第一帧。
      await tester.pump(const Duration(milliseconds: 100));
      if (finder.evaluate().isNotEmpty) {
        return;
      }
    }
  }

  Future<void> pumpPanel(
    WidgetTester tester, {
    required String cwd,
    ValueChanged<String>? onAttach,
    ThemeData? theme,
    bool embedded = false,
    double? width,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        home: Scaffold(
          body: Row(
            children: [
              const Expanded(child: SizedBox()),
              SizedBox(
                width: width,
                child: WorkspacePanel(
                  cwd: cwd,
                  onAttach: onAttach ?? (_) {},
                  onClose: () {},
                  embedded: embedded,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await pumpUntil(tester, find.text('搜索文件名…'));
  }

  testWidgets('浅色主题:构建、显示标签页与文件树', (tester) async {
    final dir = createTempSync('omni_ws_panel_light_');
    File('${dir.path}/hello.txt').writeAsStringSync('hi');

    await pumpPanel(tester, cwd: dir.path);

    expect(find.text('文件'), findsWidgets);
    expect(find.text('Git'), findsOneWidget);
    expect(find.text('终端'), findsOneWidget);
    expect(find.text('hello.txt'), findsOneWidget);
    // 独立模式:渲染自身拖拽条,默认宽度在 370~520 契约内。
    expect(find.byTooltip('拖动调整面板宽度'), findsOneWidget);
    final panel = tester.widget<WorkspacePanel>(find.byType(WorkspacePanel));
    expect(panel.initialWidth, inInclusiveRange(370, 520));
  });

  testWidgets('深色主题:正常构建并显示文件树', (tester) async {
    final dir = createTempSync('omni_ws_panel_dark_');
    File('${dir.path}/dark_file.md').writeAsStringSync('# t');

    await pumpPanel(tester, cwd: dir.path, theme: ThemeData.dark());

    expect(find.text('dark_file.md'), findsOneWidget);
  });

  testWidgets('embedded 模式:无拖拽条,尺寸跟随外层', (tester) async {
    final dir = createTempSync('omni_ws_panel_embed_');
    File('${dir.path}/emb.txt').writeAsStringSync('x');

    await pumpPanel(tester, cwd: dir.path, embedded: true, width: 360);

    expect(find.text('emb.txt'), findsOneWidget);
    // 尺寸由外层 SizedBox 决定:360px。
    final size = tester.getSize(find.byType(WorkspacePanel));
    expect(size.width, 360);
    // 不渲染自身拖拽条。
    expect(find.byTooltip('拖动调整面板宽度'), findsNothing);
  });

  testWidgets('embedded 模式:224px 平板窄宽度无溢出', (tester) async {
    final dir = createTempSync('omni_ws_panel_n224_');
    File('${dir.path}/narrow.txt').writeAsStringSync('x');
    File('${dir.path}/a_very_long_file_name_for_overflow_check.dart')
        .writeAsStringSync('x');

    await pumpPanel(tester, cwd: dir.path, embedded: true, width: 224);

    expect(find.text('narrow.txt'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('embedded 模式:Git 与终端标签页在 300px 下无溢出', (tester) async {
    final dir = createTempSync('omni_ws_panel_n300_');
    File('${dir.path}/plain.txt').writeAsStringSync('x');

    await pumpPanel(tester, cwd: dir.path, embedded: true, width: 300);

    await tester.tap(find.text('Git'));
    await pumpUntil(tester, find.text('当前目录不在 Git 仓库中'));
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('终端'));
    await pumpUntil(tester, find.text('在下方输入命令,回车在当前目录执行'));
    expect(find.text('在下方输入命令,回车在当前目录执行'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('点击文件进入编辑器,返回后回到文件树', (tester) async {
    final dir = createTempSync('omni_ws_panel_edit_');
    File('${dir.path}/hello.txt').writeAsStringSync('hi');

    await pumpPanel(tester, cwd: dir.path);

    await tester.tap(find.text('hello.txt'));
    // 等最终内容出现(编辑器头部先出现不代表文件已读完)。
    await pumpUntil(tester, find.text('hi'));

    expect(find.text('hi'), findsOneWidget);
    expect(find.byTooltip('返回文件列表'), findsOneWidget);

    await tester.tap(find.byTooltip('返回文件列表'));
    await tester.pump();
    expect(find.text('hello.txt'), findsOneWidget);
  });

  testWidgets('搜索后引用路径回调拿到绝对路径', (tester) async {
    final dir = createTempSync('omni_ws_panel_attach_');
    Directory('${dir.path}/sub').createSync();
    File('${dir.path}/sub/hello.dart').writeAsStringSync('x');
    final attached = <String>[];

    await pumpPanel(tester, cwd: dir.path, onAttach: attached.add);

    await tester.enterText(find.byType(TextField).first, 'hello');
    // 防抖 250ms 后触发搜索;扫描是真实 IO。
    await pumpUntil(tester, find.text('hello.dart'));

    await tester.tap(find.byTooltip('引用到聊天').first);
    expect(attached, ['${dir.resolveSymbolicLinksSync()}/sub/hello.dart']);
  });

  testWidgets('Git 标签页:非仓库目录给出提示', (tester) async {
    final dir = createTempSync('omni_ws_panel_norepo_');
    File('${dir.path}/plain.txt').writeAsStringSync('x');

    await pumpPanel(tester, cwd: dir.path);

    await tester.tap(find.text('Git'));
    await pumpUntil(tester, find.text('当前目录不在 Git 仓库中'));
    expect(find.text('当前目录不在 Git 仓库中'), findsOneWidget);
  });

  testWidgets('终端标签页:回车运行命令并显示输出', (tester) async {
    final dir = createTempSync('omni_ws_panel_term_');

    await pumpPanel(tester, cwd: dir.path);

    await tester.tap(find.text('终端'));
    await pumpUntil(tester, find.text('在下方输入命令,回车在当前目录执行'));

    await tester.enterText(find.byType(TextField).last, 'echo ws-widget-ok');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    // 命令是真实子进程,轮询等待退出码出现。
    await pumpUntil(tester, find.textContaining('退出码'));

    expect(find.textContaining('ws-widget-ok'), findsWidgets);
    expect(find.textContaining('退出码 0'), findsOneWidget);
  });

  testWidgets('切换 cwd:内部状态整体重建,不串目录', (tester) async {
    final dirA = createTempSync('omni_ws_panel_a_');
    final dirB = createTempSync('omni_ws_panel_b_');
    File('${dirA.path}/a_only.txt').writeAsStringSync('A');
    File('${dirB.path}/b_only.txt').writeAsStringSync('B');

    await pumpPanel(tester, cwd: dirA.path);
    expect(find.text('a_only.txt'), findsOneWidget);

    // 同一个面板元素位置,cwd 属性变化触发整体重建。
    await pumpPanel(tester, cwd: dirB.path);
    expect(find.text('b_only.txt'), findsOneWidget);
    expect(find.text('a_only.txt'), findsNothing);
  });

  testWidgets('Git 标签页:同屏展示更改、分支与提交树，支持展开提交查看文件差异且窄宽无溢出', (
    tester,
  ) async {
    final gitBin = await tester.runAsync(resolveGitBinary);
    if (gitBin == null) return;
    final dir = createTempSync('omni_ws_panel_git_vscode_');
    final env = {
      ...isolatedGitEnv('/dev/null'),
      'GIT_AUTHOR_NAME': 'Omni',
      'GIT_AUTHOR_EMAIL': 'test@example.org',
      'GIT_COMMITTER_NAME': 'Omni',
      'GIT_COMMITTER_EMAIL': 'test@example.org',
    };
    void runGit(List<String> args) {
      final r = Process.runSync(
        gitBin,
        args,
        workingDirectory: dir.path,
        environment: env,
      );
      if (r.exitCode != 0) fail('git ${args.join(' ')} failed: ${r.stderr}');
    }

    runGit(['init', '-q', '-b', 'main']);
    File('${dir.path}/app.dart').writeAsStringSync('void main() {}\n');
    runGit(['add', 'app.dart']);
    runGit(['commit', '-m', 'Initial commit']);
    runGit(['switch', '-c', 'feat/git-graph']);
    File('${dir.path}/graph.dart').writeAsStringSync('class Graph {}\n');
    runGit(['add', 'graph.dart']);
    runGit(['commit', '-m', 'Add graph feature']);
    // Unstaged + staged changes simultaneously.
    File('${dir.path}/app.dart').writeAsStringSync('void main() { print(1); }\n');
    File('${dir.path}/staged.txt').writeAsStringSync('ready\n');
    runGit(['add', 'staged.txt']);

    await pumpPanel(tester, cwd: dir.path, embedded: true, width: 320);

    await tester.tap(find.text('Git'));
    await pumpUntil(tester, find.byKey(const ValueKey('git-section-graph')));

    expect(find.byKey(const ValueKey('git-section-staged')), findsOneWidget);
    expect(find.byKey(const ValueKey('git-section-changes')), findsOneWidget);
    expect(find.byKey(const ValueKey('git-section-branches')), findsOneWidget);
    expect(find.byKey(const ValueKey('git-section-graph')), findsOneWidget);
    expect(find.text('main'), findsWidgets);
    expect(find.text('feat/git-graph'), findsWidgets);
    expect(find.text('Add graph feature'), findsWidgets);
    expect(find.text('Initial commit'), findsWidgets);

    // Expand commit in tree to inspect its changed files and open inline diff.
    final graphCommit = find.descendant(
      of: find.byType(WorkspaceCommitGraphView),
      matching: find.text('Add graph feature'),
    );
    expect(graphCommit, findsOneWidget);
    await tester.ensureVisible(graphCommit);
    await tester.pump();
    await tester.tap(graphCommit);
    await pumpUntil(tester, find.text('变更的文件 (1)'));
    expect(find.text('变更的文件 (1)'), findsOneWidget);

    final commitFile = find.descendant(
      of: find.byWidgetPredicate(
        (w) =>
            w.key is ValueKey<String> &&
            (w.key as ValueKey<String>).value.startsWith('git-graph-details-'),
      ),
      matching: find.textContaining('graph.dart'),
    );
    await tester.ensureVisible(commitFile);
    await tester.pump();
    await tester.tap(commitFile);
    await pumpUntil(tester, find.textContaining('+class Graph {}'));
    expect(find.textContaining('+class Graph {}'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
