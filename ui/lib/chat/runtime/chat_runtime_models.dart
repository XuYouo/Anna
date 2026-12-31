enum ThinkingStage {
  thinking(1),
  toolCall(2),
  executing(3),
  complete(4),
  cancelled(5);

  const ThinkingStage(this.value);

  final int value;

  static ThinkingStage fromValue(int value) {
    return ThinkingStage.values.firstWhere(
      (stage) => stage.value == value,
      orElse: () => ThinkingStage.thinking,
    );
  }
}

enum ChatIslandDisplayLayer {
  mode('mode'),
  tools('tools');

  const ChatIslandDisplayLayer(this.wireName);

  final String wireName;

  static ChatIslandDisplayLayer fromWireName(String? value) {
    final normalized = value?.trim().toLowerCase() ?? '';
    if (normalized == 'model') {
      return ChatIslandDisplayLayer.tools;
    }
    for (final layer in ChatIslandDisplayLayer.values) {
      if (layer.wireName == normalized) {
        return layer;
      }
    }
    return ChatIslandDisplayLayer.mode;
  }
}
