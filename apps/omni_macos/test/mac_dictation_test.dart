import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omni_macos/mac_dictation.dart';
import 'package:speech_to_text/speech_recognition_result.dart';
import 'package:speech_to_text/speech_to_text.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const channel = MethodChannel('plugin.csdcorp.com/speech_to_text');
  late MacDictation dictation;
  final calls = <MethodCall>[];

  setUp(() {
    calls.clear();
    dictation = MacDictation(speech: SpeechToText.withMethodChannel());
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return true;
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    messenger.setMessageHandler(channel.name, null);
  });

  Future<void> result(String words, ResultType type) async {
    final body = SpeechRecognitionResult([
      SpeechRecognitionWords(words, null, 0.9),
    ], type.value);
    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(
        MethodCall('textRecognition', jsonEncode(body.toJson())),
      ),
      null,
    );
  }

  test('本机听写按需授权、限定在设备端、可连续使用并取消', () async {
    expect(calls, isEmpty);
    final partials = <String>[];
    final text = dictation.listen('zh_CN', partials.add);
    await Future<void>.delayed(Duration.zero);
    final options =
        calls.singleWhere((c) => c.method == 'listen').arguments as Map;
    expect(options['onDevice'], true);
    expect(options['listenMode'], ListenMode.dictation.index);
    expect(options['localeId'], 'zh_CN');
    await result('第一', ResultType.partial);
    expect(partials, ['第一']);
    await dictation.stop();
    await result('第一条草稿', ResultType.finalResult);
    expect(await text, '第一条草稿');
    final next = dictation.listen('en_US', partials.add);
    await Future<void>.delayed(Duration.zero);
    await result('cancel this', ResultType.partial);
    await dictation.stop(cancel: true);
    expect(await next, isNull);
    expect(calls.where((c) => c.method == 'initialize'), hasLength(1));
    expect(calls.where((c) => c.method == 'cancel'), isNotEmpty);
  });

  test('授权弹窗期间切走不再启动录音，授权失败可重试', () async {
    final response = Completer<bool>();
    var attempt = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'initialize') {
        if (++attempt == 1) return false;
        return response.future;
      }
      return true;
    });
    await expectLater(dictation.listen('zh_CN', (_) {}), throwsStateError);
    final next = dictation.listen('zh_CN', (_) {});
    await dictation.stop(cancel: true);
    response.complete(true);
    expect(await next, isNull);
    expect(calls.map((c) => c.method), ['initialize', 'initialize']);
  });

  test('本机识别不可用不会降级联网，随后可再次尝试', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'listen') {
        throw PlatformException(code: 'onDeviceError', message: 'unavailable');
      }
      return true;
    });
    for (var i = 0; i < 2; i++) {
      await expectLater(dictation.listen('zh_CN', (_) {}), throwsStateError);
    }
    final listens = calls.where((call) => call.method == 'listen');
    expect(listens, hasLength(2));
    expect(listens.every((call) => call.arguments['onDevice'] == true), isTrue);
  });
}
