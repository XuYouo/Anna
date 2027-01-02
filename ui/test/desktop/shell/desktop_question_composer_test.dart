import 'dart:async';
import 'dart:io';

import 'package:acp_dart/acp_dart.dart' as acp;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ui/desktop/desktop_controller.dart';
import 'package:ui/desktop/desktop_storage.dart';
import 'package:ui/desktop/desktop_theme.dart';
import 'package:ui/desktop/runtime/desktop_runtime.dart';
import 'package:ui/desktop/shell/desktop_workbench_page.dart';
import 'package:ui/l10n/generated/app_localizations.dart';
import 'package:ui/l10n/legacy_text_localizer.dart';
import 'package:ui/services/storage_service.dart';

import 'fake_desktop_runtime.dart';
import 'workbench_test_support.dart';

DesktopQuestion _makeQuestion({
  required String message,
  required Map<String, dynamic> properties,
  List<String> requiredFields = const <String>[],
}) {
  return DesktopQuestion.fromRequest(
    acp.CreateElicitationRequest.fromJson({
      'sessionId': 'test-session',
      'mode': 'form',
      'message': message,
      'requestedSchema': {
        'type': 'object',
        'properties': properties,
        if (requiredFields.isNotEmpty) 'required': requiredFields,
      },
    }),
  );
}

Future<void> _pumpFrames(WidgetTester tester, {int frames = 10}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await StorageService.init();
    LegacyTextLocalizer.setResolvedLocale(const Locale('zh'));
  });

  tearDown(LegacyTextLocalizer.clearResolvedLocale);

  Future<(DesktopWorkbenchController, FakeDesktopRuntime, String)>
  makeWorkbench(WidgetTester tester) async {
    final project = Directory.systemTemp.createTempSync('desktop-question-');
    addTearDown(() {
      if (project.existsSync()) project.deleteSync(recursive: true);
    });
    final runtime = FakeDesktopRuntime()..autoRespond = false;
    final store = DesktopLocalStore(MemoryDesktopKeyValueBackend());
    final controller = DesktopWorkbenchController(
      store: store,
      runtime: runtime,
    );
    addTearDown(controller.dispose);
    await controller.init(restoreSelectedSession: false);
    final id = (await controller.createConversation(
      cwd: project.path,
      title: '提问会话',
      startSession: false,
    ))!;
    controller.selectConversation(id, ensureOpen: false);
    await controller.ensureSessionOpen(id);
    unawaited(controller.sendMessage(id, '开始任务'));
    await tester.pump();
    addTearDown(() => runtime.finishTurn(id));
    return (controller, runtime, id);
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

  workbenchTest('提问面板接入输入框上方且优先级高于排队条，选择即提交并完整还原草稿与队列', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 820);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final (controller, runtime, id) = await makeWorkbench(tester);
    // Enqueue 2 prompts and leave an unsent draft in the composer.
    await controller.submitComposer(id, '排队消息一');
    await controller.submitComposer(id, '排队消息二');
    controller.setDraft(id, '保留的未发草稿');

    await tester.pumpWidget(
      wrapPage(DesktopWorkbenchPage(controller: controller)),
    );
    await _pumpFrames(tester);

    expect(find.byKey(ValueKey('queue-bar-$id')), findsOneWidget);
    final composerField = find.byKey(const ValueKey('desktop-composer-field'));
    expect(
      tester.widget<TextField>(composerField).controller!.text,
      '保留的未发草稿',
    );

    // Emit a single-choice ask-question request while prompts are queued.
    runtime.emitPendingQuestion(
      id,
      question: _makeQuestion(
        message: '请选择默认实现方案',
        properties: {
          'plan': {
            'type': 'string',
            'title': '方案',
            'oneOf': [
              {'const': 'lite', 'title': '轻量方案'},
              {'const': 'full', 'title': '完整方案'},
            ],
          },
        },
        requiredFields: ['plan'],
      ),
    );
    await _pumpFrames(tester);

    // Docked question panel takes highest priority over queue strip.
    expect(find.byKey(const ValueKey('desktop-question-panel')), findsOneWidget);
    expect(find.byKey(ValueKey('queue-bar-$id')), findsNothing);
    expect(find.byKey(const ValueKey('answer-agent')), findsNothing);
    expect(find.byKey(const ValueKey('question-queued-badge')), findsOneWidget);
    expect(find.text('排队 2'), findsOneWidget);
    expect(find.text('请选择默认实现方案'), findsOneWidget);

    // Composer switched cleanly to isolated question input without erasing chat draft.
    expect(tester.widget<TextField>(composerField).controller!.text, isEmpty);
    expect(controller.draftFor(id), '保留的未发草稿');

    // Question panel sits directly above the composer surface.
    final panelRect = tester.getRect(
      find.byKey(const ValueKey('desktop-question-panel')),
    );
    final composerRect = tester.getRect(
      find.byKey(const ValueKey('chat-minimal-composer')),
    );
    expect(panelRect.bottom, lessThanOrEqualTo(composerRect.top + 6));

    // Clicking an option immediately submits the single-choice answer.
    await tester.tap(find.byKey(const ValueKey('question-option-plan-full')));
    await _pumpFrames(tester);

    expect(runtime.questionAnswers, hasLength(1));
    expect(runtime.questionAnswers.single.$1, id);
    expect(runtime.questionAnswers.single.$2, {'plan': 'full'});
    expect(runtime.questionAnswers.single.$3, isFalse);

    // Queue strip and original chat draft are seamlessly restored.
    expect(find.byKey(const ValueKey('desktop-question-panel')), findsNothing);
    expect(find.byKey(ValueKey('queue-bar-$id')), findsOneWidget);
    expect(
      tester.widget<TextField>(composerField).controller!.text,
      '保留的未发草稿',
    );
    expect(runtime.sentPrompts, hasLength(1));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  workbenchTest('在输入框输入自定义回答并回车可直接回复单选题，不进入聊天消息或队列', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 820);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final (controller, runtime, id) = await makeWorkbench(tester);
    await tester.pumpWidget(
      wrapPage(DesktopWorkbenchPage(controller: controller)),
    );
    await _pumpFrames(tester);

    runtime.emitPendingQuestion(
      id,
      question: _makeQuestion(
        message: '希望优先修改哪个模块？',
        properties: {
          'target': {
            'type': 'string',
            'oneOf': [
              {'const': 'ui', 'title': '仅改前端'},
              {'const': 'api', 'title': '仅改后端'},
            ],
          },
        },
        requiredFields: ['target'],
      ),
    );
    await _pumpFrames(tester);

    final field = find.byKey(const ValueKey('desktop-composer-field'));
    await tester.enterText(field, '先只补单元测试，暂不改实现');
    await _pumpFrames(tester, frames: 4);

    expect(
      find.byKey(const ValueKey('question-custom-answer-preview')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('desktop-question-submit-button')),
      findsOneWidget,
    );

    // Press Enter to submit custom answer directly to the ACP question.
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await _pumpFrames(tester);

    expect(runtime.questionAnswers, hasLength(1));
    expect(runtime.questionAnswers.single.$2, {
      'target': '先只补单元测试，暂不改实现',
    });
    expect(controller.queuedFor(id), isEmpty);
    expect(runtime.sentPrompts, hasLength(1));
    expect(find.byKey(const ValueKey('desktop-question-panel')), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  workbenchTest('多字段问题支持步骤切换、多选附带自定义输入与行内校验报错', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 820);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final (controller, runtime, id) = await makeWorkbench(tester);
    await tester.pumpWidget(
      wrapPage(DesktopWorkbenchPage(controller: controller)),
    );
    await _pumpFrames(tester);

    runtime.emitPendingQuestion(
      id,
      question: _makeQuestion(
        message: '请配置本次重构参数',
        properties: {
          'plan': {
            'type': 'string',
            'title': '方案',
            'oneOf': [
              {'const': 'lite', 'title': '轻量'},
              {'const': 'full', 'title': '完整'},
            ],
          },
          'dirs': {
            'type': 'array',
            'title': '目录',
            'items': {
              'type': 'string',
              'enum': ['ui', 'app'],
            },
            'minItems': 1,
          },
          'count': {
            'type': 'integer',
            'title': '并发数',
            'minimum': 1,
            'maximum': 4,
          },
        },
        requiredFields: ['plan', 'dirs', 'count'],
      ),
    );
    await _pumpFrames(tester);

    // Step 1: pick single-choice -> automatically advances to step 2 (dirs).
    await tester.tap(find.byKey(const ValueKey('question-option-plan-full')));
    await _pumpFrames(tester, frames: 4);
    expect(find.byKey(const ValueKey('question-option-dirs-ui')), findsOneWidget);

    // Step 2: pick one option + add custom entry via composer, then click 下一项.
    await tester.tap(find.byKey(const ValueKey('question-option-dirs-ui')));
    await _pumpFrames(tester, frames: 3);
    final field = find.byKey(const ValueKey('desktop-composer-field'));
    await tester.enterText(field, 'baselib');
    await _pumpFrames(tester, frames: 3);
    await tester.tap(find.byKey(const ValueKey('question-step-next')));
    await _pumpFrames(tester, frames: 4);

    // Step 3: invalid out-of-range integer shows inline error without losing selections.
    await tester.enterText(field, '9');
    await _pumpFrames(tester, frames: 3);
    await tester.tap(find.byKey(const ValueKey('submit-agent-answer')));
    await _pumpFrames(tester, frames: 4);
    expect(find.byKey(const ValueKey('question-panel-error')), findsOneWidget);
    expect(runtime.questionAnswers, isEmpty);

    // Fix number and submit via composer Enter.
    await tester.enterText(field, '3');
    await _pumpFrames(tester, frames: 3);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await _pumpFrames(tester);

    expect(runtime.questionAnswers, hasLength(1));
    expect(runtime.questionAnswers.single.$2, {
      'plan': 'full',
      'dirs': ['ui', 'baselib'],
      'count': 3,
    });
    expect(find.byKey(const ValueKey('desktop-question-panel')), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  workbenchTest('多个并发提问支持翻页切换、跳过拒绝与布尔快速确认', (tester) async {
    tester.view.physicalSize = const Size(1280, 820);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final (controller, runtime, id) = await makeWorkbench(tester);
    await tester.pumpWidget(
      wrapPage(DesktopWorkbenchPage(controller: controller)),
    );
    await _pumpFrames(tester);

    runtime.emitPendingQuestion(
      id,
      requestId: 'q-1',
      question: _makeQuestion(
        message: '第一个问题：要写迁移脚本吗？',
        properties: {
          'migrate': {'type': 'boolean', 'title': '迁移'},
        },
        requiredFields: ['migrate'],
      ),
    );
    runtime.emitPendingQuestion(
      id,
      requestId: 'q-2',
      question: _makeQuestion(
        message: '第二个问题：继续发布？',
        properties: {
          'go': {'type': 'boolean', 'title': '继续'},
        },
        requiredFields: ['go'],
      ),
    );
    await _pumpFrames(tester);

    expect(find.text('1/2'), findsOneWidget);
    expect(find.text('第一个问题：要写迁移脚本吗？'), findsOneWidget);

    // Switch to second question, then decline it via 跳过.
    await tester.tap(find.byKey(const ValueKey('question-next-button')));
    await _pumpFrames(tester, frames: 4);
    expect(find.text('2/2'), findsOneWidget);
    expect(find.text('第二个问题：继续发布？'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('question-decline-button')));
    await _pumpFrames(tester);
    expect(runtime.questionAnswers, hasLength(1));
    expect(runtime.questionAnswers.single.$3, isTrue);

    // Remaining first question stays docked; clicking 是 answers immediately.
    expect(find.text('第一个问题：要写迁移脚本吗？'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('question-option-migrate-true')));
    await _pumpFrames(tester);

    expect(runtime.questionAnswers, hasLength(2));
    expect(runtime.questionAnswers.last.$2, {'migrate': true});
    expect(runtime.questionAnswers.last.$3, isFalse);
    expect(find.byKey(const ValueKey('desktop-question-panel')), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('DesktopQuestion.validate 默认严格校验选项，启用自定义回答时允许自定义文本并保留约束', () {
    final question = _makeQuestion(
      message: '配置参数',
      properties: {
        'plan': {
          'type': 'string',
          'minLength': 2,
          'oneOf': [
            {'const': 'lite', 'title': '轻量'},
            {'const': 'full', 'title': '完整'},
          ],
        },
        'dirs': {
          'type': 'array',
          'minItems': 1,
          'items': {
            'type': 'string',
            'enum': ['ui', 'app'],
          },
        },
        'count': {
          'type': 'integer',
          'minimum': 1,
          'maximum': 4,
        },
      },
      requiredFields: ['plan', 'dirs', 'count'],
    );

    expect(
      () => question.validate({
        'plan': 'custom-plan',
        'dirs': ['ui', 'baselib'],
        'count': 2,
      }),
      throwsFormatException,
    );

    expect(
      question.validate({
        'plan': 'custom-plan',
        'dirs': ['ui', 'baselib'],
        'count': 2,
      }, allowCustomChoices: true),
      {
        'plan': 'custom-plan',
        'dirs': ['ui', 'baselib'],
        'count': 2,
      },
    );

    expect(
      () => question.validate({
        'plan': 'a',
        'dirs': ['ui'],
        'count': 2,
      }, allowCustomChoices: true),
      throwsFormatException,
    );
    expect(
      () => question.validate({
        'plan': 'custom-plan',
        'dirs': <String>[],
        'count': 2,
      }, allowCustomChoices: true),
      throwsFormatException,
    );
    expect(
      () => question.validate({
        'plan': 'custom-plan',
        'dirs': ['ui'],
        'count': 9,
      }, allowCustomChoices: true),
      throwsFormatException,
    );
  });
}
