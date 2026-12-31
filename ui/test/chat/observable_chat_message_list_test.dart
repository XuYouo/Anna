import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:ui/chat/messages/observable_chat_message_list.dart';
import 'package:ui/models/chat_message_model.dart';

ChatMessageModel _message(String id, [String? text]) =>
    ChatMessageModel.assistantMessage(text ?? id, id: id);

void main() {
  late ObservableChatMessageList rows;
  setUp(() => rows = ObservableChatMessageList());
  tearDown(() => rows.dispose());

  test('batched usage survives subsequent transcript-only notifications', () {
    rows.add(_message('response'));
    expect(rows.lastMutationAffectsPageChrome, isFalse);
    rows.addAll([
      rows.single.copyWith(turnUsage: {'totalTokens': 101}),
    ]);
    final changed = rows.lastMutationRevision;
    expect(rows.lastMutationAffectsPageChrome, isTrue);
    rows[0] = rows.single.copyWith(content: {'text': 'next'});
    expect(rows.lastMutationAffectsPageChrome, isFalse);
    expect(rows.pageChromeRevision, changed);
    expect(rows.lastMutationRevision, greaterThan(changed));
  });

  test('invalid positions cannot replace an existing row by id', () {
    rows.add(_message('a'));
    expect(() => rows.insert(2, _message('a', 'invalid')), throwsRangeError);
    expect(() => rows.insertAll(-1, const []), throwsRangeError);
    expect(rows.single.text, 'a');
  });

  test('mixed paging, replay and edits keep the slot and newest value', () {
    rows.addAll([_message('b'), _message('d')]);
    final notifier = rows.listenableAt(1);
    final events = <String?>[];
    rows.addListener(() => events.add(rows.lastContentMessageId));
    rows.insertAll(1, [
      _message('d', 'old'),
      _message('c'),
      _message('d', 'new'),
    ]);
    rows.insert(0, _message('a'));
    rows.addAll([_message('e'), _message('e', 'updated')]);
    expect(rows.map((m) => m.id), ['a', 'b', 'c', 'd', 'e']);
    expect(rows.messageById('e')!.text, 'updated');
    expect(rows.listenableAt(3), same(notifier));
    expect(notifier.value.text, 'new');
    final revision = rows.structureRevision;
    rows[3] = rows[3].copyWith(content: {'text': 'delta'});
    rows.insertAll(0, [rows[3], rows[0]]);
    expect(rows.structureRevision, revision);
    expect(events, [null, null, null, 'd', null]);
    expect(notifier.value.text, 'delta');
    rows.removeRange(0, 3);
    expect(rows.listenableAt(0), same(notifier));
    expect(rows.messageById('a'), isNull);
    rows[0] = _message('changed');
    expect(rows.messageById('d'), isNull);
    expect(rows.indexOfId('changed'), 0);
    rows.replaceAllMessages([rows.last, rows.first, _message('e', 'last')]);
    expect(rows.map((m) => m.text), ['last', 'changed']);
    expect(rows.messageById('e'), same(rows.first));
  });

  test('mixed mutations agree with a newest-first reference list', () {
    final random = Random(713);
    final expected = <ChatMessageModel>[];
    for (var i = 0; i < 600; i++) {
      final n = expected.length;
      final item = _message('m-$i');
      switch (n == 0 ? 0 : random.nextInt(9)) {
        case 0:
          rows.insert(0, item);
          expected.insert(0, item);
        case 1:
          final index = random.nextInt(n + 1);
          final batch = [item, _message('extra-$i')];
          rows.insertAll(index, batch);
          expected.insertAll(index, batch);
        case 2:
          final index = random.nextInt(n);
          final updated = expected[index].copyWith(
            content: {'text': 'update-$i'},
          );
          rows.insert(0, updated);
          expected[index] = updated;
        case 3:
          final index = random.nextInt(n);
          expect(rows.removeAt(index), same(expected.removeAt(index)));
        case 4:
          final index = random.nextInt(n);
          rows[index] = item;
          expected[index] = item;
        case 5:
          final index = random.nextInt(n);
          final end = index + random.nextInt(n - index + 1);
          rows.removeRange(index, end);
          expected.removeRange(index, end);
        case 6:
          rows.add(item);
          expected.add(item);
        case 7:
          final target = expected[random.nextInt(n)];
          rows.removeWhere((m) => identical(m, target));
          expected.remove(target);
        case 8:
          final length = random.nextInt(n + 1);
          rows.length = length;
          expected.length = length;
      }
      expect(rows, orderedEquals(expected));
      for (var j = 0; j < expected.length; j++) {
        expect(rows.indexOfId(expected[j].id), j);
        expect(rows.messageById(expected[j].id), same(expected[j]));
      }
    }
  });

  test(
    'stable stream positions stay cached until ordering or grouping changes',
    () {
      rows.add(
        ChatMessageModel.cardMessage(
          {'type': 'agent_tool_summary', 'status': 'running'},
          id: 'tool',
          streamMeta: {'seq': 1, 'runId': 'r'},
        ),
      );
      final revision = rows.structureRevision;
      rows[0] = rows[0].copyWith(streamMeta: {'seq': 2, 'runId': 'r'});
      expect(rows.structureRevision, revision);
      rows[0] = rows[0].copyWith(
        content: {
          'cardData': {...rows[0].cardData!, 'imageUrl': 'file:///image.png'},
        },
      );
      expect(rows.structureRevision, revision + 1);
      rows[0] = rows[0].copyWith(streamMeta: {'entrySeq': 2, 'runId': 'r'});
      rows[0] = rows[0].copyWith(
        streamMeta: {'entrySeq': 2, 'runId': 'r', 'isFinal': true},
      );
      rows[0] = rows[0].copyWith(
        streamMeta: {...rows[0].streamMeta!, 'seq': 10},
      );
      expect(rows.structureRevision, revision + 4);
    },
  );
}
