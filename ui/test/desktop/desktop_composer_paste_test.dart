import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ui/desktop/desktop_host_channel.dart';
import 'package:ui/desktop/desktop_models.dart';
import 'package:ui/desktop/desktop_theme.dart';
import 'package:ui/desktop/desktop_window_chrome.dart';
import 'package:ui/desktop/shell/desktop_composer.dart';

void main() {
  final field = find.byKey(const ValueKey('desktop-composer-field'));
  final other = find.byKey(const ValueKey('other-field'));
  late List<DesktopAttachment> added;
  late Future<List<String>?> Function() readImages;
  late int requests;
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;

  setUp(() {
    added = [];
    requests = 0;
    readImages = () async => ['/cache/paste.png'];
    messenger.setMockMethodCallHandler(desktopHostChannel, (call) async {
      if (call.method != 'readClipboardImages') return null;
      requests++;
      return readImages();
    });
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') return {'text': '粘贴'};
      if (call.method == 'Clipboard.hasStrings') return {'value': true};
      return null;
    });
    DesktopWindowChrome.instance;
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(desktopHostChannel, null);
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
  });

  Widget build(String id) => MaterialApp(
    theme: desktopThemeData(Brightness.light),
    home: Scaffold(
      body: Column(
        children: [
          const TextField(key: ValueKey('other-field')),
          Expanded(
            child: DesktopComposer(
              conversationId: id,
              initialDraft: 'ab',
              onDraftChanged: (_) {},
              attachments: const [],
              onAddAttachments: () {},
              onRemoveAttachment: (_) {},
              onPasteImages: added.addAll,
              busy: false,
              sending: false,
              onSend: () => fail('paste must not send'),
              onCancel: () {},
              sendWithEnter: true,
              cwd: '',
            ),
          ),
        ],
      ),
    ),
  );

  Future<void> paste(WidgetTester tester) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pump();
  }

  Future<bool> menu(WidgetTester tester) async {
    const codec = StandardMethodCodec();
    final response = Completer<bool>();
    await messenger.handlePlatformMessage(
      desktopHostChannel.name,
      codec.encodeMethodCall(const MethodCall('pasteFromMenu')),
      (value) => response.complete(codec.decodeEnvelope(value!) as bool),
    );
    await tester.pump();
    return response.future;
  }

  testWidgets('⌘V 和编辑菜单添加截图或多张访达图片，保持文字和选区', (tester) async {
    await tester.pumpWidget(build('home'));
    await tester.showKeyboard(field);
    final controller = tester.widget<TextField>(field).controller!;
    controller.selection = const TextSelection(baseOffset: 0, extentOffset: 1);
    final before = controller.value;
    await paste(tester);
    expect(added.single.path, '/cache/paste.png');
    readImages = () async => ['/a.JPG', '/b.webp', '/a.JPG', '/c.txt', 'x.jpg'];
    expect(await menu(tester), isTrue);
    expect(added.map((item) => item.path), [
      '/cache/paste.png',
      '/a.JPG',
      '/b.webp',
    ]);
    expect(controller.value, before);
    expect(requests, 2);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('常规文字粘贴替换选区，其他文本框不查询图片', (tester) async {
    readImages = () async => null;
    await tester.pumpWidget(build('main'));
    await tester.showKeyboard(field);
    final controller = tester.widget<TextField>(field).controller!;
    controller.selection = const TextSelection(baseOffset: 0, extentOffset: 1);
    await paste(tester);
    expect(controller.text, '粘贴b');
    await tester.showKeyboard(other);
    expect(await menu(tester), isFalse);
    await paste(tester);
    expect(find.text('粘贴'), findsOneWidget);
    expect(added, isEmpty);
    expect(requests, 1);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('输入法组词期间不读图片，切换会话后忽略延迟的图片', (tester) async {
    await tester.pumpWidget(build('main'));
    await tester.showKeyboard(field);
    final controller = tester.widget<TextField>(field).controller!;
    controller.value = const TextEditingValue(
      text: 'ni',
      composing: TextRange(start: 0, end: 2),
      selection: TextSelection.collapsed(offset: 2),
    );
    await paste(tester);
    expect(requests, 0);
    controller.clearComposing();
    final pending = Completer<List<String>?>();
    readImages = () => pending.future;
    await paste(tester);
    expect(requests, 1);
    await tester.pumpWidget(build('second'));
    pending.complete(['/a.png']);
    await tester.pump();
    expect(added, isEmpty);
    expect(controller.text, 'ab');
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
}
