import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:speech_to_text/speech_to_text.dart';
import 'package:ui/desktop/shell/desktop_dictation.dart';

/// One native recognizer per macOS window. Permission prompts are deferred
/// until the user taps the microphone. Never fall back to network recognition.
class MacDictation implements DesktopDictation {
  MacDictation({SpeechToText? speech}) : _speech = speech ?? SpeechToText();

  final SpeechToText _speech;
  Completer<String?>? _active;
  String? _lastWords;
  bool _listening = false;
  String? _failure;
  Timer? _finalWait;

  void _finish([String? error]) {
    final current = _active;
    if (current == null || current.isCompleted) return;
    _failure = error;
    current.complete(_lastWords);
  }

  @override
  Future<String?> listen(String locale, ValueChanged<String> onPreview) async {
    if (_active != null) throw StateError('请先结束正在进行的听写');
    final current = _active = Completer<String?>();
    _lastWords = null;
    _failure = null;
    try {
      final granted = await _speech.initialize(
        onStatus: (status) {
          if (status == SpeechToText.doneStatus) _finish();
        },
        onError: (error) => _finish(switch (error.errorMsg) {
          'error_permission' => '请在系统设置中允许 Anna 使用麦克风和语音识别',
          'error_no_match' || 'error_speech_timeout' => '没有听清，请重试',
          _ => '听写失败，请检查麦克风和本机听写语言',
        }),
      );
      if (current.isCompleted) return null;
      if (!granted) throw StateError('请在系统设置中允许 Anna 使用麦克风和语音识别');
      _listening = true;
      await _speech.listen(
        listenOptions: SpeechListenOptions(
          localeId: locale,
          onDevice: true,
          listenMode: ListenMode.dictation,
          listenFor: const Duration(seconds: 55),
          autoPunctuation: true,
        ),
        onResult: (result) {
          if (_active != current || current.isCompleted) return;
          final words = result.recognizedWords.trim();
          if (words.isNotEmpty) {
            _lastWords = words;
            onPreview(words);
          }
          if (result.finalResult) _finish();
        },
      );
      final value = await current.future.timeout(
        const Duration(minutes: 1),
        onTimeout: () => _lastWords,
      );
      if (_failure != null && value == null) throw StateError(_failure!);
      return value;
    } on ListenFailedException {
      throw StateError('无法启动本机听写，请检查麦克风并在系统设置中启用对应的听写语言');
    } finally {
      _finalWait?.cancel();
      if (_listening) {
        _listening = false;
        try {
          await _speech.cancel();
        } catch (_) {
          // The operating system may already have released the audio device.
        }
      }
      _active = null;
    }
  }

  @override
  Future<void> stop({bool cancel = false}) async {
    if (_active == null || _active!.isCompleted) return;
    if (cancel || !_listening) {
      _lastWords = null;
      _finish();
      return;
    }
    _finalWait?.cancel();
    _finalWait = Timer(const Duration(seconds: 2), _finish);
    try {
      await _speech.stop();
    } catch (_) {
      _finish('未能完成本机听写');
    }
  }
}
