import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ui/desktop/desktop_models.dart';
import 'package:ui/desktop/dispatch/dispatch_dialog.dart';
import 'package:ui/services/model_brand.dart';
import 'package:ui/widgets/model_brand_icon.dart';
import 'package:ui/widgets/omni_glass.dart';
import 'package:ui/widgets/omni_segmented_slider.dart';
import 'package:ui/widgets/settings_detail_sheet.dart';

class _FakeWorktreeService extends DispatchWorktreeService {
  _FakeWorktreeService({required this.inspectResult, this.onCreate});

  final GitWorktreeRepoInfo inspectResult;
  final Future<DispatchWorktreeBatchResult> Function(
    List<DispatchWorktreePlan>,
  )?
  onCreate;

  int inspectCalls = 0;
  int createCalls = 0;
  final List<List<DispatchWorktreePlan>> batches = [];

  @override
  Future<GitWorktreeRepoInfo> inspect(String cwd) async {
    inspectCalls++;
    return inspectResult;
  }

  @override
  Future<DispatchWorktreeBatchResult> createWorktrees(
    List<DispatchWorktreePlan> plans,
  ) {
    createCalls++;
    batches.add(List<DispatchWorktreePlan>.from(plans));
    final handler = onCreate;
    if (handler != null) return handler(plans);
    return Future.value(
      DispatchWorktreeBatchResult(created: plans, failures: const []),
    );
  }
}

class _DialogHost extends StatelessWidget {
  const _DialogHost({
    required this.cwd,
    required this.agents,
    required this.initialPrompt,
    required this.brightness,
    required this.onResult,
    this.service,
  });

  final String cwd;
  final List<String> agents;
  final String initialPrompt;
  final Brightness brightness;
  final DispatchWorktreeService? service;
  final ValueChanged<List<DispatchTarget>?> onResult;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      theme: ThemeData(brightness: brightness, useMaterial3: true),
      home: Scaffold(
        body: Center(
          child: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () async {
                final result = await showDispatchDialog(
                  context,
                  cwd: cwd,
                  agents: [
                    for (final name in agents)
                      AgentCliPreset(
                        id: name.toLowerCase(),
                        name: name,
                        executable: name,
                      ),
                  ],
                  initialPrompt: initialPrompt,
                  worktreeService: service,
                );
                onResult(result);
              },
              child: const Text('打开派发'),
            ),
          ),
        ),
      ),
    );
  }
}

void main() {
  final dialogFinder = find.byKey(ValueKey('dispatch-dialog'));
  final confirmFinder = find.byKey(ValueKey('dispatch-confirm-button'));
  final cancelFinder = find.byKey(ValueKey('dispatch-cancel-button'));
  final errorBannerFinder = find.byKey(ValueKey('dispatch-error-banner'));

  Future<void> openDialog(
    WidgetTester tester, {
    required String cwd,
    required List<String> agents,
    required String initialPrompt,
    required ValueChanged<List<DispatchTarget>?> onResult,
    DispatchWorktreeService? service,
    Brightness brightness = Brightness.light,
  }) async {
    await tester.pumpWidget(
      _DialogHost(
        cwd: cwd,
        agents: agents,
        initialPrompt: initialPrompt,
        service: service,
        brightness: brightness,
        onResult: onResult,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('打开派发'));
    await tester.pumpAndSettle();
  }

  GitWorktreeRepoInfo gitInfo(String cwd, {bool uncommitted = false}) {
    return GitWorktreeRepoInfo(
      isGit: true,
      directoryExists: true,
      repoRoot: cwd,
      headCommit: '0123456789abcdef0123456789abcdef01234567',
      currentBranch: 'main',
      hasUncommittedChanges: uncommitted,
    );
  }

  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
  });

  testWidgets('取消返回 null，非 Git 目录默认共享且支持单独编辑与多选 agentIndex', (tester) async {
    final view = tester.view;
    view.physicalSize = const Size(1200, 1800);
    view.devicePixelRatio = 1.0;
    addTearDown(view.reset);

    List<DispatchTarget>? result = const [
      DispatchTarget(agentIndex: -1, cwd: 'sentinel', prompt: 'sentinel'),
    ];
    final fake = _FakeWorktreeService(
      inspectResult: const GitWorktreeRepoInfo(
        isGit: false,
        directoryExists: true,
      ),
    );

    await openDialog(
      tester,
      cwd: '/tmp/non-git',
      agents: const ['Alpha', 'Beta', 'Gamma'],
      initialPrompt: '初始任务',
      service: fake,
      onResult: (value) => result = value,
    );

    expect(dialogFinder, findsOneWidget);
    expect(find.text('独立工作树'), findsNothing);
    expect(find.textContaining('非 Git 目录'), findsWidgets);

    // Cancel returns null.
    await tester.tap(cancelFinder);
    await tester.pumpAndSettle();
    expect(result, isNull);
    expect(dialogFinder, findsNothing);

    // Reopen: deselect middle agent and edit only agent 0 and agent 2 prompts.
    await tester.tap(find.text('打开派发'));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('dispatch-agent-checkbox-1')));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('dispatch-agent-prompt-0')),
      '任务甲',
    );
    await tester.enterText(
      find.byKey(const ValueKey('dispatch-agent-prompt-2')),
      '任务丙',
    );
    await tester.pump();

    await tester.tap(confirmFinder);
    await tester.pumpAndSettle();

    expect(result, hasLength(2));
    final targets = result!;
    expect(targets[0].agentIndex, 0);
    expect(targets[0].prompt, '任务甲');
    expect(targets[0].cwd, '/tmp/non-git');
    expect(targets[0].branch, isNull);
    expect(targets[1].agentIndex, 2);
    expect(targets[1].prompt, '任务丙');
    expect(targets[1].branch, isNull);
    expect(fake.createCalls, 0);
  });

  testWidgets('Git 仓库默认独立工作树：列出位置与分支，确认后返回工作树 cwd 与 branch', (tester) async {
    final view = tester.view;
    view.physicalSize = const Size(1200, 1800);
    view.devicePixelRatio = 1.0;
    addTearDown(view.reset);

    const repo = '/tmp/fake-git-repo';
    List<DispatchTarget>? result;
    final fake = _FakeWorktreeService(
      inspectResult: gitInfo(repo, uncommitted: true),
      onCreate: (plans) => Future.value(
        DispatchWorktreeBatchResult(created: plans, failures: const []),
      ),
    );

    await openDialog(
      tester,
      cwd: repo,
      agents: const ['Claude', 'Codex'],
      initialPrompt: '修复缺陷',
      service: fake,
      onResult: (value) => result = value,
    );

    expect(find.text('独立工作树'), findsOneWidget);
    expect(find.text('共享当前目录'), findsOneWidget);
    expect(find.textContaining('不会带入新工作树'), findsOneWidget);

    expect(
      tester
          .widgetList<ModelBrandIcon>(find.byType(ModelBrandIcon))
          .map((w) => w.brand),
      [ModelBrand.claudecode, ModelBrand.codex],
    );
    // Planned locations and branches are shown before confirming.
    expect(find.textContaining('位置：'), findsNWidgets(2));
    expect(find.textContaining('分支：omni-dispatch/'), findsNWidgets(2));

    // Customize second target via common prompt edit only updates non-edited ones.
    await tester.enterText(
      find.byKey(const ValueKey('dispatch-agent-prompt-1')),
      '专属任务',
    );
    await tester.enterText(
      find.byKey(const ValueKey('dispatch-common-prompt-field')),
      '新公共任务',
    );
    await tester.pump();

    await tester.tap(confirmFinder);
    await tester.pumpAndSettle();

    expect(dialogFinder, findsNothing);
    expect(result, hasLength(2));
    final targets = result!;
    expect(targets[0].agentIndex, 0);
    expect(targets[0].prompt, '新公共任务');
    expect(targets[1].agentIndex, 1);
    expect(targets[1].prompt, '专属任务');
    expect(targets[0].cwd, isNot(repo));
    expect(targets[1].cwd, isNot(targets[0].cwd));
    expect(targets[0].branch, isNotNull);
    expect(targets[1].branch, isNotNull);
    expect(targets[0].branch, isNot(targets[1].branch));
    expect(fake.createCalls, 1);
  });

  testWidgets('显式切换共享当前目录时 Git 仓库不创建工作树且 branch 为 null', (tester) async {
    final view = tester.view;
    view.physicalSize = const Size(1200, 1800);
    view.devicePixelRatio = 1.0;
    addTearDown(view.reset);

    const repo = '/tmp/fake-git-repo';
    List<DispatchTarget>? result;
    final fake = _FakeWorktreeService(inspectResult: gitInfo(repo));

    await openDialog(
      tester,
      cwd: repo,
      agents: const ['A', 'B'],
      initialPrompt: '一起处理',
      service: fake,
      onResult: (value) => result = value,
    );

    await tester.tap(find.text('共享当前目录'));
    await tester.pumpAndSettle();
    expect(find.textContaining('不会创建工作树或新分支'), findsOneWidget);

    await tester.tap(confirmFinder);
    await tester.pumpAndSettle();

    expect(result, hasLength(2));
    expect(result!.every((t) => t.cwd == repo && t.branch == null), isTrue);
    expect(fake.createCalls, 0);
  });

  testWidgets('HEAD 不存在的 Git 仓库自动回退共享并提示原因', (tester) async {
    final view = tester.view;
    view.physicalSize = const Size(1200, 1800);
    view.devicePixelRatio = 1.0;
    addTearDown(view.reset);

    final fake = _FakeWorktreeService(
      inspectResult: const GitWorktreeRepoInfo(
        isGit: true,
        directoryExists: true,
        repoRoot: '/tmp/unborn',
        message: '当前 Git 仓库还没有提交（HEAD 尚不存在），无法从 HEAD 创建工作树。',
      ),
    );
    List<DispatchTarget>? result;

    await openDialog(
      tester,
      cwd: '/tmp/unborn',
      agents: const ['A'],
      initialPrompt: '任务',
      service: fake,
      onResult: (value) => result = value,
    );

    expect(find.text('独立工作树'), findsNothing);
    expect(find.textContaining('HEAD 尚不存在'), findsWidgets);

    await tester.tap(confirmFinder);
    await tester.pumpAndSettle();
    expect(result!.single.branch, isNull);
    expect(result!.single.cwd, '/tmp/unborn');
  });

  testWidgets('防止重复点击、异步期间禁止返回与取消关闭', (tester) async {
    final view = tester.view;
    view.physicalSize = const Size(1200, 1800);
    view.devicePixelRatio = 1.0;
    addTearDown(view.reset);

    final completer = Completer<DispatchWorktreeBatchResult>();
    final fake = _FakeWorktreeService(
      inspectResult: gitInfo('/tmp/fake-git'),
      onCreate: (_) => completer.future,
    );
    List<DispatchTarget>? result;
    var callbackCalled = false;

    await openDialog(
      tester,
      cwd: '/tmp/fake-git',
      agents: const ['A', 'B'],
      initialPrompt: '并发任务',
      service: fake,
      onResult: (value) {
        callbackCalled = true;
        result = value;
      },
    );

    await tester.tap(confirmFinder);
    await tester.pump();
    // Second tap while busy must be a no-op.
    await tester.tap(confirmFinder, warnIfMissed: false);
    await tester.pump();

    expect(fake.createCalls, 1);
    expect(find.text('正在准备…'), findsOneWidget);
    expect(dialogFinder, findsOneWidget);

    // Back / maybePop is vetoed while submitting (maybePop returns true when
    // the route consumes/vetoes the pop request; dialog must stay open).
    final nav = tester.state<NavigatorState>(find.byType(Navigator).first);
    await nav.maybePop();
    await tester.pump();
    expect(dialogFinder, findsOneWidget);

    // Cancel button and barrier dismissal are both blocked while submitting.
    await tester.tap(cancelFinder, warnIfMissed: false);
    await tester.tapAt(const Offset(20, 20));
    await tester.pump();
    expect(dialogFinder, findsOneWidget);
    expect(callbackCalled, isFalse);
    expect(result, isNull);

    completer.complete(
      const DispatchWorktreeBatchResult(
        created: [],
        failures: [
          DispatchWorktreeFailure(
            plan: DispatchWorktreePlan(
              agentIndex: 1,
              repoRoot: '/tmp/fake-git',
              worktreePath: '/tmp/wt-b',
              branch: 'b',
              baseCommit: 'abc',
            ),
            message: '模拟磁盘错误',
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();

    // Still open on partial failure (0 succeeded here, both uncreated); retry possible.
    expect(dialogFinder, findsOneWidget);
    expect(errorBannerFinder, findsOneWidget);
  });

  testWidgets('静默部分失败被拦截：展示失败原因与已保留位置，重试仅创建未完成目标', (tester) async {
    final view = tester.view;
    view.physicalSize = const Size(1200, 1800);
    view.devicePixelRatio = 1.0;
    addTearDown(view.reset);

    final fake = _FakeWorktreeService(
      inspectResult: gitInfo('/tmp/fake-git'),
      onCreate: (plans) async {
        if (plans.length == 2) {
          return DispatchWorktreeBatchResult(
            created: [plans[0]],
            failures: [
              DispatchWorktreeFailure(plan: plans[1], message: '分支被占用测试错误'),
            ],
          );
        }
        return DispatchWorktreeBatchResult(created: plans, failures: const []);
      },
    );
    List<DispatchTarget>? result;
    var callbackCalled = false;

    await openDialog(
      tester,
      cwd: '/tmp/fake-git',
      agents: const ['A', 'B'],
      initialPrompt: '初始',
      service: fake,
      onResult: (value) {
        callbackCalled = true;
        result = value;
      },
    );

    await tester.tap(confirmFinder);
    await tester.pumpAndSettle();

    expect(dialogFinder, findsOneWidget);
    expect(callbackCalled, isFalse);
    expect(errorBannerFinder, findsOneWidget);
    expect(find.textContaining('部分工作树创建失败'), findsOneWidget);
    expect(find.textContaining('分支被占用测试错误'), findsOneWidget);
    expect(find.textContaining('以下已创建工作树保留在磁盘上'), findsOneWidget);
    expect(find.textContaining('不会自动删除'), findsWidgets);

    // Retry only creates the missing index 1 target, reusing created index 0.
    await tester.tap(confirmFinder);
    await tester.pumpAndSettle();

    expect(callbackCalled, isTrue);
    expect(dialogFinder, findsNothing);
    expect(fake.batches.length, 2);
    expect(fake.batches[0].map((p) => p.agentIndex).toList(), [0, 1]);
    expect(fake.batches[1].map((p) => p.agentIndex).toList(), [1]);
    expect(result, hasLength(2));
    expect(result!.map((t) => t.agentIndex).toList(), [0, 1]);
    final targets = result!;
    expect(targets[0].branch, isNotNull);
    expect(targets[1].branch, isNotNull);
  });

  testWidgets('空白任务描述阻止提交并给出提示', (tester) async {
    final view = tester.view;
    view.physicalSize = const Size(1200, 1800);
    view.devicePixelRatio = 1.0;
    addTearDown(view.reset);

    final fake = _FakeWorktreeService(inspectResult: gitInfo('/tmp/fake-git'));
    var resultCalled = false;

    await openDialog(
      tester,
      cwd: '/tmp/fake-git',
      agents: const ['A'],
      initialPrompt: '初始任务',
      service: fake,
      onResult: (_) => resultCalled = true,
    );

    await tester.enterText(
      find.byKey(const ValueKey('dispatch-agent-prompt-0')),
      '   ',
    );
    await tester.tap(confirmFinder);
    await tester.pumpAndSettle();

    expect(find.textContaining('任务描述不能为空'), findsOneWidget);
    expect(resultCalled, isFalse);
    expect(fake.createCalls, 0);
  });

  testWidgets(
    '复用共享 SettingsDetailSheet / OmniGlassSheet / OmniSegmentedSlider 弹层与动效',
    (tester) async {
      final view = tester.view;
      view.physicalSize = const Size(1200, 1000);
      view.devicePixelRatio = 1.0;
      addTearDown(view.reset);

      final fake = _FakeWorktreeService(
        inspectResult: gitInfo('/tmp/fake-git'),
      );
      List<DispatchTarget>? result;
      var returned = false;
      await openDialog(
        tester,
        cwd: '/tmp/fake-git',
        agents: const ['A', 'B'],
        initialPrompt: '任务',
        service: fake,
        onResult: (value) {
          returned = true;
          result = value;
        },
      );

      expect(find.byType(SettingsDetailSheet), findsOneWidget);
      expect(find.byType(OmniGlassSheet), findsOneWidget);
      expect(
        find.byType(OmniSegmentedSlider<DispatchWorkspaceMode>),
        findsOneWidget,
      );
      expect(find.byType(Dialog), findsNothing);
      expect(find.byType(SegmentedButton<DispatchWorkspaceMode>), findsNothing);

      final sheetContext = tester.element(dialogFinder);
      final route = ModalRoute.of(sheetContext);
      expect(route, isA<ModalBottomSheetRoute<dynamic>>());

      final surfaceRect = tester.getRect(find.byType(OmniGlassSheet));
      expect(surfaceRect.width, lessThanOrEqualTo(640.1));
      expect(surfaceRect.center.dx, closeTo(600, 1));

      // Idle barrier tap dismisses via the shared route and returns null.
      await tester.tapAt(const Offset(30, 30));
      await tester.pumpAndSettle();
      expect(returned, isTrue);
      expect(result, isNull);
      expect(dialogFinder, findsNothing);
    },
  );

  testWidgets('窄屏手机与平板尺寸下共享弹层无溢出且底部确认按钮可达', (tester) async {
    for (final size in const [Size(390, 844), Size(768, 1024)]) {
      final view = tester.view;
      view.physicalSize = size;
      view.devicePixelRatio = 1.0;
      addTearDown(view.reset);

      List<DispatchTarget>? result;
      final fake = _FakeWorktreeService(
        inspectResult: gitInfo('/tmp/fake-git'),
      );
      await openDialog(
        tester,
        cwd: '/tmp/fake-git',
        agents: const ['Alpha', 'Beta', 'Gamma'],
        initialPrompt: '移动端复用任务',
        service: fake,
        onResult: (value) => result = value,
      );

      expect(tester.takeException(), isNull);
      expect(confirmFinder.hitTestable(), findsOneWidget);
      await tester.tap(confirmFinder);
      await tester.pumpAndSettle();
      expect(result, hasLength(3));
      expect(result!.every((t) => t.branch != null), isTrue);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('深浅色主题下共享弹层均正常渲染', (tester) async {
    final view = tester.view;
    view.physicalSize = const Size(1200, 1800);
    view.devicePixelRatio = 1.0;
    addTearDown(view.reset);

    for (final brightness in [Brightness.light, Brightness.dark]) {
      final fake = _FakeWorktreeService(
        inspectResult: gitInfo('/tmp/fake-git'),
      );
      await openDialog(
        tester,
        cwd: '/tmp/fake-git',
        agents: const ['A', 'B'],
        initialPrompt: '任务',
        service: fake,
        brightness: brightness,
        onResult: (_) {},
      );
      expect(dialogFinder, findsOneWidget);
      expect(find.byType(OmniGlassSheet), findsOneWidget);
      final sheet = tester.widget<OmniGlassSheet>(find.byType(OmniGlassSheet));
      expect(sheet.backgroundColor, isNull);
      expect(Theme.of(tester.element(dialogFinder)).brightness, brightness);
      expect(tester.takeException(), isNull);
      await tester.tap(cancelFinder);
      await tester.pumpAndSettle();
    }
  });
}
