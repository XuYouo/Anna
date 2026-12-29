import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ui/desktop/bridge/phone_bridge.dart';
import 'package:ui/desktop/desktop_controller.dart';
import 'package:ui/desktop/desktop_models.dart';
import 'package:ui/desktop/desktop_storage.dart';
import 'package:ui/desktop/desktop_theme.dart';
import 'package:ui/desktop/desktop_window_chrome.dart';
import 'package:ui/desktop/dispatch/dispatch_dialog.dart';
import 'package:ui/desktop/runtime/desktop_runtime.dart';
import 'package:ui/desktop/shell/desktop_chat_header.dart';
import 'package:ui/desktop/shell/desktop_workbench_page.dart';
import 'package:ui/desktop/workspace/workspace_panel.dart';
import 'package:ui/features/home/pages/chat/chat_page_models.dart';
import 'package:ui/features/home/pages/chat/widgets/chat_empty_greeting.dart';
import 'package:ui/features/home/pages/chat/widgets/chat_widgets.dart';
import 'package:ui/l10n/generated/app_localizations.dart';
import 'package:ui/l10n/legacy_text_localizer.dart';
import 'package:ui/models/chat_message_model.dart';
import 'package:ui/services/storage_service.dart';
import 'package:ui/widgets/omni_adaptive_layout.dart';
import 'package:ui/widgets/omni_header_body.dart';

import 'fake_desktop_runtime.dart';
import 'workbench_test_support.dart';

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
    DesktopPickDirectoryFn? pickDirectory,
    DesktopPickFilesFn? pickFiles,
    bool seed = true,
  }) async {
    final store = DesktopLocalStore(MemoryDesktopKeyValueBackend());
    final controller = DesktopWorkbenchController(
      store: store,
      runtime: runtime ?? FakeDesktopRuntime(),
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
    expect(find.byType(WorkspacePanel), findsNothing);
    expect(
      find.byKey(const ValueKey('chat-app-bar-workspace-button')),
      findsOneWidget,
    );

    await tester.tap(
      find.byKey(const ValueKey('chat-app-bar-workspace-button')),
    );
    await pumpFrames(tester, frames: 20);

    expect(controller.workspacePanelOpen, isTrue);
    expect(find.byType(WorkspacePanel), findsOneWidget);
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

    expect(find.byType(WorkspacePanel), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  workbenchTest('首页可直接输入：选目录取消保留草稿，选定后带草稿启动 Agent 且只发送一次', (tester) async {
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

    // Tap send twice while directory picker is open: only one directory pick in flight.
    await tester.tap(find.byKey(const ValueKey('desktop-send-button')));
    await pumpFrames(tester, frames: 3);
    expect(pickers.length, 1);
    await tester.tap(
      find.byKey(const ValueKey('desktop-send-button')),
      warnIfMissed: false,
    );
    await pumpFrames(tester, frames: 2);
    expect(pickers.length, 1);
    expect(runtime.sentPrompts, isEmpty);

    // Cancel directory selection: draft stays in the enabled composer.
    pickers.single.complete(null);
    await pumpFrames(tester, frames: 6);
    expect(controller.selectedConversation, isNull);
    expect(runtime.sentPrompts, isEmpty);
    expect(tester.widget<TextField>(field).controller!.text, draftText);

    // Confirm directory selection: draft transfers, Agent starts and prompt sends once.
    await tester.tap(find.byKey(const ValueKey('desktop-send-button')));
    await pumpFrames(tester, frames: 3);
    expect(pickers.length, 2);
    pickers.last.complete('/tmp/home-selected-project');
    await pumpFrames(tester, frames: 20);

    expect(controller.selectedConversation, isNotNull);
    expect(controller.selectedConversation!.cwd, '/tmp/home-selected-project');
    expect(runtime.openCalls, isNotEmpty);
    expect(runtime.openCalls.first.cwd, '/tmp/home-selected-project');
    expect(runtime.sentPrompts.length, 1);
    expect(runtime.sentPrompts.single.$1, controller.selectedConversation!.id);
    expect(runtime.sentPrompts.single.$2, contains(draftText));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  workbenchTest('首页轻量目录入口与附件先选目录、保留草稿并启动会话', (tester) async {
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

    // Single lightweight text entry instead of two large buttons.
    expect(find.widgetWithText(TextButton, '选择项目目录'), findsOneWidget);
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

    expect(pickDirCalls, 1);
    expect(pickFileCalls, 1);
    final conv = controller.selectedConversation;
    expect(conv, isNotNull);
    expect(conv!.cwd, '/tmp/home-attach-project');
    expect(controller.draftFor(conv.id), '先写好草稿再添加附件');
    expect(controller.attachmentsFor(conv.id), hasLength(1));
    expect(runtime.openCalls, isNotEmpty);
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
    runtime.seedSession(originId, sessionId: 'sess-approval');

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
    await tester.tap(find.byKey(const ValueKey('desktop-dispatch-button')));
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 40));
    }
    await controller.drainBackgroundTasks();
    await pumpFrames(tester, frames: 8);
    expect(dispatchCalls, 1);
    expect(controller.conversations.length, 2);

    await tester.tap(find.byKey(const ValueKey('chat-app-bar-more-button')));
    await pumpFrames(tester);
    await tester.tap(find.text('手机桥接配对').last);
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
    final brandRect = tester.getRect(find.text('Omnibot'));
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
}
