import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ui/chat/messages/chat_link_previews.dart';
import 'package:ui/chat/messages/observable_chat_message_list.dart';
import 'package:ui/models/chat_message_model.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('cn.com.omnimind.bot/AssistCoreEvent');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const a = 'https://example.com/a';
  const b = 'https://example.com/b';
  late ObservableChatMessageList rows;
  late bool visible;
  late int saved;
  setUp(() {
    visible = true;
    saved = 0;
    rows = ObservableChatMessageList()
      ..add(ChatMessageModel.userMessage(a, id: 'target'));
  });

  tearDown(() {
    rows.dispose();
    messenger.setMockMethodCallHandler(channel, null);
  });

  Future<void> sync() => syncChatLinkPreviews(
    messageId: 'target',
    currentMessages: () => visible ? rows : null,
    replace: (index, message) => rows[index] = message,
    persist: () async {
      saved++;
    },
  );
  List getPreviews() =>
      rows.messageById('target')!.content!['linkPreviews'] as List;

  test(
    'an edit during parsing is reconciled against the new message',
    () async {
      final parsed = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        final text = call.arguments['text'] as String;
        parsed.add(text);
        if (text == a) rows[0] = ChatMessageModel.userMessage(b, id: 'target');
        return [
          {'url': text, 'title': text, 'status': 'ready'},
        ];
      });
      await sync();
      expect(parsed, [a, b]);
      expect(rows.first.text, b);
      expect(getPreviews().single['title'], b);
      expect(saved, 1);
    },
  );

  test(
    'out-of-order previews keep both results after the index changes',
    () async {
      rows[0] = ChatMessageModel.userMessage('$a $b', id: 'target');
      final gate = Completer<void>();
      final second = Completer<void>();
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'reconcileChatLinkPreviews') {
          return [
            for (final url in [a, b]) {'url': url, 'status': 'loading'},
          ];
        }
        final url = call.arguments['url'];
        if (url == a) {
          await gate.future;
        } else {
          second.complete();
        }
        return {'url': url, 'title': url, 'status': 'ready'};
      });
      final done = sync();
      await second.future;
      await Future<void>.delayed(Duration.zero);
      expect(getPreviews().last['status'], 'ready');
      rows.insert(
        0,
        ChatMessageModel.assistantMessage('inserted', id: 'later'),
      );
      gate.complete();
      await done;
      expect(rows.first.content?['linkPreviews'], isNull);
      expect(getPreviews().map((p) => p['title']), [a, b]);
      expect(saved, 2);
    },
  );

  for (final action in ['switch', 'edit', 'remove']) {
    test('a delayed link result cannot overwrite a $action', () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'reconcileChatLinkPreviews') {
          return [
            {'url': a, 'status': 'loading'},
          ];
        }
        switch (action) {
          case 'switch':
            visible = false;
          case 'edit':
            rows[0] = rows[0].copyWith(
              content: {...?rows[0].content, 'text': b},
            );
          case 'remove':
            rows.clear();
        }
        return {'url': a, 'title': 'obsolete', 'status': 'ready'};
      });
      await sync();
      expect(saved, 0);
      if (action == 'edit') expect(rows.first.text, b);
      if (rows.isNotEmpty) expect(getPreviews().single['status'], 'loading');
    });
  }
}
