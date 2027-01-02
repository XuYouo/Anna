import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ui/desktop/desktop_controller.dart';
import 'package:ui/desktop/desktop_storage.dart';
import 'package:ui/desktop/desktop_theme.dart';
import 'package:ui/desktop/shell/desktop_input_field.dart';
import 'package:ui/desktop/shell/desktop_right_pane_tabs.dart';
import 'package:ui/desktop/shell/workbench_sheet.dart';
import 'package:ui/desktop/shell/desktop_workbench_page.dart';
import 'package:ui/desktop/workspace/interactive_terminal.dart';
import 'package:ui/desktop/workspace/workspace_panel.dart';
import 'package:ui/l10n/generated/app_localizations.dart';
import 'package:ui/l10n/legacy_text_localizer.dart';
import 'package:ui/services/storage_service.dart';
import 'package:ui/theme/omni_theme_palette.dart';
import 'package:ui/widgets/omni_segmented_slider.dart';
import 'package:xterm/xterm.dart';

import 'fake_desktop_runtime.dart';
import 'workbench_test_support.dart';

class _FakePtyHandle {
  _FakePtyHandle({required this.cwd, required this.command});

  final String cwd;
  final List<String> command;
  final output = StreamController<String>.broadcast();
  final exitCode = Completer<int>();
  final writes = <String>[];
  bool terminated = false;

  DesktopPty asDesktopPty() => (
    output: output.stream,
    exitCode: exitCode.future,
    write: writes.add,
    resize: (_, _) {},
    terminate: () {
      terminated = true;
      if (!exitCode.isCompleted) exitCode.complete(0);
      unawaited(output.close());
    },
  );

  void dispose() {
    if (!exitCode.isCompleted) exitCode.complete(0);
    if (!output.isClosed) unawaited(output.close());
  }
}

Future<void> _pumpFrames(
  WidgetTester tester, {
  int frames = 12,
  Duration step = const Duration(milliseconds: 60),
}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(step);
  }
}

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await StorageService.init();
    LegacyTextLocalizer.setResolvedLocale(const Locale('zh'));
  });

  tearDown(() {
    LegacyTextLocalizer.clearResolvedLocale();
  });

  Future<(DesktopWorkbenchController, Directory)> makeWorkbench() async {
    final project = Directory.systemTemp.createTempSync('right-pane-tabs-');
    addTearDown(() {
      if (project.existsSync()) project.deleteSync(recursive: true);
    });
    File('${project.path}/README.md').writeAsStringSync('# demo\n');
    final store = DesktopLocalStore(MemoryDesktopKeyValueBackend());
    final controller = DesktopWorkbenchController(
      store: store,
      runtime: FakeDesktopRuntime(),
    );
    addTearDown(controller.dispose);
    await controller.init(restoreSelectedSession: false);
    final id = (await controller.createConversation(
      cwd: project.path,
      title: '主会话',
      startSession: false,
    ))!;
    controller.selectConversation(id, ensureOpen: false);
    return (controller, project);
  }

  Widget wrapPage(Widget child) {
    return ProviderScope(
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: desktopThemeData(Brightness.light),
        darkTheme: desktopThemeData(Brightness.dark),
        themeMode: ThemeMode.dark,
        locale: const Locale('zh'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: child,
      ),
    );
  }

  workbenchTest('右侧栏默认打开新标签页，可自由选择文件、Git、多终端与临时侧聊，未发送侧聊不记录', (tester) async {
    tester.view.physicalSize = const Size(1440, 860);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final handles = <_FakePtyHandle>[];
    final previousLauncher = launchDesktopPty;
    launchDesktopPty = (cwd, command, env) {
      final handle = _FakePtyHandle(cwd: cwd, command: command);
      handles.add(handle);
      return handle.asDesktopPty();
    };
    addTearDown(() {
      launchDesktopPty = previousLauncher;
      for (final handle in handles) {
        handle.dispose();
      }
    });

    final (controller, _) = await makeWorkbench();
    await tester.pumpWidget(
      wrapPage(DesktopWorkbenchPage(controller: controller)),
    );
    await _pumpFrames(tester);

    // Standalone side-chat header button is removed; side chat lives in New Tab.
    expect(find.byKey(const ValueKey('side-chat')), findsNothing);

    // Clicking the top-right workspace button opens a fresh "新标签页" launcher
    // instead of fixed Files & Git tabs.
    await tester.tap(
      find.byKey(const ValueKey('chat-app-bar-workspace-button')),
    );
    await _pumpFrames(tester, frames: 18);

    expect(find.byType(DesktopRightPaneTabBar), findsOneWidget);
    expect(find.byType(DesktopRightPaneNewTab), findsOneWidget);
    expect(find.byType(OmniSegmentedSlider<int>), findsNothing);
    expect(find.byKey(const ValueKey('right-pane-tab-files')), findsNothing);
    expect(find.byKey(const ValueKey('right-pane-tab-git')), findsNothing);
    expect(find.byType(WorkspacePanel), findsNothing);

    // Open Files from the New Tab launcher: replaces the New Tab in place.
    await tester.tap(find.byKey(const ValueKey('right-pane-new-tab-files')));
    await _pumpFrames(tester);
    expect(find.byKey(const ValueKey('right-pane-tab-files')), findsOneWidget);
    expect(find.byType(WorkspacePanel), findsOneWidget);
    expect(find.byType(DesktopRightPaneNewTab), findsNothing);

    // Click `+` to open a new launcher tab, then pick Git.
    await tester.tap(find.byKey(const ValueKey('right-pane-add-tab')));
    await _pumpFrames(tester);
    expect(find.byType(DesktopRightPaneNewTab), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('right-pane-new-tab-git')));
    await _pumpFrames(tester);
    expect(find.byKey(const ValueKey('right-pane-tab-git')), findsOneWidget);
    expect(find.byType(WorkspacePanel), findsOneWidget);

    // Create Terminal 1 via `+` -> New Tab -> 终端.
    await tester.tap(find.byKey(const ValueKey('right-pane-add-tab')));
    await _pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('right-pane-new-tab-terminal')));
    await _pumpFrames(tester);

    expect(handles, hasLength(1));
    expect(find.text('打开交互式终端'), findsNothing);
    expect(find.byType(TerminalView), findsOneWidget);
    expect(
      find.byKey(const ValueKey('right-pane-tab-terminal-1')),
      findsOneWidget,
    );

    // Create Terminal 2 via `+` -> New Tab -> 终端.
    await tester.tap(find.byKey(const ValueKey('right-pane-add-tab')));
    await _pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('right-pane-new-tab-terminal')));
    await _pumpFrames(tester);

    expect(handles, hasLength(2));
    expect(
      find.byKey(const ValueKey('right-pane-tab-terminal-1')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('right-pane-tab-terminal-2')),
      findsOneWidget,
    );
    expect(find.text('终端 1'), findsOneWidget);
    expect(find.text('终端 2'), findsOneWidget);

    // Open Side Chat via `+` -> New Tab -> 侧聊: remains pending with ZERO
    // persisted conversation until a message is actually sent.
    await tester.tap(find.byKey(const ValueKey('right-pane-add-tab')));
    await _pumpFrames(tester);
    await tester.tap(
      find.byKey(const ValueKey('right-pane-new-tab-side-chat')),
    );
    await _pumpFrames(tester);

    expect(controller.sideConversation, isNull);
    expect(controller.conversations, hasLength(1));
    final pendingTab = find.byKey(
      const ValueKey('right-pane-tab-pending-side-1'),
    );
    expect(pendingTab, findsOneWidget);
    expect(find.byKey(const ValueKey('desktop-composer-field')), findsNWidgets(2));

    // Closing the unsent pending side chat leaves zero recorded side chat.
    await tester.tap(
      find.descendant(of: pendingTab, matching: find.byTooltip('关闭标签页')),
    );
    await _pumpFrames(tester);
    expect(pendingTab, findsNothing);
    expect(controller.sideConversation, isNull);
    expect(controller.conversations, hasLength(1));

    // Re-open Side Chat and send a message: now it materializes and persists.
    await tester.tap(find.byKey(const ValueKey('right-pane-add-tab')));
    await _pumpFrames(tester);
    await tester.tap(
      find.byKey(const ValueKey('right-pane-new-tab-side-chat')),
    );
    await _pumpFrames(tester);
    await tester.enterText(
      find.byKey(const ValueKey('desktop-composer-field')).last,
      '在侧聊中提一个问题',
    );
    await _pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('desktop-send-button')).last);
    await _pumpFrames(tester, frames: 20);

    final side = controller.sideConversation;
    expect(side, isNotNull);
    expect(controller.conversations, hasLength(2));
    final sideTab = find.byKey(ValueKey('right-pane-tab-side-${side!.id}'));
    expect(sideTab, findsOneWidget);
    expect(find.byKey(const ValueKey('right-pane-tab-files')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('right-pane-tab-terminal-1')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('desktop-composer-field')), findsNWidgets(2));
    // Newly created active tab is automatically scrolled into the visible bar.
    final barRect = tester.getRect(find.byType(DesktopRightPaneTabBar));
    final sideTabRect = tester.getRect(sideTab);
    expect(sideTabRect.right, lessThanOrEqualTo(barRect.right));
    expect(sideTabRect.left, greaterThanOrEqualTo(barRect.left));

    // Switch to Files and back to the Side Chat without losing any tab.
    await tester.ensureVisible(find.byKey(const ValueKey('right-pane-tab-files')));
    await _pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('right-pane-tab-files')));
    await _pumpFrames(tester);
    expect(find.byType(WorkspacePanel), findsOneWidget);
    expect(sideTab, findsOneWidget);

    await tester.ensureVisible(sideTab);
    await _pumpFrames(tester);
    await tester.tap(sideTab);
    await _pumpFrames(tester);
    expect(find.byKey(const ValueKey('desktop-composer-field')), findsNWidgets(2));

    // Switch to Terminal 2 and close it via the active tab's close button.
    final term2Tab = find.byKey(const ValueKey('right-pane-tab-terminal-2'));
    await tester.ensureVisible(term2Tab);
    await _pumpFrames(tester);
    await tester.tap(term2Tab);
    await _pumpFrames(tester);
    final term2Close = find.descendant(
      of: term2Tab,
      matching: find.byTooltip('关闭标签页'),
    );
    await tester.tap(term2Close);
    await _pumpFrames(tester);
    expect(find.text('结束终端？'), findsOneWidget);
    await tester.tap(find.text('结束'));
    await _pumpFrames(tester);

    expect(handles[1].terminated, isTrue);
    expect(
      find.byKey(const ValueKey('right-pane-tab-terminal-2')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('right-pane-tab-terminal-1')),
      findsOneWidget,
    );

    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  workbenchTest('快捷键 ⌘` 直接启动并显示终端，无需点击打开交互式终端', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final handles = <_FakePtyHandle>[];
    final previousLauncher = launchDesktopPty;
    launchDesktopPty = (cwd, command, env) {
      final handle = _FakePtyHandle(cwd: cwd, command: command);
      handles.add(handle);
      return handle.asDesktopPty();
    };
    addTearDown(() {
      launchDesktopPty = previousLauncher;
      for (final handle in handles) {
        handle.dispose();
      }
    });

    final (controller, _) = await makeWorkbench();
    await tester.pumpWidget(
      wrapPage(DesktopWorkbenchPage(controller: controller)),
    );
    await _pumpFrames(tester);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.backquote);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await _pumpFrames(tester, frames: 18);

    expect(handles, hasLength(1));
    expect(find.text('打开交互式终端'), findsNothing);
    expect(find.byType(TerminalView), findsOneWidget);
    expect(
      find.byKey(const ValueKey('right-pane-tab-terminal-1')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('独立 DesktopTerminalPane 在支持 PTY 时自动启动终端而不停留引导按钮', (
    tester,
  ) async {
    final handles = <_FakePtyHandle>[];
    final previousLauncher = launchDesktopPty;
    launchDesktopPty = (cwd, command, env) {
      final handle = _FakePtyHandle(cwd: cwd, command: command);
      handles.add(handle);
      return handle.asDesktopPty();
    };
    final pool = DesktopTerminalPool();
    addTearDown(() {
      pool.dispose();
      launchDesktopPty = previousLauncher;
      for (final handle in handles) {
        handle.dispose();
      }
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: desktopThemeData(Brightness.dark),
        home: Scaffold(
          body: DesktopTerminalPane(cwd: '/tmp/direct-term', pool: pool),
        ),
      ),
    );
    await tester.pump();

    expect(handles, hasLength(1));
    expect(find.text('打开交互式终端'), findsNothing);
    expect(find.byType(TerminalView), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  workbenchTest('快捷键 ⌘J 支持打开、切换和收起终端，并复用同一终端会话', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final handles = <_FakePtyHandle>[];
    final previousLauncher = launchDesktopPty;
    launchDesktopPty = (cwd, command, env) {
      final handle = _FakePtyHandle(cwd: cwd, command: command);
      handles.add(handle);
      return handle.asDesktopPty();
    };
    addTearDown(() {
      launchDesktopPty = previousLauncher;
      for (final handle in handles) {
        handle.dispose();
      }
    });

    final (controller, _) = await makeWorkbench();
    await tester.pumpWidget(
      wrapPage(DesktopWorkbenchPage(controller: controller)),
    );
    await _pumpFrames(tester);

    Future<void> pressCmdJ() async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyJ);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await _pumpFrames(tester, frames: 18);
    }

    // First ⌘J opens right pane and starts terminal immediately.
    await pressCmdJ();
    expect(controller.workspacePanelOpen, isTrue);
    expect(handles, hasLength(1));
    expect(find.byType(TerminalView), findsOneWidget);
    expect(
      find.byKey(const ValueKey('right-pane-tab-terminal-1')),
      findsOneWidget,
    );

    // Open a Files tab via `+` -> 文件, then ⌘J brings focus back to terminal.
    await tester.tap(find.byKey(const ValueKey('right-pane-add-tab')));
    await _pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('right-pane-new-tab-files')));
    await _pumpFrames(tester);
    expect(find.byType(TerminalView), findsNothing);
    await pressCmdJ();
    expect(controller.workspacePanelOpen, isTrue);
    expect(handles, hasLength(1));
    expect(find.byType(TerminalView), findsOneWidget);

    // Pressing ⌘J while terminal is active toggles the terminal panel closed.
    await pressCmdJ();
    expect(controller.workspacePanelOpen, isFalse);
    expect(find.byType(TerminalView), findsNothing);

    // Pressing ⌘J again reopens the same terminal without spawning a new PTY.
    await pressCmdJ();
    expect(controller.workspacePanelOpen, isTrue);
    expect(handles, hasLength(1));
    expect(find.byType(TerminalView), findsOneWidget);

    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('终端配色和背景随浅色与深色主题动态切换', (tester) async {
    final handles = <_FakePtyHandle>[];
    final previousLauncher = launchDesktopPty;
    launchDesktopPty = (cwd, command, env) {
      final handle = _FakePtyHandle(cwd: cwd, command: command);
      handles.add(handle);
      return handle.asDesktopPty();
    };
    final session = DesktopTerminalSession(
      cwd: '/tmp/theme-term',
      command: const ['/bin/zsh'],
    );
    addTearDown(() {
      session.dispose();
      launchDesktopPty = previousLauncher;
      for (final handle in handles) {
        handle.dispose();
      }
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: desktopThemeData(Brightness.light),
        darkTheme: desktopThemeData(Brightness.dark),
        themeMode: ThemeMode.light,
        home: Scaffold(body: DesktopTerminalView(session: session)),
      ),
    );
    await tester.pump();
    var view = tester.widget<TerminalView>(find.byType(TerminalView));
    expect(view.theme.background, OmniThemePalette.light.pageBackground);
    expect(view.theme.foreground, OmniThemePalette.light.textPrimary);

    await tester.pumpWidget(
      MaterialApp(
        theme: desktopThemeData(Brightness.light),
        darkTheme: desktopThemeData(Brightness.dark),
        themeMode: ThemeMode.dark,
        home: Scaffold(body: DesktopTerminalView(session: session)),
      ),
    );
    await tester.pumpAndSettle();
    view = tester.widget<TerminalView>(find.byType(TerminalView));
    expect(view.theme.background, OmniThemePalette.dark.pageBackground);
    expect(view.theme.foreground, OmniThemePalette.dark.textPrimary);
    expect(tester.takeException(), isNull);
  });

  workbenchTest('新标签页搜索工作区文件后点击直接在文件面板打开编辑', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final (controller, _) = await makeWorkbench();
    await tester.pumpWidget(
      wrapPage(DesktopWorkbenchPage(controller: controller)),
    );
    await _pumpFrames(tester);

    await tester.tap(
      find.byKey(const ValueKey('chat-app-bar-workspace-button')),
    );
    await _pumpFrames(tester, frames: 18);

    expect(find.byType(DesktopRightPaneNewTab), findsOneWidget);
    final searchField = tester.widget<TextField>(
      find.byKey(const ValueKey('right-pane-new-tab-search')),
    );
    expect(searchField.decoration?.filled, isFalse);
    expect(searchField.decoration?.border, InputBorder.none);
    expect(searchField.decoration?.enabledBorder, InputBorder.none);
    expect(searchField.decoration?.focusedBorder, InputBorder.none);

    await tester.enterText(
      find.byKey(const ValueKey('right-pane-new-tab-search')),
      'README',
    );
    for (var i = 0; i < 30; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 50));
      if (find.text('README.md').evaluate().isNotEmpty) break;
    }
    expect(find.text('README.md'), findsOneWidget);
    await tester.tap(find.text('README.md'));
    for (var i = 0; i < 30; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 50));
      if (find.textContaining('# demo').evaluate().isNotEmpty) break;
    }

    expect(find.byKey(const ValueKey('right-pane-tab-files')), findsOneWidget);
    expect(find.textContaining('# demo'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  workbenchTest('新建会话未选项目且输入框为空时也显示右侧栏按钮，支持打开终端或选择项目目录', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1440, 860);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final handles = <_FakePtyHandle>[];
    final previousLauncher = launchDesktopPty;
    launchDesktopPty = (cwd, command, env) {
      final handle = _FakePtyHandle(cwd: cwd, command: command);
      handles.add(handle);
      return handle.asDesktopPty();
    };
    addTearDown(() {
      launchDesktopPty = previousLauncher;
      for (final handle in handles) {
        handle.dispose();
      }
    });

    final project = Directory.systemTemp.createTempSync('right-pane-empty-');
    addTearDown(() {
      if (project.existsSync()) project.deleteSync(recursive: true);
    });
    File('${project.path}/notes.txt').writeAsStringSync('hello');

    final store = DesktopLocalStore(MemoryDesktopKeyValueBackend());
    final controller = DesktopWorkbenchController(
      store: store,
      runtime: FakeDesktopRuntime(),
      pickDirectory: () async => project.path,
    );
    addTearDown(controller.dispose);
    await controller.init(restoreSelectedSession: false);
    controller.ensureProject(project.path);

    await tester.pumpWidget(
      wrapPage(DesktopWorkbenchPage(controller: controller)),
    );
    await _pumpFrames(tester);

    expect(controller.selectedConversationId, isNull);
    expect(controller.newChatCwd, isNull);
    expect(
      find.byKey(const ValueKey('chat-app-bar-workspace-button')),
      findsOneWidget,
    );

    // Open right pane while new chat has no project and empty input.
    await tester.tap(
      find.byKey(const ValueKey('chat-app-bar-workspace-button')),
    );
    await _pumpFrames(tester, frames: 18);

    expect(find.byType(DesktopRightPaneNewTab), findsOneWidget);
    expect(
      find.byKey(const ValueKey('right-pane-new-tab-open-directory')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('right-pane-new-tab-terminal')),
      findsOneWidget,
    );
    expect(
      find.byKey(ValueKey('right-pane-new-tab-project-${project.path}')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('right-pane-new-tab-search')),
      findsNothing,
    );

    // Can launch an interactive terminal immediately without a project.
    await tester.tap(find.byKey(const ValueKey('right-pane-new-tab-terminal')));
    await _pumpFrames(tester);
    expect(handles, hasLength(1));
    expect(find.byType(TerminalView), findsOneWidget);

    // Opening a new tab and picking an existing project switches into workspace mode.
    await tester.tap(find.byKey(const ValueKey('right-pane-add-tab')));
    await _pumpFrames(tester);
    await tester.tap(
      find.byKey(ValueKey('right-pane-new-tab-project-${project.path}')),
    );
    await _pumpFrames(tester, frames: 12);

    expect(controller.newChatCwd, project.path);
    expect(
      find.byKey(const ValueKey('right-pane-new-tab-search')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('right-pane-new-tab-files')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('right-pane-new-tab-git')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  workbenchTest('右侧栏标签页关闭按钮常显，悬停与切换选中时标签宽度与位置保持不变', (
    tester,
  ) async {
    var activeId = 'tab-3';
    final specs = const [
      DesktopRightPaneTabSpec(
        id: 'tab-1',
        tabKey: ValueKey('stable-tab-1'),
        label: '新标签页',
        icon: Icon(Icons.add),
      ),
      DesktopRightPaneTabSpec(
        id: 'tab-2',
        tabKey: ValueKey('stable-tab-2'),
        label: '新标签页',
        icon: Icon(Icons.add),
      ),
      DesktopRightPaneTabSpec(
        id: 'tab-3',
        tabKey: ValueKey('stable-tab-3'),
        label: 'Git',
        icon: Icon(Icons.merge_type),
      ),
    ];

    await tester.pumpWidget(
      wrapPage(
        Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 520,
              child: StatefulBuilder(
                builder: (context, setState) => DesktopRightPaneTabBar(
                  tabs: specs,
                  activeTabId: activeId,
                  onSelectTab: (id) => setState(() => activeId = id),
                  onCloseTab: (_) {},
                  onAddTab: () {},
                  onClosePane: () {},
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final tab1 = find.byKey(const ValueKey('stable-tab-1'));
    final tab2 = find.byKey(const ValueKey('stable-tab-2'));
    final tab3 = find.byKey(const ValueKey('stable-tab-3'));

    // Every closable tab (including inactive ones) renders its close icon immediately.
    expect(
      find.descendant(of: tab1, matching: find.byTooltip('关闭标签页')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: tab2, matching: find.byTooltip('关闭标签页')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: tab3, matching: find.byTooltip('关闭标签页')),
      findsOneWidget,
    );

    final initialRect1 = tester.getRect(tab1);
    final initialRect2 = tester.getRect(tab2);
    final initialRect3 = tester.getRect(tab3);

    // Hovering an inactive tab does not change any tab's width or position.
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(initialRect1.center);
    await tester.pumpAndSettle();
    expect(tester.getRect(tab1), initialRect1);
    expect(tester.getRect(tab2), initialRect2);
    expect(tester.getRect(tab3), initialRect3);

    // Selecting middle tab keeps all three tabs pinned to the exact same geometry.
    await tester.tap(tab2);
    await tester.pumpAndSettle();
    expect(activeId, 'tab-2');
    expect(tester.getRect(tab1), initialRect1);
    expect(tester.getRect(tab2), initialRect2);
    expect(tester.getRect(tab3), initialRect3);

    // Selecting first tab keeps all three tabs pinned as well.
    await tester.tap(tab1);
    await tester.pumpAndSettle();
    expect(activeId, 'tab-1');
    expect(tester.getRect(tab1), initialRect1);
    expect(tester.getRect(tab2), initialRect2);
    expect(tester.getRect(tab3), initialRect3);

    expect(tester.takeException(), isNull);
  });

  workbenchTest('桌面搜索框与输入框与新标签页卡片同色，且聚焦时不改变外观样式', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 820);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final project = Directory.systemTemp.createTempSync('desktop-input-style-');
    addTearDown(() {
      if (project.existsSync()) project.deleteSync(recursive: true);
    });
    File('${project.path}/demo.dart').writeAsStringSync('void main() {}');

    final formController = TextEditingController();
    addTearDown(formController.dispose);

    await tester.pumpWidget(
      wrapPage(
        Scaffold(
          body: Column(
            children: [
              Expanded(
                child: DesktopRightPaneNewTab(
                  cwd: project.path,
                  onOpenFiles: () {},
                  onOpenGit: () {},
                  onOpenTerminal: () {},
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(16),
                child: WorkbenchField(
                  formController,
                  '示例字段',
                  hint: '请输入内容',
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await _pumpFrames(tester);

    // Verify new-tab search bar matches the "文件" action card's fill and border.
    final cardContainer = tester.widget<AnimatedContainer>(
      find.descendant(
        of: find.byKey(const ValueKey('right-pane-new-tab-files')),
        matching: find.byType(AnimatedContainer),
      ),
    );
    final cardDecoration = cardContainer.decoration! as BoxDecoration;

    final searchContainerFinder = find.descendant(
      of: find.byType(DesktopSearchField),
      matching: find.byType(Container),
    );
    final idleSearchDecoration =
        tester.widget<Container>(searchContainerFinder).decoration!
            as BoxDecoration;
    expect(idleSearchDecoration.color, cardDecoration.color);
    expect(idleSearchDecoration.border, cardDecoration.border);
    expect(idleSearchDecoration.boxShadow, isNull);

    // Focusing the search bar leaves its fill, border, and shadows completely unchanged.
    await tester.tap(find.byKey(const ValueKey('right-pane-new-tab-search')));
    await _pumpFrames(tester, frames: 4);
    final focusedSearchDecoration =
        tester.widget<Container>(searchContainerFinder).decoration!
            as BoxDecoration;
    expect(focusedSearchDecoration.color, idleSearchDecoration.color);
    expect(focusedSearchDecoration.border, idleSearchDecoration.border);
    expect(focusedSearchDecoration.boxShadow, isNull);

    // Verify WorkbenchField and desktopThemeData keep identical fill/border on focus.
    final workbenchTextField = tester.widget<TextField>(
      find.descendant(
        of: find.byType(WorkbenchField),
        matching: find.byType(TextField),
      ),
    );
    expect(workbenchTextField.decoration?.fillColor, cardDecoration.color);
    expect(
      workbenchTextField.decoration?.focusedBorder,
      workbenchTextField.decoration?.enabledBorder,
    );

    for (final brightness in Brightness.values) {
      final theme = desktopThemeData(brightness);
      expect(
        theme.inputDecorationTheme.focusedBorder,
        theme.inputDecorationTheme.enabledBorder,
      );
      expect(theme.inputDecorationTheme.hoverColor, Colors.transparent);
    }

    expect(tester.takeException(), isNull);
  });
}
