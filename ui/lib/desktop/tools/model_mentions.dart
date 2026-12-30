part of '../desktop_controller.dart';

class DesktopModelMention {
  const DesktopModelMention(
    this.providerId,
    this.providerName,
    this.modelId,
    this.name,
  );
  final String providerId;
  final String providerName;
  final String modelId;
  final String name;
  static const prefix =
      r'''(?:^|[\s,（(【\[「『“‘"'，。、！？；：\u200e\u200f\u3400-\u9fff])''';

  String get token => '@$modelId:$providerId';
  String get reference => 'model:$providerId/$modelId';
}

extension DesktopModelMentions on DesktopWorkbenchController {
  Iterable<DesktopModelMention> _mentionCatalog(String? conversationId) sync* {
    final current = recordById(conversationId)?.presetId;
    for (final preset in effectivePresets) {
      if (preset.id != current && !isPresetInstalled(preset)) continue;
      for (final model in modelsFor(
        preset.id,
        conversationId: conversationId,
      )) {
        if (model.id.contains(RegExp(r'[\s@]'))) continue;
        yield DesktopModelMention(preset.id, preset.name, model.id, model.name);
      }
    }
  }

  List<DesktopModelMention> modelMentions(
    String query, {
    String? conversationId,
  }) {
    final text = query.toLowerCase();
    final parts = text
        .split(RegExp(r'[-:/\s]+'))
        .where((s) => s.isNotEmpty)
        .toList();
    if (parts.join().runes.length < 2) return const [];
    final matches = <({DesktopModelMention entry, int rank})>[];
    for (final m in _mentionCatalog(conversationId)) {
      final words = '${m.modelId} ${m.name} ${m.providerId} ${m.providerName}'
          .toLowerCase()
          .split(RegExp(r'[-:/\s_.]+'));
      final exact =
          m.modelId.toLowerCase() == text ||
          m.token.substring(1).toLowerCase() == text;
      final prefix = m.token.substring(1).toLowerCase().startsWith(text);
      if (!prefix &&
          !parts.every((part) => words.any((w) => w.startsWith(part)))) {
        continue;
      }
      final favorite = modelPreferences(m.providerId).favorites
          .contains(m.modelId);
      matches.add((
        entry: m,
        rank:
            (exact
                ? 0
                : prefix
                ? 2
                : 4) +
            (favorite ? 0 : 1),
      ));
    }
    matches.sort(
      (a, b) => a.rank == b.rank
          ? a.entry.token.compareTo(b.entry.token)
          : a.rank.compareTo(b.rank),
    );
    return matches.take(8).map((v) => v.entry).toList();
  }

  /// Resolve only explicit references outside code. Keep the original user
  /// message and selection intact, including when the prompt is queued.
  String? _modelMentionContext(String id, String prompt) {
    if (!prompt.contains('@') && !prompt.contains('model:')) return null;
    final prose = prompt.replaceAll(
      RegExp(r'```[\s\S]*?(?:```|$)|~~~[\s\S]*?(?:~~~|$)|`[^`\n]*`'),
      ' ',
    );
    final starts = RegExp('${DesktopModelMention.prefix}(@|model:)')
        .allMatches(prose);
    if (starts.isEmpty) return null;
    // Check complete catalog strings before interpreting closing punctuation.
    // Model ids can themselves contain slashes, dots or balanced brackets.
    final end = RegExp(
      r'''[.!?;]*(?:$|[\s,）)】\]」』”’"'，。、！？；：\u200e\u200f\u3400-\u9fff])''',
    );
    final known = <String, DesktopModelMention?>{};
    final catalog = _mentionCatalog(id).toList();
    for (final item in catalog) {
      final short = '@${item.modelId}';
      known[short] = known.containsKey(short) ? null : item;
    }
    for (final item in catalog) {
      known[item.token] = item;
      known[item.reference] = item;
    }
    final targets = <String, Map<String, String>>{};
    for (final match in starts) {
      final offset = match.end - match[1]!.length;
      String? token;
      for (final candidate in known.keys) {
        if ((token == null || candidate.length > token.length) &&
            prose.startsWith(candidate, offset) &&
            end.matchAsPrefix(prose, offset + candidate.length) != null) {
          token = candidate;
        }
      }
      final item = known[token];
      if (item == null) continue;
      targets[item.reference] = {
        'providerInstanceId': item.providerId,
        'model': item.modelId,
      };
    }
    if (targets.isEmpty) return null;
    return 'The following model references designate delegation targets. '
        'When delegating to one of them, pass its exact target object to delegate_task. '
        'Keep the current thread model. ${jsonEncode(targets)}';
  }
}
