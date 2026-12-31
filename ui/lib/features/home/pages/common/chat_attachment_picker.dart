import 'package:android_file_picker/android_file_picker.dart';
import 'package:file_picker/file_picker.dart';
import 'package:ui/chat/composer/chat_input_area.dart';
import 'package:ui/chat/messages/chat_attachments.dart';
import 'package:ui/services/screen_dialog_service.dart';

/// Keep picker sources intact; the native ACP boundary copies document URIs.
/// Size is optional metadata and must not cause file I/O during selection.
({String path, int? size})? pickedAttachmentMetadata(PlatformFile file) {
  final localPath = file.path;
  final uri = file is AndroidPlatformFile
      ? file.safHandle?.uri ?? file.uri
      : file.uri;
  final source = localPath != null && localPath.isNotEmpty
      ? localPath
      : uri.scheme == 'content'
      ? uri.toString()
      : null;
  if (source == null || source.isEmpty) return null;
  final size = file.lengthSync();
  return (path: source, size: size != null && size > 0 ? size : null);
}

/// Only the floating command window needs to yield to an external picker.
Future<List<PlatformFile>> pickChatAttachments({
  FileType type = FileType.any,
  bool fromOverlay = false,
}) async {
  final hidden =
      fromOverlay && await ScreenDialogService.hideForExternalActivity();
  try {
    if (hidden) await Future<void>.delayed(const Duration(milliseconds: 80));
    return await FilePicker.pickFiles(type: type);
  } finally {
    if (hidden) {
      await Future<void>.delayed(const Duration(milliseconds: 120));
      await ScreenDialogService.restoreAfterExternalActivity();
    }
  }
}

void addPickedChatAttachments(
  List<ChatInputAttachment> pending,
  Iterable<PlatformFile> files,
) {
  final paths = {for (final item in pending) item.path};
  for (final file in files) {
    final metadata = pickedAttachmentMetadata(file);
    if (metadata == null || !paths.add(metadata.path)) continue;
    final path = metadata.path;
    final name = file.name.trim();
    final mimeType = chatAttachmentMimeType(
      name.isEmpty ? path : name,
      extension: file.extension,
    );
    pending.add(
      ChatInputAttachment(
        id: '${path}_${DateTime.now().microsecondsSinceEpoch}',
        name: name.isEmpty ? chatAttachmentFileName(path) : name,
        path: path,
        size: metadata.size,
        mimeType: mimeType,
        isImage: isChatImagePath(path, mimeType: mimeType),
      ),
    );
  }
}
