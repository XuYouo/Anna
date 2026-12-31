import 'package:android_file_picker/android_file_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ui/chat/composer/chat_input_area.dart';
import 'package:ui/features/home/pages/common/chat_attachment_picker.dart';

void main() {
  test('uses cached path and native size without accessing the file', () {
    final file = AndroidPlatformFile.fromMap({
      'name': 'report.pdf',
      'path': '/nonexistent/report.pdf',
      'size': 42,
      'safHandle': {'uri': 'content://documents/42', 'access': 'read'},
    });
    expect(pickedAttachmentMetadata(file), (
      path: Uri.file('/nonexistent/report.pdf').toFilePath(),
      size: 42,
    ));
  });

  test('preserves content URI when the picker has no cached path', () {
    final file = AndroidPlatformFile(
      name: 'report.pdf',
      uri: Uri.parse('content://documents/42'),
    );
    expect(file.path, isNull);
    expect(pickedAttachmentMetadata(file), (
      path: 'content://documents/42',
      size: null,
    ));
  });

  test('uses SAF handle when native payload has no local path', () {
    final file = AndroidPlatformFile.fromMap({
      'name': 'report.pdf',
      'uri': 'content://documents/42',
      'safHandle': {'uri': 'content://documents/42', 'access': 'read'},
    });
    expect(pickedAttachmentMetadata(file), (
      path: 'content://documents/42',
      size: null,
    ));
  });

  test('skips empty sources and keeps unknown sizes optional', () {
    expect(
      pickedAttachmentMetadata(
        AndroidPlatformFile(name: 'empty', uri: Uri.file('')),
      ),
      isNull,
    );
    expect(
      pickedAttachmentMetadata(
        AndroidPlatformFile(
          name: 'empty',
          uri: Uri.file('/empty'),
          bytesLength: 0,
        ),
      ),
      (path: Uri.file('/empty').toFilePath(), size: null),
    );
  });

  test(
    'picker deduplicates paths across selections and preserves URI metadata',
    () {
      final files = [
        AndroidPlatformFile(
          name: 'Image.PNG',
          uri: Uri.parse('content://documents/42'),
        ),
        AndroidPlatformFile(
          name: 'notes.md',
          uri: Uri.file('/tmp/notes.md'),
          bytesLength: 31,
        ),
      ];
      final pending = <ChatInputAttachment>[];
      addPickedChatAttachments(pending, [...files, files.first]);
      addPickedChatAttachments(pending, files);
      expect(pending, hasLength(2));
      expect(pending.first.name, 'Image.PNG');
      expect(pending.first.path, 'content://documents/42');
      expect(pending.first.mimeType, 'image/png');
      expect(pending.first.isImage, isTrue);
      expect(pending.last.mimeType, 'text/markdown');
      expect(pending.last.size, 31);
      expect(pending.last.isImage, isFalse);
    },
  );
}
