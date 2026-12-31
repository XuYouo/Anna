import 'package:flutter_test/flutter_test.dart';
import 'package:ui/chat/messages/chat_attachments.dart';

void main() {
  test('image-only sends keep empty text and exclude archived results', () {
    final image = {'path': 'content://documents/13', 'mimeType': 'image/png'};
    final prompt = buildChatPromptContent('', [
      image,
      {
        'path': '/previous/trace.json',
        'historyPayloadOffloaded': true,
        'promptPath': '/previous/trace.json',
      },
    ]);
    expect(prompt.text, isEmpty);
    expect(prompt.attachments, [image]);
  });

  test('workspace hints keep reference-only files out of the upload', () {
    for (final send in [false, 'false']) {
      final file = {
        'name': 'notes.md',
        'path': '/local/notes.md',
        'workspacePath': 'workspace/notes.md',
        'sendToModel': send,
      };
      final chat = buildChatPromptContent('read', [file]);
      expect(chat.attachments, isEmpty);
      expect(
        chat.text,
        'read\n已添加到 workspace，可通过以下路径读取：\n'
        '- notes.md: workspace/notes.md',
      );
      final task = buildChatPromptContent('read', [
        file,
      ], includeWorkspaceReferences: true);
      expect(task.text, chat.text);
      expect(task.attachments, [file]);
    }
  });

  test('overlay exposes only explicit prompt paths', () {
    final prompt = buildChatPromptContent('look', [
      {'name': 'image.png', 'workspacePath': '/private/image.png'},
      {
        'path': r'C:\tmp\notes.txt',
        'promptPath': 'workspace/notes.txt',
        'sendToModel': false,
      },
    ], explicitPathsOnly: true);
    expect(
      prompt.text,
      'look\n已添加到 workspace，可通过以下路径读取：\n'
      '- notes.txt: workspace/notes.txt',
    );
    expect(prompt.attachments.single['name'], 'image.png');
  });

  test(
    'complete history records are display files, not prompt attachments',
    () {
      final attachments = buildAgentRuntimeAttachmentsFromMessageContent({
        'attachments': [
          {'name': 'original.txt', 'path': '/workspace/original.txt'},
          {
            'name': 'complete.json',
            'path': '/workspace/complete.json',
            'historyPayloadOffloaded': true,
          },
        ],
      });

      expect(attachments.single['name'], 'original.txt');
    },
  );

  test('keeps local image attachments path-only for native agent runtime', () {
    final attachments = buildAgentRuntimeAttachmentsFromMessageContent({
      'attachments': [
        {
          'name': 'shot.png',
          'path': '/tmp/shot.png',
          'mimeType': 'image/png',
          'isImage': true,
        },
      ],
    });

    expect(attachments, hasLength(1));
    expect(attachments.single['path'], '/tmp/shot.png');
    expect(attachments.single.containsKey('dataUrl'), isFalse);
  });

  test('preserves existing remote url and compact dataUrl payloads', () {
    final attachments = buildAgentRuntimeAttachmentsFromMessageContent({
      'attachments': [
        {
          'name': 'remote.png',
          'url': 'https://example.com/remote.png',
          'mimeType': 'image/png',
          'isImage': true,
        },
        {
          'name': 'inline.png',
          'dataUrl': 'data:image/png;base64,AAAA',
          'mimeType': 'image/png',
          'isImage': true,
        },
      ],
    });

    expect(attachments, hasLength(2));
    expect(attachments[0]['url'], 'https://example.com/remote.png');
    expect(attachments[1]['dataUrl'], 'data:image/png;base64,AAAA');
  });
}
