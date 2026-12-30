import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/gestures.dart';
import 'package:ui/desktop/shell/desktop_message_actions.dart';
import 'package:ui/widgets/streaming_text.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ui/desktop/desktop_app.dart';
import 'package:ui/desktop/desktop_controller.dart';
import 'package:ui/desktop/desktop_storage.dart';
import 'package:ui/desktop/providers/desktop_provider.dart';
import 'package:ui/desktop/providers/agent_registry.dart';
import 'package:ui/desktop/providers/provider_page.dart';
import 'package:ui/desktop/shell/workbench_sheet.dart';
import 'package:ui/desktop/schedule/desktop_schedule.dart';
import 'package:ui/l10n/legacy_text_localizer.dart';
import 'package:ui/services/storage_service.dart';

import '../workspace/temp_workspace.dart';
import 'fake_desktop_runtime.dart';
import 'workbench_test_support.dart';

class _Registry extends DesktopAgentRegistry {
  _Registry() : super(findCommand: (_) => '/mock/uvx');
  @override
  Future<List<RegistryAgent>> list() async => RegistryAgent.parse({
    'version': '1.0.0',
    'agents': [
      for (final id in ['test', 'second'])
        {
          'id': id,
          'name': 'Sample $id',
          'version': '1.0.1',
          'description': 'local fixture',
          'repository': 'https://example.org/$id',
          'distribution': {
            'uvx': {
              'package': '$id==1.0.1',
              'args': ['--acp'],
            },
          },
        },
    ],
  }, platform: 'darwin-aarch64');
}

class _Credentials implements DesktopCredentialStore {
  final data = <String, String>{};
  @override
  Future<void> remove(String id) async {
    data.remove(id);
  }

  @override
  Future<String?> read(String id) async => data[id];
  @override
  Future<void> write(String id, String value) async {
    data[id] = value;
  }
}

void main() {
  late WidgetTester ui;
  late DesktopWorkbenchController c;
  late FakeDesktopRuntime runtime;
  late Directory cwd;
  late _Credentials vault;
  late String id;
  Finder key(String value) => find.byKey(ValueKey(value));
  Future<void> settle([int frames = 12]) async {
    for (var i = 0; i < frames; i++) {
      await ui.pump(const Duration(milliseconds: 60));
    }
  }

  Future<void> tap(Finder finder) async {
    await ui.ensureVisible(finder);
    await settle(2);
    await ui.tap(finder);
    await settle();
  }

  Future<void> enter(Finder finder, String value) async {
    await ui.ensureVisible(finder);
    await settle(2);
    await ui.enterText(finder, value);
    await settle(2);
  }

  Future<void> boot(
    WidgetTester tester, {
    Size size = const Size(1280, 800),
    bool blank = false,
  }) async {
    ui = tester;
    ui.view.physicalSize = size;
    ui.view.devicePixelRatio = 1;
    addTearDown(ui.view.reset);
    SharedPreferences.setMockInitialValues({});
    await StorageService.init();
    LegacyTextLocalizer.setResolvedLocale(const Locale('zh'));
    addTearDown(LegacyTextLocalizer.clearResolvedLocale);
    cwd = Directory.systemTemp.createTempSync('omni-ui-');
    vault = _Credentials();
    runtime = FakeDesktopRuntime();
    final store = DesktopLocalStore(MemoryDesktopKeyValueBackend());
    c = DesktopWorkbenchController(
      store: store,
      runtime: runtime,
      providerService: DesktopProviderService(
        credentials: vault,
        bundledLauncher: '/test/agent',
      ),
      scheduleTimers: false,
      pickDirectory: () async => cwd.path,
      resolveExecutable: (path) => '/test/$path',
      isExecutableFile: (_) => true,
    );
    addTearDown(() {
      c.dispose();
      runtime.dispose();
      if (cwd.existsSync()) cwd.deleteSync(recursive: true);
    });
    await c.init(restoreSelectedSession: false);
    if (!blank) {
      id = (await c.createConversation(cwd: cwd.path, title: '正在整理项目'))!;
      await c.ensureSessionOpen(id);
    }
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
    await settle();
  }

  Future<void> close() async {
    expect(ui.takeException(), isNull);
    await ui.pumpWidget(const SizedBox.shrink());
    await settle();
  }

  Future<bool> sendDrop(
    WidgetTester tester,
    String event,
    Offset? position, {
    List<String>? paths,
  }) async {
    const codec = StandardMethodCodec();
    final reply = Completer<bool>();
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      'com.omnimind.omnibot.macos/window',
      codec.encodeMethodCall(
        MethodCall(
          event,
          position == null
              ? null
              : {'x': position.dx, 'y': position.dy, 'paths': ?paths},
        ),
      ),
      (data) =>
          reply.complete(data != null && codec.decodeEnvelope(data) == true),
    );
    return reply.future;
  }

  workbenchTest('Finder 拖入目标会话只追加附件，侧聊和设置不会把文件交给主会话', (tester) async {
    await boot(tester);
    final note = File('${cwd.path}/备注 1.txt')..writeAsStringSync('abc');
    final second = (await c.createConversation(
      cwd: cwd.path,
      title: '记录二',
      select: false,
    ))!;
    c.setDraft(second, '先前草稿');
    await settle();
    final row = tester.getCenter(key('sidebar-conv-$second'));
    expect(await sendDrop(tester, 'fileDrag', row), isTrue);
    await settle(2);
    expect(key('desktop-file-drop-highlight'), findsOneWidget);
    await sendDrop(tester, 'fileDrag', null);
    await settle(2);
    expect(key('desktop-file-drop-highlight'), findsNothing);
    Future<void> attach(String target, Offset point) async {
      expect(
        await sendDrop(
          tester,
          'fileDrop',
          point,
          paths: [note.path, note.path, 'https://example.org'],
        ),
        isTrue,
      );
      for (var i = 0; i < 60 && c.attachmentsFor(target).isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await settle(2);
      }
      await settle();
      expect(c.attachmentsFor(target).single.size, 3);
      expect(c.attachmentsFor(target).single.path, note.path);
    }

    await attach(second, row);
    expect(c.selectedConversationId, second);
    expect(c.draftFor(second), '先前草稿');
    expect(c.attachmentsFor(id), isEmpty);
    c.removeAttachment(second, note.path);
    await settle();
    final side = (await c.startRelated(second))!;
    await settle();
    await attach(side, tester.getCenter(key('desktop-composer-field').last));
    expect(c.selectedConversationId, second);
    expect(c.attachmentsFor(second), isEmpty);
    final main = tester.getCenter(key('desktop-composer-field').first);
    await tap(key('sidebar-settings-button'));
    expect(
      await sendDrop(tester, 'fileDrop', main, paths: [note.path]),
      isFalse,
    );
    expect(c.attachmentsFor(second), isEmpty);
    expect(runtime.sentPrompts, isEmpty);
    await close();
  });

  workbenchTest('侧栏按运行和队列实时筛选，任务页保留筛选，空结果可以一键清除', (tester) async {
    await boot(tester, size: const Size(960, 640));
    final second = (await c.createConversation(
      cwd: cwd.path,
      title: '正在运行的会话',
      select: false,
    ))!;
    runtime.autoRespond = false;
    final run = c.sendMessage(second, '尝试运行');
    await settle();
    expect(runtime.lookup(second)?.busy, isTrue);
    expect(await c.queueMessage(second, '排队消息'), isTrue);
    await settle();
    expect(key('sidebar-conv-$id'), findsOneWidget);
    await tap(key('sidebar-working'));
    expect(key('sidebar-conv-$id'), findsNothing);
    expect(key('sidebar-conv-$second'), findsOneWidget);
    await tap(key('sidebar-filter'));
    await tap(key('scope-queue'));
    expect(find.text('项目 · 有待发消息'), findsOneWidget);
    await tap(key('sidebar-schedules'));
    expect(find.text('项目 · 有待发消息'), findsOneWidget);
    await tap(key('sidebar-filter'));
    await tap(key('scope-pinned'));
    expect(find.text('暂无符合条件的会话'), findsOneWidget);
    c.togglePinConversation(id);
    await settle();
    expect(key('sidebar-conv-$id'), findsOneWidget);
    expect(key('sidebar-conv-$second'), findsNothing);
    await tap(key('clear-sidebar-filter'));
    expect(key('sidebar-conv-$second'), findsOneWidget);
    runtime.autoRespond = true;
    runtime.finishTurn(second, assistantText: '完成');
    await run;
    await settle();
    expect(runtime.sentPrompts, hasLength(2));
    expect(c.selectedConversationId, id);
    await close();
  });

  workbenchTest('整窗设置可搜索和返回，任务页按 Esc 不会停止后台会话', (tester) async {
    await boot(tester, size: const Size(960, 640));
    runtime.autoRespond = false;
    final turn = c.sendMessage(id, '后台执行');
    await settle();
    final session = runtime.lookup(id)!;
    expect(session.busy, isTrue);
    await enter(key('desktop-composer-field'), '保持这段新草稿');
    await tap(key('sidebar-settings-button'));
    expect(key('desktop-settings-page'), findsOneWidget);
    expect(find.byType(BottomSheet), findsNothing);
    await enter(key('settings-search'), '模型');
    expect(key('settings-commands'), findsNothing);
    await tap(key('settings-providers'));
    expect(key('settings-commands'), findsOneWidget);
    await tap(key('provider-add'));
    await enter(key('provider-name'), '未保存的配置');
    await tap(key('settings-close-button'));
    expect(find.byType(AlertDialog), findsOneWidget);
    await tap(find.text('放弃更改'));
    expect(c.providers, isEmpty);
    expect(c.draftFor(id), '保持这段新草稿');
    await tap(key('sidebar-schedules'));
    expect(key('schedules-page'), findsOneWidget);
    await ui.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle();
    expect(key('schedules-page'), findsNothing);
    expect(runtime.lookup(id), same(session));
    expect(session.busy, isTrue);
    expect(c.draftFor(id), '保持这段新草稿');
    runtime.finishTurn(id, assistantText: '工作完成');
    expect(await turn, isTrue);
    expect(runtime.sentPrompts, hasLength(1));
    await close();
  });

  workbenchTest('目录支持搜索、确认前取消和添加固定版本，不改变正在使用的提供商', (tester) async {
    await boot(tester, size: const Size(960, 640));
    final before = c.recordById(id)!.presetId;
    final context = ui.element(key('open-providers'));
    final result = showWorkbenchSheet<String>(
      context,
      (ctx) => AgentRegistryPage(
        controller: c,
        createRegistry: (_) => _Registry(),
        onFinish: (id) => Navigator.pop(ctx, id),
      ),
      width: 674,
    );
    await settle();
    expect(key('registry-test'), findsOneWidget);
    await enter(find.byType(TextField).last, 'second');
    expect(key('registry-test'), findsNothing);
    await tap(key('registry-add-second'));
    expect(find.byType(AlertDialog), findsOneWidget);
    await tap(
      find.descendant(of: find.byType(AlertDialog), matching: find.text('取消')),
    );
    expect(c.customPresets, isEmpty);
    await tap(key('registry-add-second'));
    await tap(
      find.descendant(of: find.byType(AlertDialog), matching: find.text('添加')),
    );
    expect(await result, 'registry-second');
    expect(c.customPresets.single.args, [
      '--from',
      'second==1.0.1',
      'second',
      '--acp',
    ]);
    expect(c.recordById(id)!.presetId, before);
    await close();
  });

  workbenchTest('提供商编辑器在最小窗口可保存并分开保管密钥，新增时不会发送聊天', (tester) async {
    await boot(tester, size: const Size(960, 640));
    await tap(key('open-providers'));
    expect(key('settings-runtime'), findsOneWidget);
    expect(key('desktop-settings-page'), findsOneWidget);
    expect(find.byType(BottomSheet), findsNothing);
    await tap(key('provider-add'));
    await enter(key('provider-name'), '本地服务');
    await enter(key('provider-url'), 'https://example.org/v1/chat/completions');
    await enter(key('provider-key'), 'test-value-0000');
    await enter(key('provider-models'), 'first\nsecond');
    await tap(find.text('允许工具调用'));
    await tap(key('provider-save'));
    final profile = c.providers.single;
    expect(profile.name, '本地服务');
    expect(profile.baseUrl, 'https://example.org/v1');
    expect(profile.models, ['first', 'second']);
    expect(profile.hasCredential, isTrue);
    expect(profile.tools, isFalse);
    expect(await c.providerService.credential(profile), 'test-value-0000');
    expect(
      c.store.loadWorkbenchItems('providers').toString(),
      isNot(contains('test-value-0000')),
    );
    expect(key('provider-use-${profile.id}'), findsOneWidget);
    expect(c.defaultPresetId, profile.id);
    expect(c.selectedConversation!.presetId, isNot(profile.id));
    expect(runtime.sentPrompts, isEmpty);
    await close();
  });

  workbenchTest('首次使用可从定时任务打开目录并直接使用模板，不创建空会话', (tester) async {
    await boot(tester, blank: true, size: const Size(960, 640));
    expect(c.projects, isEmpty);
    await tap(key('sidebar-schedules'));
    await tap(find.text('每日项目进展'));
    expect(key('schedule-title'), findsOneWidget);
    await tap(key('schedule-save'));
    expect(c.schedules.single.title, '每日项目进展');
    expect(c.schedules.single.cwd, cwd.path);
    expect(c.conversations, isEmpty);
    expect(runtime.sentPrompts, isEmpty);
    await close();
  });

  workbenchTest('从本轮消息打开文件改动，确认撤销和重做，原消息和草稿保留', (tester) async {
    await boot(tester, size: const Size(960, 640));
    final file = File('${cwd.path}/file.txt');
    runtime.autoRespond = false;
    await tester.runAsync(() async {
      final git = (await resolveGitBinary())!;
      Future<void> run(List<String> args) async {
        final r = await Process.run(
          git,
          [
            '-c',
            'user.name=Omni',
            '-c',
            'user.email=test@example.org',
            ...args,
          ],
          workingDirectory: cwd.path,
          environment: isolatedGitEnv('/dev/null'),
        );
        expect(r.exitCode, 0, reason: r.stderr.toString());
      }

      await run(['init', '-q', '-b', 'main']);
      await file.writeAsString('before\n');
      await run(['add', 'file.txt']);
      await run(['commit', '-m', 'seed']);
      final sending = c.sendMessage(id, '追加一行');
      for (var i = 0; i < 100 && runtime.sentPrompts.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      await file.writeAsString('before\nafter\n');
      runtime.finishTurn(id, assistantText: '已追加一行');
      expect(await sending, isTrue);
    });
    await settle();
    c.setDraft(id, '未发送');
    Future<void> waitFor(Finder finder) async {
      for (var i = 0; i < 100 && finder.evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        await settle(2);
      }
      expect(finder, findsWidgets);
      await settle();
    }

    await tap(find.text('本轮改动 · 1 个文件'));
    await waitFor(find.text('+after'));
    await tap(key('turn-restore-file'));
    await tap(find.text('撤销').last);
    await waitFor(find.text('重做此文件改动'));
    expect(file.readAsStringSync(), 'before\n');
    await tap(key('turn-restore-file'));
    await tap(find.text('重做').last);
    await waitFor(find.text('撤销此文件改动'));
    expect(file.readAsStringSync(), 'before\nafter\n');
    await tap(find.text('返回会话').first);
    expect(c.draftFor(id), '未发送');
    expect(c.messagesFor(id).where((m) => m.user == 1).single.text, '追加一行');
    expect(runtime.sentPrompts, hasLength(1));
    await close();
  });

  workbenchTest('在临时仓库对比分支，添加多行评论，保留原草稿并返回会话', (tester) async {
    await boot(tester, size: const Size(1410, 850));
    Future<void> waitFor(Finder finder) async {
      for (var i = 0; i < 100 && finder.evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        await settle(2);
      }
      expect(finder, findsWidgets);
      await settle();
    }

    await tester.runAsync(() async {
      final git = (await resolveGitBinary())!;
      Future<void> run(List<String> args) async {
        final r = await Process.run(
          git,
          [
            '-c',
            'user.name=Omni',
            '-c',
            'user.email=test@example.org',
            ...args,
          ],
          workingDirectory: cwd.path,
          environment: isolatedGitEnv('/dev/null'),
        );
        if (r.exitCode != 0) throw StateError(r.stderr.toString());
      }

      await run(['init', '-q', '-b', 'main']);
      await run(['commit', '--allow-empty', '-m', 'Initial']);
      await run(['switch', '-c', 'review']);
      await File('${cwd.path}/file.txt').writeAsString('alpha\nbeta\n');
      await run(['add', 'file.txt']);
      await run(['commit', '-m', 'Add lines']);
    });
    await enter(key('desktop-composer-field'), '/git');
    await tap(key('desktop-send-button'));
    await waitFor(key('git-branches'));
    await enter(key('desktop-composer-field'), '原有说明');
    await tap(key('git-branches'));
    await waitFor(find.byTooltip('与当前分支对比'));
    expect(find.byType(BottomSheet), findsNothing);
    await tap(find.byTooltip('与当前分支对比'));
    await waitFor(find.text('+alpha'));
    expect(key('git-review'), findsOneWidget);
    await tap(find.byTooltip('点击行号选择，按住 ⇧ 点击可选多行').first);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tap(find.byTooltip('点击行号选择，按住 ⇧ 点击可选多行').last);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tap(find.text('添加评论'));
    expect(find.text('添加审阅意见 · 2 行'), findsOneWidget);
    await enter(find.byType(TextField).last, '替换这两行');
    await tap(find.text('加入草稿'));
    expect(find.textContaining('已向会话草稿添加 1 条意见'), findsOneWidget);
    await tap(find.text('返回会话'));
    await waitFor(key('desktop-composer-field'));
    final draft = c.draftFor(id);
    expect(draft, startsWith('原有说明\n替换这两行'));
    expect(draft, contains('file.txt:1-2'));
    expect(draft, contains('> +alpha\n> +beta'));
    expect(find.text(draft), findsOneWidget);
    expect(runtime.sentPrompts, isEmpty);
    await close();
  });

  workbenchTest('在任务面板创建、手动执行、编辑与删除，结果指向实际会话', (tester) async {
    await boot(tester, size: const Size(960, 640));
    final sidebar = ui.element(key('desktop-sidebar'));
    final sidebarRect = ui.getRect(key('desktop-sidebar'));
    c.setDraft(id, '未发送的草稿');
    await tap(key('sidebar-schedules'));
    expect(key('schedules-page'), findsOneWidget);
    expect(find.byType(BottomSheet), findsNothing);
    expect(ui.element(key('desktop-sidebar')), same(sidebar));
    expect(ui.getRect(key('desktop-sidebar')), sidebarRect);
    await tap(key('new-schedule'));
    await enter(key('schedule-title'), '每日检查');
    await enter(key('schedule-prompt'), '请生成进展摘要');
    await tap(key('schedule-save'));
    expect(c.schedules, hasLength(1));
    final task = c.schedules.single.id;
    expect(key('schedule-$task'), findsOneWidget);
    await tap(find.byTooltip('立即运行'));
    for (var i = 0; i < 30 && c.scheduleById(task)!.pending; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 12)),
      );
      await settle(2);
    }
    final run = c.scheduleById(task)!.latest!;
    expect(run.status, DesktopRunStatus.succeeded);
    expect(runtime.sentPrompts.single, (run.conversationId, '请生成进展摘要'));
    expect(c.selectedConversationId, id);
    await tap(find.byTooltip('编辑任务'));
    await enter(key('schedule-title'), '每日检查修改');
    await tap(key('schedule-save'));
    expect(c.schedules.single.title, '每日检查修改');
    expect(c.schedules.single.latest!.id, run.id);
    await tap(find.byTooltip('删除任务'));
    await tap(find.text('删除').last);
    expect(c.schedules, isEmpty);
    expect(c.recordById(run.conversationId), isNotNull);
    await tap(key('sidebar-conv-$id'));
    expect(key('schedules-page'), findsNothing);
    expect(c.draftFor(id), '未发送的草稿');
    await close();
  });

  workbenchTest('工作台输入、运行中追加、侧聊、回填主草稿以及上下文入口', (tester) async {
    await boot(tester);
    runtime.autoRespond = false;
    await enter(key('desktop-composer-field'), '检查此项目');
    await tap(key('desktop-send-button'));
    expect(runtime.sentPrompts.single, (id, '检查此项目'));
    await enter(key('desktop-composer-field'), '验证编译结果');
    await tap(key('desktop-enqueue-button'));
    expect(c.queuedFor(id).single.text, '验证编译结果');
    runtime.finishTurn(id, assistantText: '完成了第一步');
    await settle();
    expect(runtime.sentPrompts.last, (id, '验证编译结果'));
    runtime.finishTurn(id, assistantText: '验证成功');
    runtime.autoRespond = true;
    await settle();
    await tap(key('side-chat'));
    final side = c.sideConversation!.id;
    expect(key('desktop-composer-field'), findsNWidgets(2));
    await enter(key('desktop-composer-field').last, '补充说明');
    await tap(key('desktop-send-button').last);
    expect(runtime.sentPrompts.last.$1, side);
    expect(runtime.sentPrompts.last.$2, contains('验证成功'));
    expect(runtime.sentPrompts.last.$2, contains('补充说明'));
    await tap(key('bring-side-result'));
    expect(c.draftFor(id), contains('已完成分析'));
    expect(c.sideConversation, isNull);
    expect(c.selectedConversationId, id);
    await tap(key('context-$id'));
    expect(find.text('上下文与审批'), findsOneWidget);
    await tap(find.text('自动压缩'));
    expect(c.recordById(id)!.thread.autoCompact, isTrue);
    await close();
  });

  workbenchTest('从旧问题修改会创建新分支，只继承问题之前的上下文，并还原附件', (tester) async {
    await boot(tester);
    runtime.autoRespond = false;
    final file = File('${cwd.path}/草稿.md')..writeAsStringSync('保留原文');
    for (final question in ['原始目标', '修改这个问题', '之后的请求']) {
      if (question == '修改这个问题') c.addAttachmentPath(id, file.path);
      final turn = c.sendMessage(id, question);
      await settle();
      runtime.finishTurn(id, assistantText: '回复 $question');
      await turn;
    }
    await enter(key('desktop-composer-field'), '原会话尚未发送的内容');
    final old = c
        .messagesFor(id)
        .firstWhere((m) => m.user == 1 && (m.text ?? '').startsWith('修改这个问题'));
    final target = find.byWidgetPredicate(
      (w) => w is DesktopMessageActions && w.message?.id == old.id,
    );
    await tester.ensureVisible(target);
    await settle();
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(target));
    await settle();
    await tap(key('fork-${old.id}'));
    final fork = c.selectedConversation!;
    expect(fork.id, isNot(id));
    expect(fork.thread.parentId, id);
    expect(fork.thread.pendingContext, contains('回复 原始目标'));
    expect(fork.thread.pendingContext, isNot(contains('修改这个问题')));
    expect(fork.thread.pendingContext, isNot(contains('之后的请求')));
    expect(c.draftFor(fork.id), '修改这个问题');
    expect(c.attachmentsFor(fork.id).single.path, file.path);
    expect(c.draftFor(id), '原会话尚未发送的内容');
    expect(c.messagesFor(id).where((m) => m.user == 1), hasLength(3));
    expect(file.readAsStringSync(), '保留原文');
    expect(runtime.sentPrompts, hasLength(3));
    await mouse.removePointer();
    await close();
  });

  workbenchTest('悬停引用回复、选择文字侧聊、搜索及从历史分叉均保留原会话草稿', (tester) async {
    await boot(tester);
    runtime.autoRespond = false;
    final question = c.sendMessage(id, '早期问题');
    await settle();
    runtime.finishTurn(id, assistantText: '这是一条可引用的回复');
    await question;
    await settle();
    final reply = c.messagesFor(id).first;
    final target = find.byWidgetPredicate(
      (w) => w is DesktopMessageActions && w.message?.id == reply.id,
    );
    expect(target, findsOneWidget);
    await enter(key('desktop-composer-field'), '原主会话');
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(target));
    await settle();
    expect(key('quote-${reply.id}'), findsOneWidget);
    await tap(key('quote-${reply.id}'));
    final parentDraft = c.draftFor(id);
    expect(parentDraft, contains('原主会话\n\n> 这是一条可引用的回复'));
    final commands = tester.widget<StreamingSelectionActions>(
      find.descendant(
        of: target,
        matching: find.byType(StreamingSelectionActions),
      ),
    );
    commands.actions['侧聊']!('可引用');
    await settle();
    final side = c.sideConversation!;
    expect(c.draftFor(side.id), '> 可引用\n\n');
    expect(c.draftFor(id), parentDraft);
    expect(key('sidebar-conv-${side.id}'), findsNothing);
    expect(key('related-${side.id}'), findsOneWidget);
    await enter(
      find.descendant(
        of: key('sidebar-search-field'),
        matching: find.byType(TextField),
      ),
      '侧聊',
    );
    expect(key('sidebar-conv-${side.id}'), findsOneWidget);
    c.hideRelated(revealWorkspace: false);
    await settle();
    await mouse.moveTo(tester.getCenter(target));
    await settle();
    await tap(key('fork-${reply.id}'));
    final fork = c.selectedConversation!;
    expect(fork.thread.parentId, id);
    expect(fork.thread.pendingContext, contains('这是一条可引用的回复'));
    expect(runtime.sentPrompts, hasLength(1));
    expect(c.draftFor(id), parentDraft);
    await mouse.removePointer();
    await close();
  });

  workbenchTest('⌘S 暂存和取回草稿，选择多条暂存保留剩余内容，不触发模型', (tester) async {
    await boot(tester, size: const Size(960, 640));
    final field = key('desktop-composer-field');
    Future<void> save() async {
      await tester.tap(field);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await settle();
    }

    await enter(field, '暂存一个想法');
    await save();
    expect(c.stashedDrafts(id).single.text, '暂存一个想法');
    expect(c.draftFor(id), isEmpty);
    expect(key('desktop-stash'), findsOneWidget);
    await enter(field, '下一项工作');
    await save();
    await save();
    expect(find.text('暂存的草稿'), findsOneWidget);
    await tap(find.text('暂存一个想法'));
    expect(c.draftFor(id), '暂存一个想法');
    expect(c.stashedDrafts(id).single.text, '下一项工作');
    expect(runtime.sentPrompts, isEmpty);
    await close();
  });

  workbenchTest('会话过期时可携带历史重连，确认前不改变会话，重连不重放原问题', (tester) async {
    await boot(tester, size: const Size(960, 640));
    await c.sendMessage(id, '先完成一次对话');
    await settle();
    final previous = c.recordById(id)!.sessionId;
    c.setDraft(id, '下一步');
    runtime.openFailureForCwd = cwd.path;
    await c.ensureSessionOpen(id, force: true);
    await settle();
    expect(key('error-provider-button'), findsOneWidget);
    await tap(find.text('携带历史重连'));
    await tap(find.text('取消'));
    expect(c.recordById(id)!.sessionId, previous);
    await tap(find.text('携带历史重连'));
    runtime.openFailureForCwd = null;
    await tap(find.text('重新连接'));
    expect(c.selectedConversationId, id);
    expect(c.openErrors, isEmpty);
    expect(runtime.openCalls.last.sessionId, isNull);
    expect(c.recordById(id)!.sessionId, isNot(previous));
    expect(c.recordById(id)!.thread.pendingContext, contains('先完成一次对话'));
    expect(runtime.sentPrompts, hasLength(1));
    expect(c.draftFor(id), '下一步');
    await close();
  });

  workbenchTest('侧聊连接出错时，小窗口内保留恢复入口', (tester) async {
    await boot(tester);
    runtime.openFailureForCwd = cwd.path;
    await tap(key('side-chat'));
    expect(c.sideConversation, isNotNull);
    expect(key('retry-open-button'), findsOneWidget);
    tester.view.physicalSize = const Size(960, 640);
    await settle();
    runtime.openFailureForCwd = null;
    await tap(key('retry-open-button'));
    expect(c.openErrors, isEmpty);
    await close();
  });
}
