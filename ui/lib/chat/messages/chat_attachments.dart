/// Input for an already submitted message. An image-only send keeps its empty
/// text even when earlier entries in the conversation contain a question.
typedef ChatPromptContent = ({
  String text,
  List<Map<String, dynamic>> attachments,
});

const _mimeTypes = {
  'png': 'image/png',
  'jpg': 'image/jpeg',
  'jpeg': 'image/jpeg',
  'gif': 'image/gif',
  'webp': 'image/webp',
  'bmp': 'image/bmp',
  'heic': 'image/heic',
  'heif': 'image/heif',
  'pdf': 'application/pdf',
  'txt': 'text/plain',
  'md': 'text/markdown',
};

String chatAttachmentFileName(String path) {
  final separator = path.lastIndexOf(RegExp(r'[/\\]'));
  return separator < 0 || separator == path.length - 1
      ? path
      : path.substring(separator + 1);
}

String? chatAttachmentMimeType(String source, {String? extension}) {
  if (extension != null && extension.isNotEmpty) {
    return _mimeTypes[extension.toLowerCase()];
  }
  final end = source.indexOf(RegExp(r'[?#]'));
  final path = end < 0 ? source : source.substring(0, end);
  final dot = path.lastIndexOf('.');
  if (dot < 0 || path.length - dot > 5) return null;
  return _mimeTypes[path.substring(dot + 1).toLowerCase()];
}

bool isChatImagePath(String path, {String? mimeType}) =>
    (mimeType?.trim().toLowerCase().startsWith('image/') ?? false) ||
    (chatAttachmentMimeType(path)?.startsWith('image/') ?? false);

bool isChatImageAttachment(Map<String, dynamic> item) {
  if (item['isImage'] == true) return true;
  final data = item['dataUrl'];
  if (data is String &&
      data.length >= 11 &&
      data.substring(0, 11).toLowerCase() == 'data:image/') {
    return true;
  }
  return isChatImagePath(
        item['path']?.toString() ?? '',
        mimeType: item['mimeType']?.toString(),
      ) ||
      isChatImagePath(item['url']?.toString() ?? '');
}

/// Keep file and content URI references intact. The native ACP adapter owns
/// materialization. A history payload is a preview, never a prompt resource.
List<Map<String, dynamic>> buildAgentRuntimeAttachmentsFromMessageContent(
  Map<String, dynamic>? content,
) {
  final raw = content?['attachments'];
  if (raw is! List) return const [];
  return [
    for (final item in raw.whereType<Map>())
      if (item['historyPayloadOffloaded'] != true)
        item.map((key, value) => MapEntry(key.toString(), value)),
  ];
}

String formatChatAttachmentSize(Object? rawSize) {
  final int? size = rawSize is int
      ? rawSize
      : (rawSize is String ? int.tryParse(rawSize) : null);
  if (size == null || size <= 0) return '';
  if (size < 1024) return '${size}B';
  if (size < 1024 * 1024) return '${(size / 1024).toStringAsFixed(1)}KB';
  return '${(size / (1024 * 1024)).toStringAsFixed(1)}MB';
}

String chatAttachmentName(Map<String, dynamic> item) {
  final name = item['name']?.toString().trim() ?? '';
  if (name.isNotEmpty) return name;
  final fileName = item['fileName']?.toString().trim() ?? '';
  if (fileName.isNotEmpty) return fileName;
  return chatAttachmentFileName(item['path']?.toString().trim() ?? '');
}

/// A workspace reference may contribute a path hint but must not turn into
/// a file upload. The task adapter accepts references with sendToModel=false.
ChatPromptContent buildChatPromptContent(
  String text,
  List<Map<String, dynamic>> attachments, {
  bool includeWorkspaceReferences = false,
  bool explicitPathsOnly = false,
}) {
  if (attachments.isEmpty) return (text: text, attachments: const []);
  final resources = <Map<String, dynamic>>[];
  final lines = <String>[];
  final names = <String>[];
  for (final item in attachments) {
    if (item['historyPayloadOffloaded'] == true) continue;
    final send = item['sendToModel']?.toString().toLowerCase() != 'false';
    if (send || includeWorkspaceReferences) resources.add(item);
    var path = item['promptPath']?.toString().trim() ?? '';
    if (path.isEmpty && !explicitPathsOnly) {
      path = item['workspacePath']?.toString().trim() ?? '';
      if (path.isEmpty && !send) path = item['path']?.toString().trim() ?? '';
    }
    final name = chatAttachmentName(item);
    if (path.isNotEmpty) {
      lines.add(name.isEmpty ? '- $path' : '- $name: $path');
    } else if (name.isNotEmpty && !isChatImageAttachment(item)) {
      names.add(name);
    }
  }
  final hint = lines.isNotEmpty
      ? '已添加到 workspace，可通过以下路径读取：\n${lines.join('\n')}'
      : names.isNotEmpty
      ? '已附加附件：${names.join('、')}'
      : '';
  final promptText = hint.isEmpty
      ? text
      : text.trim().isEmpty
      ? hint
      : '$text\n$hint';
  return (text: promptText, attachments: resources);
}
