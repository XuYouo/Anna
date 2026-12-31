import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/gestures.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:ui/desktop/shell/desktop_message_actions.dart';
import 'package:ui/widgets/streaming_text.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ui/desktop/desktop_app.dart';
import 'package:ui/desktop/desktop_controller.dart';
import 'package:ui/desktop/desktop_host_channel.dart';
import 'package:ui/desktop/desktop_storage.dart';
import 'package:ui/desktop/providers/desktop_provider.dart';
import 'package:ui/desktop/providers/agent_registry.dart';
import 'package:ui/desktop/providers/provider_page.dart';
import 'package:ui/desktop/shell/workbench_sheet.dart';
import 'package:ui/desktop/schedule/desktop_schedule.dart';
import 'package:ui/l10n/legacy_text_localizer.dart';
import 'package:ui/services/storage_service.dart';
import 'package:ui/services/model_brand.dart';
import 'package:ui/theme/app_icon_controller.dart';
import 'package:ui/theme/app_icon_variant.dart';
import 'package:ui/widgets/app_icon.dart';
import 'package:ui/widgets/model_brand_icon.dart';
import 'package:ui/services/home_greeting_settings_service.dart';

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
    DateTime Function() now = DateTime.now,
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
      now: now,
      providerService: DesktopProviderService(
        credentials: vault,
        bundledLauncher: (File('${cwd.path}/test-agent')..createSync()).path,
        directory: '${cwd.path}/providers',
      ),
      scheduleTimers: false,
      scratchDirectory: '${cwd.path}/Scratch',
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
      'com.xuyouo.anna.macos/window',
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

  workbenchTest('桌面工具栏和选模弹层悬停不显示提示，按钮仍可操作', (tester) async {
    await boot(tester);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);

    Future<void> hover(Finder button, String label) async {
      expect(button.hitTestable(), findsOneWidget);
      await mouse.moveTo(tester.getCenter(button));
      await settle(24);
      expect(find.text(label, findRichText: true), findsNothing);
      expect(
        find.descendant(of: button, matching: find.bySemanticsLabel(label)),
        findsOneWidget,
      );
    }

    await hover(key('chat-app-bar-more-button'), '对话选项');
    final preset = c.recordById(id)!.presetId;
    await tap(key('desktop-model-selector'));
    final favorite = key('favorite-$preset-model-a');
    await hover(favorite, '收藏模型');
    await tap(favorite);
    expect(c.modelPreferences(preset).favorites, contains('model-a'));
    await close();
  });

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

  workbenchTest('侧栏搜索覆盖折叠项目，支持内容、操作和项目筛选，保留会话草稿', (tester) async {
    await boot(tester, size: const Size(960, 640));
    await c.sendMessage(id, '只有正文包含的关键词');
    final other = (await c.createConversation(cwd: cwd.path, title: '待切换会话'))!;
    await settle();
    await enter(key('desktop-composer-field'), '等我回来');
    await tap(key('project-header-${cwd.path}'));
    expect(key('sidebar-conv-$id'), findsNothing);
    await tap(key('sidebar-search-button'));
    final card = key('desktop-quick-search-card');
    final field = key('quick-search-field');
    expect(tester.getCenter(card), const Offset(480, 320));
    expect(ui.widget<TextField>(field).focusNode!.hasFocus, isTrue);
    expect(key('quick-search-action-new-chat'), findsOneWidget);
    expect(key('quick-search-action-open-folder'), findsOneWidget);
    expect(key('quick-search-item-$id'), findsOneWidget);
    final original = tester.getRect(card);
    final tabsTop = tester.getTopLeft(key('quick-search-tab-content')).dy;
    await tap(key('quick-search-tab-content'));
    await enter(field, '正文包含');
    expect(key('quick-search-item-$id'), findsOneWidget);
    expect(key('quick-search-item-$other'), findsNothing);
    expect(key('quick-search-action-new-chat'), findsNothing);
    expect(tester.getRect(card), original);
    expect(tester.getTopLeft(key('quick-search-tab-content')).dy, tabsTop);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle();
    expect(c.selectedConversationId, id);
    expect(c.draftFor(other), '等我回来');
    expect(c.projects.single.collapsed, isTrue);
    await tap(key('sidebar-search-button'));
    await tap(key('quick-search-tab-projects'));
    await tap(key('quick-search-project-${cwd.path}'));
    expect(card, findsNothing);
    expect(c.newChatCwd, cwd.path);
    expect(c.selectedConversationId, isNull);
    await tap(key('sidebar-search-button'));
    await tap(key('quick-search-tab-actions'));
    await enter(field, '工作台设置');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle();
    expect(key('settings-appearance'), findsOneWidget);
    await tap(key('settings-close-button'));
    expect(c.draftFor(other), '等我回来');
    expect(runtime.sentPrompts, hasLength(1));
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

  workbenchTest('外观设置能连续切换六款图标，恢复 Dock 选择并保留对话草稿', (tester) async {
    const channel = MethodChannel('cn.com.omnimind.bot/app_state');
    final messenger = tester.binding.defaultBinaryMessenger;
    final applied = <String>[];
    var dock = 'mint';
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'getAppIconVariant') return dock;
      if (call.method == 'setAppIconVariant') {
        dock = call.arguments['variant'] as String;
        applied.add(dock);
        return null;
      }
      throw MissingPluginException();
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      AppIconController.currentNotifier.value = AppIconVariant.ink;
    });
    await boot(tester, blank: true);
    expect(find.text('Anna'), findsOneWidget);
    expect(
      find.image(AssetImage(AppIconVariant.mint.assetPath)),
      findsOneWidget,
    );
    final field = key('desktop-composer-field');
    await enter(field, '稍后继续');
    await tap(key('sidebar-settings-button'));
    await tap(key('settings-appearance'));
    expect(find.text('应用图标'), findsOneWidget);
    expect(find.textContaining('Dock'), findsOneWidget);
    expect(find.text('默认'), findsOneWidget);
    expect(find.byType(AppIconImage), findsNWidgets(6));
    Finder choice(AppIconVariant icon) =>
        key('appearance-app-icon-${icon.storageValue}');
    expect(
      ui.widget<Semantics>(choice(AppIconVariant.mint)).properties.selected,
      isTrue,
    );
    final row = ui.getTopLeft(choice(AppIconVariant.ink)).dy;
    for (final variant in AppIconVariant.values) {
      final button = choice(variant);
      expect(ui.getTopLeft(button).dy, row);
      await ui.tap(button);
      await settle();
      expect(ui.widget<Semantics>(button).properties.selected, isTrue);
      expect(StorageService.getAppIconVariant(), variant);
      expect(dock, variant.name);
    }
    expect(applied, ['ink', 'cobalt', 'camellia', 'paper', 'mint', 'orbit']);
    await tap(key('settings-close-button'));
    expect(
      find.image(AssetImage(AppIconVariant.orbit.assetPath)),
      findsOneWidget,
    );
    expect(ui.widget<TextField>(field).controller!.text, '稍后继续');
    await close();
  });

  workbenchTest('首页内置短语直接插入并保留原草稿，设置可管理，双斜杠和 Tab 只填入不发送', (tester) async {
    await boot(tester, blank: true, size: const Size(960, 640));
    final field = key('desktop-composer-field');
    String text() => ui.widget<TextField>(field).controller!.text;
    final notifier = HomeGreetingSettingsService.notifier;
    addTearDown(() => notifier.value = HomeGreetingSettings.defaults);
    await HomeGreetingSettingsService.togglePinnedQuickPrompt(
      'builtin_summarize',
    );
    await HomeGreetingSettingsService.togglePinnedQuickPrompt(
      'builtin_install_minis_skills',
    );
    await settle();
    await enter(field, '原有内容');
    await tap(find.text('总结一下'));
    expect(text(), startsWith('原有内容\n请帮我总结'));
    await tap(find.text('安装技能'));
    expect(text(), contains('MinisSkills'));
    expect(c.projects, isEmpty);
    expect(c.conversations, isEmpty);
    expect(ui.widget<TextField>(field).focusNode!.hasFocus, isTrue);
    await tap(key('sidebar-settings-button'));
    expect(key('settings-registry'), findsNothing);
    await tap(key('settings-phrases'));
    await tap(key('phrase-pin-builtin_summarize'));
    await tap(key('phrase-add'));
    await enter(key('phrase-title'), '测试短语');
    await enter(key('phrase-text'), '请汇总今天的提交');
    await tap(key('phrase-save'));
    final added = notifier.value.quickPrompts.first;
    expect(added.title, '测试短语');
    await tap(key('phrase-pin-${added.id}'));
    await tap(key('phrase-${added.id}'));
    await enter(key('phrase-text'), '请汇总昨天的提交');
    await tap(key('phrase-save'));
    expect(
      StorageService.getString(kHomeGreetingSettingsStorageKey),
      contains('请汇总昨天的提交'),
    );
    await tap(key('settings-close-button'));
    expect(find.text('测试短语'), findsOneWidget);
    expect(text(), contains('MinisSkills'));
    await enter(field, '前缀 //测试');
    await settle();
    expect(key('suggest-测试短语'), findsOneWidget);
    await ui.sendKeyEvent(LogicalKeyboardKey.tab);
    await settle();
    expect(text(), '前缀 请汇总昨天的提交');
    expect(runtime.sentPrompts, isEmpty);
    expect(c.conversations, isEmpty);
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
    await enter(key('settings-search'), '本地命令');
    expect(key('settings-commands'), findsNothing);
    await tap(key('settings-providers'));
    expect(key('settings-commands'), findsNothing);
    await tap(key('provider-add'));
    await tap(key('add-api-provider'));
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
    expect(key('open-providers'), findsNothing);
    await tap(key('chat-app-bar-more-button'));
    expect(find.text('模型提供商'), findsNothing);
    await ui.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle();
    final before = c.recordById(id)!.presetId;
    final context = ui.element(key('chat-app-bar-more-button'));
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

  workbenchTest('桌面预测只在空草稿按 Tab 接受，Esc 忽略，保留输入和附件', (tester) async {
    await boot(tester);
    final field = key('desktop-composer-field');
    final session = runtime.requireFake(id);
    session.promptSuggestion = '继续跑测试';
    runtime.configurationChanged();
    await settle();
    expect(key('accept-prompt-suggestion'), findsOneWidget);
    await tap(field);
    await ui.sendKeyEvent(LogicalKeyboardKey.tab);
    await settle();
    expect(c.draftFor(id), '继续跑测试');
    expect(session.promptSuggestion, isNull);
    expect(runtime.sentPrompts, isEmpty);
    session.promptSuggestion = '下一句';
    runtime.configurationChanged();
    await settle();
    expect(key('accept-prompt-suggestion'), findsNothing);
    await ui.showKeyboard(field);
    ui.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: 'ni',
        selection: TextSelection.collapsed(offset: 2),
        composing: TextRange(start: 0, end: 2),
      ),
    );
    await settle();
    await ui.sendKeyEvent(LogicalKeyboardKey.tab);
    await settle();
    expect(c.draftFor(id), 'ni');
    expect(session.promptSuggestion, '下一句');
    expect(runtime.sentPrompts, isEmpty);
    await enter(field, '');
    await settle();
    await ui.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle();
    expect(session.promptSuggestion, isNull);
    expect(c.draftFor(id), '');
    session.promptSuggestion = '不要替换附件';
    c.addAttachmentPath(id, '${cwd.path}/one.txt');
    runtime.configurationChanged();
    await settle();
    expect(key('accept-prompt-suggestion'), findsNothing);
    expect(runtime.sentPrompts, isEmpty);
    await close();
  });

  workbenchTest('统一选模器支持收藏、快捷键、搜索、按模型展示思考强度和 Fast', (tester) async {
    await boot(tester, size: const Size(960, 640));
    final s = runtime.requireFake(id);
    s.configOptions = [
      {
        'id': 'effort',
        'name': 'Reasoning',
        'type': 'select',
        'category': 'thought_level',
        'currentValue': 'low',
        'options': [
          for (final v in [
            'low',
            'medium',
            'high',
            'xhigh',
            'max',
            'ultra',
            'persistent',
          ])
            {'value': v, 'name': v},
        ],
      },
      {
        'id': 'fast-mode',
        'name': 'Speed',
        'type': 'select',
        'category': 'speed',
        'currentValue': 'off',
        'options': [
          {'value': 'off', 'name': 'Standard'},
          {'value': 'fast', 'name': 'Fast'},
        ],
      },
    ];
    runtime.configurationChanged();
    await settle();
    final p = c.recordById(id)!.presetId;
    final button = key('desktop-model-selector');
    await tap(button);
    expect(find.text('Extra High'), findsOneWidget);
    expect(key('speed-fast'), findsOneWidget);
    expect(
      find.descendant(
        of: key('picker-model-$p-model-a'),
        matching: find.text('Model A'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: key('picker-model-$p-model-a'),
        matching: find.textContaining('model-a'),
      ),
      findsNothing,
    );
    await tap(key('favorite-$p-model-a'));
    expect(c.modelPreferences(p).favorites, contains('model-a'));
    await tap(key('picker-provider-*'));
    expect(key('picker-model-$p-model-a'), findsOneWidget);
    expect(
      find.descendant(
        of: key('picker-model-$p-model-a'),
        matching: find.textContaining('model-a'),
      ),
      findsNothing,
    );
    expect(key('picker-model-$p-model-b'), findsNothing);
    await tap(key('effort-persistent'));
    expect(c.recordById(id)!.thread.config['effort'], 'persistent');
    await tap(button);
    await tap(key('speed-fast'));
    expect(c.recordById(id)!.thread.config['fast-mode'], 'fast');
    expect(runtime.sentPrompts, isEmpty);
    await tap(button);
    await enter(key('picker-search'), 'model-b');
    expect(key('picker-model-$p-model-b'), findsOneWidget);
    expect(
      find.descendant(
        of: key('picker-model-$p-model-b'),
        matching: find.textContaining('model-b'),
      ),
      findsNothing,
    );
    expect(key('picker-model-$p-model-a'), findsNothing);
    expect(key('speed-fast'), findsNothing);
    await ui.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await ui.sendKeyEvent(LogicalKeyboardKey.digit1);
    await ui.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await settle();
    expect(s.currentModelId, 'model-b');
    expect(c.recordById(id)!.thread.config, isEmpty);
    await tap(button);
    await ui.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await ui.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle();
    expect(s.currentModelId, 'model-a');
    await tap(button);
    await tap(key('picker-current-mode'));
    await tap(key('picker-mode-mode-plan'));
    expect(s.currentModeId, 'mode-plan');
    expect(c.recordById(id)!.modeId, 'mode-plan');
    expect(runtime.sentPrompts, isEmpty);
    await close();
  });

  workbenchTest('选模器直接管理预览中的账号，不切换当前会话和默认提供商', (tester) async {
    await boot(tester, size: const Size(960, 640));
    final active = c.recordById(id)!.presetId;
    final initial = c.defaultPresetId;
    final other = c.effectivePresets.firstWhere((p) => p.id != active).id;
    await tap(key('desktop-model-selector'));
    await tap(key('picker-provider-$other'));
    await tap(key('picker-provider-settings'));
    expect(key('detect-$other'), findsOneWidget);
    await tap(key('settings-close-button'));
    expect(c.recordById(id)!.presetId, active);
    expect(c.defaultPresetId, initial);
    expect(runtime.sentPrompts, isEmpty);
    await close();
  });

  workbenchTest('设置只在提供商内打开 ACP 目录，隐藏、显示与添加 ID 会同步到聊天', (tester) async {
    await boot(tester, size: const Size(960, 640));
    final p = c.recordById(id)!.presetId;
    expect(key('open-providers'), findsNothing);
    await tap(key('sidebar-settings-button'));
    await tap(key('settings-providers'));
    expect(key('settings-registry'), findsNothing);
    expect(key('open-registry'), findsOneWidget);
    expect(key('refresh-all-agents'), findsOneWidget);
    await tap(key('model-visible-model-b'));
    expect(c.modelPreferences(p).hidden, contains('model-b'));
    await tap(key('add-custom-model'));
    await enter(find.byType(TextField).last, 'custom-agent-model');
    await tap(find.text('添加').last);
    expect(c.modelPreferences(p).custom, contains('custom-agent-model'));
    await tap(key('settings-close-button'));
    await tap(key('desktop-model-selector'));
    expect(key('picker-model-$p-model-b'), findsNothing);
    expect(key('picker-model-$p-custom-agent-model'), findsOneWidget);
    await ui.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle();
    expect(key('desktop-model-menu'), findsNothing);
    await close();
  });

  workbenchTest('从共享预设添加服务商，选模器保留品牌、真实模型 ID 和无项目会话', (tester) async {
    await boot(tester, blank: true);
    String field(String id) => ui
        .widget<TextField>(
          find.descendant(of: key(id), matching: find.byType(TextField)),
        )
        .controller!
        .text;
    ModelBrand mark(String id) => ui
        .widget<ModelBrandIcon>(
          find.descendant(of: key(id), matching: find.byType(ModelBrandIcon)),
        )
        .brand;
    Future<void> showPresets() async {
      final editor = Scrollable.of(ui.element(key('provider-models')));
      editor.position.jumpTo(editor.position.minScrollExtent);
      await settle();
    }

    expect(key('open-providers'), findsNothing);
    await tap(key('sidebar-settings-button'));
    await tap(key('settings-providers'));
    await tap(key('provider-add'));
    await tap(key('add-api-provider'));
    expect(key('provider-preset-chip-gemini_interactions'), findsNothing);
    await tap(key('provider-preset-chip-openai_compatible'));
    expect(field('provider-name'), 'OpenAI');
    await tap(key('provider-preset-chip-deepseek'));
    expect(field('provider-url'), 'https://api.deepseek.com');
    expect(field('provider-name'), 'DeepSeek');
    await enter(key('provider-key'), 'dummy-secret');
    await enter(key('provider-models'), 'deepseek-chat');
    await showPresets();
    await tap(key('provider-preset-chip-anthropic'));
    await tap(
      find.descendant(of: find.byType(AlertDialog), matching: find.text('取消')),
    );
    expect(field('provider-key'), 'dummy-secret');
    expect(field('provider-url'), 'https://api.deepseek.com');
    await tap(key('provider-preset-chip-anthropic'));
    await tap(find.text('切换'));
    expect(field('provider-key'), isEmpty);
    expect(field('provider-models'), isEmpty);
    expect(field('provider-url'), 'https://api.anthropic.com');
    expect(field('provider-name'), 'Anthropic');
    await tap(key('provider-preset-chip-custom'));
    await enter(key('provider-name'), '工作账号');
    await enter(key('provider-url'), 'https://openrouter.ai/api/v1');
    const claude = 'anthropic/claude-sonnet-4';
    const gpt = 'openai/gpt-5.4';
    await enter(key('provider-models'), '$claude\n$gpt');
    await showPresets();
    await tap(key('provider-preset-chip-custom'));
    expect(field('provider-url'), 'https://openrouter.ai/api/v1');
    await tap(key('provider-save'));
    final profile = c.providers.single;
    final pid = profile.id;
    expect(profile.api, DesktopWireApi.chat);
    expect(profile.models, [claude, gpt]);
    expect(vault.data, isEmpty);
    expect(mark('provider-use-$pid'), ModelBrand.openrouter);
    expect(mark('agent-model-$claude'), ModelBrand.claude);
    await tap(key('settings-close-button'));
    await tap(key('desktop-model-selector'));
    expect(key('desktop-model-menu'), findsOneWidget);
    expect(key('picker-provider-$pid').hitTestable(), findsOneWidget);
    expect(mark('picker-provider-$pid'), ModelBrand.openrouter);
    await tap(key('picker-provider-$pid'));
    expect(mark('picker-model-$pid-$claude'), ModelBrand.claude);
    expect(mark('picker-model-$pid-$gpt'), ModelBrand.openai);
    await tap(key('picker-model-$pid-$gpt'));
    expect(c.newChatModel(pid), gpt);
    expect(mark('desktop-model-selector'), ModelBrand.openai);
    expect(c.conversations, isEmpty);
    expect(runtime.sentPrompts, isEmpty);
    await enter(key('desktop-composer-field'), '检查连接');
    await tap(key('desktop-send-button'));
    for (var i = 0; i < 60 && runtime.sentPrompts.isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 12)),
      );
      await settle(2);
    }
    expect(runtime.sentPrompts, hasLength(1));
    expect(runtime.sentPrompts.single.$2, contains('检查连接'));
    expect(runtime.modelChanges.single.$2, gpt);
    expect(c.selectedConversation!.presetId, pid);
    expect(c.selectedConversation!.modelId, gpt);
    expect(c.projects, isEmpty);
    await close();
  });

  workbenchTest('提供商编辑器在最小窗口可保存并分开保管密钥，新增时不会发送聊天', (tester) async {
    await boot(tester, size: const Size(960, 640));
    expect(key('open-providers'), findsNothing);
    await tap(key('sidebar-settings-button'));
    await tap(key('settings-providers'));
    expect(key('settings-runtime'), findsOneWidget);
    expect(key('desktop-settings-page'), findsOneWidget);
    expect(find.byType(BottomSheet), findsNothing);
    await tap(key('provider-add'));
    await tap(key('add-api-provider'));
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

  workbenchTest('首次使用定时任务可以不选择目录，或显式打开项目，不创建空会话', (tester) async {
    await boot(tester, blank: true, size: const Size(960, 640));
    expect(c.projects, isEmpty);
    await tap(key('sidebar-schedules'));
    await tap(find.text('每日项目进展'));
    expect(key('schedule-title'), findsOneWidget);
    await tap(key('schedule-save'));
    expect(c.schedules.single.title, '每日项目进展');
    expect(c.schedules.single.cwd, isEmpty);
    expect(c.projects, isEmpty);
    await tap(find.text('每日项目进展').first);
    await tap(find.bySemanticsLabel('编辑任务'));
    final choose = find.widgetWithIcon(IconButton, LucideIcons.folderPlus);
    await tester.ensureVisible(choose);
    await tap(choose);
    await tap(key('schedule-save'));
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
    final compare = find.widgetWithIcon(IconButton, LucideIcons.gitCompare);
    await waitFor(compare);
    expect(find.byType(BottomSheet), findsNothing);
    await tap(compare);
    await waitFor(find.text('+alpha'));
    expect(key('git-review'), findsOneWidget);
    final lines = find.byWidgetPredicate((widget) {
      if (widget is! InkWell || widget.onTap == null) return false;
      final key = widget.key;
      return key is ValueKey<String> && key.value.startsWith('review-line-');
    });
    await tap(lines.first);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tap(lines.last);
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
    await tap(find.bySemanticsLabel('立即运行'));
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
    await tap(find.bySemanticsLabel('编辑任务'));
    await enter(key('schedule-title'), '每日检查修改');
    await tap(key('schedule-save'));
    expect(c.schedules.single.title, '每日检查修改');
    expect(c.schedules.single.latest!.id, run.id);
    await tap(find.bySemanticsLabel('删除任务'));
    await tap(find.text('删除').last);
    expect(c.schedules, isEmpty);
    expect(c.recordById(run.conversationId), isNotNull);
    await tap(key('sidebar-conv-$id'));
    expect(key('schedules-page'), findsNothing);
    expect(c.draftFor(id), '未发送的草稿');
    await close();
  });

  workbenchTest('首页粘贴图片可预览和移除，选区、文字和空会话状态保持不变', (tester) async {
    await boot(tester, blank: true);
    final source = File('assets/images/memory_logo_mark.png').absolute;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(desktopHostChannel, (call) async {
      if (call.method == 'readClipboardImages') return [source.path];
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(desktopHostChannel, null),
    );
    final field = key('desktop-composer-field');
    await enter(field, '请看图片');
    final editor = tester.widget<TextField>(field).controller!;
    editor.selection = const TextSelection(baseOffset: 0, extentOffset: 2);
    final before = editor.value;
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await settle();
    expect(editor.value, before);
    expect(c.attachmentsFor(c.newChatDraftKey).single.path, source.path);
    final preview = key('preview-attachment-${source.path}');
    expect(preview, findsOneWidget);
    await tap(preview);
    expect(Navigator.of(tester.element(field)).canPop(), isTrue);
    Navigator.of(tester.element(field)).pop();
    await settle();
    await tap(key('remove-attachment-${source.path}'));
    expect(c.attachmentsFor(c.newChatDraftKey), isEmpty);
    expect(c.conversations, isEmpty);
    expect(runtime.sentPrompts, isEmpty);
    await close();
  });

  workbenchTest('队列拖拽保留附件、草稿和暂停状态，恢复后按新顺序发送', (tester) async {
    await boot(tester);
    c.pauseOutbox(id);
    await c.queueMessage(id, '先检查');
    await settle();
    final first = c.queuedFor(id).single;
    expect(key('drag-queued-${first.id}'), findsNothing);
    final file = File('${cwd.path}/report.txt')..writeAsStringSync('ok');
    c.addAttachmentPath(id, file.path);
    await c.queueMessage(id, '读附件');
    await c.queueMessage(id, '运行测试');
    await settle();
    await enter(key('desktop-composer-field'), '还在写的草稿');
    final prompts = c.queuedFor(id);
    final last = prompts.last;
    final handle = key('drag-queued-${last.id}');
    expect(tester.getSize(key('queue-bar-$id')).height, 108);
    await tester.drag(
      handle,
      const Offset(0, -72),
      kind: PointerDeviceKind.mouse,
    );
    await settle();
    expect(c.queuedFor(id), [last, first, prompts[1]]);
    await tester.drag(
      find.text('运行测试'),
      const Offset(0, 36),
      kind: PointerDeviceKind.mouse,
    );
    await settle();
    expect(c.queuedFor(id), [first, last, prompts[1]]);
    expect(c.queuePaused(id), isTrue);
    expect(runtime.sentPrompts, isEmpty);
    expect(c.draftFor(id), '还在写的草稿');
    expect(c.store.loadWorkbenchItems('outbox.$id').map((e) => e['id']), [
      first.id,
      last.id,
      prompts[1].id,
    ]);
    c.resumeOutbox(id);
    await settle();
    expect(runtime.sentPrompts.map((e) => e.$2), ['先检查', '运行测试', '读附件']);
    expect(runtime.sentAttachments.last.$2.single.path, file.path);
    expect(c.queuedFor(id), isEmpty);
    expect(c.draftFor(id), '还在写的草稿');
    await close();
  });

  workbenchTest('队列拖动时 Esc 只撤销排序，保持任务运行和草稿焦点', (tester) async {
    await boot(tester);
    runtime.autoRespond = false;
    final run = c.sendMessage(id, '当前工作');
    await settle();
    await c.queueMessage(id, '下一条');
    await c.queueMessage(id, '最后一条');
    await settle();
    final field = key('desktop-composer-field');
    await enter(field, '保留草稿');
    final queue = c.queuedFor(id);
    final drag = await tester.startGesture(
      tester.getCenter(key('drag-queued-${queue.last.id}')),
      kind: PointerDeviceKind.mouse,
    );
    await drag.moveBy(const Offset(0, -36));
    await settle(4);
    expect(key('dragging-queued-${queue.last.id}'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle();
    await drag.up();
    await settle();
    expect(key('dragging-queued-${queue.last.id}'), findsNothing);
    expect(c.queuedFor(id), queue);
    expect(runtime.lookup(id)?.busy, isTrue);
    expect(ui.widget<TextField>(field).focusNode!.hasFocus, isTrue);
    runtime.autoRespond = true;
    runtime.finishTurn(id, assistantText: '收到');
    await run;
    await settle();
    expect(runtime.sentPrompts.map((e) => e.$2), ['当前工作', '下一条', '最后一条']);
    await close();
  });

  workbenchTest('前一轮在拖动时结束，松手后按新顺序发送且不中断原任务', (tester) async {
    await boot(tester);
    runtime.autoRespond = false;
    final run = c.sendMessage(id, '当前任务');
    await settle();
    await c.queueMessage(id, '原第一条');
    await c.queueMessage(id, '移到最前');
    await settle();
    final last = c.queuedFor(id).last;
    final drag = await tester.startGesture(
      tester.getCenter(key('drag-queued-${last.id}')),
      kind: PointerDeviceKind.mouse,
    );
    await drag.moveBy(const Offset(0, -10));
    await settle(2);
    await drag.moveBy(const Offset(0, -26));
    await settle(4);
    expect(key('dragging-queued-${last.id}'), findsOneWidget);
    runtime.autoRespond = true;
    runtime.finishTurn(id, assistantText: '完成');
    await run;
    await settle();
    expect(runtime.sentPrompts, hasLength(1));
    await drag.up();
    await settle();
    expect(runtime.sentPrompts.map((e) => e.$2), ['当前任务', '移到最前', '原第一条']);
    expect(c.queuedFor(id), isEmpty);
    await close();
  });

  workbenchTest('队列拖到边缘自动滚动，取消拖动保留顺序且点击文字仍可编辑', (tester) async {
    await boot(tester);
    c.pauseOutbox(id);
    for (var i = 0; i < 6; i++) {
      await c.queueMessage(id, '排队第 $i 条');
    }
    await settle();
    final original = c.queuedFor(id);
    final drag = await tester.startGesture(
      tester.getCenter(key('drag-queued-${original.first.id}')),
      kind: PointerDeviceKind.mouse,
    );
    await drag.moveBy(const Offset(0, 12));
    await settle(2);
    await drag.moveBy(const Offset(0, 100));
    await settle(18);
    final scrollable = tester.state<ScrollableState>(
      find
          .descendant(
            of: key('queue-bar-$id'),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(scrollable.position.maxScrollExtent, 108);
    expect(scrollable.position.pixels, scrollable.position.maxScrollExtent);
    await drag.cancel();
    await settle();
    expect(c.queuedFor(id), original);
    await tap(find.text('排队第 5 条'));
    expect(c.queuedFor(id), original.take(5));
    expect(c.draftFor(id), '排队第 5 条');
    expect(runtime.sentPrompts, isEmpty);
    await close();
  });

  workbenchTest('队列贴在输入框顶部，取回编辑恢复附件并独立保留原草稿', (tester) async {
    await boot(tester);
    runtime.autoRespond = false;
    final field = key('desktop-composer-field');
    await enter(field, '先做这件事');
    await tap(key('desktop-send-button'));
    final stop = ui.getRect(key('desktop-stop-button'));
    await enter(field, '**补充**\n保留格式');
    expect(key('desktop-stop-button'), findsNothing);
    expect(key('desktop-send-button'), findsNothing);
    expect(ui.getRect(key('desktop-enqueue-button')), stop);
    final picture = '${cwd.path}/备忘.png';
    c.addAttachmentPath(id, picture);
    await settle();
    await tap(key('desktop-enqueue-button'));
    final prompt = c.queuedFor(id).single;
    final strip = key('queue-bar-$id');
    expect(ui.getSize(strip).height, 36);
    expect(
      ui.getRect(strip).bottom,
      closeTo(ui.getRect(key('chat-minimal-composer')).top, 3),
    );
    expect(key('steer-queued-${prompt.id}'), findsOneWidget);
    expect(key('remove-queued-${prompt.id}'), findsOneWidget);
    expect(key('more-queued-${prompt.id}'), findsOneWidget);
    expect(key('desktop-stop-button'), findsOneWidget);
    await enter(field, '临时想法');
    await tap(key('more-queued-${prompt.id}'));
    expect(find.text('编辑消息'), findsOneWidget);
    expect(find.text('在侧聊中打开'), findsOneWidget);
    expect(find.text('关闭排队模式'), findsOneWidget);
    await tap(key('edit-queued-${prompt.id}'));
    expect(strip, findsNothing);
    expect(find.byType(AlertDialog), findsNothing);
    expect(c.queuedFor(id), isEmpty);
    expect(c.stashedDrafts(id).single.text, '临时想法');
    expect(c.attachmentsFor(id).single.path, picture);
    expect(ui.widget<TextField>(field).controller!.text, prompt.text);
    expect(ui.widget<TextField>(field).focusNode!.hasFocus, isTrue);
    await enter(field, '已改好');
    await tap(key('desktop-enqueue-button'));
    expect(runtime.sentPrompts, hasLength(1));
    expect(c.queuedFor(id).single.text, '已改好');
    final queuedId = c.queuedFor(id).single.id;
    await tap(key('more-queued-$queuedId'));
    await tap(key('toggle-queue-mode-$queuedId'));
    expect(c.preferSteer, isTrue);
    await tap(key('more-queued-$queuedId'));
    expect(find.text('开启排队模式'), findsOneWidget);
    await tap(key('toggle-queue-mode-$queuedId'));
    expect(c.preferSteer, isFalse);
    await tap(key('more-queued-$queuedId'));
    await tap(key('side-chat-queued-$queuedId'));
    expect(c.queuedFor(id), isEmpty);
    expect(c.sideConversation, isNotNull);
    expect(
      runtime.sentPrompts.any((entry) => entry.$2.contains('已改好')),
      isTrue,
    );
    await enter(field.first, '删除测试');
    await tap(key('desktop-enqueue-button').first);
    final removable = c.queuedFor(id).single;
    await tap(key('remove-queued-${removable.id}'));
    expect(c.queuedFor(id), isEmpty);
    await enter(field.first, '最后排队');
    await tap(key('desktop-enqueue-button').first);
    runtime.finishTurn(id, assistantText: '收到');
    await settle();
    expect(
      runtime.sentPrompts.any((entry) => entry.$2.contains('最后排队')),
      isTrue,
    );
    runtime.finishTurn(id, assistantText: '完成');
    await settle();
    await close();
  });

  workbenchTest('窗口拉宽后消息居中，滚动条仍在聊天区域右沿', (tester) async {
    await boot(tester, size: const Size(1680, 840));
    await c.sendMessage(id, '第一条消息');
    await settle();
    final chat = key('message-list-$id');
    final scroll = find
        .descendant(of: chat, matching: find.byType(CustomScrollView))
        .first;
    final scrollbar = find.descendant(
      of: chat,
      matching: find.byType(Scrollbar),
    );
    expect(scrollbar, findsWidgets);
    final bounds = ui.getRect(scroll);
    expect(bounds.right, closeTo(1680, 1));
    expect(ui.getRect(scrollbar.first).right, closeTo(bounds.right, 1));
    final row = ui.getRect(find.byType(DesktopMessageActions).first);
    final composer = ui.getRect(key('chat-minimal-composer'));
    expect(row.width, 820);
    expect(row.left, closeTo(composer.left, 1));
    expect(row.right, closeTo(composer.right, 1));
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
    await tap(key('chat-app-bar-workspace-button'));
    await tap(key('right-pane-new-tab-side-chat'));
    // Unsent side chat is not persisted yet.
    expect(c.sideConversation, isNull);
    expect(c.conversations, hasLength(1));
    expect(key('desktop-composer-field'), findsNWidgets(2));
    await enter(key('desktop-composer-field').last, '补充说明');
    await tap(key('desktop-send-button').last);
    final side = c.sideConversation!.id;
    expect(runtime.sentPrompts.last.$1, side);
    expect(runtime.sentPrompts.last.$2, contains('验证成功'));
    expect(runtime.sentPrompts.last.$2, contains('补充说明'));
    await tap(key('bring-side-result'));
    expect(c.draftFor(id), contains('已完成分析'));
    expect(c.sideConversation, isNull);
    expect(c.selectedConversationId, id);
    runtime.controlledSessions[id]!.configOptions = [
      {'id': 'background_compaction', 'type': 'select', 'currentValue': 'off'},
    ];
    await tap(key('context-$id'));
    expect(find.text('上下文与审批'), findsOneWidget);
    await tap(find.text('后台压缩'));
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
    await mouse.moveTo(tester.getCenter(key('reply-footer-${reply.id}')));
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
    // Pending side chat pre-fills the quote without persisting a record yet.
    expect(c.sideConversation, isNull);
    expect(c.conversations, hasLength(1));
    expect(
      tester
          .widget<TextField>(key('desktop-composer-field').last)
          .controller!
          .text,
      '> 可引用\n\n',
    );
    expect(c.draftFor(id), parentDraft);
    // Sending materializes the side chat; it stays out of the inline bar and
    // is accessible from the header `...` menu and quick search.
    await tap(key('desktop-send-button').last);
    final side = c.sideConversation!;
    expect(c.draftFor(id), parentDraft);
    expect(key('sidebar-conv-${side.id}'), findsNothing);
    expect(key('related-${side.id}'), findsNothing);
    expect(key('chat-app-bar-mode-icon'), findsNothing);
    expect(key('chat-app-bar-mode-label'), findsNothing);
    c.hideRelated(revealWorkspace: false);
    await settle();
    await tap(key('chat-app-bar-more-button'));
    expect(key('header-side-chat-${side.id}'), findsOneWidget);
    await tap(key('header-side-chat-${side.id}'));
    expect(c.sideConversation?.id, side.id);
    expect(c.workspacePanelOpen, isTrue);
    await tap(key('sidebar-search-button'));
    await enter(key('quick-search-field'), '侧聊');
    expect(key('quick-search-item-${side.id}'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle();
    expect(key('desktop-quick-search-card'), findsNothing);
    expect(c.draftFor(id), parentDraft);
    c.hideRelated(revealWorkspace: false);
    await settle();
    await mouse.moveTo(tester.getCenter(key('reply-footer-${reply.id}')));
    await settle();
    await tap(key('fork-${reply.id}'));
    final fork = c.selectedConversation!;
    expect(fork.thread.parentId, id);
    expect(fork.thread.pendingContext, contains('这是一条可引用的回复'));
    expect(runtime.sentPrompts, hasLength(2));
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

  workbenchTest('缓存到期时可切换压缩或保留，小窗口中不挤出输入工具栏', (tester) async {
    var instant = DateTime(2030, 2, 1);
    await boot(
      tester,
      size: const Size(780, 680),
      blank: true,
      now: () => instant,
    );
    id = (await c.createConversation(
      cwd: cwd.path,
      preset: c.presetById('claude-code'),
    ))!;
    await c.ensureSessionOpen(id);
    runtime.controlledSessions[id]!
      ..commands = [
        {'name': 'compact'},
      ]
      ..contextUsed = 235000
      ..contextLimit = 1000000
      ..idleCompactionAllowed = true
      ..promptCacheTtlMs = 300000;
    await c.sendMessage(id, '已确认的目标');
    await settle();
    final choice = key('resume-compact-$id');
    expect(choice, findsNothing);
    instant = instant.add(const Duration(minutes: 5));
    await ui.pump(const Duration(minutes: 5));
    await settle();
    expect(
      find.descendant(of: choice, matching: find.text('压缩')),
      findsOneWidget,
    );
    await tap(choice);
    expect(
      find.descendant(of: choice, matching: find.text('保留')),
      findsOneWidget,
    );
    await enter(key('desktop-composer-field'), '继续同一个会话');
    await ui.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle();
    expect(runtime.sentPrompts.map((e) => e.$2), ['已确认的目标', '继续同一个会话']);
    expect(choice, findsNothing);
    expect(ui.takeException(), isNull);
    await close();
  });

  workbenchTest('首页输入压缩命令不会创建空会话或清空输入', (tester) async {
    await boot(tester, blank: true);
    final field = key('desktop-composer-field');
    await enter(field, '/compact 保留目标');
    await ui.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle();
    expect(c.selectedConversationId, isNull);
    expect(runtime.sentPrompts, isEmpty);
    expect(ui.widget<TextField>(field).controller!.text, '/compact 保留目标');
    expect(find.text('请先发送一条消息或选择已有会话'), findsOneWidget);
    await close();
  });

  workbenchTest('回车提交 /compact 时保留不支持命令的提示和原稿，支持后只发命令', (tester) async {
    await boot(tester);
    await c.sendMessage(id, '已经讨论过');
    await settle();
    final field = key('desktop-composer-field');
    await enter(field, '/compact');
    await ui.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle();
    expect(runtime.sentPrompts, hasLength(1));
    expect(ui.widget<TextField>(field).controller!.text, '/compact');
    expect(find.textContaining('未提供原生 /compact'), findsOneWidget);
    runtime.controlledSessions[id]!.commands = [
      {'name': 'compact'},
    ];
    await ui.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle();
    expect(runtime.sentPrompts.last, (id, '/compact'));
    expect(runtime.sentPrompts, hasLength(2));
    expect(ui.widget<TextField>(field).controller!.text, isEmpty);
    await close();
  });

  workbenchTest('手动压缩期间能排队，结束后只发送一次', (tester) async {
    await boot(tester);
    await c.sendMessage(id, '确认项目目录');
    await settle();
    runtime.autoRespond = false;
    runtime.controlledSessions[id]!.commands = [
      {'name': 'compact'},
    ];
    final result = c.compactContext(id);
    await settle();
    await enter(key('desktop-composer-field'), '继续');
    await ui.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle();
    expect(c.queuedFor(id).single.text, '继续');
    expect(runtime.sentPrompts.last.$2, '/compact');
    runtime.finishTurn(id);
    await settle();
    expect(await result, isTrue);
    expect(c.queuedFor(id), isEmpty);
    expect(
      runtime.sentPrompts.where((prompt) => prompt.$2 == '继续'),
      hasLength(1),
    );
    runtime.finishTurn(id);
    await settle();
    await close();
  });

  workbenchTest('手动压缩的状态行独立于输入框，保留草稿并在压缩结束后消失', (tester) async {
    await boot(tester);
    await c.sendMessage(id, '确认项目目录');
    await settle();
    runtime.autoRespond = false;
    final field = key('desktop-composer-field');
    await enter(field, '下一步修改');
    runtime.controlledSessions[id]!.commands = [
      {'name': 'compact'},
    ];
    final result = c.compactContext(id);
    await settle();
    expect(c.isCompacting(id), isTrue);
    expect(find.text('compacting'), findsOneWidget);
    expect(key('compacting-motion'), findsOneWidget);
    expect(
      ui.getCenter(find.text('compacting')).dy,
      lessThan(ui.getTopLeft(field).dy),
    );
    runtime.finishTurn(id, assistantText: '已确认项目目录');
    await settle();
    expect(await result, isTrue);
    expect(key('compacting-motion'), findsNothing);
    expect(find.text('compacting'), findsNothing);
    expect(ui.widget<TextField>(field).controller!.text, '下一步修改');
    await close();
  });

  workbenchTest('冷启动发送立即显示一条消息，切换会话不串消息，连接就绪后只提交一次', (tester) async {
    await boot(tester, blank: true);
    final gate = runtime.openBarrier = Completer<void>();
    runtime.autoRespond = false;
    final field = key('desktop-composer-field');
    final projectBar = key('welcome-open-directory-button');
    await enter(field, '先做这件事');
    expect(projectBar, findsOneWidget);
    await tap(key('desktop-send-button'));
    expect(projectBar, findsNothing);
    final target = c.selectedConversationId!;
    final preview = c.pendingPromptFor(target)!;
    final bubble = key('user-message-bubble-${preview.id}');
    expect(bubble, findsOneWidget);
    expect(c.messagesFor(target), isEmpty);
    expect(runtime.sentPrompts, isEmpty);
    expect(key('desktop-stop-button'), findsOneWidget);
    expect(find.textContaining('正在连接'), findsNothing);
    expect(tester.widget<TextField>(field).controller!.text, isEmpty);
    await enter(field, '下一条草稿');
    await tap(key('new-conversation-button'));
    expect(bubble, findsNothing);
    expect(projectBar, findsOneWidget);
    await tap(key('sidebar-conv-$target'));
    expect(projectBar, findsNothing);
    expect(bubble, findsOneWidget);
    expect(tester.widget<TextField>(field).controller!.text, '下一条草稿');
    gate.complete();
    await settle();
    expect(c.pendingPromptFor(target), isNull);
    expect(bubble, findsOneWidget);
    expect(c.messagesFor(target).single.id, preview.id);
    expect(runtime.openCalls, hasLength(1));
    expect(runtime.sentPrompts.single, (target, '先做这件事'));
    runtime.finishTurn(target, assistantText: '做完了');
    await settle();
    expect(bubble, findsOneWidget);
    expect(c.draftFor(target), '下一条草稿');
    await close();
  });

  workbenchTest('恢复历史时可直接输入和发送，停止待发消息会恢复草稿', (tester) async {
    await boot(tester);
    await c.sendMessage(id, '先前的问题');
    await c.closeSession(id);
    final gate = runtime.openBarrier = Completer<void>();
    c.selectConversation(id);
    await settle();
    expect(c.isConnecting(id), isTrue);
    expect(find.textContaining('正在连接'), findsNothing);
    expect(find.text('先前的问题'), findsWidgets);
    expect(key('desktop-computer-button'), findsNothing);
    final field = key('desktop-composer-field');
    expect(
      tester.widget<TextField>(field).decoration?.hintText,
      isNot(contains('连接')),
    );
    await enter(field, '后续的问题');
    await tap(key('desktop-send-button'));
    final bubble = key('user-message-bubble-${c.pendingPromptFor(id)!.id}');
    expect(bubble, findsOneWidget);
    await tap(key('desktop-stop-button'));
    expect(bubble, findsNothing);
    expect(tester.widget<TextField>(field).controller!.text, '后续的问题');
    gate.complete();
    await settle();
    expect(runtime.sentPrompts, hasLength(1));
    expect(c.messagesFor(id).where((m) => m.user == 1), hasLength(1));
    await close();
  });

  workbenchTest('每轮用量和操作仅在回复底部悬停时显示，移出后位置不变', (tester) async {
    await boot(tester);
    await c.sendMessage(id, '第一条');
    await c.sendMessage(id, '第二条');
    final items = runtime.requireFake(id).messages;
    for (final i in [0, 2]) {
      items[i + 1] = items[i + 1].copyWith(
        turnUsage: {'inputTokens': 1234 + i, 'outputTokens': 56 + i},
      );
      items[i] = items[i].copyWith(
        turnUsage: {'durationMs': 2500 + i * 1000, 'endedAt': 1730000000000},
      );
    }
    await settle();
    final reply = items.first;
    final footer = key('reply-footer-${reply.id}');
    final copy = key('copy-${reply.id}');
    final stats = find.text('输入 1234 · 输出 56 tokens');
    final duration = find.text('2.5s');
    expect(stats, findsOneWidget);
    for (final child in [copy, stats, duration]) {
      expect(find.descendant(of: footer, matching: child), findsOneWidget);
    }
    expect(
      find.descendant(
        of: footer,
        matching: find.text('输入 1236 · 输出 58 tokens'),
      ),
      findsNothing,
    );
    final bounds = tester.getRect(footer);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(bounds.topCenter - const Offset(0, 16));
    await settle();
    expect(copy.hitTestable(), findsNothing);
    await mouse.moveTo(bounds.topCenter + const Offset(0, 2));
    await settle();
    expect(copy.hitTestable(), findsOneWidget);
    expect(
      tester.getCenter(stats).dy,
      closeTo(tester.getCenter(duration).dy, 1),
    );
    await mouse.moveTo(Offset.zero);
    await settle();
    expect(copy.hitTestable(), findsNothing);
    expect(tester.getRect(footer), bounds);
    await mouse.removePointer();
    await close();
  });

  workbenchTest('首次启动不会发消息，首次连接失败显示具体原因并保留草稿', (tester) async {
    await boot(tester, blank: true);
    await tester.pump(const Duration(seconds: 3));
    expect(c.conversations, isEmpty);
    expect(runtime.openCalls, isEmpty);
    expect(find.textContaining('消息未发出'), findsNothing);
    runtime.throwOnOpen = true;
    await enter(key('desktop-composer-field'), '稍后发送');
    await tap(key('desktop-send-button'));
    expect(c.conversations, hasLength(1));
    expect(c.draftFor(c.selectedConversationId!), '稍后发送');
    expect(key('desktop-computer-button'), findsOneWidget);
    expect(find.text('选择项目'), findsOneWidget);
    expect(key('error-provider-button'), findsOneWidget);
    expect(find.textContaining('模拟 open 异常'), findsWidgets);
    expect(find.textContaining('消息未发出'), findsNothing);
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

  workbenchTest('纯图片消息不显示路径正文，悬停可取回/分支且隐藏复制按钮', (tester) async {
    await boot(tester);
    runtime.autoRespond = false;
    final image = File('${cwd.path}/shot.png')
      ..writeAsBytesSync(const [137, 80, 78, 71, 13, 10, 26, 10]);
    c.addAttachmentPath(id, image.path);
    final turn = c.sendMessage(id, '');
    await settle();
    runtime.finishTurn(id, assistantText: '看到了截图');
    await turn;
    await settle();

    expect(find.textContaining('附件文件路径'), findsNothing);
    final user = c.messagesFor(id).firstWhere((m) => m.user == 1);
    expect(user.text, isEmpty);
    final target = find.byWidgetPredicate(
      (w) => w is DesktopMessageActions && w.message?.id == user.id,
    );
    await tester.ensureVisible(target);
    await settle();
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(target));
    await settle();

    expect(key('copy-${user.id}'), findsNothing);
    expect(key('quote-${user.id}'), findsOneWidget);
    expect(key('ask-side-${user.id}'), findsOneWidget);
    expect(key('fork-${user.id}'), findsOneWidget);

    await tap(key('quote-${user.id}'));
    expect(c.draftFor(id), isEmpty);
    expect(c.attachmentsFor(id).single.path, image.path);
    await mouse.removePointer();
    await close();
  });

  workbenchTest('侧聊连接出错时，小窗口内保留恢复入口', (tester) async {
    await boot(tester);
    runtime.openFailureForCwd = cwd.path;
    await tap(key('chat-app-bar-workspace-button'));
    await tap(key('right-pane-new-tab-side-chat'));
    expect(c.sideConversation, isNull);
    await enter(key('desktop-composer-field').last, '触发连接检查');
    await tap(key('desktop-send-button').last);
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
