import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ui/desktop/desktop_app.dart';
import 'package:ui/desktop/desktop_controller.dart';
import 'package:ui/desktop/desktop_host_channel.dart';
import 'package:ui/desktop/desktop_storage.dart';
import 'package:ui/desktop/desktop_theme.dart';
import 'package:ui/desktop/desktop_window_chrome.dart';
import 'package:ui/desktop/shell/desktop_background_settings.dart';
import 'package:ui/desktop/shell/desktop_detail.dart';
import 'package:ui/desktop/shell/desktop_settings_page.dart';
import 'package:ui/desktop/shell/desktop_workbench_page.dart';
import 'package:ui/l10n/generated/app_localizations.dart';
import 'package:ui/l10n/legacy_text_localizer.dart';
import 'package:ui/services/app_background_service.dart';
import 'package:ui/services/storage_service.dart';
import 'package:ui/theme/liquid_glass_controller.dart';
import 'package:ui/theme/omni_theme_palette.dart';
import 'package:ui/widgets/app_background_widgets.dart';
import 'package:ui/widgets/desktop_content_frame.dart';
import 'package:ui/widgets/navigation/page_transition.dart';
import 'package:ui/widgets/omni_slider.dart';

import 'fake_desktop_runtime.dart';

Future<Uint8List> _createSamplePngBytes({
  int width = 320,
  int height = 160,
}) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRect(
    Rect.fromLTWH(0, 0, width / 2, height.toDouble()),
    Paint()..color = const Color(0xFF2B6CB0),
  );
  canvas.drawRect(
    Rect.fromLTWH(width / 2, 0, width / 2, height.toDouble()),
    Paint()..color = const Color(0xFFE53E3E),
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List();
  } finally {
    image.dispose();
    picture.dispose();
  }
}

Future<Size> _decodeImageSize(Uint8List bytes) async {
  final codec = await ui.instantiateImageCodec(bytes);
  try {
    final frame = await codec.getNextFrame();
    try {
      return Size(
        frame.image.width.toDouble(),
        frame.image.height.toDouble(),
      );
    } finally {
      frame.image.dispose();
    }
  } finally {
    codec.dispose();
  }
}

Future<void> _pumpFrames(WidgetTester tester, [int count = 6]) async {
  for (var i = 0; i < count; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() predicate, {
  int maxTries = 40,
}) async {
  for (var i = 0; i < maxTries; i++) {
    if (predicate()) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 15)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<Map<Object?, Object?>> sidebarEffectCalls;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await StorageService.init();
    LegacyTextLocalizer.setResolvedLocale(const Locale('zh'));
    AppBackgroundService.notifier.value = AppBackgroundConfig.defaults;
    AppBackgroundService.visualProfileNotifier.value =
        AppBackgroundVisualProfile.defaultProfile;
    DesktopWindowChrome.instance.resetDebugOverrides();
    desktopBackgroundImagePickerOverride = null;

    sidebarEffectCalls = <Map<Object?, Object?>>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(desktopHostChannel, (call) async {
          if (call.method == 'setSidebarEffect') {
            sidebarEffectCalls.add(
              Map<Object?, Object?>.from(call.arguments as Map),
            );
          } else if (call.method == 'isFullScreen') {
            return false;
          }
          return null;
        });
  });

  tearDown(() async {
    desktopBackgroundImagePickerOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(desktopHostChannel, null);
    DesktopWindowChrome.instance.resetDebugOverrides();
    AppBackgroundService.notifier.value = AppBackgroundConfig.defaults;
    AppBackgroundService.visualProfileNotifier.value =
        AppBackgroundVisualProfile.defaultProfile;
    LegacyTextLocalizer.clearResolvedLocale();
  });

  Future<DesktopWorkbenchController> makeController() async {
    final backend = MemoryDesktopKeyValueBackend();
    final runtime = FakeDesktopRuntime();
    final controller = DesktopWorkbenchController(
      store: DesktopLocalStore(backend),
      runtime: runtime,
      phoneBridge: null,
      resolveExecutable: (exe) => '/usr/local/bin/$exe',
      isExecutableFile: (_) => true,
    );
    addTearDown(() {
      controller.dispose();
      runtime.dispose();
    });
    await controller.init(restoreSelectedSession: false);
    await controller.drainBackgroundWrites();
    return controller;
  }

  Widget buildApp(
    DesktopWorkbenchController controller, {
    ThemeMode? overrideThemeMode,
  }) {
    return ListenableBuilder(
      listenable: Listenable.merge([controller, AppBackgroundService.notifier]),
      builder: (context, _) {
        final bgConfig = AppBackgroundService.current;
        final transparent =
            bgConfig.isActive || controller.sidebarTranslucent;
        return MaterialApp(
          theme: desktopThemeData(
            Brightness.light,
            transparentScaffold: transparent,
          ),
          darkTheme: desktopThemeData(
            Brightness.dark,
            transparentScaffold: transparent,
          ),
          themeMode: overrideThemeMode ?? controller.themeMode,
          locale: const Locale('zh'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          builder: (context, child) => buildDesktopAppBuilderContent(
            context: context,
            backgroundConfig: bgConfig,
            glassSettings: const LiquidGlassSettings(enabled: false),
            glassEffectsEnabled: false,
            child: child,
          ),
          home: DesktopWorkbenchPage(controller: controller),
        );
      },
    );
  }

  test(
    'renderCroppedBackgroundImage respects aspect ratio and max dimension',
    () async {
      final png = await _createSamplePngBytes(width: 400, height: 200);
      final codec = await ui.instantiateImageCodec(png);
      final frame = await codec.getNextFrame();
      try {
        final squareBytes = await renderCroppedBackgroundImage(
          image: frame.image,
          cropFrameSize: const Size(240, 240),
          scale: 1.5,
          offset: const Offset(20, 0),
          maxOutputDimension: 120,
        );
        final squareSize = await _decodeImageSize(squareBytes);
        expect(squareSize.width, 120);
        expect(squareSize.height, 120);

        final wideBytes = await renderCroppedBackgroundImage(
          image: frame.image,
          cropFrameSize: const Size(320, 200),
          scale: 1.0,
          offset: Offset.zero,
        );
        final wideSize = await _decodeImageSize(wideBytes);
        expect(wideSize.width / wideSize.height, closeTo(16 / 10, 0.02));
      } finally {
        frame.image.dispose();
        codec.dispose();
      }
    },
  );

  testWidgets(
    '外观设置开启 macOS 左侧栏透明效果并同步原生侧栏宽度与收起状态',
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    (tester) async {
      tester.view.physicalSize = const Size(1280, 820);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final controller = await makeController();
      await tester.pumpWidget(buildApp(controller));
      await _pumpFrames(tester);

      expect(controller.sidebarTranslucent, isFalse);
      expect(DesktopWindowChrome.instance.activeSidebarWidth, 0.0);

      // Open Settings -> Appearance.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.comma);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await _pumpFrames(tester);

      await tester.tap(find.byKey(const ValueKey('settings-appearance')));
      await _pumpFrames(tester);

      final switchFinder = find.byKey(
        const ValueKey('appearance-sidebar-translucent-switch'),
      );
      expect(switchFinder, findsOneWidget);

      sidebarEffectCalls.clear();
      await tester.tap(switchFinder);
      await _pumpFrames(tester);
      await controller.drainBackgroundWrites();

      expect(controller.sidebarTranslucent, isTrue);
      expect(controller.store.loadPreferences().sidebarTranslucent, isTrue);
      expect(sidebarEffectCalls, isNotEmpty);
      expect(sidebarEffectCalls.last['enabled'], isTrue);
      expect(
        (sidebarEffectCalls.last['width'] as num).toDouble(),
        greaterThan(180),
      );
      expect(DesktopWindowChrome.instance.activeSidebarWidth, greaterThan(180));

      // Return to workbench: sidebar stays transparent and syncs workbench width.
      await tester.tap(find.byKey(const ValueKey('settings-close-button')));
      await _pumpFrames(tester);

      final sidebarMaterial = tester.widget<Material>(
        find
            .descendant(
              of: find.byKey(const ValueKey('desktop-sidebar')),
              matching: find.byType(Material),
            )
            .first,
      );
      expect(sidebarMaterial.type, MaterialType.transparency);
      expect(sidebarMaterial.color, Colors.transparent);
      expect(DesktopWindowChrome.instance.activeSidebarWidth, greaterThan(180));

      // Collapse sidebar via Cmd+B -> native vibrancy strip collapses to 0.
      sidebarEffectCalls.clear();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await _pumpFrames(tester, 10);

      expect(controller.sidebarCollapsed, isTrue);
      expect(DesktopWindowChrome.instance.activeSidebarWidth, 0.0);
      expect(sidebarEffectCalls, isNotEmpty);
      expect(sidebarEffectCalls.last['enabled'], isTrue);
      expect((sidebarEffectCalls.last['width'] as num).toDouble(), 0.0);
    },
  );

  testWidgets(
    '同时恢复透明侧栏和本地背景后，鼠标可以滚动设置、切换侧栏并返回工作台',
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    (tester) async {
      tester.view.physicalSize = const Size(2498, 1846);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      final dir = Directory.systemTemp.createTempSync('desktop_bg_restart_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = File('${dir.path}/background.png');
      await tester.runAsync(() async {
        await file.writeAsBytes(await _createSamplePngBytes());
      });
      await StorageService.setJson('app_background_config_v1', {
        'enabled': true,
        'sourceType': 'local',
        'localImagePath': file.path,
      });
      final store = DesktopLocalStore(MemoryDesktopKeyValueBackend());
      await store.savePreferences(
        const DesktopPreferences(sidebarTranslucent: true),
      );
      await tester.pumpWidget(
        OmniDesktopApp(
          store: store,
          runtime: FakeDesktopRuntime(),
          restoreSelectedSessionOnLaunch: false,
          probeCliOnLaunch: false,
        ),
      );
      await _pumpFrames(tester);
      expect(AppBackgroundService.current.isActive, isTrue);
      expect(DesktopWindowChrome.instance.activeSidebarWidth, greaterThan(0));

      Future<void> click(String key) async {
        await tester.tap(
          find.byKey(ValueKey(key)),
          kind: PointerDeviceKind.mouse,
        );
        await _pumpFrames(tester);
      }

      await click('sidebar-settings-button');
      await click('settings-appearance');
      const sidebar = 'appearance-sidebar-translucent-switch';
      final toggle = find.byKey(const ValueKey(sidebar));
      final before = tester.getCenter(toggle);
      tester.binding.handlePointerEvent(
        PointerScrollEvent(position: before, scrollDelta: const Offset(0, 180)),
      );
      await _pumpFrames(tester);
      expect(tester.getCenter(toggle).dy, lessThan(before.dy));
      await click(sidebar);
      expect(sidebarEffectCalls.last['enabled'], isFalse);
      await click(sidebar);
      expect(sidebarEffectCalls.last['enabled'], isTrue);
      await click('settings-close-button');
      expect(
        find.byKey(const ValueKey('sidebar-settings-button')),
        findsOneWidget,
      );
      expect(AppBackgroundService.current.localImagePath, file.path);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    '外观设置支持选择背景、交互裁剪、调节透明度与磨砂效果、重新裁剪及清除',
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final tempDir = Directory.systemTemp.createTempSync(
        'omni_appearance_test_',
      );
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });

      final sourceFile = File('${tempDir.path}/sample_wallpaper.png');
      await tester.runAsync(() async {
        final png = await _createSamplePngBytes(width: 320, height: 160);
        await sourceFile.writeAsBytes(png, flush: true);
      });
      desktopBackgroundImagePickerOverride = () async => sourceFile.path;

      final controller = await makeController();
      await tester.pumpWidget(buildApp(controller));
      await _pumpFrames(tester);

      // Open Settings -> Appearance.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.comma);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await _pumpFrames(tester);
      await tester.tap(find.byKey(const ValueKey('settings-appearance')));
      await _pumpFrames(tester);

      expect(
        find.byKey(const ValueKey('appearance-bg-opacity-slider')),
        findsNothing,
      );

      // Pick image -> crop dialog opens.
      final pickButton = find.byKey(
        const ValueKey('appearance-background-pick-button'),
      );
      await tester.ensureVisible(pickButton);
      await _pumpFrames(tester);
      await tester.tap(pickButton);
      await _pumpUntil(
        tester,
        () => find.byKey(const ValueKey('bg-crop-stage')).evaluate().isNotEmpty,
      );

      expect(
        find.byKey(const ValueKey('desktop-background-crop-dialog')),
        findsOneWidget,
      );

      // Switch to 1:1 crop aspect, zoom in, drag crop stage, and confirm crop.
      await tester.tap(find.byKey(const ValueKey('bg-crop-aspect-square1x1')));
      await _pumpFrames(tester);
      final zoomSlider = find.byKey(const ValueKey('bg-crop-zoom-slider'));
      tester.widget<OmniSlider>(zoomSlider).onChanged!(1.6);
      await _pumpFrames(tester);
      await tester.drag(
        find.byKey(const ValueKey('bg-crop-stage')),
        const Offset(24, -12),
      );
      await _pumpFrames(tester);

      await tester.tap(find.byKey(const ValueKey('bg-crop-confirm-button')));
      await _pumpUntil(
        tester,
        () =>
            find
                .byKey(const ValueKey('desktop-background-crop-dialog'))
                .evaluate()
                .isEmpty &&
            AppBackgroundService.current.isActive,
      );
      await _pumpFrames(tester);

      expect(
        find.byKey(const ValueKey('desktop-background-crop-dialog')),
        findsNothing,
      );
      expect(AppBackgroundService.current.isActive, isTrue);
      expect(
        AppBackgroundService.current.sourceType,
        AppBackgroundSourceType.local,
      );
      expect(AppBackgroundService.current.sourceLocalImagePath, isNotEmpty);

      final croppedPath = AppBackgroundService.current.localImagePath;
      final croppedSize = await tester.runAsync(() async {
        final bytes = await File(croppedPath).readAsBytes();
        return _decodeImageSize(bytes);
      });
      expect(croppedSize, isNotNull);
      expect(croppedSize!.width, closeTo(croppedSize.height, 1.0));

      // Adjust opacity, blur, and frost sliders.
      final opacitySlider = find.byKey(
        const ValueKey('appearance-bg-opacity-slider'),
      );
      final blurSlider = find.byKey(const ValueKey('appearance-bg-blur-slider'));
      final frostSlider = find.byKey(
        const ValueKey('appearance-bg-frost-slider'),
      );
      expect(opacitySlider, findsOneWidget);
      expect(blurSlider, findsOneWidget);
      expect(frostSlider, findsOneWidget);

      tester.widget<OmniSlider>(opacitySlider).onChangeEnd!(0.45);
      tester.widget<OmniSlider>(blurSlider).onChangeEnd!(16.0);
      tester.widget<OmniSlider>(frostSlider).onChangeEnd!(0.40);
      await _pumpFrames(tester);

      expect(AppBackgroundService.current.imageOpacity, closeTo(0.45, 0.001));
      expect(AppBackgroundService.current.blurSigma, closeTo(16.0, 0.001));
      expect(AppBackgroundService.current.frostOpacity, closeTo(0.40, 0.001));

      // Live preview layer reflects updated imageOpacity.
      final previewOpacity = tester.widget<Opacity>(
        find
            .descendant(
              of: find.byKey(
                const ValueKey('desktop-appearance-bg-preview-layer'),
              ),
              matching: find.byKey(
                const ValueKey('app-background-image-opacity'),
              ),
            )
            .first,
      );
      expect(previewOpacity.opacity, closeTo(0.45, 0.001));

      // Reload from storage to confirm persistence.
      AppBackgroundService.notifier.value = AppBackgroundConfig.defaults;
      await AppBackgroundService.load();
      expect(AppBackgroundService.current.isActive, isTrue);
      expect(AppBackgroundService.current.imageOpacity, closeTo(0.45, 0.001));
      expect(AppBackgroundService.current.blurSigma, closeTo(16.0, 0.001));
      expect(AppBackgroundService.current.frostOpacity, closeTo(0.40, 0.001));

      // Re-crop into 16:9 widescreen from original source image.
      final cropButton = find.byKey(
        const ValueKey('appearance-background-crop-button'),
      );
      await tester.ensureVisible(cropButton);
      await _pumpFrames(tester);
      await tester.tap(cropButton);
      await _pumpUntil(
        tester,
        () => find.byKey(const ValueKey('bg-crop-stage')).evaluate().isNotEmpty,
      );
      await tester.tap(find.byKey(const ValueKey('bg-crop-aspect-wide16x9')));
      await _pumpFrames(tester);
      final previousCroppedPath = AppBackgroundService.current.localImagePath;
      await tester.tap(find.byKey(const ValueKey('bg-crop-confirm-button')));
      await _pumpUntil(
        tester,
        () =>
            find
                .byKey(const ValueKey('desktop-background-crop-dialog'))
                .evaluate()
                .isEmpty &&
            AppBackgroundService.current.localImagePath != previousCroppedPath,
      );
      await _pumpFrames(tester);

      final recroppedPath = AppBackgroundService.current.localImagePath;
      final recroppedSize = await tester.runAsync(() async {
        final bytes = await File(recroppedPath).readAsBytes();
        return _decodeImageSize(bytes);
      });
      expect(recroppedSize, isNotNull);
      expect(
        recroppedSize!.width / recroppedSize.height,
        closeTo(16 / 9, 0.05),
      );

      // Clear background resets active state and removes sliders.
      final clearButton = find.byKey(
        const ValueKey('appearance-background-clear-button'),
      );
      await tester.ensureVisible(clearButton);
      await _pumpFrames(tester);
      await tester.tap(clearButton);
      await _pumpFrames(tester);

      expect(AppBackgroundService.current.isActive, isFalse);
      expect(AppBackgroundService.current.localImagePath, isEmpty);
      expect(
        find.byKey(const ValueKey('appearance-bg-opacity-slider')),
        findsNothing,
      );
    },
  );

  testWidgets('深色模式下 AppBackgroundLayer 使用深色磨砂遮罩而非白色遮罩', (
    tester,
  ) async {
    const config = AppBackgroundConfig(
      enabled: true,
      sourceType: AppBackgroundSourceType.local,
      localImagePath: '/tmp/nonexistent-test-bg.png',
      remoteImageUrl: '',
      imageOpacity: 0.6,
      blurSigma: 10,
      frostOpacity: 0.35,
      brightness: 1,
      focalX: 0,
      focalY: 0,
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: desktopLightTheme,
        darkTheme: desktopDarkTheme,
        themeMode: ThemeMode.dark,
        home: Scaffold(
          body: AppBackgroundLayer(
            config: config,
            fallbackColor: OmniThemePalette.dark.pageBackground,
            layerKey: const ValueKey('dark-bg-layer'),
          ),
        ),
      ),
    );

    final backdropFilter = tester.widget<BackdropFilter>(
      find.descendant(
        of: find.byKey(const ValueKey('dark-bg-layer')),
        matching: find.byType(BackdropFilter),
      ),
    );
    final maskBox = backdropFilter.child! as DecoratedBox;
    final gradient =
        (maskBox.decoration as BoxDecoration).gradient! as LinearGradient;
    // Every stop in dark frost veil should be dark (low luminance), never white.
    for (final color in gradient.colors) {
      expect(color.computeLuminance(), lessThan(0.15));
    }
  });

  testWidgets(
    '打开设置无右滑动画、保持左侧栏透明效果，且各设置主页面滚动条贴齐窗口右沿',
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    (tester) async {
      tester.view.physicalSize = const Size(1680, 840);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final store = DesktopLocalStore(MemoryDesktopKeyValueBackend());
      await store.savePreferences(
        const DesktopPreferences(sidebarTranslucent: true),
      );
      final controller = DesktopWorkbenchController(
        store: store,
        runtime: FakeDesktopRuntime(),
      );
      addTearDown(controller.dispose);
      await controller.init(restoreSelectedSession: false);

      await tester.pumpWidget(buildApp(controller));
      await _pumpFrames(tester);

      // Click Settings and assert immediate cut with zero slide animation.
      await tester.tap(find.byKey(const ValueKey('sidebar-settings-button')));
      await tester.pump();
      await tester.pump();

      expect(find.byKey(const ValueKey('desktop-settings-page')), findsOneWidget);
      expect(find.byType(SharedXPageTransition), findsNothing);
      final settingsRoute = ModalRoute.of(
        tester.element(find.byKey(const ValueKey('desktop-settings-page'))),
      )! as PageRoute<dynamic>;
      expect(settingsRoute.transitionDuration, Duration.zero);
      expect(settingsRoute.reverseTransitionDuration, Duration.zero);
      expect(
        tester.getTopLeft(find.byKey(const ValueKey('desktop-settings-page'))),
        Offset.zero,
      );

      // Translucent sidebar stays genuinely transparent (no opaque route backdrop).
      final settingsScaffold = tester.widget<Scaffold>(
        find.byKey(const ValueKey('desktop-settings-page')),
      );
      expect(settingsScaffold.backgroundColor, Colors.transparent);
      final sidebarBox = tester.widget<ColoredBox>(
        find
            .descendant(
              of: find.byKey(const ValueKey('desktop-settings-page')),
              matching: find.byType(ColoredBox),
            )
            .first,
      );
      expect(sidebarBox.color, Colors.transparent);
      final searchContainer = tester.widget<Container>(
        find
            .descendant(
              of: find.byKey(const ValueKey('settings-search')),
              matching: find.byType(Container),
            )
            .first,
      );
      final searchDecoration = searchContainer.decoration! as BoxDecoration;
      expect(searchDecoration.color!.a, lessThan(0.2));
      expect(DesktopWindowChrome.instance.activeSidebarWidth, greaterThan(180));

      // Verify every Settings main section places its main scrollbar flush to the window right edge.
      for (final section in DesktopSettingsSection.values) {
        await tester.tap(find.byKey(ValueKey('settings-${section.name}')));
        await _pumpFrames(tester, 4);
        final detail = find.byType(DesktopDetailPane);
        expect(detail, findsOneWidget, reason: section.name);
        final scrollbars = find.descendant(
          of: detail,
          matching: find.byType(Scrollbar),
        );
        expect(scrollbars, findsWidgets, reason: section.name);
        final rightmostScrollbar = tester
            .widgetList<Scrollbar>(scrollbars)
            .indexed
            .map((e) => tester.getRect(scrollbars.at(e.$1)).right)
            .reduce((a, b) => a > b ? a : b);
        expect(
          rightmostScrollbar,
          closeTo(1680, 1),
          reason: '${section.name} scrollbar should align with window right edge',
        );
      }

      // Closing Settings also cuts back immediately.
      await tester.tap(find.byKey(const ValueKey('settings-close-button')));
      await tester.pump();
      await tester.pump();
      expect(find.byKey(const ValueKey('desktop-settings-page')), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    '工作台与设置页内容区带圆角交界，且设置页左侧栏宽度追随主窗口并双向拖拽同步',
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final controller = await makeController();
      controller.setSidebarTranslucent(true);
      await tester.pumpWidget(buildApp(controller));
      await _pumpFrames(tester);

      // Workbench wraps content area with rounded left corners when sidebar is open.
      final wbFrameFinder = find.byKey(
        const ValueKey('desktop-workbench-content-frame'),
      );
      expect(wbFrameFinder, findsOneWidget);
      expect(
        tester.widget<DesktopContentFrame>(wbFrameFinder).roundLeftCorners,
        isTrue,
      );

      final initialSidebarWidth = tester
          .getSize(find.byKey(const ValueKey('desktop-sidebar')))
          .width;
      expect(initialSidebarWidth, closeTo(260, 1));
      // Native macOS vibrancy extends past the sidebar by the content corner radius.
      expect(
        (sidebarEffectCalls.last['width'] as num).toDouble(),
        closeTo(initialSidebarWidth + kDesktopContentCornerRadius, 1),
      );

      // Drag the main workbench sidebar wider using mouse pointer.
      // Note: WidgetTester.drag consumes kDragSlopDefault (20px) before firing
      // horizontal drag updates, so a 68px gesture shifts width by +48px.
      await tester.drag(
        find.byKey(const ValueKey('chat-conversation-resize-handle')),
        const Offset(68, 0),
        kind: PointerDeviceKind.mouse,
      );
      await _pumpFrames(tester, 8);
      final resizedWorkbenchWidth = tester
          .getSize(find.byKey(const ValueKey('desktop-sidebar')))
          .width;
      expect(resizedWorkbenchWidth, closeTo(initialSidebarWidth + 48, 2));

      // Open Settings: sidebar matches main workbench width and has rounded content frame.
      await tester.tap(find.byKey(const ValueKey('sidebar-settings-button')));
      await _pumpFrames(tester, 4);
      final settingsSidebarFinder = find.byKey(
        const ValueKey('settings-sidebar-container'),
      );
      final settingsFrameFinder = find.byKey(
        const ValueKey('desktop-settings-content-frame'),
      );
      expect(settingsSidebarFinder, findsOneWidget);
      expect(settingsFrameFinder, findsOneWidget);
      expect(
        tester.widget<DesktopContentFrame>(settingsFrameFinder).roundLeftCorners,
        isTrue,
      );
      expect(
        tester.getSize(settingsSidebarFinder).width,
        closeTo(resizedWorkbenchWidth, 1),
      );

      // Drag the resize handle inside Settings narrower by -36px (-56px with slop).
      await tester.drag(
        find.byKey(const ValueKey('settings-sidebar-resize-handle')),
        const Offset(-56, 0),
        kind: PointerDeviceKind.mouse,
      );
      await _pumpFrames(tester, 6);
      final resizedSettingsWidth = tester.getSize(settingsSidebarFinder).width;
      expect(resizedSettingsWidth, closeTo(resizedWorkbenchWidth - 36, 2));
      expect(
        StorageService.getDouble('chat_hd_pad_left_pane_width'),
        closeTo(resizedSettingsWidth, 2),
      );
      expect(
        (sidebarEffectCalls.last['width'] as num).toDouble(),
        closeTo(resizedSettingsWidth + kDesktopContentCornerRadius, 1),
      );

      // Return to main workbench: workbench sidebar immediately matches Settings width.
      await tester.tap(find.byKey(const ValueKey('settings-close-button')));
      await _pumpFrames(tester, 6);
      expect(
        tester.getSize(find.byKey(const ValueKey('desktop-sidebar'))).width,
        closeTo(resizedSettingsWidth, 1),
      );

      // Collapsing the workbench sidebar flattens left corners and hides vibrancy strip.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await _pumpFrames(tester, 10);
      expect(
        tester.widget<DesktopContentFrame>(wbFrameFinder).roundLeftCorners,
        isFalse,
      );
      expect((sidebarEffectCalls.last['width'] as num).toDouble(), 0.0);
      expect(tester.takeException(), isNull);
    },
  );
}
