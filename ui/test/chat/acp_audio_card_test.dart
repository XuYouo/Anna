import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ui/chat/cards/acp_audio_card.dart';

void main() {
  testWidgets(
    'inline audio is decoded on demand and recycled rows forget failures',
    (tester) async {
      Widget card(String data, String title) => MaterialApp(
        home: Scaffold(
          body: AcpAudioCard(
            cardData: {
              'audioDataUrl': 'data:audio/mpeg;base64,$data',
              'title': title,
            },
          ),
        ),
      );
      await tester.pumpWidget(card('!!!', 'first'));
      expect(find.text('first'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      await tester.tap(find.byIcon(Icons.play_circle_outline));
      await tester.pump();
      expect(find.text('first（无法播放）'), findsOneWidget);
      await tester.pumpWidget(card('!!!', 'renamed'));
      expect(find.text('renamed（无法播放）'), findsOneWidget);
      await tester.pumpWidget(card('YQ==', 'replacement'));
      expect(find.text('replacement'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    },
  );
}
