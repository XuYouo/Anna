import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ui/core/router/go_router_manager.dart';
import 'package:ui/features/home/pages/agent/agent_mode_setting_page.dart';
import 'package:ui/features/home/pages/agent/remote_codex_setting_page.dart';
import 'package:ui/l10n/generated/app_localizations.dart';
import 'package:ui/services/storage_service.dart';
import 'package:ui/theme/app_theme.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('cn.com.omnimind.bot/AgentRuntime');

  Widget buildTestApp(Widget child) {
    return MaterialApp(
      theme: AppTheme.lightTheme,
      darkTheme: AppTheme.darkTheme,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: const Locale('zh'),
      home: child,
    );
  }

  void setLargeSurface(WidgetTester tester) {
    tester.view.physicalSize = const Size(1080, 2600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  test('recognizes only 100.64.0.0/10 Tailscale IPv4 bridge URLs', () {
    expect(isTailnetBridgeUrl('ws://100.64.1.2:17321/codex'), isTrue);
    expect(isTailnetBridgeUrl('100.127.255.254:17321/codex'), isTrue);
    expect(isTailnetBridgeUrl('ws://100.63.1.2:17321/codex'), isFalse);
    expect(isTailnetBridgeUrl('ws://100.128.1.2:17321/codex'), isFalse);
    expect(isTailnetBridgeUrl('ws://192.168.1.10:17321/codex'), isFalse);
    expect(isTailnetBridgeUrl('wss://8.8.8.8:17321/codex'), isFalse);
    expect(isTailnetBridgeUrl(''), isFalse);
  });

  testWidgets('built-in Tailscale toggle autosaves with the bridge config', (
    tester,
  ) async {
    setLargeSurface(tester);
    final calls = <MethodCall>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'config/remote/read':
          return <String, dynamic>{
            'remoteEnabled': true,
            'remoteBridgeUrl': 'ws://100.64.1.2:17321/codex',
            'remoteBridgeToken': 'test-token',
            'remoteCwd': '/Users/name/project',
            'tailnetEnabled': false,
          };
        case 'config/remote/write':
          final args = Map<String, dynamic>.from((call.arguments as Map));
          return <String, dynamic>{
            ...args,
            'remoteConfigured': true,
          };
        case 'tailnet/status':
          return <String, dynamic>{'state': 'stopped'};
        default:
          return <String, dynamic>{};
      }
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    await tester.pumpWidget(buildTestApp(const RemoteCodexSettingPage()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.byKey(const Key('remote-pc-bridge-tailnet-card')), findsOneWidget);
    final toggle = find.byKey(const Key('codex-config-tailnet-toggle'));
    expect(toggle, findsOneWidget);
    await tester.ensureVisible(toggle);
    await tester.tap(toggle);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 750));
    await tester.pump();

    final writes = calls
        .where((call) => call.method == 'config/remote/write')
        .toList();
    expect(writes, hasLength(1));
    final written = writes.single.arguments as Map;
    expect(written['tailnetEnabled'], isTrue);
    expect(written['remoteBridgeUrl'], 'ws://100.64.1.2:17321/codex');
  });

  testWidgets('shows login URL and supports disconnect, reconnect and ready port update', (
    tester,
  ) async {
    setLargeSurface(tester);
    final calls = <MethodCall>[];
    var tailnetStatus = <String, dynamic>{
      'state': 'login',
      'loginUrl': 'https://login.tailscale.com/a/xyz',
    };
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'config/remote/read':
          return <String, dynamic>{
            'remoteEnabled': true,
            'remoteBridgeUrl': 'ws://100.64.1.2:17321/codex',
            'remoteBridgeToken': 'test-token',
            'remoteCwd': '/Users/name/project',
            'tailnetEnabled': true,
          };
        case 'tailnet/status':
          return tailnetStatus;
        case 'tailnet/disconnect':
          tailnetStatus = <String, dynamic>{'state': 'stopped'};
          return tailnetStatus;
        case 'tailnet/connect':
          tailnetStatus = <String, dynamic>{
            'state': 'login',
            'loginUrl': 'https://login.tailscale.com/a/xyz',
          };
          return tailnetStatus;
        case 'tailnet/reconnect':
          tailnetStatus = <String, dynamic>{
            'state': 'ready',
            'ip': '100.70.0.2',
            'port': 41002,
          };
          return tailnetStatus;
        default:
          return <String, dynamic>{};
      }
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    await tester.pumpWidget(buildTestApp(const RemoteCodexSettingPage()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('请在浏览器中完成 Tailscale 登录'), findsOneWidget);
    expect(
      find.byKey(const Key('codex-config-tailnet-login-url')),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('codex-config-tailnet-disconnect-button')),
      findsOneWidget,
    );

    final disconnect = find.byKey(
      const Key('codex-config-tailnet-disconnect-button'),
    );
    await tester.ensureVisible(disconnect);
    await tester.tap(disconnect);
    await tester.pump();
    expect(
      calls.where((call) => call.method == 'tailnet/disconnect'),
      hasLength(1),
    );
    expect(
      find.byKey(const Key('codex-config-tailnet-connect-button')),
      findsOneWidget,
    );

    final connect = find.byKey(
      const Key('codex-config-tailnet-connect-button'),
    );
    await tester.ensureVisible(connect);
    await tester.tap(connect);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    final connectCall = calls.singleWhere(
      (call) => call.method == 'tailnet/connect',
    );
    expect(connectCall.arguments, {
      'remoteBridgeUrl': 'ws://100.64.1.2:17321/codex',
    });

    final reconnect = find.byKey(
      const Key('codex-config-tailnet-reconnect-button'),
    );
    await tester.ensureVisible(reconnect);
    await tester.tap(reconnect);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(
      calls.where((call) => call.method == 'tailnet/reconnect'),
      hasLength(1),
    );
    expect(find.text('隧道已连接'), findsOneWidget);
    expect(find.textContaining('127.0.0.1:41002'), findsOneWidget);
  });

  testWidgets('test connection and directory listing carry tailnetEnabled', (
    tester,
  ) async {
    setLargeSurface(tester);
    final calls = <MethodCall>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'config/remote/read':
          return <String, dynamic>{
            'remoteEnabled': true,
            'remoteBridgeUrl': 'ws://100.64.1.2:17321/codex',
            'remoteBridgeToken': 'test-token',
            'remoteCwd': '/Users/name/project',
            'tailnetEnabled': true,
          };
        case 'tailnet/status':
          return <String, dynamic>{
            'state': 'ready',
            'ip': '100.70.0.2',
            'port': 41002,
          };
        case 'config/remote/test':
          return <String, dynamic>{'ok': true, 'ready': true};
        case 'config/remote/fs/list':
          return <String, dynamic>{
            'ok': true,
            'path': '/Users/name/project',
            'cwd': '/Users/name/project',
            'entries': <Map<String, dynamic>>[],
          };
        default:
          return <String, dynamic>{};
      }
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    await tester.pumpWidget(buildTestApp(const RemoteCodexSettingPage()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    final testButton = find.text('测试连接');
    await tester.ensureVisible(testButton);
    await tester.tap(testButton);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    final testCall = calls.singleWhere(
      (call) => call.method == 'config/remote/test',
    );
    expect((testCall.arguments as Map)['tailnetEnabled'], isTrue);

    final folderButton = find.byTooltip('选择目录');
    await tester.ensureVisible(folderButton);
    await tester.tap(folderButton);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    final listCall = calls.singleWhere(
      (call) => call.method == 'config/remote/fs/list',
    );
    expect((listCall.arguments as Map)['tailnetEnabled'], isTrue);
    expect((listCall.arguments as Map)['path'], '/Users/name/project');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('remote bridge page is reachable from the real settings entry', (
    tester,
  ) async {
    setLargeSurface(tester);
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await StorageService.init();
    const pluginChannel = MethodChannel('cn.com.omnimind.bot/PluginPlatform');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'agent/list':
          return <String, dynamic>{
            'agents': <Map<String, dynamic>>[
              <String, dynamic>{
                'id': 'codex-acp',
                'name': 'Codex',
                'description': 'Codex ACP Agent',
                'command': 'codex-acp',
                'arguments': <String>[],
                'enabled': true,
                'builtIn': true,
                'source': 'official',
                'selected': true,
                'installed': true,
                'status': 'online',
                'managedAdapter': false,
              },
            ],
          };
        case 'config/remote/read':
          return <String, dynamic>{
            'remoteEnabled': true,
            'remoteBridgeUrl': 'ws://100.64.1.2:17321/codex',
            'remoteBridgeToken': 'test-token',
            'remoteCwd': '/Users/name/project',
            'tailnetEnabled': true,
          };
        case 'tailnet/status':
          return <String, dynamic>{'state': 'stopped'};
        default:
          return null;
      }
    });
    messenger.setMockMethodCallHandler(pluginChannel, (call) async {
      if (call.method == 'listActions') return <dynamic>[];
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      messenger.setMockMethodCallHandler(pluginChannel, null);
    });

    final router = GoRouter(
      navigatorKey: GoRouterManager.rootNavigatorKey,
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => const AgentModeSettingPage(embedded: true),
        ),
        GoRoute(
          path: '/home/remote_codex_setting',
          builder: (_, _) => const RemoteCodexSettingPage(),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      MaterialApp.router(
        routerConfig: router,
        theme: AppTheme.lightTheme,
        locale: const Locale('zh'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
      ),
    );
    await tester.pumpAndSettle();

    final bridgeTile = find.byKey(const Key('agent-remote-bridge'));
    expect(bridgeTile, findsOneWidget);
    await tester.ensureVisible(bridgeTile);
    await tester.tap(bridgeTile);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();

    expect(find.byType(RemoteCodexSettingPage), findsOneWidget);
    expect(find.text('内置 Tailscale'), findsOneWidget);
    expect(find.byKey(const Key('codex-config-tailnet-toggle')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

}
