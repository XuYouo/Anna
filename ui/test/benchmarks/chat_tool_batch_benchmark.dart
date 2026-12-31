// Run explicitly with flutter test --no-pub -r expanded test/benchmarks/chat_tool_batch_benchmark.dart.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ui/chat/messages/observable_chat_message_list.dart';
import 'package:ui/chat/timeline/chat_message_list.dart';
import 'package:ui/chat/timeline/chat_timeline_layout.dart';
import 'package:ui/l10n/generated/app_localizations.dart';

import '../chat/trace_fixture.dart';

const calls = int.fromEnvironment('CALLS', defaultValue: 1000);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  for (final platform in [TargetPlatform.macOS, TargetPlatform.android]) {
    testWidgets('consecutive tool calls on ${platform.name}', (tester) async {
      final rows = ObservableChatMessageList()
        ..addAll(interleavedTrace(calls).where((m) => m.type == 2));
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      addTearDown(rows.dispose);
      final layoutSamples = <int>[];
      final watch = Stopwatch();
      for (var i = 0; i < 12; i++) {
        watch
          ..reset()
          ..start();
        final layout = ChatTimelineLayout(
          rows,
          activeTaskIds: const {'run'},
          agentId: null,
          hideToolCards: false,
          useAcpPresentation: true,
          desktop: platform == TargetPlatform.macOS,
        );
        watch.stop();
        expect(layout.rows, hasLength(1));
        if (i >= 2) layoutSamples.add(watch.elapsedMicroseconds);
      }
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: platform),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: ChatMessageList(
              messages: rows,
              scrollController: scroll,
              activeAgentTurnIds: const {'run'},
              useAcpPresentation: true,
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 32));
      final samples = <int>[];
      for (var i = 0; i < 12; i++) {
        watch
          ..reset()
          ..start();
        rows[0] = rows[0].copyWith(
          content: {
            'cardData': {
              ...rows.first.cardData!,
              'toolTitle': 'Reading $i',
              'status': 'running',
              'terminalOutput': 'Line $i',
            },
          },
        );
        await tester.pump(const Duration(milliseconds: 16));
        watch.stop();
        if (i >= 2) samples.add(watch.elapsedMicroseconds);
      }
      layoutSamples.sort();
      samples.sort();
      expect(
        find.textContaining('Reading 11', findRichText: true),
        findsWidgets,
      );
      stdout.writeln(
        'TRACE_BENCH ${jsonEncode({'case': 'batch-${platform.name}', 'calls': calls, 'layoutUs': (layoutSamples[4] + layoutSamples[5]) ~/ 2, 'medianUpdateUs': (samples[4] + samples[5]) ~/ 2})}',
      );
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
