import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ui/desktop/desktop_app.dart';
import 'package:ui/desktop/desktop_controller.dart';
import 'package:ui/desktop/desktop_host_channel.dart';
import 'package:ui/desktop/desktop_storage.dart';
import 'package:ui/desktop/desktop_theme.dart';
import 'package:ui/desktop/shell/desktop_settings_page.dart';
import 'package:ui/l10n/generated/app_localizations.dart';
import 'package:ui/l10n/legacy_text_localizer.dart';
import 'package:ui/services/storage_service.dart';

import 'fake_desktop_runtime.dart';
import 'workbench_test_support.dart';

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await StorageService.init();
    LegacyTextLocalizer.setResolvedLocale(const Locale('zh'));
  });

  tearDown(LegacyTextLocalizer.clearResolvedLocale);

  workbenchTest('首次启动默认开启后台运行并同步给原生窗口，手动关闭后重启保持关闭', (
    tester,
  ) async {
    final recorded = <bool>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(desktopHostChannel, (call) async {
      if (call.method == 'backgroundSchedules') {
        recorded.add(call.arguments as bool);
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(desktopHostChannel, null),
    );

    final backend = MemoryDesktopKeyValueBackend();
    final store = DesktopLocalStore(backend);
    final controller = DesktopWorkbenchController(
      store: store,
      runtime: FakeDesktopRuntime(),
      scheduleTimers: false,
    );
    addTearDown(controller.dispose);

    await controller.init(restoreSelectedSession: false);
    await controller.drainBackgroundWrites();

    expect(controller.backgroundSchedules, isTrue);
    expect(recorded, [true]);

    // Explicitly turn off background running and verify persistence across restart.
    await controller.setBackgroundSchedules(false);
    expect(controller.backgroundSchedules, isFalse);
    expect(recorded, [true, false]);

    final restarted = DesktopWorkbenchController(
      store: DesktopLocalStore(backend),
      runtime: FakeDesktopRuntime(),
      scheduleTimers: false,
    );
    addTearDown(restarted.dispose);
    await restarted.init(restoreSelectedSession: false);
    await restarted.drainBackgroundWrites();

    expect(restarted.backgroundSchedules, isFalse);
    expect(recorded, [true, false, false]);
  });

  workbenchTest('窗口隐藏进入后台生命周期时不会中断运行中的智能体', (tester) async {
    final project = Directory.systemTemp.createTempSync('desktop-bg-run-');
    addTearDown(() {
      if (project.existsSync()) project.deleteSync(recursive: true);
    });
    final runtime = FakeDesktopRuntime()..autoRespond = false;
    final store = DesktopLocalStore(MemoryDesktopKeyValueBackend());
    final controller = DesktopWorkbenchController(
      store: store,
      runtime: runtime,
      scheduleTimers: false,
    );
    addTearDown(controller.dispose);
    await controller.init(restoreSelectedSession: false);

    final id = (await controller.createConversation(
      cwd: project.path,
      title: '后台智能体会话',
      startSession: false,
    ))!;
    controller.selectConversation(id, ensureOpen: false);
    await controller.ensureSessionOpen(id);
    unawaited(controller.sendMessage(id, '持续执行的后台任务'));
    await tester.pump();
    addTearDown(() => runtime.finishTurn(id));

    await tester.pumpWidget(
      ProviderScope(
        child: OmniDesktopApp(
          controller: controller,
          probeCliOnLaunch: false,
          restoreSelectedSessionOnLaunch: false,
          homeBuilder: (_) => const SizedBox.shrink(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    expect(runtime.lookup(id)?.busy, isTrue);
    expect(runtime.canceledIds, isEmpty);

    // Simulate macOS hiding the window (e.g. Command+W -> orderOut -> hidden).
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump();
    await controller.drainBackgroundWrites();

    // Running agent stays active and uncancelled while the window is hidden.
    expect(runtime.lookup(id)?.busy, isTrue);
    expect(runtime.canceledIds, isEmpty);
    expect(controller.backgroundSchedules, isTrue);

    // Agent can finish its turn cleanly while hidden in background.
    runtime.finishTurn(id, assistantText: '后台任务已完成');
    await tester.pump();
    expect(runtime.lookup(id)?.busy, isFalse);
    expect(
      controller.messagesFor(id).any(
        (m) => (m.content?['text']?.toString() ?? '').contains('后台任务已完成'),
      ),
      isTrue,
    );

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  workbenchTest('设置页默认开启后台运行开关且快捷键列表包含 ⌘ W 隐藏窗口', (tester) async {
    tester.view.physicalSize = const Size(1280, 820);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final store = DesktopLocalStore(MemoryDesktopKeyValueBackend());
    final controller = DesktopWorkbenchController(
      store: store,
      runtime: FakeDesktopRuntime(),
      scheduleTimers: false,
    );
    addTearDown(controller.dispose);
    await controller.init(restoreSelectedSession: false);

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: desktopThemeData(Brightness.light),
          darkTheme: desktopThemeData(Brightness.dark),
          themeMode: ThemeMode.dark,
          locale: const Locale('zh'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: DesktopSettingsPage(
            controller: controller,
            initial: DesktopSettingsSection.general,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(controller.backgroundSchedules, isTrue);
    await tester.scrollUntilVisible(
      find.text('关闭窗口后继续运行'),
      300,
      scrollable: find.byType(Scrollable).last,
    );
    expect(find.text('关闭窗口后继续运行'), findsOneWidget);

    await tester.tap(find.text('键盘快捷键'));
    await tester.pumpAndSettle();
    expect(find.text('隐藏窗口'), findsOneWidget);
    expect(find.text('⌘ W'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
  });
}
