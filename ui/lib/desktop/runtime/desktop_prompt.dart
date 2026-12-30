part of 'desktop_runtime.dart';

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
    acp.TextContentBlock(text: text),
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
    if (type == FileSystemEntityType.file) {
      final size = await file.length();
      final mime = switch (attachment.name.split('.').last.toLowerCase()) {
        'jpg' || 'jpeg' => 'image/jpeg',
        'png' => 'image/png',
        'gif' => 'image/gif',
        'webp' => 'image/webp',
        _ => null,
      };
      if (mime != null && prompt['image'] == true) {
        if (size > remaining) throw StateError('图片总大小超出 12 MB，请分批发送');
        final bytes = await file.readAsBytes();
        remaining -= bytes.length;
        if (remaining < 0) throw StateError('图片总大小超出 12 MB，请分批发送');
        blocks.add(
          acp.ImageContentBlock(
            data: base64Encode(bytes),
            mimeType: mime,
            uri: uri,
          ),
        );
        continue;
      }
      if (mime == null &&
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
    blocks.add(acp.ResourceLinkContentBlock(name: attachment.name, uri: uri));
  }
  return blocks;
}
