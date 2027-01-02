import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:ui/desktop/bridge/phone_bridge.dart';
import 'package:ui/desktop/desktop_controller.dart';
import 'package:ui/desktop/desktop_models.dart';
import 'package:ui/desktop/desktop_storage.dart';
import 'package:ui/desktop/desktop_theme.dart';
import 'package:ui/desktop/desktop_window_chrome.dart';
import 'package:ui/desktop/dispatch/dispatch_dialog.dart';
import 'package:ui/desktop/runtime/desktop_runtime.dart';
import 'package:ui/desktop/shell/desktop_chat_header.dart';
import 'package:ui/desktop/shell/desktop_composer.dart';
import 'package:ui/desktop/shell/desktop_right_pane_tabs.dart';
import 'package:ui/desktop/shell/desktop_workbench_page.dart';
import 'package:ui/desktop/workspace/workspace_panel.dart';
import 'package:ui/chat/layout/chat_pane_layout.dart';
import 'package:ui/chat/widgets/chat_empty_greeting.dart';
import 'package:ui/chat/timeline/chat_message_list.dart';
import 'package:ui/l10n/generated/app_localizations.dart';
import 'package:ui/l10n/legacy_text_localizer.dart';
import 'package:ui/models/chat_message_model.dart';
import 'package:ui/services/storage_service.dart';
import 'package:ui/widgets/omni_adaptive_layout.dart';
import 'package:ui/widgets/omni_header_body.dart';
import 'package:ui/widgets/omni_slider.dart';

import 'fake_desktop_runtime.dart';
import 'workbench_test_support.dart';

class _PairingBridge extends PhoneBridge {
  final List<String> directories = [];
  PhoneBridgeStatus current = const PhoneBridgeStatus(
    phase: PhoneBridgePhase.idle,
  );
  @override
  PhoneBridgeStatus get status => current;
  @override
  bool get running =>
      current.phase == PhoneBridgePhase.login ||
      current.phase == PhoneBridgePhase.ready;

  void advance(PhoneBridgeStatus status) {
    current = status;
    notifyListeners();
  }

  @override
  Future<void> start({
    required String cwd,
    required String executable,
    required List<String> args,
    String hostname = 'anna-mac',
    StartDesktopAgentFn? spawnAgent,
    String? providerId,
  }) async {
    directories.add(cwd);
    await Future<void>.delayed(Duration.zero);
    advance(
      PhoneBridgeStatus(
        phase: PhoneBridgePhase.login,
        loginUrl: 'https://login.example.com/tailscale',
        cwd: cwd,
      ),
    );
  }

  @override
  Future<void> stop() async =>
      advance(const PhoneBridgeStatus(phase: PhoneBridgePhase.idle));
}

Future<void> pumpFrames(
  WidgetTester tester, {
  int frames = 12,
  Duration step = const Duration(milliseconds: 60),
}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(step);
  }
}

void useSurface(WidgetTester tester, double width, [double height = 800]) {
  tester.view.physicalSize = Size(width, height);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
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

  Future<DesktopWorkbenchController> makeController({
    FakeDesktopRuntime? runtime,
    PhoneBridge? bridge,
    DesktopPickDirectoryFn? pickDirectory,
    DesktopPickFilesFn? pickFiles,
    bool seed = true,
  }) async {
    final store = DesktopLocalStore(MemoryDesktopKeyValueBackend());
    final scratch = Directory.systemTemp.createTempSync('home-draft-');
    addTearDown(() => scratch.deleteSync(recursive: true));
    final controller = DesktopWorkbenchController(
      store: store,
      scratchDirectory: scratch.path,
      runtime: runtime ?? FakeDesktopRuntime(),
      phoneBridge: bridge,
      pickDirectory: pickDirectory,
      pickFiles: pickFiles,
    );
    addTearDown(controller.dispose);
    await controller.init(restoreSelectedSession: false);
    if (seed) {
      final id = await controller.createConversation(
        cwd: '/tmp/desktop-workbench-project',
        title: '复用移动端视图的会话',
        startSession: false,
      );
      expect(id, isNotNull);
      controller.selectConversation(id!, ensureOpen: false);
    }
    return controller;
  }

  Widget wrapPage(Widget child) {
    return ProviderScope(
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: desktopThemeData(Brightness.light),
        darkTheme: desktopThemeData(Brightness.dark),
        themeMode: ThemeMode.light,
        locale: const Locale('zh'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: child,
      ),
    );
  }

  workbenchTest('回复里的应用链接使用消息所在会话的工作目录', (tester) async {
    useSurface(tester, 1280);
    final runtime = FakeDesktopRuntime();
    final controller = await makeController(runtime: runtime, seed: false);
    final project = Directory.systemTemp.createTempSync('anna-project-');
    addTearDown(() => project.deleteSync(recursive: true));
    final app = Directory('${project.path}/Release/Anna.app')
      ..createSync(recursive: true);
    final id = (await controller.createConversation(
      cwd: project.path,
      title: '下载',
      startSession: false,
    ))!;
    controller.selectConversation(id, ensureOpen: false);
    runtime.seedSession(id, sessionId: 'link');
    runtime
        .requireFake(id)
        .messages
        .insert(
          0,
          ChatMessageModel.assistantMessage(
            '[打开新版 Anna.app](Release/Anna.app)',
            id: 'link-ai',
          ),
        );
    await tester.pumpWidget(
      wrapPage(DesktopWorkbenchPage(controller: controller)),
    );
    await pumpFrames(tester);
    await tester.tap(find.text('打开新版 Anna.app', findRichText: true).last);
    for (
      var i = 0;
      i < 50 && find.byType(AlertDialog).evaluate().isEmpty;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump();
    }
    await pumpFrames(tester);
    expect(find.text(app.resolveSymbolicLinksSync()), findsOneWidget);
    await tester.tap(find.text('取消'));
    await pumpFrames(tester);
    expect(find.byType(AlertDialog), findsNothing);
    expect(controller.selectedConversationId, id);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  workbenchTest('1280 宽复用共享平板聊天组件与嵌入工作区，长文本截断不溢出', (tester) async {
    useSurface(tester, 1280);
    final runtime = FakeDesktopRuntime();
    final controller = await makeController(runtime: runtime);
    final selected = controller.selectedConversation!;
    runtime.seedSession(selected.id, sessionId: 'sess-long');
    final session = runtime.requireFake(selected.id);
    session.messages.insert(
      0,
      ChatMessageModel.assistantMessage(
        '前缀 ${'ABCDEFGHIJKLMNOPQRSTUVWXYZ' * 40} 后缀',
        id: 'long-ai',
      ),
    );
    controller.renameConversation(selected.id, '非常长的会话标题'.padRight(160, '测试'));

    await tester.pumpWidget(
      wrapPage(DesktopWorkbenchPage(controller: controller)),
    );
    await pumpFrames(tester);

    expect(find.byType(DesktopChatHeader), findsOneWidget);
    expect(find.byType(ChatMessageList), findsOneWidget);
    expect(find.byType(OmniHeaderBody), findsWidgets);
    expect(find.byType(OmniContentWidth), findsOneWidget);
    // Desktop header spans full chat column width rather than floating inside 840px.
    final headerRect = tester.getRect(find.byType(DesktopChatHeader));
    expect(headerRect.height, kDesktopTopBarHeight);
    expect(headerRect.width, greaterThan(840));
    expect(
      tester.getSize(find.byKey(const ValueKey('chat-app-bar-more-button'))),
      const Size(30, 30),
    );
    expect(
      tester.getSize(
        find.byKey(const ValueKey('chat-app-bar-workspace-button')),
      ),
      const Size(30, 30),
    );
    expect(
      find.byKey(const ValueKey('chat-conversation-resize-handle')),
      findsOneWidget,
    );
    expect(find.byType(WorkspacePanel), findsNothing);

    final titleText = tester.widget<Text>(
      find.byKey(const ValueKey('chat-app-bar-title')),
    );
    expect(titleText.maxLines, 1);
    expect(titleText.overflow, TextOverflow.ellipsis);

    await tester.tap(
      find.byKey(const ValueKey('chat-app-bar-workspace-button')),
    );
    await pumpFrames(tester, frames: 20);

    expect(find.byType(DesktopRightPaneNewTab), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('right-pane-new-tab-files')));
    await pumpFrames(tester, frames: 12);

    expect(find.byType(WorkspacePanel), findsOneWidget);
    expect(
      tester.widget<WorkspacePanel>(find.byType(WorkspacePanel)).embedded,
      isTrue,
    );
    expect(
      find.byKey(const ValueKey('chat-workspace-resize-handle')),
      findsOneWidget,
    );

    final handle = find.byKey(const ValueKey('chat-workspace-resize-handle'));
    final beforeWidth = tester.getSize(find.byType(WorkspacePanel)).width;
    await tester.drag(handle, const Offset(-40, 0));
    await pumpFrames(tester, frames: 6);
    final afterWidth = tester.getSize(find.byType(WorkspacePanel)).width;
    expect(afterWidth, greaterThan(beforeWidth));

    tester.view.physicalSize = const Size(960, 800);
    await pumpFrames(tester, frames: 12);
    expect(find.byType(WorkspacePanel), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  workbenchTest('960 宽打开工作区联动收起侧栏，共享拖拽手柄可双击收起', (tester) async {
    useSurface(tester, 960);
    final controller = await makeController();
    await tester.pumpWidget(
      wrapPage(DesktopWorkbenchPage(controller: controller)),
    );
    await pumpFrames(tester);

    final layoutAtStart = const HdPadPaneLayoutResolver().resolve(952);
    expect(layoutAtStart.rightWidth, 0);
    expect(find.byType(DesktopRightPaneNewTab), findsNothing);
    expect(
      find.byKey(const ValueKey('chat-app-bar-workspace-button')),
      findsOneWidget,
    );

    await tester.tap(
      find.byKey(const ValueKey('chat-app-bar-workspace-button')),
    );
    await pumpFrames(tester, frames: 20);

    expect(controller.workspacePanelOpen, isTrue);
    expect(find.byType(DesktopRightPaneNewTab), findsOneWidget);
    expect(controller.sidebarCollapsed, isTrue);
    expect(
      find.byKey(const ValueKey('chat-workspace-resize-handle')),
      findsOneWidget,
    );

    final handleCenter = tester.getCenter(
      find.byKey(const ValueKey('chat-workspace-resize-handle')),
    );
    await tester.tapAt(handleCenter);
    await tester.pump(const Duration(milliseconds: 40));
    await tester.tapAt(handleCenter);
    await pumpFrames(tester, frames: 20);

    expect(find.byType(DesktopRightPaneNewTab), findsNothing);
    expect(find.byType(WorkspacePanel), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  workbenchTest('手机未连接时可以直接返回工作台，保留原会话和草稿', (tester) async {
    useSurface(tester, 960, 640);
    final bridge = _PairingBridge();
    addTearDown(bridge.dispose);
    final c = await makeController(bridge: bridge);
    final id = c.selectedConversationId!;
    await tester.pumpWidget(wrapPage(DesktopWorkbenchPage(controller: c)));
    await pumpFrames(tester);
    final field = find.byKey(const ValueKey('desktop-composer-field'));
    await tester.enterText(field, '未发送的草稿');
    await tester.tap(find.byKey(const ValueKey('sidebar-phone-bridge')));
    await pumpFrames(tester);
    expect(find.text('Tailscale 需要登录'), findsOneWidget);
    final page = find.byType(PhoneBridgePage);
    final back = find.text('返回工作台');
    expect(find.byTooltip('停止服务'), findsNothing);
    expect(
      tester.getTopLeft(back).dx,
      greaterThanOrEqualTo(kDesktopTrafficLightInset),
    );
    await tester.tap(back);
    await pumpFrames(tester);
    expect(page, findsNothing);
    expect(c.selectedConversationId, id);
    expect(tester.widget<TextField>(field).controller!.text, '未发送的草稿');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  workbenchTest('配对启动中、出错和已停止时都能用快捷键或返回按钮离开', (tester) async {
    useSurface(tester, 1100, 680);
    final bridge = _PairingBridge();
    addTearDown(bridge.dispose);
    final c = await makeController(bridge: bridge);
    await tester.pumpWidget(wrapPage(DesktopWorkbenchPage(controller: c)));
    await pumpFrames(tester);
    for (final phase in [
      PhoneBridgePhase.starting,
      PhoneBridgePhase.error,
      PhoneBridgePhase.idle,
    ]) {
      await tester.tap(find.byKey(const ValueKey('sidebar-phone-bridge')));
      await pumpFrames(tester);
      bridge.advance(PhoneBridgeStatus(phase: phase));
      await pumpFrames(tester);
      expect(find.byType(PhoneBridgePage), findsOneWidget);
      expect(find.byTooltip('停止服务'), findsNothing);
      if (phase == PhoneBridgePhase.starting) {
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      } else if (phase == PhoneBridgePhase.error) {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.bracketLeft);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      } else {
        await tester.tap(find.text('返回工作台'));
      }
      await pumpFrames(tester);
      expect(find.byType(PhoneBridgePage), findsNothing);
      expect(
        find.byKey(const ValueKey('desktop-composer-field')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  });

  workbenchTest('无项目也能配对和重试，返回保留服务，可从对话选项关闭', (tester) async {
    useSurface(tester, 1100, 680);
    final bridge = _PairingBridge();
    addTearDown(bridge.dispose);
    final c = await makeController(seed: false, bridge: bridge);
    await tester.pumpWidget(wrapPage(DesktopWorkbenchPage(controller: c)));
    await pumpFrames(tester);
    await tester.tap(find.byKey(const ValueKey('desktop-computer-button')));
    await pumpFrames(tester, frames: 18);
    final cwd = bridge.directories.single;
    expect(cwd, startsWith('${c.scratchDirectory}/Chat-'));
    expect(Directory(cwd).existsSync(), isTrue);
    expect(c.preparePairingDirectory(), cwd);
    expect(Directory(c.scratchDirectory!).listSync(), hasLength(1));
    expect(c.conversations, isEmpty);
    expect(c.projects, isEmpty);
    expect(find.text('Tailscale 需要登录'), findsOneWidget);
    final header = tester.getRect(find.text('手机扫码配对'));
    final caption = tester.getRect(find.textContaining('通过 Tailscale 把本机'));
    expect(caption.top, greaterThan(header.bottom));
    bridge.advance(
      PhoneBridgeStatus(
        phase: PhoneBridgePhase.error,
        cwd: cwd,
        error: '配对进程离线',
      ),
    );
    await pumpFrames(tester);
    expect(find.text('配对进程离线'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('phone-pairing-start')));
    await pumpFrames(tester);
    expect(bridge.directories, [cwd, cwd]);
    bridge.advance(
      PhoneBridgeStatus(
        phase: PhoneBridgePhase.ready,
        cwd: cwd,
        qrPayload: 'omnibot://codex-bridge?test=1',
        bridgeUrl: 'ws://100.100.0.1:1234/codex',
      ),
    );
    await pumpFrames(tester);
    expect(find.byType(QrImageView), findsOneWidget);
    expect(find.byTooltip('停止服务'), findsNothing);
    await tester.tap(find.text('返回工作台'));
    await pumpFrames(tester);
    expect(find.byType(PhoneBridgePage), findsNothing);
    expect(bridge.status.phase, PhoneBridgePhase.ready);
    await tester.tap(find.byKey(const ValueKey('desktop-computer-button')));
    await pumpFrames(tester);
    expect(find.byType(QrImageView), findsOneWidget);
    expect(bridge.directories, [cwd, cwd]);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await pumpFrames(tester);
    expect(find.byType(PhoneBridgePage), findsNothing);
    expect(bridge.running, isTrue);
    await tester.tap(find.byKey(const ValueKey('chat-app-bar-more-button')));
    await pumpFrames(tester);
    await tester.tap(find.text('关闭手机互联'));
    await pumpFrames(tester);
    expect(bridge.running, isTrue);
    await tester.tap(find.text('关闭'));
    await pumpFrames(tester);
    expect(bridge.status.phase, PhoneBridgePhase.idle);
    await tester.tap(find.byKey(const ValueKey('desktop-computer-button')));
    await pumpFrames(tester);
    expect(find.byType(QrImageView), findsNothing);
    expect(find.text('Tailscale 需要登录'), findsOneWidget);
    expect(c.conversations, isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  workbenchTest('打开项目草稿工作区后仍能返回无项目，草稿和历史独立', (tester) async {
    useSurface(tester, 1440);
    final runtime = FakeDesktopRuntime();
    final c = await makeController(seed: false, runtime: runtime);
    final project = Directory(c.scratchDirectory!).createTempSync('project-');
    c.beginNewChat(cwd: project.path);
    await tester.pumpWidget(wrapPage(DesktopWorkbenchPage(controller: c)));
    await pumpFrames(tester);
    await tester.tap(
      find.byKey(const ValueKey('chat-app-bar-workspace-button')),
    );
    await pumpFrames(tester, frames: 20);
    expect(find.byType(DesktopRightPaneNewTab), findsOneWidget);
    expect(find.byKey(const ValueKey('right-pane-new-tab-side-chat')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('right-pane-new-tab-files')));
    await pumpFrames(tester, frames: 12);
    expect(find.byType(WorkspacePanel), findsOneWidget);
    expect(c.newChatCwd, project.path);
    expect(find.byKey(const ValueKey('desktop-project-clear')), findsNothing);
    await tester.tap(
      find.byKey(const ValueKey('welcome-open-directory-button')),
    );
    await pumpFrames(tester);
    await tester.tap(find.text('无项目'));
    await pumpFrames(tester, frames: 20);
    expect(
      find.byKey(const ValueKey('chat-app-bar-workspace-button')),
      findsOneWidget,
    );
    expect(find.byType(WorkspacePanel), findsNothing);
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
      find.byKey(const ValueKey('right-pane-new-tab-search')),
      findsNothing,
    );
    expect(c.newChatCwd, isNull);
    expect(runtime.openCalls, isEmpty);
    expect(c.conversations, isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  workbenchTest('自动批准需要二次确认，重复选择无项目保留选择，切换项目重置权限', (tester) async {
    useSurface(tester, 1100, 680);
    final c = await makeController(seed: false);
    c.ensureProject('/tmp/notes');
    await tester.pumpWidget(wrapPage(DesktopWorkbenchPage(controller: c)));
    await pumpFrames(tester);
    Future<void> tap(Finder item) async {
      await tester.tap(item);
      await pumpFrames(tester);
    }

    for (final approve in [false, true]) {
      await tap(find.byKey(const ValueKey('desktop-permission-button')));
      await tap(find.text('自动批准工具'));
      expect(find.text('允许自动批准工具？'), findsOneWidget);
      expect(c.newChatPermission, DesktopPermissionPolicy.ask);
      await tap(find.text(approve ? '允许' : '取消'));
    }
    expect(c.newChatPermission, DesktopPermissionPolicy.allow);
    await tap(find.byKey(const ValueKey('welcome-open-directory-button')));
    await tap(find.text('发送首条消息时创建独立目录'));
    expect(c.newChatPermission, DesktopPermissionPolicy.allow);
    await tap(find.byKey(const ValueKey('welcome-open-directory-button')));
    await tap(find.text('/tmp/notes'));
    expect(c.newChatCwd, '/tmp/notes');
    expect(c.newChatPermission, DesktopPermissionPolicy.allow);
    expect(c.conversations, isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  workbenchTest('全局和项目入口分离，反复新建只在提交时留下对应目录和审批设置', (tester) async {
    useSurface(tester, 1280);
    final runtime = FakeDesktopRuntime();
    final c = await makeController(runtime: runtime);
    final old = c.selectedConversation!;
    await tester.pumpWidget(wrapPage(DesktopWorkbenchPage(controller: c)));
    await pumpFrames(tester);
    Finder key(String name) => find.byKey(ValueKey(name));
    Future<void> tap(String name) async {
      await tester.tap(key(name));
      await pumpFrames(tester);
    }

    final field = key('desktop-composer-field');
    String input() => tester.widget<TextField>(field).controller!.text;
    await tap('new-conversation-button');
    expect(c.selectedConversationId, isNull);
    expect(c.newChatCwd, isNull);
    expect(find.text('选择项目'), findsOneWidget);
    expect(find.text('本机'), findsOneWidget);
    expect(
      tester.getTopLeft(key('welcome-open-directory-button')).dy,
      lessThan(tester.getTopLeft(field).dy),
    );
    expect(
      tester.getCenter(key('desktop-permission-button')).dx,
      lessThan(tester.getCenter(key('desktop-model-selector')).dx),
    );
    expect(
      tester.getCenter(key('desktop-model-selector')).dx,
      lessThan(tester.getCenter(key('desktop-send-button')).dx),
    );
    await tester.enterText(field, '稍后单独发送');
    await tap('project-add-${old.cwd}');
    expect(c.newChatCwd, old.cwd);
    expect(c.selectedConversationId, isNull);
    expect(input(), isEmpty);
    expect(key('desktop-project-clear'), findsNothing);
    await tester.enterText(field, '检查这个项目');
    await tap('project-add-${old.cwd}');
    expect(input(), '检查这个项目');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await pumpFrames(tester);
    expect(input(), '稍后单独发送');
    expect(c.newChatCwd, isNull);
    expect(c.conversations.single.id, old.id);
    expect(runtime.openCalls, isEmpty);
    expect(Directory(c.scratchDirectory!).listSync(), isEmpty);
    await tap('project-add-${old.cwd}');
    await tap('desktop-permission-button');
    await tester.tap(find.text('允许项目内编辑'));
    await pumpFrames(tester);
    expect(c.newChatPermission, DesktopPermissionPolicy.edits);
    expect(c.conversations.single.id, old.id);
    await tap('desktop-send-button');
    final project = c.selectedConversation!;
    expect(project.cwd, old.cwd);
    expect(project.projectless, isFalse);
    expect(find.byType(DesktopProjectBar), findsNothing);
    expect(
      runtime.requireFake(project.id).permissionPolicy,
      DesktopPermissionPolicy.edits,
    );
    expect(runtime.openCalls.single.cwd, old.cwd);
    expect(runtime.sentPrompts.single.$2, contains('检查这个项目'));
    await tap('new-conversation-button');
    expect(c.newChatPermission, DesktopPermissionPolicy.edits);
    expect(input(), '稍后单独发送');
    await tap('desktop-send-button');
    final single = c.selectedConversation!;
    expect(single.projectless, isTrue);
    expect(single.permissionPolicy, DesktopPermissionPolicy.edits);
    expect(find.byType(DesktopProjectBar), findsNothing);
    expect(runtime.openCalls.last.cwd, single.cwd);
    expect(runtime.sentPrompts.last.$2, contains('稍后单独发送'));
    expect(Directory(c.scratchDirectory!).listSync(), hasLength(1));
    expect(c.conversations, hasLength(3));
    await tap('new-conversation-button');
    expect(find.byType(DesktopProjectBar), findsOneWidget);
    expect(find.text('选择项目'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  workbenchTest('草稿可以选择已有项目、移除项目和使用本地命令，全程不创建空会话', (tester) async {
    useSurface(tester, 1100, 680);
    final runtime = FakeDesktopRuntime();
    final c = await makeController(runtime: runtime, seed: false);
    c.ensureProject('/tmp/notes');
    await tester.pumpWidget(wrapPage(DesktopWorkbenchPage(controller: c)));
    await pumpFrames(tester);
    final field = find.byKey(const ValueKey('desktop-composer-field'));
    Future<void> tap(Finder item) async {
      await tester.tap(item);
      await pumpFrames(tester);
    }

    await tester.enterText(field, '保留草稿');
    await tap(find.byKey(const ValueKey('welcome-open-directory-button')));
    await tap(find.text('/tmp/notes'));
    expect(c.newChatCwd, '/tmp/notes');
    expect(c.draftFor(c.newChatDraftKey), '保留草稿');
    expect(find.byKey(const ValueKey('desktop-project-clear')), findsNothing);
    await tap(find.byKey(const ValueKey('welcome-open-directory-button')));
    await tap(find.text('无项目'));
    expect(c.newChatCwd, isNull);
    expect(c.draftFor(c.newChatDraftKey), '保留草稿');
    await tester.enterText(field, '/new 追加草稿');
    await tester.pump();
    await tap(find.byKey(const ValueKey('desktop-send-button')));
    expect(c.draftFor(c.newChatDraftKey), '追加草稿');
    expect(runtime.sentPrompts, isEmpty);
    expect(c.conversations, isEmpty);
    await c.drainBackgroundWrites();
    expect(c.store.loadConversations(), isEmpty);
    expect(Directory(c.scratchDirectory!).listSync(), isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  workbenchTest('首页取消选目录保留草稿，直接发送只创建一个无项目会话', (tester) async {
    useSurface(tester, 1280, 800);
    final runtime = FakeDesktopRuntime();
    final pickers = <Completer<String?>>[];
    final controller = await makeController(
      runtime: runtime,
      seed: false,
      pickDirectory: () {
        final completer = Completer<String?>();
        pickers.add(completer);
        return completer.future;
      },
    );

    await tester.pumpWidget(
      wrapPage(DesktopWorkbenchPage(controller: controller)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(controller.selectedConversation, isNull);
    expect(find.byType(ChatMessageList), findsOneWidget);
    expect(find.byType(ChatEmptyGreeting), findsOneWidget);
    expect(find.text('选择常用 Agent 快速开始'), findsNothing);

    final field = find.byKey(const ValueKey('desktop-composer-field'));
    final textField = tester.widget<TextField>(field);
    expect(textField.enabled, isTrue);

    const draftText = '首页直接输入的任务描述';
    await tester.enterText(field, draftText);
    await pumpFrames(tester, frames: 3);

    await tester.tap(
      find.byKey(const ValueKey('welcome-open-directory-button')),
    );
    await pumpFrames(tester, frames: 3);
    expect(pickers, hasLength(1));
    await tester.tap(find.byKey(const ValueKey('open-directory-button')));
    await pumpFrames(tester, frames: 2);
    expect(pickers, hasLength(1));
    expect(runtime.sentPrompts, isEmpty);

    // Cancel directory selection: draft stays in the enabled composer.
    pickers.single.complete(null);
    await pumpFrames(tester, frames: 6);
    expect(controller.selectedConversation, isNull);
    expect(runtime.sentPrompts, isEmpty);
    expect(tester.widget<TextField>(field).controller!.text, draftText);

    await tester.tap(find.byKey(const ValueKey('desktop-send-button')));
    await pumpFrames(tester, frames: 20);
    expect(pickers, hasLength(1));
    expect(controller.projects, isEmpty);
    final first = controller.selectedConversation!;
    expect(first.projectless, isTrue);
    expect(Directory(first.cwd).existsSync(), isTrue);
    expect(find.byKey(const ValueKey('project-header-none')), findsOneWidget);
    expect(runtime.openCalls.single.cwd, first.cwd);
    expect(runtime.sentPrompts.length, 1);
    expect(runtime.sentPrompts.single.$1, controller.selectedConversation!.id);
    expect(runtime.sentPrompts.single.$2, contains(draftText));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  workbenchTest('首页添加附件只打开文件选择器，保留草稿且不预先启动智能体', (tester) async {
    useSurface(tester, 1280, 800);
    final runtime = FakeDesktopRuntime()..autoRespond = false;
    var pickDirCalls = 0;
    var pickFileCalls = 0;
    final controller = await makeController(
      runtime: runtime,
      seed: false,
      pickDirectory: () async {
        pickDirCalls++;
        return '/tmp/home-attach-project';
      },
      pickFiles: () async {
        pickFileCalls++;
        return [
          DesktopAttachment.fromPath(
            '/tmp/home-attach-project/note.txt',
            size: 5,
          ),
        ];
      },
    );

    await tester.pumpWidget(
      wrapPage(DesktopWorkbenchPage(controller: controller)),
    );
    await pumpFrames(tester, frames: 4);

    expect(find.text('选择项目'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('welcome-new-conversation-button')),
      findsNothing,
    );

    await tester.enterText(
      find.byKey(const ValueKey('desktop-composer-field')),
      '先写好草稿再添加附件',
    );
    await pumpFrames(tester, frames: 3);
    await tester.tap(find.byKey(const ValueKey('desktop-attach-button')));
    for (var i = 0; i < 16; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(pickDirCalls, 0);
    expect(pickFileCalls, 1);
    expect(controller.selectedConversation, isNull);
    expect(controller.conversations, isEmpty);
    expect(controller.projects, isEmpty);
    final draft = controller.newChatDraftKey;
    expect(controller.draftFor(draft), '先写好草稿再添加附件');
    expect(controller.attachmentsFor(draft), hasLength(1));
    expect(runtime.openCalls, isEmpty);
    await tester.tap(find.byKey(const ValueKey('desktop-send-button')));
    await pumpFrames(tester, frames: 20);
    expect(controller.conversations.single.projectless, isTrue);
    expect(runtime.sentPrompts.single.$2, contains('先写好草稿再添加附件'));
    expect(controller.attachmentsFor(draft), isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  workbenchTest('窄窗口在会话列表与聊天之间切换且消息操作区不溢出', (tester) async {
    useSurface(tester, 640, 760);
    final controller = await makeController();
    await tester.pumpWidget(
      wrapPage(DesktopWorkbenchPage(controller: controller)),
    );
    await pumpFrames(tester);

    expect(find.byType(ChatMessageList), findsOneWidget);
    expect(
      find.byKey(const ValueKey('chat-app-bar-menu-button')),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('chat-app-bar-menu-button')));
    await pumpFrames(tester, frames: 8);
    final id = controller.selectedConversationId!;
    expect(find.byKey(ValueKey('sidebar-conv-$id')), findsOneWidget);

    await tester.tap(find.byKey(ValueKey('sidebar-conv-$id')));
    await pumpFrames(tester, frames: 8);
    expect(
      find.byKey(const ValueKey('desktop-composer-field')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  workbenchTest('共享视图下审批、并行派发、快捷键与手机桥接保持可用', (tester) async {
    useSurface(tester, 1280, 900);
    final runtime = FakeDesktopRuntime();
    final bridge = PhoneBridge();
    addTearDown(bridge.dispose);
    final controller = DesktopWorkbenchController(
      store: DesktopLocalStore(MemoryDesktopKeyValueBackend()),
      runtime: runtime,
      phoneBridge: bridge,
    );
    addTearDown(controller.dispose);
    await controller.init(restoreSelectedSession: false);
    final originId = (await controller.createConversation(
      cwd: '/tmp/dispatch-origin',
      title: '主会话',
      initialDraft: '公共要求',
    ))!;
    controller.selectConversation(originId, ensureOpen: false);
    runtime.seedSession(originId, sessionId: 'sess-approval').configOptions = [
      {'id': 'notifications', 'type': 'boolean', 'currentValue': true},
    ];

    var bridgeTapped = 0;
    var dispatchCalls = 0;
    await tester.pumpWidget(
      wrapPage(
        DesktopWorkbenchPage(
          controller: controller,
          onOpenPhoneBridge: (context) async => bridgeTapped++,
          showDispatchDialogFn:
              (
                context, {
                required cwd,
                required agents,
                required initialPrompt,
              }) async {
                dispatchCalls++;
                expect(cwd, '/tmp/dispatch-origin');
                expect(initialPrompt, '公共要求');
                return const [
                  DispatchTarget(
                    agentIndex: 0,
                    cwd: '/tmp/dispatch-sub',
                    prompt: '子任务',
                  ),
                ];
              },
        ),
      ),
    );
    await pumpFrames(tester);

    final composer = find.byType(DesktopComposer);
    expect(composer, findsOneWidget);
    for (final control in [
      find.text('参数'),
      find.byTooltip('打开工作区面板'),
      find.byTooltip('收起工作区面板'),
      find.text('并行派发'),
    ]) {
      expect(find.descendant(of: composer, matching: control), findsNothing);
    }

    runtime.emitPendingPermission(
      originId,
      options: const [
        DesktopPermissionOption(
          optionId: 'allow_once',
          name: '允许一次',
          kind: 'allow_once',
        ),
      ],
      toolTitle: '允许执行测试？',
    );
    await pumpFrames(tester, frames: 4);
    expect(
      find.byKey(const ValueKey('desktop-permission-card')),
      findsOneWidget,
    );
    await tester.tap(
      find.byKey(const ValueKey('permission-option-allow_once')).last,
    );
    await pumpFrames(tester, frames: 6);
    expect(runtime.replies, contains((originId, 'allow_once')));
    expect(find.byKey(const ValueKey('desktop-permission-card')), findsNothing);

    runtime.autoRespond = true;
    await tester.tap(find.byKey(const ValueKey('chat-app-bar-more-button')));
    await pumpFrames(tester);
    for (final duplicate in [
      '重命名会话',
      '手机桥接配对',
      '工作台设置',
      '收起工作区',
      '展开工作区',
    ]) {
      expect(find.text(duplicate), findsNothing);
    }
    expect(find.text('会话与工具…'), findsOneWidget);
    expect(find.text('连接其他电脑…'), findsOneWidget);
    await tester.tap(find.text('并行派发'));
    await pumpFrames(tester);
    await controller.drainBackgroundTasks();
    await pumpFrames(tester, frames: 8);
    expect(dispatchCalls, 1);
    expect(controller.conversations.length, 2);

    await tester.tap(find.byKey(const ValueKey('sidebar-phone-bridge')));
    await pumpFrames(tester);
    expect(bridgeTapped, 1);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await pumpFrames(tester, frames: 12);
    expect(controller.sidebarCollapsed, isTrue);

    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  workbenchTest('融合标题栏在侧栏展开、收起与全屏下正确避让 macOS 红绿灯且不重复侧栏按钮', (tester) async {
    useSurface(tester, 1280, 800);
    DesktopWindowChrome.instance.setDebugOverrides(
      hasTrafficLights: true,
      isFullScreen: false,
    );
    addTearDown(DesktopWindowChrome.instance.resetDebugOverrides);

    final controller = await makeController();
    await tester.pumpWidget(
      wrapPage(DesktopWorkbenchPage(controller: controller)),
    );
    await pumpFrames(tester);

    // Sidebar visible: sidebar owns traffic-light clearance & collapse button;
    // chat header does not show a duplicate sidebar toggle.
    expect(
      find.byKey(const ValueKey('sidebar-collapse-button')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('chat-app-bar-sidebar-button')),
      findsNothing,
    );
    final brandRect = tester.getRect(find.text('Anna'));
    expect(brandRect.left, greaterThanOrEqualTo(kDesktopTrafficLightInset));

    // Collapse sidebar: chat header reveals sidebar-expand button past traffic lights.
    await tester.tap(find.byKey(const ValueKey('sidebar-collapse-button')));
    await pumpFrames(tester, frames: 16);
    expect(
      find.byKey(const ValueKey('chat-app-bar-sidebar-button')),
      findsOneWidget,
    );
    final expandBtnRect = tester.getRect(
      find.byKey(const ValueKey('chat-app-bar-sidebar-button')),
    );
    expect(expandBtnRect.left, greaterThanOrEqualTo(kDesktopTrafficLightInset));
    expect(expandBtnRect.size, const Size(30, 30));

    // Entering macOS fullscreen hides traffic lights and reclaims left inset.
    DesktopWindowChrome.instance.setDebugOverrides(
      hasTrafficLights: true,
      isFullScreen: true,
    );
    await pumpFrames(tester, frames: 12);
    final fullscreenBtnRect = tester.getRect(
      find.byKey(const ValueKey('chat-app-bar-sidebar-button')),
    );
    expect(fullscreenBtnRect.left, lessThan(32));

    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  workbenchTest('独立外观设置支持调节字体大小与聊天内容宽度，输入框宽度同步跟随', (tester) async {
    useSurface(tester, 1600, 900);
    final runtime = FakeDesktopRuntime();
    final controller = await makeController(runtime: runtime);
    final selected = controller.selectedConversation!;
    runtime.seedSession(selected.id, sessionId: 'sess-appearance');
    runtime
        .requireFake(selected.id)
        .messages
        .insert(
          0,
          ChatMessageModel.userMessage('测试字体与宽度同步', id: 'u-appearance'),
        );

    await tester.pumpWidget(
      wrapPage(DesktopWorkbenchPage(controller: controller)),
    );
    await pumpFrames(tester);

    double composerWidth() => tester
        .getSize(
          find.ancestor(
            of: find.byKey(const ValueKey('desktop-composer-field')),
            matching: find.byType(OverlayPortal),
          ),
        )
        .width;
    double messageColumnWidth() => tester
        .getSize(
          find
              .descendant(
                of: find.byType(OmniContentWidth).first,
                matching: find.byType(ConstrainedBox),
              )
              .first,
        )
        .width;

    expect(controller.chatFontSize, DesktopPreferences.defaultChatFontSize);
    expect(
      controller.chatContentWidth,
      DesktopPreferences.defaultChatContentWidth,
    );
    expect(
      composerWidth(),
      closeTo(DesktopPreferences.defaultChatContentWidth, 0.5),
    );
    expect(
      messageColumnWidth(),
      closeTo(DesktopPreferences.defaultChatContentWidth, 0.5),
    );

    // Open Settings -> Appearance via Cmd+,
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.comma);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await pumpFrames(tester);

    expect(find.byKey(const ValueKey('settings-appearance')), findsOneWidget);
    // General section no longer contains Theme slider.
    expect(find.byKey(const ValueKey('theme-mode-slider')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('settings-appearance')));
    await pumpFrames(tester);
    expect(find.byKey(const ValueKey('theme-mode-slider')), findsOneWidget);

    final fontSlider = find.byKey(const ValueKey('appearance-font-size-slider'));
    final widthSlider = find.byKey(
      const ValueKey('appearance-chat-width-slider'),
    );
    expect(fontSlider, findsOneWidget);
    expect(widthSlider, findsOneWidget);

    // Adjust font size slider toward 20px and width slider toward 1100px.
    tester.widget<OmniSlider>(fontSlider).onChanged!(19.0);
    tester.widget<OmniSlider>(widthSlider).onChanged!(1080.0);
    await pumpFrames(tester);

    expect(controller.chatFontSize, 19.0);
    expect(controller.chatContentWidth, 1080.0);
    expect(find.text('19 px'), findsOneWidget);
    expect(find.text('1080 px'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('appearance-font-size-reset')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('appearance-chat-width-reset')),
      findsOneWidget,
    );

    // Return to workbench and verify chat messages + composer follow both settings.
    await tester.tap(find.byKey(const ValueKey('settings-close-button')));
    await pumpFrames(tester);

    expect(messageColumnWidth(), closeTo(1080.0, 0.5));
    expect(composerWidth(), closeTo(1080.0, 0.5));
    final composerField = tester.widget<TextField>(
      find.byKey(const ValueKey('desktop-composer-field')),
    );
    expect(composerField.style?.fontSize, 18.0);
    final userMsgText = tester.widget<Text>(find.text('测试字体与宽度同步'));
    expect(userMsgText.style?.fontSize, 19.0);

    await controller.drainBackgroundWrites();
    final saved = controller.store.loadPreferences();
    expect(saved.chatFontSize, 19.0);
    expect(saved.chatContentWidth, 1080.0);

    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
