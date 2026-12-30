import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ui/desktop/conversations/thread_context.dart';
import 'package:ui/desktop/desktop_app.dart';
import 'package:ui/desktop/desktop_controller.dart';
import 'package:ui/desktop/desktop_models.dart';
import 'package:ui/desktop/desktop_storage.dart';
import 'package:ui/desktop/runtime/desktop_runtime.dart';
import 'package:ui/l10n/legacy_text_localizer.dart';
import 'package:ui/models/chat_message_model.dart';
import 'package:ui/services/storage_service.dart';

import 'fake_desktop_runtime.dart';
import 'workbench_test_support.dart';

void main() {
  late DesktopWorkbenchController c;
  late FakeDesktopRuntime runtime;
  late String root;
  late WidgetTester ui;
  Finder key(String value) => find.byKey(ValueKey(value));
  Future<void> frames([int count = 10]) async {
    for (var i = 0; i < count; i++) {
      await ui.pump(const Duration(milliseconds: 65));
    }
  }

  Future<void> press(Finder finder) async {
    await ui.ensureVisible(finder);
    await frames(2);
    await ui.tap(finder);
    await frames();
  }

  Future<void> boot(
    WidgetTester tester, {
    Size size = const Size(1480, 900),
  }) async {
    ui = tester;
    ui.view.physicalSize = size;
    ui.view.devicePixelRatio = 1;
    addTearDown(ui.view.reset);
    SharedPreferences.setMockInitialValues({});
    await StorageService.init();
    LegacyTextLocalizer.setResolvedLocale(const Locale('zh'));
    addTearDown(LegacyTextLocalizer.clearResolvedLocale);
    final dir = Directory.systemTemp.createTempSync('agent-views-');
    runtime = FakeDesktopRuntime();
    final store = DesktopLocalStore(
      MemoryDesktopKeyValueBackend(),
      historyStore: InMemoryConversationHistoryStore(),
    );
    c = DesktopWorkbenchController(
      store: store,
      runtime: runtime,
      scheduleTimers: false,
      scratchDirectory: '${dir.path}/scratch',
      resolveExecutable: (s) => '/test/$s',
      isExecutableFile: (_) => true,
    );
    addTearDown(() {
      c.dispose();
      runtime.dispose();
      dir.deleteSync(recursive: true);
    });
    await c.init(restoreSelectedSession: false);
    root = (await c.createConversation(cwd: dir.path, title: '整理本周变更'))!;
    await c.ensureSessionOpen(root);
    await ui.pumpWidget(
      OmniDesktopApp(
        controller: c,
        store: store,
        probeCliOnLaunch: false,
        initializeStorage: () async {},
        initializeBackground: () async {},
        restoreSelectedSessionOnLaunch: false,
      ),
    );
    await frames();
  }

  Future<void> close() async {
    expect(ui.takeException(), isNull);
    await ui.pumpWidget(const SizedBox.shrink());
    await frames();
  }

  Future<void> seed() async {
    await c.sendMessage(root, '请分工检查代码与测试');
    final session = runtime.controlledSessions[root]!;
    final turn = session.lastPromptMessageId!.replaceFirst(
      RegExp(r'-user$'),
      '-ai',
    );
    for (var index = 0; index < 4; index++) {
      session.subagents['child$index'] = AcpSubagentSession.fromJson({
        'root': session.sessionId,
        'parent': index == 1 ? 'child0' : session.sessionId,
        'session': 'child$index',
        'title': ['检查接口', '检查异常处理', '验证文档', '运行测试'][index],
        'model': 'model-b',
        'state': {'state': 'idle', 'stopReason': 'end_turn'},
        'turns': [turn],
        'start': 1000,
        'end': 6000,
        'messages': [
          ChatMessageModel(
            id: 'answer-$index',
            type: 1,
            user: 2,
            content: {'text': '子智能体 $index 的独立结果'},
          ).toJson(),
          if (index == 0)
            ChatMessageModel(
              id: 'task',
              type: 1,
              user: 1,
              content: {
                'text': '请检查接口',
                'sessionMessage': true,
                'senderSessionId': session.sessionId,
                'recipientSessionId': 'child0',
              },
            ).toJson(),
        ],
      });
    }
    runtime.emitSubagentUpdate(root);
    await c.startRelated(
      root,
      kind: DesktopThreadKind.delegated,
      title: '校对报告',
      reveal: false,
      inherit: false,
      parentTurn: turn,
    );
    await frames();
  }

  workbenchTest('原生子智能体按轮折叠、更多、嵌套跳转、主区域只读与返回，保持父会话', (tester) async {
    await boot(tester);
    await seed();
    c.setDraft(root, '留在主会话');
    await frames();
    expect(key('subagents-$root'), findsOneWidget);
    expect(find.text('5 个子智能体 · 5 秒'), findsOneWidget);
    await press(key('toggle-turn-subagents'));
    expect(find.text('检查接口'), findsOneWidget);
    expect(find.text('运行测试'), findsNothing);
    await press(key('toggle-more-subagents'));
    expect(find.text('运行测试'), findsOneWidget);
    await press(key('toggle-more-subagents'));
    expect(find.text('运行测试'), findsNothing);
    await press(find.text('检查接口'));
    expect(find.text('来自父会话'), findsOneWidget);
    expect(find.text('只读 · 回到父会话发送消息'), findsOneWidget);
    expect(key('desktop-composer-field'), findsOneWidget);
    expect(runtime.sessions.keys, [root]);
    await press(find.text('检查异常处理').last);
    expect(find.text('返回上级子智能体'), findsOneWidget);
    await press(key('native-open-main'));
    expect(key('desktop-composer-field'), findsNothing);
    expect(c.selectedConversationId, root);
    await press(key('native-back-true'));
    await press(key('native-back-true'));
    expect(c.draftFor(root), '留在主会话');
    expect(runtime.sessions.keys, [root]);
    expect(runtime.sentPrompts, hasLength(1));
    await close();
  });

  workbenchTest('子任务在右侧独立对话，审批可从父会话响应，修饰键和中键切换主区域', (tester) async {
    await boot(tester);
    await seed();
    final child = c.childrenOf(root).single;
    await c.ensureSessionOpen(child.id);
    runtime.emitPendingPermission(
      child.id,
      options: const [
        DesktopPermissionOption(
          optionId: 'approve',
          name: '允许',
          kind: 'allow_once',
        ),
      ],
    );
    await frames();
    expect(find.text('来自「校对报告」'), findsOneWidget);
    await press(key('permission-option-approve'));
    expect(runtime.replies, [(child.id, 'approve')]);
    await press(key('subagents-$root'));
    final list = key('agent-list-$root');
    expect(list, findsOneWidget);
    await press(find.descendant(of: list, matching: find.text('校对报告')));
    expect(c.sideConversation?.id, child.id);
    expect(key('desktop-composer-field'), findsNWidgets(2));
    await tester.enterText(key('desktop-composer-field').last, '补一段总结');
    await frames();
    await press(key('desktop-send-button').last);
    expect(runtime.sentPrompts.last, (child.id, '补一段总结'));
    expect(c.selectedConversationId, root);
    await press(key('subagents-$root'));
    final row = find.descendant(of: list, matching: find.text('校对报告'));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.tap(row);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await frames();
    expect(c.selectedConversationId, child.id);
    await press(find.text('回到父会话'));
    await press(key('subagents-$root'));
    await tester.tap(
      row,
      kind: PointerDeviceKind.mouse,
      buttons: kMiddleMouseButton,
    );
    await frames();
    expect(c.selectedConversationId, child.id);
    await close();
  });

  workbenchTest('默认主区域可用修饰键反向打开侧栏，删除原生分支保留兄弟和父会话', (tester) async {
    await boot(tester);
    await seed();
    c.setOpenRelatedInMain(true);
    await frames();
    await press(key('toggle-turn-subagents'));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.tap(find.text('检查接口'));
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await frames();
    expect(key('native-open-main'), findsOneWidget);
    await press(key('native-close-side'));
    await press(find.text('检查接口'));
    expect(key('desktop-composer-field'), findsNothing);
    await press(key('native-agent-menu'));
    await press(find.text('删除子智能体'));
    await press(find.text('删除'));
    expect(
      c.nativeThreads(root).map((e) => e.child.sessionId),
      unorderedEquals(['child2', 'child3']),
    );
    expect(c.childrenOf(root).single.title, '校对报告');
    expect(c.selectedConversationId, root);
    expect(key('desktop-composer-field'), findsOneWidget);
    runtime.emitSubagentUpdate(root);
    await frames();
    expect(c.nativeThreads(root), hasLength(2));
    expect(runtime.sentPrompts, hasLength(1));
    await close();
  });

  workbenchTest('远端子智能体主区域和侧栏均只读，打开历史不连接不发送', (tester) async {
    await boot(tester);
    final worker = (await c.createConversation(
      cwd: c.recordById(root)!.cwd,
      preset: const AgentCliPreset(
        id: 'linked-fake',
        name: '远端',
        executable: '',
      ),
      title: '跨机复核',
      select: false,
      thread: DesktopThreadContext(
        kind: DesktopThreadKind.delegated,
        parentId: root,
        environmentId: 'linked-fake',
        remoteLabel: '远端 Mac',
        remoteCwd: '/tmp/repo',
      ),
    ))!;
    await frames();
    await press(key('subagents-$root'));
    await press(
      find.descendant(of: key('agent-list-$root'), matching: find.text('跨机复核')),
    );
    expect(key('linked-side-$worker'), findsOneWidget);
    expect(key('desktop-composer-field'), findsOneWidget);
    await press(key('native-open-main'));
    expect(key('linked-main-$worker'), findsOneWidget);
    expect(key('desktop-composer-field'), findsNothing);
    await press(key('native-back-true'));
    expect(c.selectedConversationId, root);
    expect(runtime.sessions.keys, [root]);
    expect(runtime.sentPrompts, isEmpty);
    await close();
  });

  workbenchTest('复用原生助手时旧轮保留自己的耗时和入口，只有最新一轮显示待处理请求', (tester) async {
    await boot(tester);
    final session = runtime.controlledSessions[root]!;
    final turns = <String>[];
    for (final seconds in [12, 7]) {
      await c.sendMessage(root, '复核第${turns.length + 1}次');
      final reply = session.messages.first;
      turns.add(reply.runId!);
      session.messages[0] = reply.copyWith(
        turnUsage: {'durationMs': seconds * 1000},
      );
    }
    session.subagents['review'] = AcpSubagentSession.fromJson({
      'root': session.sessionId,
      'parent': session.sessionId,
      'session': 'review',
      'title': '继续复核',
      'turns': turns,
      'messages': [],
    });
    session.permission = const DesktopPermissionRequest(
      childSessionId: 'review',
      toolCallId: 'ask',
      toolTitle: '执行测试',
      options: [
        DesktopPermissionOption(optionId: 'ok', name: '允许', kind: 'allow_once'),
      ],
    );
    runtime.emitSubagentUpdate(root);
    await frames();
    final old = find.text('1 个子智能体 · 12 秒');
    expect(old, findsOneWidget);
    expect(find.text('1 个子智能体 · 1 个进行中 · 7 秒'), findsOneWidget);
    await press(old);
    expect(find.text('后续已追加'), findsOneWidget);
    expect(find.text('待审批'), findsOneWidget);
    await press(key('permission-option-ok'));
    expect(find.text('1 个子智能体 · 7 秒'), findsOneWidget);
    expect(old, findsOneWidget);
    await close();
  });

  workbenchTest('同连接子智能体审批轮换，先处理第二个请求', (tester) async {
    await boot(tester);
    await seed();
    final session = runtime.controlledSessions[root]!;
    DesktopPermissionRequest make(String child) => DesktopPermissionRequest(
      childSessionId: child,
      toolCallId: 'same',
      toolTitle: '审批测试',
      options: const [
        DesktopPermissionOption(optionId: 'ok', name: '允许', kind: 'allow_once'),
      ],
    );
    final first = make('child0');
    session.permission = first;
    session.morePermissions.add(make('child1'));
    runtime.emitSubagentUpdate(root);
    await frames();
    c.setConversationArchived(root, true);
    expect(c.recordById(root)!.archived, isFalse);
    await c.deleteConversation(root);
    expect(c.recordById(root), isNotNull);
    expect(find.text('来自「检查接口」'), findsOneWidget);
    await press(find.textContaining('下一条  1/2'));
    expect(find.text('来自「检查异常处理」'), findsOneWidget);
    await press(key('permission-option-ok'));
    expect(session.pendingPermissions, [first]);
    expect(find.text('来自「检查接口」'), findsOneWidget);
    await press(key('permission-option-ok'));
    expect(session.pendingPermissions, isEmpty);
    await close();
  });

  workbenchTest('项目会话可以打开电脑配对界面，配对信息遮挡且校验失败可重填', (tester) async {
    await boot(tester);
    await press(key('chat-app-bar-more-button'));
    await press(find.text('连接其他电脑…'));
    await frames(15);
    final sheet = find.byType(TextField);
    expect(ui.widget<TextField>(sheet.last).obscureText, isTrue);
    await tester.enterText(sheet.at(sheet.evaluate().length - 2), '测试电脑');
    await tester.enterText(sheet.last, 'invalid');
    await frames();
    await press(find.text('验证并连接'));
    expect(find.text('无法识别配对信息'), findsOneWidget);
    await close();
  });

  workbenchTest('窄窗口选中模型引用不切换当前模型，委派信息与用户原文分开', (tester) async {
    await boot(tester, size: const Size(760, 720));
    final field = key('desktop-composer-field');
    final agent = c.recordById(root)!.presetId;
    final before = runtime.lookup(root)!.currentModelId;
    await tester.enterText(field, '请交给@model-b');
    await frames();
    final token = '@model-b:$agent';
    await press(find.text(token).first);
    expect(c.draftFor(root), '请交给$token ');
    expect(runtime.lookup(root)!.currentModelId, before);
    await press(key('desktop-send-button'));
    expect(
      runtime.sentPrompts.single.$2,
      contains('"providerInstanceId":"$agent","model":"model-b"'),
    );
    expect(
      c.messagesFor(root).where((m) => m.user == 1).single.text?.trim(),
      '请交给$token',
    );
    expect(runtime.lookup(root)!.currentModelId, before);
    await close();
  });
}
