import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ui/features/home/pages/command_overlay/widgets/cards/deep_thinking_card.dart';
import 'package:ui/l10n/legacy_text_localizer.dart';
import 'package:ui/theme/app_theme.dart';
import 'package:ui/widgets/omnibot_markdown_body.dart';
import 'package:ui/widgets/streaming_text.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    LegacyTextLocalizer.setResolvedLocale(const Locale('zh'));
  });
  tearDown(LegacyTextLocalizer.clearResolvedLocale);

  testWidgets('桌面思考中与结束后均渲染 Markdown，原位追加并可选择', (tester) async {
    Widget card(String text, {bool complete = false}) => MaterialApp(
      theme: AppTheme.darkTheme.copyWith(platform: TargetPlatform.macOS),
      home: Scaffold(
        body: DeepThinkingCard(
          thinkingText: text,
          isLoading: !complete,
          stage: complete ? 4 : 2,
          autoCollapseOnComplete: false,
          showStatusAvatar: false,
          isCollapsible: true,
        ),
      ),
    );
    const first = '## 核实计划\n- **确认** 输入\n- 检查 `demo`';
    await tester.pumpWidget(card(first));
    Future<void> reveal() async {
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }
    }

    await reveal();
    final stream = find.byType(StreamingText);
    final body = find.byType(OmnibotMarkdownBody);
    final state = tester.state(stream);
    expect(tester.widget<StreamingText>(stream).isFinal, isFalse);
    expect(tester.widget<StreamingText>(stream).selectable, isTrue);
    expect(tester.widget<OmnibotMarkdownBody>(body).data, first);
    expect(find.textContaining('## 核实计划', findRichText: true), findsNothing);
    expect(find.textContaining('核实计划', findRichText: true), findsWidgets);
    const update = '$first\n\n> 结论';
    await tester.pumpWidget(card(update, complete: true));
    await reveal();
    expect(tester.state(stream), same(state));
    expect(tester.widget<StreamingText>(stream).isFinal, isTrue);
    expect(tester.widget<OmnibotMarkdownBody>(body).data, update);
    expect(find.textContaining('结论', findRichText: true), findsWidgets);
    expect(tester.takeException(), isNull);
  });
}
