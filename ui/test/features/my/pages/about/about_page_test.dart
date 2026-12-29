import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ui/widgets/settings_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ui/features/my/pages/about/about_page.dart';
import 'package:ui/l10n/generated/app_localizations.dart';
import 'package:ui/services/app_update_service.dart';
import 'package:ui/services/storage_service.dart';
import 'package:ui/theme/app_icon_controller.dart';
import 'package:ui/theme/app_icon_variant.dart';
import 'package:ui/widgets/agent_avatar.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const deviceChannel = MethodChannel('device_info');
  const updateChannel = MethodChannel('cn.com.omnimind.bot/app_update');

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await StorageService.init();
    AppIconController.syncFromStorage();
  });

  testWidgets('About and the default Agent avatar follow the same app icon', (
    tester,
  ) async {
    const appStateChannel = MethodChannel('cn.com.omnimind.bot/app_state');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(appStateChannel, (_) async {
      throw MissingPluginException();
    });
    addTearDown(() => messenger.setMockMethodCallHandler(appStateChannel, null));
    final controller = AppIconController();
    addTearDown(controller.dispose);
    const tint = Color(0xFFDBB9C7);
    const avatarKey = ValueKey('default-agent-avatar');
    await tester.pumpWidget(
      const MaterialApp(
        home: Column(
          children: [
            AgentAvatarCircle(key: avatarKey, backgroundColor: tint),
            Expanded(child: AboutPage()),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    final sparkle = find.image(AssetImage(AppIconVariant.sparkle.assetPath));
    expect(sparkle, findsNWidgets(2));

    expect(await controller.setVariant(AppIconVariant.classic), isTrue);
    await tester.pumpAndSettle();

    final classic = find.image(AssetImage(AppIconVariant.classic.assetPath));
    expect(sparkle, findsNothing);
    expect(classic, findsNWidgets(2));
    final avatar = tester.widget<Image>(
      find.descendant(of: find.byKey(avatarKey), matching: classic),
    );
    expect(avatar.color, tint);
    expect(avatar.colorBlendMode, BlendMode.modulate);
    expect(tester.takeException(), isNull);
  });

  tearDown(() async {
    AppUpdateService.betaOptInNotifier.value = false;
    AppUpdateService.statusNotifier.value = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(deviceChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(updateChannel, null);
  });

  testWidgets('renders version and update hint from services', (tester) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(deviceChannel, (call) async {
          if (call.method == 'getAppVersion') {
            return <String, dynamic>{'versionName': '0.0.1'};
          }
          return null;
        });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(updateChannel, (call) async {
          if (call.method == 'getBetaOptIn') {
            return false;
          }
          if (call.method == 'getCachedStatus') {
            return <String, dynamic>{
              'currentVersion': '0.0.1',
              'latestVersion': '0.0.2',
              'hasUpdate': true,
              'checkedAt': 1,
              'publishedAt': 2,
              'releaseUrl': 'https://github.com/XuYouo/Anna/releases/tag/v0.0.2',
              'releaseNotes': 'notes',
              'apkName': 'OpenOmniBot-v0.0.2.apk',
              'apkDownloadUrl':
                  'https://github.com/XuYouo/Anna/releases/download/v0.0.2/OpenOmniBot-v0.0.2.apk',
            };
          }
          if (call.method == 'checkNow') {
            return <String, dynamic>{
              'currentVersion': '0.0.1',
              'latestVersion': '0.0.2',
              'hasUpdate': true,
              'checkedAt': 1,
              'publishedAt': 2,
              'releaseUrl': 'https://github.com/XuYouo/Anna/releases/tag/v0.0.2',
              'releaseNotes': 'notes',
              'apkName': 'OpenOmniBot-v0.0.2.apk',
              'apkDownloadUrl':
                  'https://github.com/XuYouo/Anna/releases/download/v0.0.2/OpenOmniBot-v0.0.2.apk',
            };
          }
          return null;
        });

    await tester.pumpWidget(
      const MaterialApp(
        locale: Locale('zh'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: AboutPage(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(SingleChildScrollView), findsOneWidget);
    expect(find.text('Version 0.0.1'), findsOneWidget);
    expect(find.text('Omnibot'), findsNothing);
    expect(find.text('加入 beta 测试'), findsOneWidget);
    expect(find.textContaining('发现新版本'), findsOneWidget);
    expect(find.text('查看新版本'), findsOneWidget);
    expect(find.text('帮助'), findsOneWidget);
    expect(find.text('我要反馈'), findsNothing);
    expect(find.text('安装包下载源'), findsNothing);
  });

  testWidgets('shows cached beta opt-in value on the first frame', (
    tester,
  ) async {
    AppUpdateService.betaOptInNotifier.value = true;
    final betaRead = Completer<bool>();

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(deviceChannel, (call) async {
          if (call.method == 'getAppVersion') {
            return <String, dynamic>{'versionName': '0.0.1'};
          }
          return null;
        });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(updateChannel, (call) async {
          if (call.method == 'getBetaOptIn') {
            return betaRead.future;
          }
          if (call.method == 'getCachedStatus') {
            return null;
          }
          return null;
        });

    await tester.pumpWidget(
      const MaterialApp(
        locale: Locale('zh'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: AboutPage(),
      ),
    );
    await tester.pump();

    final betaSwitch = tester.widget<OmniSettingsSwitch>(
      find.byType(OmniSettingsSwitch),
    );
    expect(betaSwitch.value, isTrue);
    expect(betaSwitch.duration, Duration.zero);

    betaRead.complete(true);
    await tester.pumpAndSettle();
  });

  testWidgets('hides up-to-date hint and keeps help entries', (tester) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(deviceChannel, (call) async {
          if (call.method == 'getAppVersion') {
            return <String, dynamic>{'versionName': '0.0.1'};
          }
          return null;
        });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(updateChannel, (call) async {
          if (call.method == 'getBetaOptIn') {
            return false;
          }
          if (call.method == 'getCachedStatus') {
            return <String, dynamic>{
              'currentVersion': '0.0.1',
              'latestVersion': '0.0.1',
              'hasUpdate': false,
              'checkedAt': 1,
              'publishedAt': 2,
              'releaseUrl': 'https://github.com/XuYouo/Anna/releases/tag/v0.0.1',
              'releaseNotes': 'notes',
              'apkName': 'OpenOmniBot-v0.0.1.apk',
              'apkDownloadUrl':
                  'https://github.com/XuYouo/Anna/releases/download/v0.0.1/OpenOmniBot-v0.0.1.apk',
            };
          }
          return null;
        });

    await tester.pumpWidget(
      const MaterialApp(
        locale: Locale('zh'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: AboutPage(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Version 0.0.1'), findsOneWidget);
    expect(find.text('已是最新版'), findsNothing);
    expect(find.text('检查更新'), findsOneWidget);
    expect(find.text('请求日志'), findsOneWidget);
    expect(find.text('使用手册'), findsOneWidget);
    expect(find.text('我要反馈'), findsNothing);
  });
}
