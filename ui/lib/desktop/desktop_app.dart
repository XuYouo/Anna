import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ui/desktop/bridge/phone_bridge.dart';
import 'package:ui/desktop/desktop_controller.dart';
import 'package:ui/desktop/desktop_models.dart';
import 'package:ui/desktop/desktop_storage.dart';
import 'package:ui/desktop/desktop_theme.dart';
import 'package:ui/desktop/desktop_window_chrome.dart';
import 'package:ui/desktop/dispatch/dispatch_dialog.dart'
    show showDispatchDialog;
import 'package:ui/desktop/runtime/desktop_runtime.dart';
import 'package:ui/desktop/shell/desktop_workbench_page.dart';
import 'package:ui/l10n/generated/app_localizations.dart';
import 'package:ui/l10n/legacy_text_localizer.dart';
import 'package:ui/services/app_background_service.dart';
import 'package:ui/services/model_brand.dart';
import 'package:ui/services/model_vendor_catalog.dart';
import 'package:ui/services/storage_service.dart';
import 'package:ui/theme/app_icon_controller.dart';
import 'package:ui/widgets/app_icon.dart';
import 'package:ui/widgets/model_brand_icon.dart';
import 'package:ui/theme/app_theme_controller.dart';
import 'package:ui/theme/app_theme_mode.dart';
import 'package:ui/theme/liquid_glass_controller.dart';
import 'package:ui/widgets/omnibot_error_widget.dart';

Future<void> runOmniDesktop() async {
  WidgetsFlutterBinding.ensureInitialized();
  installOmnibotErrorWidget();
  LegacyTextLocalizer.setResolvedLocale(const Locale('zh'));
  // Match web_main.dart: StorageService must be initialized before any widget
  // using ChatTabletLayout (pane drag handlers call StorageService directly).
  try {
    await StorageService.init();
    AppIconController.syncFromStorage();
  } catch (error, stack) {
    // Surface a retryable startup screen from OmniDesktopApp rather than
    // mounting views that would crash mid-drag on uninitialized preferences.
    debugPrint(
      '[OmniDesktop] early StorageService.init failed: $error\n$stack',
    );
  }
  runApp(const ProviderScope(child: OmniDesktopApp()));
}

Future<void> main() => runOmniDesktop();

class OmniDesktopApp extends StatefulWidget {
  final DesktopLocalStore? store;
  final DesktopWorkbenchController? controller;
  final DesktopRuntime? runtime;
  final PhoneBridge? phoneBridge;
  final DesktopPickDirectoryFn? pickDirectory;
  final DesktopPickFilesFn? pickFiles;
  final DesktopPickExecutableFn? pickExecutable;
  final Future<void> Function()? initializeStorage;
  final Future<void> Function()? initializeBackground;
  final Future<DesktopLocalStore> Function()? storeOpener;
  final Widget Function(DesktopWorkbenchController controller)? homeBuilder;

  final ShowDispatchDialogFn? showDispatchDialogFn;
  final Future<void> Function(BuildContext context)? onOpenPhoneBridge;
  final String? storeFallbackDirectory;
  final String? historyDirectoryPath;
  final bool restoreSelectedSessionOnLaunch;
  final bool? probeCliOnLaunch;
  final bool enableGlassEffects;

  const OmniDesktopApp({
    super.key,
    this.store,
    this.controller,
    this.runtime,
    this.phoneBridge,
    this.pickDirectory,
    this.pickFiles,
    this.pickExecutable,
    this.initializeStorage,
    this.initializeBackground,
    this.storeOpener,
    this.homeBuilder,
    this.showDispatchDialogFn,
    this.onOpenPhoneBridge,
    this.storeFallbackDirectory,
    this.historyDirectoryPath,
    this.restoreSelectedSessionOnLaunch = true,
    this.probeCliOnLaunch,
    this.enableGlassEffects = true,
  });

  @override
  State<OmniDesktopApp> createState() => OmniDesktopAppState();
}

class OmniDesktopAppState extends State<OmniDesktopApp>
    with WidgetsBindingObserver {
  BuildContext? _scopeContext;
  DesktopWorkbenchController? _controller;
  bool _ownsController = false;

  bool _storageReady = false;
  bool _bootstrapping = false;
  bool _bootstrapStarted = false;
  bool _ready = false;
  Object? _bootstrapError;
  StackTrace? _bootstrapErrorStack;
  int _bootstrapAttempt = 0;
  bool _syncingTheme = false;
  bool _sidebarTranslucent = false;

  final List<String> _nonFatalWarnings = <String>[];
  List<String> get nonFatalWarnings => List.unmodifiable(_nonFatalWarnings);

  bool get storageReady => _storageReady;

  ProviderContainer get _scopeContainer =>
      ProviderScope.containerOf(_scopeContext!, listen: false);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Start after first build so ProviderScope context is captured.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _bootstrapStarted) return;
      _bootstrapStarted = true;
      unawaited(_startBootstrap());
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      final controller = _controller;
      if (controller != null && _ready) {
        unawaited(controller.flushAll().catchError((_) {}));
      }
    }
  }

  void _attachController(
    DesktopWorkbenchController controller, {
    required bool owns,
  }) {
    final previous = _controller;
    if (previous != null && !identical(previous, controller)) {
      previous.removeListener(_syncThemeFromControllerToProvider);
      if (_ownsController) previous.dispose();
    }
    _controller = controller;
    _ownsController = owns;
    controller.removeListener(_syncThemeFromControllerToProvider);
    controller.addListener(_syncThemeFromControllerToProvider);
  }

  Future<void> _startBootstrap() async {
    final attempt = ++_bootstrapAttempt;
    setState(() {
      _bootstrapping = true;
      _ready = false;
      _bootstrapError = null;
      _bootstrapErrorStack = null;
    });

    try {
      final controller = await _prepareController();
      if (!mounted || attempt != _bootstrapAttempt) return;
      _syncThemeModeSilently(controller);
      _sidebarTranslucent = controller.sidebarTranslucent;
      unawaited(
        DesktopWindowChrome.instance.syncSidebarEffect(
          enabled: _sidebarTranslucent,
        ),
      );
      setState(() {
        _bootstrapping = false;
        _ready = true;
      });

      final shouldProbeCli =
          widget.probeCliOnLaunch ?? (widget.controller == null);
      if (shouldProbeCli) {
        unawaited(controller.probeAllClis(force: true));
      }
    } catch (error, stack) {
      debugPrint('[OmniDesktop] bootstrap failed: $error\n$stack');
      if (!mounted || attempt != _bootstrapAttempt) return;
      setState(() {
        _bootstrapping = false;
        _ready = false;
        _bootstrapError = error;
        _bootstrapErrorStack = stack;
      });
    }
  }

  Future<DesktopLocalStore> _openDesktopStore() async {
    final provided = widget.store;
    if (provided != null) return provided;
    final customOpener = widget.storeOpener;
    if (customOpener != null) return customOpener();
    return DesktopLocalStore.openResilient(
      fallbackDirectory: widget.storeFallbackDirectory,
      historyDirectoryPath: widget.historyDirectoryPath,
      onWarning: (warning) => _nonFatalWarnings.add(warning),
    );
  }

  Future<DesktopWorkbenchController> _prepareController() async {
    // 1. Hard prerequisite: ChatTabletLayout reads/writes StorageService during
    // pane drags. Never mount those views until StorageService.init succeeded.
    try {
      final initStorage = widget.initializeStorage ?? StorageService.init;
      await initStorage();
      // Verify StorageService itself is backed (custom hooks may only prepare
      // mocks without assigning StorageService's instance).
      try {
        StorageService.getString('__omni_desktop_storage_check__');
      } catch (_) {
        await StorageService.init();
      }
      _storageReady = true;
    } catch (error) {
      _storageReady = false;
      throw StateError('StorageService 初始化失败，无法安全加载会话分栏与拖拽视图：$error');
    }

    AppIconController.syncFromStorage();
    await AppIconController.syncFromNative();

    // 2. Desktop conversation/draft/history store (falls back to file backend).
    final store = await _openDesktopStore();

    // 3. Background configuration from app settings (best-effort).
    try {
      final loadBackground =
          widget.initializeBackground ?? AppBackgroundService.load;
      await loadBackground();
    } catch (error) {
      _nonFatalWarnings.add('背景配置加载失败，已使用默认背景：$error');
    }

    // 4. Workbench controller. An injected, already-initialized controller is
    // used immediately without re-running init or getting stuck on loading.
    final injected = widget.controller;
    final DesktopWorkbenchController controller;
    if (injected != null) {
      controller = injected;
      _attachController(controller, owns: false);
      if (!controller.initialized) {
        await controller.init(
          restoreSelectedSession: widget.restoreSelectedSessionOnLaunch,
        );
      }
    } else {
      if (_ownsController && _controller != null) {
        _controller!.removeListener(_syncThemeFromControllerToProvider);
        _controller!.dispose();
        _controller = null;
      }
      controller = DesktopWorkbenchController(
        store: store,
        runtime: widget.runtime,
        phoneBridge: widget.phoneBridge,
        pickDirectory: widget.pickDirectory,
        pickFiles: widget.pickFiles,
        pickExecutableHandler: widget.pickExecutable,
      );
      _attachController(controller, owns: true);
      await controller.init(
        restoreSelectedSession: widget.restoreSelectedSessionOnLaunch,
      );
    }

    // 5. Align desktop controller theme with app-wide theme provider.
    if (_storageReady) {
      try {
        final appMode = _scopeContainer.read(appThemeModeProvider);
        controller.syncThemeModeFromHost(appMode.materialThemeMode);
      } catch (error) {
        _nonFatalWarnings.add('主题配置读取失败：$error');
      }
    }
    return controller;
  }

  void _syncThemeModeSilently(DesktopWorkbenchController controller) {
    if (!_storageReady) return;
    try {
      final appMode = _scopeContainer.read(appThemeModeProvider);
      controller.syncThemeModeFromHost(appMode.materialThemeMode);
    } catch (_) {}
  }

  void _syncThemeFromControllerToProvider() {
    if (!_storageReady || !_ready) return;
    final controller = _controller;
    if (controller == null) return;
    if (_sidebarTranslucent != controller.sidebarTranslucent && mounted) {
      setState(() => _sidebarTranslucent = controller.sidebarTranslucent);
    }
    if (_syncingTheme) return;
    try {
      final current = _scopeContainer
          .read(appThemeModeProvider)
          .materialThemeMode;
      if (current == controller.themeMode) return;
      _syncingTheme = true;
      unawaited(
        _scopeContainer
            .read(appThemeModeProvider.notifier)
            .setThemeMode(_toAppThemeMode(controller.themeMode))
            .catchError((Object error) {
              _nonFatalWarnings.add('主题保存失败：$error');
            })
            .whenComplete(() {
              _syncingTheme = false;
            }),
      );
    } catch (error) {
      _syncingTheme = false;
    }
  }

  AppThemeMode _toAppThemeMode(ThemeMode mode) {
    return switch (mode) {
      ThemeMode.light => AppThemeMode.light,
      ThemeMode.dark => AppThemeMode.dark,
      ThemeMode.system => AppThemeMode.system,
    };
  }

  Future<void> retryBootstrap() {
    _bootstrapStarted = true;
    return _startBootstrap();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    final controller = _controller;
    if (controller != null) {
      controller.removeListener(_syncThemeFromControllerToProvider);
      if (_ownsController) {
        unawaited(controller.flushAll().catchError((_) {}));
        controller.dispose();
      }
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ProviderScope(
      child: Builder(
        builder: (context) {
          _scopeContext = context;
          return TooltipVisibility(
            visible: false,
            child: _buildAppContent(context),
          );
        },
      ),
    );
  }

  Widget _buildAppContent(BuildContext context) {
    if (!_ready || _controller == null) {
      final themeMode = _controller?.themeMode ?? ThemeMode.system;
      return MaterialApp(
        title: 'Anna',
        debugShowCheckedModeBanner: false,
        theme: desktopThemeData(Brightness.light),
        darkTheme: desktopThemeData(Brightness.dark),
        themeMode: themeMode,
        locale: const Locale('zh'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Scaffold(
          body: SafeArea(
            child: _bootstrapError != null
                ? DesktopBootstrapErrorView(
                    error: _bootstrapError!,
                    stackTrace: _bootstrapErrorStack,
                    retrying: _bootstrapping,
                    onRetry: () => unawaited(retryBootstrap()),
                  )
                : const DesktopBootstrapLoadingView(),
          ),
        ),
      );
    }

    final controller = _controller!;
    return Consumer(
      builder: (context, ref, _) {
        final storageThemeMode = _storageReady
            ? ref.watch(appThemeModeProvider).materialThemeMode
            : controller.themeMode;
        final glass = ref.watch(liquidGlassSettingsProvider);

        if (_storageReady &&
            controller.themeMode != storageThemeMode &&
            !_syncingTheme) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) {
              controller.syncThemeModeFromHost(storageThemeMode);
            }
          });
        }

        return ValueListenableBuilder<AppBackgroundConfig>(
          valueListenable: AppBackgroundService.notifier,
          builder: (context, backgroundConfig, _) {
            final transparentScaffold =
                backgroundConfig.isActive || _sidebarTranslucent;
            return MaterialApp(
              title: 'Anna',
              debugShowCheckedModeBanner: false,
              theme: desktopThemeData(
                Brightness.light,
                transparentScaffold: transparentScaffold,
              ),
              darkTheme: desktopThemeData(
                Brightness.dark,
                transparentScaffold: transparentScaffold,
              ),
              themeMode: storageThemeMode,
              themeAnimationCurve: Curves.easeInOutCubic,
              themeAnimationDuration: const Duration(milliseconds: 220),
              locale: const Locale('zh'),
              supportedLocales: AppLocalizations.supportedLocales,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              home: AnimatedBuilder(
                animation: controller,
                builder: (context, _) {
                  final customBuilder = widget.homeBuilder;
                  if (customBuilder != null) return customBuilder(controller);
                  return DesktopWorkbenchPage(
                    controller: controller,
                    onOpenPhoneBridge: widget.onOpenPhoneBridge,
                    showDispatchDialogFn:
                        widget.showDispatchDialogFn ?? showDispatchDialog,
                  );
                },
              ),
              builder: (context, child) {
                LegacyTextLocalizer.setResolvedLocale(
                  Localizations.localeOf(context),
                );
                unawaited(
                  DesktopWindowChrome.instance.syncBrightness(
                    Theme.of(context).brightness,
                  ),
                );
                return buildDesktopAppBuilderContent(
                  context: context,
                  backgroundConfig: backgroundConfig,
                  glassSettings: glass,
                  glassEffectsEnabled: widget.enableGlassEffects,
                  child: ListenableBuilder(
                    listenable: controller,
                    child: child,
                    builder: (context, navigator) => ModelBrandScope(
                      brands: {
                        for (final profile in controller.providers)
                          profile.id: ?ModelVendorCatalog.providerBrand(
                            name: profile.name,
                            baseUrl: profile.baseUrl,
                          ),
                        for (final preset in controller.customPresets)
                          preset.id:
                              ?(ModelBrand.forAgent(preset.brandId) ??
                              ModelBrand.forAgent(
                                desktopAdapterName(preset.executable),
                              ) ??
                              ModelBrand.forAgent(preset.name)),
                      },
                      child: navigator!,
                    ),
                  ),
                );
              },
            );
          },
        );
      },
    );
  }
}

class DesktopBootstrapLoadingView extends StatelessWidget {
  const DesktopBootstrapLoadingView({super.key});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        key: const ValueKey('desktop-bootstrap-loading'),
        mainAxisSize: MainAxisSize.min,
        children: [
          const AppIconImage(size: 52),
          const SizedBox(height: 18),
          const Text(
            'Anna',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 14),
          const SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          const SizedBox(height: 10),
          Text(
            '正在恢复会话与本地配置…',
            style: TextStyle(
              fontSize: 12,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

class DesktopBootstrapErrorView extends StatefulWidget {
  final Object error;
  final StackTrace? stackTrace;
  final bool retrying;
  final VoidCallback onRetry;

  const DesktopBootstrapErrorView({
    super.key,
    required this.error,
    required this.stackTrace,
    required this.retrying,
    required this.onRetry,
  });

  @override
  State<DesktopBootstrapErrorView> createState() =>
      _DesktopBootstrapErrorViewState();
}

class _DesktopBootstrapErrorViewState extends State<DesktopBootstrapErrorView> {
  bool _copied = false;
  bool _showStack = false;

  Future<void> _copyDetails() async {
    final text = '${widget.error}\n${widget.stackTrace ?? ''}';
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    setState(() => _copied = true);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.error_outline_rounded,
                    color: scheme.error,
                    size: 24,
                  ),
                  const SizedBox(width: 10),
                  Text(
                    '工作台初始化失败',
                    key: const ValueKey('desktop-bootstrap-error-title'),
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                      color: scheme.onSurface,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 220),
                child: SingleChildScrollView(
                  child: SelectableText(
                    '${widget.error}',
                    key: const ValueKey('desktop-bootstrap-error-message'),
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.5,
                      fontFamily: 'monospace',
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              TextButton(
                onPressed: () => setState(() => _showStack = !_showStack),
                style: TextButton.styleFrom(
                  minimumSize: const Size(0, 28),
                  padding: EdgeInsets.zero,
                ),
                child: Text(_showStack ? '收起堆栈' : '查看完整堆栈'),
              ),
              if (_showStack && widget.stackTrace != null)
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 180),
                  child: SingleChildScrollView(
                    child: SelectableText(
                      '${widget.stackTrace}',
                      style: TextStyle(
                        fontSize: 11,
                        fontFamily: 'monospace',
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              const SizedBox(height: 18),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    key: const ValueKey('desktop-bootstrap-retry-button'),
                    onPressed: widget.retrying ? null : widget.onRetry,
                    icon: const Icon(Icons.refresh_rounded, size: 16),
                    label: Text(widget.retrying ? '正在重试…' : '重试初始化'),
                  ),
                  OutlinedButton.icon(
                    key: const ValueKey('desktop-bootstrap-copy-error-button'),
                    onPressed: _copyDetails,
                    icon: Icon(_copied ? Icons.check : Icons.copy, size: 15),
                    label: Text(_copied ? '已复制错误详情' : '复制错误详情'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
