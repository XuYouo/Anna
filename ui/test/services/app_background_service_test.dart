import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ui/l10n/legacy_text_localizer.dart';
import 'package:ui/services/app_background_service.dart';
import 'package:ui/services/storage_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await StorageService.init();
    LegacyTextLocalizer.setResolvedLocale(const Locale('zh'));
    AppBackgroundService.notifier.value = AppBackgroundConfig.defaults;
  });

  tearDown(() async {
    LegacyTextLocalizer.clearResolvedLocale();
    AppBackgroundService.notifier.value = AppBackgroundConfig.defaults;
  });

  test('fromJson clamps background values into supported range', () {
    final config = AppBackgroundConfig.fromJson(const <String, dynamic>{
      'enabled': true,
      'sourceType': 'remote',
      'remoteImageUrl': 'https://example.com/bg.jpg',
      'blurSigma': 100,
      'frostOpacity': -1,
      'brightness': 3,
      'focalX': -3,
      'focalY': 4,
      'imageScale': 8,
      'chatTextSize': 30,
      'chatTextColorMode': 'custom',
      'chatTextHexColor': '1d3e7b',
    });

    expect(config.enabled, isTrue);
    expect(config.sourceType, AppBackgroundSourceType.remote);
    expect(config.blurSigma, 24);
    expect(config.frostOpacity, 0);
    expect(config.brightness, 1.5);
    expect(config.focalX, -1);
    expect(config.focalY, 1);
    expect(config.imageScale, 3);
    expect(config.chatTextSize, 22);
    expect(config.chatTextColorMode, AppBackgroundTextColorMode.custom);
    expect(config.chatTextHexColor, '#1D3E7B');
  });

  test('save load and reset round-trip shared background config', () async {
    const config = AppBackgroundConfig(
      enabled: true,
      sourceType: AppBackgroundSourceType.remote,
      localImagePath: '',
      remoteImageUrl: 'https://example.com/background.jpg',
      blurSigma: 12,
      frostOpacity: 0.22,
      brightness: 1.1,
      focalX: 0.3,
      focalY: -0.25,
      imageScale: 1.8,
      chatTextSize: 17.5,
      chatTextColorMode: AppBackgroundTextColorMode.custom,
      chatTextHexColor: '#1D3E7B',
    );

    await AppBackgroundService.save(config);

    expect(AppBackgroundService.current.isActive, isTrue);
    expect(
      AppBackgroundService.current.remoteImageUrl,
      'https://example.com/background.jpg',
    );

    AppBackgroundService.notifier.value = AppBackgroundConfig.defaults;
    await AppBackgroundService.load();

    expect(AppBackgroundService.current.enabled, isTrue);
    expect(
      AppBackgroundService.current.sourceType,
      AppBackgroundSourceType.remote,
    );
    expect(
      AppBackgroundService.current.remoteImageUrl,
      'https://example.com/background.jpg',
    );
    expect(AppBackgroundService.current.blurSigma, 12);
    expect(AppBackgroundService.current.frostOpacity, 0.22);
    expect(AppBackgroundService.current.brightness, 1.1);
    expect(AppBackgroundService.current.focalX, 0.3);
    expect(AppBackgroundService.current.focalY, -0.25);
    expect(AppBackgroundService.current.imageScale, 1.8);
    expect(AppBackgroundService.current.chatTextSize, 17.5);
    expect(
      AppBackgroundService.current.chatTextColorMode,
      AppBackgroundTextColorMode.custom,
    );
    expect(AppBackgroundService.current.chatTextHexColor, '#1D3E7B');

    await AppBackgroundService.reset();

    expect(AppBackgroundService.current.enabled, isFalse);
    expect(
      AppBackgroundService.current.sourceType,
      AppBackgroundSourceType.none,
    );
    expect(AppBackgroundService.current.remoteImageUrl, isEmpty);
  });

  test('derive chooses readable text tone from whole-background luminance', () {
    const config = AppBackgroundConfig(
      enabled: true,
      sourceType: AppBackgroundSourceType.remote,
      localImagePath: '',
      remoteImageUrl: 'https://example.com/background.jpg',
      blurSigma: 10,
      frostOpacity: 0.2,
      brightness: 1,
      focalX: 0,
      focalY: 0,
    );

    final darkProfile = AppBackgroundVisualProfile.derive(
      config: config,
      sampledImageLuminance: 0.16,
    );
    final lightProfile = AppBackgroundVisualProfile.derive(
      config: config,
      sampledImageLuminance: 0.9,
    );
    final customProfile = AppBackgroundVisualProfile.derive(
      config: config.copyWith(
        chatTextColorMode: AppBackgroundTextColorMode.custom,
        chatTextHexColor: '#1D3E7B',
      ),
      sampledImageLuminance: 0.2,
    );

    expect(darkProfile.usesLightText, isTrue);
    expect(darkProfile.previewToneLabel, '浅色文本');
    expect(lightProfile.usesLightText, isFalse);
    expect(lightProfile.previewToneLabel, '深色文本');
    expect(customProfile.previewToneLabel, '自定义颜色');
    expect(customProfile.primaryTextColor, const Color(0xFF1D3E7B));
  });

  test('imageOpacity and sourceLocalImagePath clamp and round-trip cleanly', () async {
    final clampedLow = AppBackgroundConfig.fromJson(const <String, dynamic>{
      'enabled': true,
      'sourceType': 'local',
      'localImagePath': '/tmp/cropped.png',
      'sourceLocalImagePath': '/tmp/original.png',
      'imageOpacity': 0.0,
      'frostOpacity': 0.99,
    });
    expect(clampedLow.imageOpacity, 0.05);
    expect(clampedLow.frostOpacity, 0.75);
    expect(clampedLow.sourceLocalImagePath, '/tmp/original.png');

    final clampedHigh = AppBackgroundConfig.fromJson(const <String, dynamic>{
      'imageOpacity': 2.5,
    });
    expect(clampedHigh.imageOpacity, 1.0);

    await AppBackgroundService.save(
      const AppBackgroundConfig(
        enabled: true,
        sourceType: AppBackgroundSourceType.local,
        localImagePath: '/tmp/cropped.png',
        sourceLocalImagePath: '/tmp/original.png',
        remoteImageUrl: '',
        imageOpacity: 0.45,
        blurSigma: 14,
        frostOpacity: 0.35,
        brightness: 1,
        focalX: 0,
        focalY: 0,
      ),
    );
    AppBackgroundService.notifier.value = AppBackgroundConfig.defaults;
    await AppBackgroundService.load();

    expect(AppBackgroundService.current.imageOpacity, closeTo(0.45, 0.0001));
    expect(AppBackgroundService.current.frostOpacity, closeTo(0.35, 0.0001));
    expect(
      AppBackgroundService.current.sourceLocalImagePath,
      '/tmp/original.png',
    );
  });

  test('derive adapts dark theme surfaces with dark frost and imageOpacity', () {
    const config = AppBackgroundConfig(
      enabled: true,
      sourceType: AppBackgroundSourceType.remote,
      localImagePath: '',
      remoteImageUrl: 'https://example.com/bright.jpg',
      imageOpacity: 0.3,
      blurSigma: 8,
      frostOpacity: 0.25,
      brightness: 1,
      focalX: 0,
      focalY: 0,
    );

    final darkThemeLowOpacity = AppBackgroundVisualProfile.derive(
      config: config,
      sampledImageLuminance: 0.95,
      surfaceBrightness: Brightness.dark,
    );
    expect(darkThemeLowOpacity.usesLightText, isTrue);

    final darkThemeFullBright = AppBackgroundVisualProfile.derive(
      config: config.copyWith(imageOpacity: 1.0, frostOpacity: 0.0),
      sampledImageLuminance: 0.95,
      surfaceBrightness: Brightness.dark,
    );
    expect(darkThemeFullBright.usesLightText, isFalse);
  });
}
