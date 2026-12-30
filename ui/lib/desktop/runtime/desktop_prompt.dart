part of 'desktop_runtime.dart';

String _desktopAttachmentExtension(String filename) {
  final index = filename.lastIndexOf('.');
  if (index <= 0 || index == filename.length - 1) return '';
  return filename.substring(index + 1).toLowerCase();
}

String? _desktopInlineImageMimeType(String filename) =>
    switch (_desktopAttachmentExtension(filename)) {
      'jpg' || 'jpeg' => 'image/jpeg',
      'png' => 'image/png',
      'gif' => 'image/gif',
      'webp' => 'image/webp',
      _ => null,
    };

String? _desktopAttachmentMimeType(String filename) =>
    switch (_desktopAttachmentExtension(filename)) {
      'jpg' || 'jpeg' => 'image/jpeg',
      'png' => 'image/png',
      'gif' => 'image/gif',
      'webp' => 'image/webp',
      'bmp' => 'image/bmp',
      'svg' => 'image/svg+xml',
      'heic' => 'image/heic',
      'heif' => 'image/heif',
      'tif' || 'tiff' => 'image/tiff',
      'pdf' => 'application/pdf',
      'json' => 'application/json',
      'md' || 'markdown' => 'text/markdown',
      'txt' || 'log' => 'text/plain',
      'csv' => 'text/csv',
      'html' || 'htm' => 'text/html',
      'xml' => 'application/xml',
      'yaml' || 'yml' => 'application/yaml',
      _ => null,
    };

/// Materialize user-selected files only when their turn is about to run.
/// Local history keeps the user's text and paths, never the base64 payload.
Future<List<acp.ContentBlock>> _promptBlocks({
  required String text,
  required String? context,
  required List<DesktopAttachment> attachments,
  required Map<String, dynamic> capabilities,
}) async {
  final blocks = <acp.ContentBlock>[
    if (context != null && context.trim().isNotEmpty)
      acp.TextContentBlock(text: context),
    if (text.trim().isNotEmpty) acp.TextContentBlock(text: text),
  ];
  final prompt =
      _normalizeStringKeyMap(capabilities['promptCapabilities']) ?? {};
  var remaining = 12 * 1024 * 1024;
  for (final attachment in attachments) {
    final file = File(attachment.path);
    final uri = file.absolute.uri.toString();
    final type = await FileSystemEntity.type(
      attachment.path,
      followLinks: false,
    );
    if (type == FileSystemEntityType.notFound) {
      throw StateError('附件不存在，已保留草稿：${attachment.name}');
    }
    int? fileSize;
    String? mimeType;
    if (type == FileSystemEntityType.file) {
      final size = await file.length();
      fileSize = size;
      mimeType = _desktopAttachmentMimeType(attachment.name);
      final inlineImageMime = _desktopInlineImageMimeType(attachment.name);
      if (inlineImageMime != null && prompt['image'] == true) {
        if (size > remaining) throw StateError('图片总大小超出 12 MB，请分批发送');
        final bytes = await file.readAsBytes();
        remaining -= bytes.length;
        if (remaining < 0) throw StateError('图片总大小超出 12 MB，请分批发送');
        blocks.add(
          acp.ImageContentBlock(
            data: base64Encode(bytes),
            mimeType: inlineImageMime,
            uri: uri,
          ),
        );
        continue;
      }
      if (inlineImageMime == null &&
          prompt['embeddedContext'] == true &&
          size <= 128 * 1024 &&
          size <= remaining) {
        try {
          final content = await file.readAsString();
          if (!content.contains('\x00')) {
            remaining -= size;
            blocks.add(
              acp.ResourceContentBlock(
                resource: acp.TextResourceContents(
                  uri: uri,
                  mimeType: 'text/plain',
                  text: content,
                ),
              ),
            );
            continue;
          }
        } on FileSystemException {
          // Binary/non-UTF8 files still have a useful resource URI.
        } on FormatException {
          /* same fallback */
        }
      }
    }
    blocks.add(
      acp.ResourceLinkContentBlock(
        name: attachment.name,
        uri: uri,
        mimeType: mimeType,
        size: fileSize,
      ),
    );
  }
  if (blocks.isEmpty) {
    throw ArgumentError.value(text, 'text', 'Prompt text is empty.');
  }
  return blocks;
}
