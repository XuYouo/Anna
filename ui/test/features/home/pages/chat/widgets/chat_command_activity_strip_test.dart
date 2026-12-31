import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ui/features/home/pages/chat/widgets/chat_command_activity_strip.dart';
import 'package:ui/chat/cards/tool_card_detail_gesture_gate.dart';
import 'package:ui/l10n/legacy_text_localizer.dart';

void main() {
  setUp(() {
    LegacyTextLocalizer.setResolvedLocale(const Locale('zh'));
  });

  tearDown(() {
    LegacyTextLocalizer.clearResolvedLocale();
  });

  testWidgets('command strip renders all commands without expand toggle', (
    tester,
  ) async {
    Map<String, dynamic>? selectedCommand;
    final commands = [
      {
        'cardId': 'slash-command-compact',
        'toolTitle': '/compact',
        'toolType': 'command',
        'toolTypeLabel': '上下文',
        'status': 'running',
        'statusLabel': '命令',
        'summary': '手动压缩',
      },
      {
        'cardId': 'slash-command-effort',
        'toolTitle': '/effort',
        'toolType': 'command',
        'toolTypeLabel': '思考',
        'status': 'success',
        'statusLabel': 'low',
        'controlType': 'effortSlider',
        'effortOptions': const ['no', 'low', 'high', 'xhigh', 'max'],
        'selectedEffort': 'low',
      },
    ];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ChatCommandActivityStrip(
            commands: commands,
            onSelectCommand: (command) => selectedCommand = command,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('compact'), findsOneWidget);
    expect(find.text('effort'), findsOneWidget);
    expect(
      find.byKey(
        const ValueKey<String>(
          '$kChatCommandEffortSliderKeyPrefix-slash-command-effort',
        ),
      ),
      findsOneWidget,
    );
    expect(find.text('xhigh'), findsOneWidget);
    expect(find.text('max'), findsOneWidget);
    expect(find.text('low'), findsOneWidget);
    expect(find.text('设置思考强度'), findsNothing);
    expect(
      find.byKey(const ValueKey('chat-tool-activity-toggle')),
      findsNothing,
    );

    expect(
      tester.getCenter(find.text('xhigh')).dx,
      lessThan(tester.getCenter(find.text('max')).dx),
    );

    await tester.tap(find.text('xhigh'));
    await tester.pumpAndSettle();

    expect(selectedCommand?['toolTitle'], 'xhigh');
  });

  testWidgets('command toggle activates once and fits a narrow command panel', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    Map<String, dynamic>? selectedCommand;
    var selectionCount = 0;
    final commands = [
      {
        'cardId': 'slash-command-agent-model',
        'toolTitle': '/model',
        'toolType': 'command',
        'toolTypeLabel': '模型',
        'status': 'running',
        'statusLabel': '命令',
        'summary': '选择 Codex 模型',
      },
      {
        'cardId': 'slash-command-agent-plan',
        'toolTitle': '/plan',
        'toolType': 'command',
        'toolTypeLabel': '计划',
        'status': 'success',
        'statusLabel': '已选',
        'summary': '当前已启用 Plan 模式',
        'isToggle': true,
        'toggleValue': true,
      },
    ];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ChatCommandActivityStrip(
            commands: commands,
            onSelectCommand: (command) {
              selectionCount++;
              selectedCommand = command;
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final planToggleKey = ValueKey<String>(
      '$kChatCommandToggleKeyPrefix-slash-command-agent-plan',
    );
    expect(find.byKey(planToggleKey), findsOneWidget);
    expect(find.text('/chat'), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(planToggleKey));
    await tester.pumpAndSettle();

    expect(selectedCommand?['toolTitle'], '/plan');
    expect(selectionCount, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('scrolling a long command list releases the gesture gate', (
    tester,
  ) async {
    final commands = List.generate(
      12,
      (index) => {
        'toolType': 'command',
        'toolTitle': '/command-$index',
        'summary': 'Command $index',
      },
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ChatCommandActivityStrip(
            commands: commands,
            onSelectCommand: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final panel = find.byKey(kCommandListKey);
    final gesture = await tester.startGesture(tester.getCenter(panel));
    await tester.pump();
    expect(ToolCardDetailGestureGate.hasActivePointers, isTrue);
    await gesture.moveBy(const Offset(0, 80));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(ToolCardDetailGestureGate.hasActivePointers, isFalse);
    expect(tester.takeException(), isNull);
  });
}
