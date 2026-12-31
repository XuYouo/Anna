import 'package:ui/models/chat_link_preview.dart';
import 'package:ui/models/chat_message_model.dart';
import 'package:ui/services/link_preview_service.dart';

import 'observable_chat_message_list.dart';

/// Both the page and the overlay can acquire a conversation id while a preview
/// is loading. The host supplies the current list until that conversation or
/// page changes. Re-read by message id after each asynchronous operation.
Future<void> syncChatLinkPreviews({
  required String messageId,
  required List<ChatMessageModel>? Function() currentMessages,
  required void Function(int, ChatMessageModel) replace,
  required Future<void> Function() persist,
  bool includeReplies = false,
}) async {
  (int, ChatMessageModel)? current() {
    final messages = currentMessages();
    if (messages == null) return null;
    final index = messages is ObservableChatMessageList
        ? messages.indexOfId(messageId)
        : messages.indexWhere((item) => item.id == messageId);
    if (index < 0) return null;
    final message = messages[index];
    if (message.type != 1 ||
        (message.user != 1 && !(includeReplies && message.user == 2)) ||
        message.isLoading ||
        message.isError ||
        message.isSummarizing) {
      return null;
    }
    return (index, message);
  }

  final service = LinkPreviewService.instance;
  Future<void> resolve(String url, String? originalText) async {
    final result = await service.loadPreview(url);
    final target = current();
    if (target == null) return;
    final (index, message) = target;
    if (message.text != originalText) return;
    final previews = message.content?['linkPreviews'];
    if (previews is! List) return;
    // Another link can finish first. Merge into the latest content and only
    // replace a still-loading entry for this URL.
    final updated = previews.toList(growable: false);
    var changed = false;
    for (var i = 0; i < updated.length; i++) {
      final entry = updated[i];
      if (entry is! Map<String, dynamic>) continue;
      final preview = ChatLinkPreview.fromJson(entry);
      if (preview.url == url &&
          preview.status == ChatLinkPreview.statusLoading) {
        updated[i] = result.toJson();
        changed = true;
      }
    }
    if (!changed) return;
    replace(
      index,
      message.copyWith(content: {...?message.content, 'linkPreviews': updated}),
    );
    await persist();
  }

  while (true) {
    final original = current()?.$2;
    if (original == null) return;
    final existing = original.content?['linkPreviews'];
    final previews = await service.reconcilePreviewMaps(
      text: original.text ?? '',
      existing: existing,
    );
    final target = current();
    if (previews == null || target == null) return;
    final (index, message) = target;
    if (!identical(original, message)) continue;
    if (_samePreviews(existing, previews)) return;

    final content = {...?message.content};
    if (previews.isEmpty) {
      content.remove('linkPreviews');
    } else {
      content['linkPreviews'] = previews;
    }
    replace(index, message.copyWith(content: content));
    final pending = <String>{};
    var hasResolved = false;
    for (final row in previews) {
      final preview = ChatLinkPreview.fromJson(row);
      if (preview.status == ChatLinkPreview.statusLoading) {
        if (preview.url.isNotEmpty) pending.add(preview.url);
      } else {
        hasResolved = true;
      }
    }
    await Future.wait([
      if (hasResolved || previews.isEmpty) persist(),
      for (final url in pending) resolve(url, message.text),
    ]);
    return;
  }
}

bool _samePreviews(Object? previous, List<Map<String, dynamic>> next) {
  if (previous is! List) return next.isEmpty;
  if (previous.length != next.length) return false;
  for (var i = 0; i < next.length; i++) {
    final entry = previous[i];
    if (entry is! Map) return false;
    for (final key in const [
      'url',
      'domain',
      'siteName',
      'title',
      'description',
      'imageUrl',
      'status',
    ]) {
      if (entry[key] != next[i][key]) return false;
    }
  }
  return true;
}
