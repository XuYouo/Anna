// Explicit file benchmark. Run separately from other tests and builds.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ui/desktop/desktop_storage.dart';
import 'package:ui/models/chat_message_model.dart';

const _rows = int.fromEnvironment('ROWS', defaultValue: 4096);

/// The largest interval between main-isolate ticks approximates how long a
/// queued input might wait. Also include work before the first / after the
/// last tick, even if the operation never yielded.
Future<T> _measure<T>(String label, Future<T> Function() operation) async {
  final rssBefore = ProcessInfo.currentRss;
  final maxRssBefore = ProcessInfo.maxRss;
  final watch = Stopwatch()..start();
  var last = 0;
  var gap = 0;
  void tick() {
    final now = watch.elapsedMicroseconds;
    if (now - last > gap) gap = now - last;
    last = now;
  }

  final timer = Timer.periodic(const Duration(milliseconds: 1), (_) => tick());
  try {
    return await operation();
  } finally {
    timer.cancel();
    watch.stop();
    tick();
    final sample = {
      'case': label,
      'rows': _rows,
      'elapsedUs': last,
      'maxTickGapUs': gap,
      'rssBeforeBytes': rssBefore,
      'rssAfterBytes': ProcessInfo.currentRss,
      'maxRssBeforeBytes': maxRssBefore,
      'processMaxRssBytes': ProcessInfo.maxRss,
    };
    stdout.writeln('TRACE_BENCH ${jsonEncode(sample)}');
  }
}

void main() {
  test('long desktop transcript survives a full disk round trip', () async {
    final dir = await Directory.systemTemp.createTemp('omni-history-bench-');
    addTearDown(() => dir.delete(recursive: true));
    final store = ConversationHistoryFileStore(dir.path);
    final messages = List.generate(
      _rows,
      (i) => ChatMessageModel.cardMessage(
        {
          'type': 'agent_tool_summary',
          'toolCallId': 'call-$i',
          'terminalOutput': '执行 $i\n${"result " * 512}',
        },
        id: 'message-$i',
        streamMeta: {'runId': 'run', 'entrySeq': _rows - i},
      ),
    );
    await _measure('write', () => store.writeSnapshot('thread', messages));
    final data = await _measure('read', () => store.read('thread'));
    expect(data, hasLength(_rows));
    expect(data.first.toJson(), equals(messages.first.toJson()));
    expect(data.last.toJson(), equals(messages.last.toJson()));
  });
}
