part of 'chat_input_area.dart';

enum AgentPermissionMode { readOnly, defaultMode, autoReview, fullAccess }

typedef ChatInputAttachmentTileBuilder = Widget Function(
  BuildContext context,
  ChatInputAttachment attachment,
  VoidCallback onRemove,
);

typedef AgentRunSettingsChanged = FutureOr<void> Function({
  String? modelId,
  String? reasoningEffort,
});

class AgentRunSettings {
  const AgentRunSettings({
    required this.modelId,
    required this.reasoningEffort,
    this.agentName = '',
    this.modelOptions = const <String>[],
    this.reasoningEffortOptions = const <String>[],
    this.isLoadingModels = false,
    this.modelListError,
  });

  final String modelId;
  final String reasoningEffort;
  final String agentName;
  final List<String> modelOptions;
  final List<String> reasoningEffortOptions;
  final bool isLoadingModels;
  final String? modelListError;
}

class ChatModelPickerSettings {
  const ChatModelPickerSettings({
    required this.modelId,
    required this.hasSelectableModels,
    required this.onOpen,
    this.onPointerDown,
    this.anchorKey,
  });

  final String modelId;
  final bool hasSelectableModels;
  final FutureOr<void> Function(BuildContext anchorContext) onOpen;
  final VoidCallback? onPointerDown;

  /// Optional key attached to the model-picker button so callers (e.g. the
  /// first-use spotlight tour) can locate the model icon precisely.
  final GlobalKey? anchorKey;
}

class ChatInputAttachment {
  final String id;
  final String name;
  final String path;
  final int? size;
  final String? mimeType;
  final bool isImage;
  final Uint8List? previewBytes;
  final String? promptPath;
  final bool sendToModel;

  const ChatInputAttachment({
    required this.id,
    required this.name,
    required this.path,
    this.size,
    this.mimeType,
    this.isImage = false,
    this.previewBytes,
    this.promptPath,
    this.sendToModel = true,
  });

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'name': name,
      'path': path,
      if (size != null) 'size': size,
      if (mimeType != null) 'mimeType': mimeType,
      'isImage': isImage,
      if ((promptPath ?? '').trim().isNotEmpty)
        'promptPath': promptPath!.trim(),
      if (!sendToModel) 'sendToModel': false,
    };
  }
}
