import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ui/desktop/bridge/phone_bridge.dart';
import 'package:ui/desktop/desktop_app.dart';
import 'package:ui/desktop/desktop_controller.dart';
import 'package:ui/desktop/desktop_models.dart';
import 'package:ui/desktop/desktop_storage.dart';
import 'package:ui/desktop/dispatch/dispatch_dialog.dart';
import 'package:ui/desktop/runtime/desktop_runtime.dart';
import 'package:ui/desktop/shell/desktop_composer.dart';
import 'package:ui/desktop/shell/desktop_right_pane_tabs.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ui/desktop/workspace/workspace_panel.dart';
import 'package:ui/services/storage_service.dart';
import 'package:ui/l10n/legacy_text_localizer.dart';
import 'package:ui/models/chat_message_model.dart';

import 'fake_desktop_runtime.dart';
import 'workbench_test_support.dart';

Future<void> pumpFrames(
  WidgetTester tester, {
  int frames = 14,
  Duration step = const Duration(milliseconds: 60),
}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(step);
  }
}

Future<void> dismissSnackBar(WidgetTester tester) async {
  final state = tester.state<ScaffoldMessengerState>(
    find.byType(ScaffoldMessenger).first,
  );
  state.hideCurrentSnackBar();
  await tester.pump(const Duration(milliseconds: 300));
}

void useLargeDesktopSurface(WidgetTester tester) {
  tester.view.physicalSize = const Size(1440, 900);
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

  workbenchTest('桌面全流程：打开目录、发送与代码复制、模型/模式切换、审批、附件、改名与主题', (tester) async {
    useLargeDesktopSurface(tester);
    final tempDir = Directory.systemTemp.createTempSync('omni_desktop_full');
    addTearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });
    final noteFile = File('${tempDir.path}/note.txt');
    noteFile.writeAsStringSync('hello');

    final runtime = FakeDesktopRuntime();
    final bridge = PhoneBridge();
    addTearDown(bridge.dispose);
    final store = DesktopLocalStore(MemoryDesktopKeyValueBackend());
    var phoneBridgeTapped = 0;

    await tester.pumpWidget(
      OmniDesktopApp(
        store: store,
        runtime: runtime,
        phoneBridge: bridge,
        restoreSelectedSessionOnLaunch: false,
        initializeStorage: () async {},
        initializeBackground: () async {},
        probeCliOnLaunch: false,
        pickDirectory: () async => tempDir.path,
        pickFiles: () async => [
          DesktopAttachment.fromPath(noteFile.path, size: 5),
        ],
        onOpenPhoneBridge: (context) async => phoneBridgeTapped++,
      ),
    );
    await pumpFrames(tester);

    // Welcome view -> open directory.
    expect(
      find.byKey(const ValueKey('welcome-open-directory-button')),
      findsOneWidget,
    );
    await tester.tap(
      find.byKey(const ValueKey('welcome-open-directory-button')),
    );
    await pumpFrames(tester);

    expect(
      find.byKey(const ValueKey('desktop-composer-field')),
      findsOneWidget,
    );
    expect(find.text(desktopFileName(tempDir.path)), findsWidgets);

    // Type and send prompt; runtime auto-connects and replies.
    await tester.enterText(
      find.byKey(const ValueKey('desktop-composer-field')),
      '请运行测试并总结结果',
    );
    await pumpFrames(tester, frames: 2);
    await tester.tap(find.byKey(const ValueKey('desktop-send-button')));
    await pumpFrames(tester, frames: 20);

    expect(runtime.sentPrompts, isNotEmpty);
    expect(runtime.sentPrompts.first.$2, contains('请运行测试并总结结果'));
    expect(find.textContaining('这是回复内容'), findsWidgets);
    expect(find.text('Model A'), findsOneWidget);

    // Switch model and mode through real dropdown menus.
    await tester.tap(find.text('Model A'));
    await pumpFrames(tester);
    await tester.tap(find.text('Model B').last);
    await pumpFrames(tester);
    final selectedId = runtime.sentPrompts.first.$1;
    expect(runtime.modelChanges, contains((selectedId, 'model-b')));

    await tester.tap(find.text('默认模式'));
    await pumpFrames(tester);
    await tester.tap(find.text('计划模式').last);
    await pumpFrames(tester);
    expect(runtime.modeChanges, contains((selectedId, 'mode-plan')));

    // Pending permission sticky card -> approve via reply option.
    runtime.emitPendingPermission(
      selectedId,
      toolTitle: '允许执行 flutter test？',
      options: const [
        DesktopPermissionOption(
          optionId: 'allow_once',
          name: '允许一次',
          kind: 'allow_once',
        ),
        DesktopPermissionOption(
          optionId: 'reject_once',
          name: '拒绝',
          kind: 'reject_once',
        ),
      ],
    );
    await pumpFrames(tester, frames: 4);
    expect(find.text('允许执行 flutter test？'), findsWidgets);
    await tester.tap(
      find.byKey(const ValueKey('permission-option-allow_once')).last,
    );
    await pumpFrames(tester, frames: 6);
    expect(runtime.replies.single, (selectedId, 'allow_once'));

    // Attachment chip -> sent as structured ACP attachment without path text pollution.
    await tester.tap(find.byKey(const ValueKey('desktop-attach-button')));
    await pumpFrames(tester);
    expect(find.text('note.txt'), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey('desktop-composer-field')),
      '看看这个附件',
    );
    await pumpFrames(tester, frames: 2);
    await tester.tap(find.byKey(const ValueKey('desktop-send-button')));
    await pumpFrames(tester, frames: 20);
    expect(runtime.sentPrompts.last.$2, '看看这个附件');
    expect(runtime.sentPrompts.last.$2, isNot(contains('附件文件路径')));
    expect(runtime.sentAttachments.last.$2.single.path, noteFile.path);

    // Rename via sidebar conversation context menu.
    await tester.tap(
      find.byKey(ValueKey('sidebar-conv-$selectedId')),
      buttons: kSecondaryButton,
    );
    await pumpFrames(tester);
    await tester.tap(find.text('重命名'));
    await pumpFrames(tester);
    await tester.enterText(
      find.byKey(const ValueKey('sidebar-rename-field')),
      '桌面集成会话',
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await pumpFrames(tester);
    expect(find.text('桌面集成会话'), findsWidgets);

    // Phone bridge entry invokes bridge flow from the sidebar footer.
    await tester.tap(find.byKey(const ValueKey('sidebar-phone-bridge')));
    await pumpFrames(tester);
    expect(phoneBridgeTapped, 1);

    // Workspace right panel opens to the New Tab launcher, then Files mounts
    // the real WorkspacePanel in temp directory.
    await tester.tap(
      find.byKey(const ValueKey('chat-app-bar-workspace-button')),
    );
    await pumpFrames(tester, frames: 20);
    expect(find.byType(DesktopRightPaneNewTab), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('right-pane-new-tab-files')));
    await pumpFrames(tester, frames: 12);
    expect(find.byType(WorkspacePanel), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('chat-app-bar-workspace-button')),
    );
    await pumpFrames(tester, frames: 6);
    expect(find.byType(WorkspacePanel), findsNothing);

    // Sidebar collapse via sidebar button & expand via integrated header button.
    await tester.tap(find.byKey(const ValueKey('sidebar-collapse-button')));
    await pumpFrames(tester, frames: 12);
    await tester.tap(find.byKey(const ValueKey('chat-app-bar-sidebar-button')));
    await pumpFrames(tester, frames: 12);

    // Theme switch to dark from sidebar bottom menu.
    await tester.tap(find.byKey(const ValueKey('sidebar-theme-menu')));
    await pumpFrames(tester);
    await tester.tap(find.text('深色').last);
    await pumpFrames(tester, frames: 18);
    expect(
      Theme.of(tester.element(find.byType(DesktopComposer))).brightness,
      Brightness.dark,
    );
  });

  workbenchTest('代码块点击复制到剪贴板', (tester) async {
    useLargeDesktopSurface(tester);
    String? clipboard;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            clipboard = (call.arguments as Map)['text']?.toString();
          }
          return null;
        });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });

    final store = DesktopLocalStore(MemoryDesktopKeyValueBackend());
    await store.saveConversations([
      DesktopConversationRecord(
        id: 'seed',
        cwd: '/tmp',
        title: '代码会话',
        presetId: 'codex',
        executable: 'fake',
        sessionId: 'sess-seed',
        createdAt: 1,
        updatedAt: 1,
      ),
    ]);
    final runtime = FakeDesktopRuntime();
    final session = runtime.seedSession('seed', sessionId: 'sess-seed');
    session.messages.insert(
      0,
      ChatMessageModel.assistantMessage(
        '下面是示例代码：\n\n```dart\nprint("hi");\n```',
        id: 'code-msg',
      ),
    );

    final controller = DesktopWorkbenchController(
      store: store,
      runtime: runtime,
    );
    addTearDown(controller.dispose);
    await controller.init(restoreSelectedSession: false);
    controller.selectConversation('seed', ensureOpen: false);

    await tester.pumpWidget(
      OmniDesktopApp(
        controller: controller,
        restoreSelectedSessionOnLaunch: false,
        initializeStorage: () async {},
        initializeBackground: () async {},
        probeCliOnLaunch: false,
      ),
    );
    await pumpFrames(tester);

    expect(find.text('print("hi");'), findsWidgets);
    await tester.tap(find.text('print("hi");').first);
    await pumpFrames(tester, frames: 4);
    expect(clipboard, contains('print("hi");'));
  });

  workbenchTest('多会话草稿隔离、停止按钮与重启后草稿/历史/选中会话恢复', (tester) async {
    useLargeDesktopSurface(tester);
    final backend = MemoryDesktopKeyValueBackend();
    final store = DesktopLocalStore(backend);
    final runtime = FakeDesktopRuntime()..autoRespond = false;
    final controller = DesktopWorkbenchController(
      store: store,
      runtime: runtime,
    );
    addTearDown(controller.dispose);
    await controller.init(restoreSelectedSession: false);
    final idA = (await controller.createConversation(
      cwd: '/tmp/projectA',
      title: '会话 Alpha',
    ))!;
    final idB = (await controller.createConversation(
      cwd: '/tmp/projectA',
      title: '会话 Beta',
    ))!;

    await tester.pumpWidget(
      OmniDesktopApp(
        controller: controller,
        restoreSelectedSessionOnLaunch: false,
        initializeStorage: () async {},
        initializeBackground: () async {},
        probeCliOnLaunch: false,
      ),
    );
    await pumpFrames(tester);

    // Draft isolation between conversations A and B.
    await tester.tap(find.byKey(ValueKey('sidebar-conv-$idA')));
    await pumpFrames(tester, frames: 8);
    await tester.enterText(
      find.byKey(const ValueKey('desktop-composer-field')),
      'Alpha 的未发送草稿',
    );
    await pumpFrames(tester, frames: 2);

    await tester.tap(find.byKey(ValueKey('sidebar-conv-$idB')));
    await pumpFrames(tester, frames: 8);
    expect(controller.selectedConversationId, idB);

    // Send message in B, verify busy state and Stop button cancels it.
    await tester.enterText(
      find.byKey(const ValueKey('desktop-composer-field')),
      '请执行长任务',
    );
    await pumpFrames(tester, frames: 2);
    await tester.tap(find.byKey(const ValueKey('desktop-send-button')));
    await pumpFrames(tester, frames: 10);
    expect(runtime.lookup(idB)?.busy, isTrue);
    expect(find.byKey(const ValueKey('desktop-stop-button')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('desktop-stop-button')));
    await pumpFrames(tester, frames: 10);
    expect(runtime.canceledIds, contains(idB));
    expect(runtime.lookup(idB)?.busy, isFalse);

    // Switch back to A: original unsent draft restored in composer.
    await tester.tap(find.byKey(ValueKey('sidebar-conv-$idA')));
    await pumpFrames(tester, frames: 10);
    final textField = tester.widget<TextField>(
      find.byKey(const ValueKey('desktop-composer-field')),
    );
    expect(textField.controller!.text, 'Alpha 的未发送草稿');
    await dismissSnackBar(tester);

    // Simulate quit & restart over persisted backend.
    await controller.closeSession(idB);
    await controller.flushDrafts();
    await controller.drainBackgroundWrites();

    final runtime2 = FakeDesktopRuntime();
    final controller2 = DesktopWorkbenchController(
      store: DesktopLocalStore(backend),
      runtime: runtime2,
    );
    await controller2.init(restoreSelectedSession: true);
    expect(controller2.selectedConversationId, idA);
    expect(controller2.draftFor(idA), 'Alpha 的未发送草稿');
    await controller2.ensureSessionOpen(idB);
    expect(
      controller2
          .messagesFor(idB)
          .any((m) => m.text?.contains('请执行长任务') ?? false),
      isTrue,
    );
    controller2.dispose();
  });

  workbenchTest('从对话选项并行派发，确认后并发创建会话并保留失败草稿', (tester) async {
    useLargeDesktopSurface(tester);
    final backend = MemoryDesktopKeyValueBackend();
    final store = DesktopLocalStore(backend);
    final runtime = FakeDesktopRuntime()..autoRespond = false;
    final controller = DesktopWorkbenchController(
      store: store,
      runtime: runtime,
    );
    addTearDown(controller.dispose);
    await controller.init(restoreSelectedSession: false);
    final originId = (await controller.createConversation(
      cwd: '/tmp/origin-proj',
      title: '主会话',
      initialDraft: '公共重构要求',
    ))!;
    runtime.openFailureForCwd = '/tmp/dispatch-fail-wt';

    String? dialogCwd;
    List<AgentCliPreset>? dialogAgents;
    String? dialogInitialPrompt;

    await tester.pumpWidget(
      OmniDesktopApp(
        controller: controller,
        restoreSelectedSessionOnLaunch: false,
        initializeStorage: () async {},
        initializeBackground: () async {},
        probeCliOnLaunch: false,
        showDispatchDialogFn:
            (
              context, {
              required cwd,
              required agents,
              required initialPrompt,
            }) async {
              dialogCwd = cwd;
              dialogAgents = agents;
              dialogInitialPrompt = initialPrompt;
              return const [
                DispatchTarget(
                  agentIndex: 0,
                  cwd: '/tmp/dispatch-ok-wt',
                  prompt: '子任务 1',
                ),
                DispatchTarget(
                  agentIndex: 1,
                  cwd: '/tmp/dispatch-fail-wt',
                  prompt: '子任务 2 失败草稿',
                  branch: 'feat/fail',
                ),
              ];
            },
      ),
    );
    await pumpFrames(tester);

    expect(controller.selectedConversationId, originId);
    runtime.autoRespond = true;
    await tester.tap(find.byKey(const ValueKey('chat-app-bar-more-button')));
    await pumpFrames(tester);
    await tester.tap(find.text('并行派发'));
    await pumpFrames(tester);

    expect(dialogCwd, '/tmp/origin-proj');
    expect(dialogAgents, isNotEmpty);
    expect(dialogInitialPrompt, '公共重构要求');
    expect(controller.draftFor(originId), isEmpty);
    expect(controller.conversations.length, 3);
    expect(
      controller.projects.map((p) => p.cwd),
      containsAll(['/tmp/dispatch-ok-wt', '/tmp/dispatch-fail-wt']),
    );

    await controller.drainBackgroundTasks();
    await pumpFrames(tester, frames: 12);

    expect(controller.dispatchFailedConversationIds, isNotEmpty);
    expect(
      find.byKey(const ValueKey('view-failed-dispatch-button')),
      findsOneWidget,
    );
    await dismissSnackBar(tester);
    await tester.tap(find.byKey(const ValueKey('view-failed-dispatch-button')));
    await pumpFrames(tester, frames: 10);

    // Failed target conversation selected and its draft loaded into composer.
    final selectedId = controller.selectedConversationId!;
    expect(controller.draftFor(selectedId), '子任务 2 失败草稿');
    final textField = tester.widget<TextField>(
      find.byKey(const ValueKey('desktop-composer-field')),
    );
    expect(textField.controller!.text, '子任务 2 失败草稿');
  });

  workbenchTest('快捷键 ⌘B 收起侧栏、⌘K 打开快速搜索并跳转会话', (tester) async {
    useLargeDesktopSurface(tester);
    final backend = MemoryDesktopKeyValueBackend();
    final controller = DesktopWorkbenchController(
      store: DesktopLocalStore(backend),
      runtime: FakeDesktopRuntime(),
    );
    addTearDown(controller.dispose);
    await controller.init(restoreSelectedSession: false);
    final id1 = (await controller.createConversation(
      cwd: '/tmp/shortcut',
      title: 'Alpha 任务',
      startSession: false,
    ))!;
    final id2 = (await controller.createConversation(
      cwd: '/tmp/shortcut',
      title: 'Beta 修复',
      startSession: false,
    ))!;

    await tester.pumpWidget(
      OmniDesktopApp(
        controller: controller,
        restoreSelectedSessionOnLaunch: false,
        initializeStorage: () async {},
        initializeBackground: () async {},
        probeCliOnLaunch: false,
      ),
    );
    await pumpFrames(tester);
    expect(controller.selectedConversationId, id2);

    // Clicking outside a macOS text field leaves focus on the nearest scope.
    final field = find.byKey(const ValueKey('desktop-composer-field'));
    await tester.enterText(field, '保留这段草稿');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    await tester.pump();
    expect(controller.sidebarCollapsed, isFalse);
    tester.widget<TextField>(field).focusNode!.unfocus();
    await pumpFrames(tester, frames: 2);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await pumpFrames(tester, frames: 10);
    expect(controller.sidebarCollapsed, isTrue);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await pumpFrames(tester, frames: 10);
    expect(controller.sidebarCollapsed, isFalse);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await pumpFrames(tester, frames: 10);
    expect(find.byKey(const ValueKey('quick-search-field')), findsOneWidget);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pump();
    expect(controller.selectedConversationId, id2);

    await tester.enterText(
      find.byKey(const ValueKey('quick-search-field')),
      'Alpha',
    );
    await pumpFrames(tester, frames: 4);
    FocusManager.instance.primaryFocus!.unfocus();
    await pumpFrames(tester, frames: 2);
    await tester.sendKeyEvent(LogicalKeyboardKey.numpadEnter);
    await pumpFrames(tester, frames: 10);
    expect(controller.selectedConversationId, id1);
  });

  workbenchTest('首页暂存不创建会话，设置换页后搜索和返回仍可用', (tester) async {
    useLargeDesktopSurface(tester);
    final store = DesktopLocalStore(MemoryDesktopKeyValueBackend());
    final runtime = FakeDesktopRuntime();
    final controller = DesktopWorkbenchController(
      store: store,
      runtime: runtime,
    );
    addTearDown(controller.dispose);
    await controller.init(restoreSelectedSession: false);
    await tester.pumpWidget(
      OmniDesktopApp(
        controller: controller,
        initializeStorage: () async {},
        initializeBackground: () async {},
        probeCliOnLaunch: false,
      ),
    );
    await pumpFrames(tester);
    Future<void> command(LogicalKeyboardKey key) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(key);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await pumpFrames(tester);
    }

    final field = find.byKey(const ValueKey('desktop-composer-field'));
    final editor = tester.widget<TextField>(field).controller!;
    await tester.enterText(field, '**首页**');
    tester.widget<TextField>(field).focusNode!.unfocus();
    await pumpFrames(tester, frames: 2);
    await command(LogicalKeyboardKey.keyS);
    expect(editor.text, isEmpty);
    await command(LogicalKeyboardKey.keyS);
    expect(editor.text, '**首页**');
    expect(runtime.openCalls, isEmpty);
    expect(controller.conversations, isEmpty);
    await command(LogicalKeyboardKey.comma);
    await tester.tap(find.byKey(const ValueKey('settings-shortcuts')));
    await pumpFrames(tester);
    await command(LogicalKeyboardKey.keyF);
    final search = find.descendant(
      of: find.byKey(const ValueKey('settings-search')),
      matching: find.byType(EditableText),
    );
    expect(tester.widget<EditableText>(search).focusNode.hasFocus, isTrue);
    await tester.enterText(search, 'markdown');
    await tester.pump();
    expect(find.byKey(const ValueKey('settings-shortcuts')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('settings-general')));
    await pumpFrames(tester);
    await tester.tap(find.text('输入框实时渲染 Markdown'));
    await pumpFrames(tester);
    await command(LogicalKeyboardKey.bracketLeft);
    expect(find.byKey(const ValueKey('desktop-settings-page')), findsNothing);
    expect(tester.widget<TextField>(field).controller, same(editor));
    expect(editor.text, '**首页**');
    await controller.drainBackgroundWrites();
    expect(store.loadPreferences().composerMarkdown, isFalse);
  });
}
