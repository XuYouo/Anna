part of '../desktop_controller.dart';

/// Stored separately from the queue. Saving or restoring a draft never
/// starts an agent, even when the associated conversation is running.
class DesktopStashedDraft {
  const DesktopStashedDraft(this.id, this.text, this.files);
  final String id;
  final String text;
  final List<DesktopAttachment> files;

  Map<String, dynamic> toJson() => {
    'id': id,
    'text': text,
    'files': [for (final file in files) file.toJson()],
  };
  factory DesktopStashedDraft.fromJson(Map<String, dynamic> data) =>
      DesktopStashedDraft(
        data['id'] as String,
        data['text'] as String,
        List.unmodifiable([
          for (final file in data['files'] as List)
            DesktopAttachment.fromJson(Map<String, dynamic>.from(file as Map)),
        ]),
      );
}

extension DesktopDraftShelf on DesktopWorkbenchController {
  // Pending project drafts contain an absolute path. Keep the store's
  // per-key filename bounded while retaining existing conversation keys.
  String _stashKey(String id) => id.startsWith('new-chat:')
      ? 'stash.new.${sha256.convert(utf8.encode(id))}'
      : 'stash.$id';

  List<DesktopStashedDraft> stashedDrafts(String id) {
    if (!_ownsComposer(id)) return const [];
    return _stashes.putIfAbsent(id, () {
      final entries = <DesktopStashedDraft>[];
      for (final item in store.loadWorkbenchItems(_stashKey(id))) {
        try {
          entries.add(DesktopStashedDraft.fromJson(item));
        } on Object {
          continue;
        }
      }
      return List.unmodifiable(entries);
    });
  }

  Future<void> _saveStash(String id, List<DesktopStashedDraft> items) async {
    // Only clear a draft after a successful durable write. Conversation
    // removal uses this same write tail to prevent resurrection on close.
    var saved = false;
    await _safeStoreWrite(() async {
      if (!_stashes.containsKey(id)) return;
      await store.saveWorkbenchItems(_stashKey(id), [
        for (final draft in items) draft.toJson(),
      ]);
      saved = true;
    });
    if (!saved) throw StateError('无法保存暂存列表，原文已保留');
    if (_disposed || !_stashes.containsKey(id)) {
      return;
    }
    _stashes[id] = List.unmodifiable(items);
    _changed();
  }

  Future<void> stashDraft(String id) async {
    final before = stashedDrafts(id);
    final text = draftFor(id);
    final files = attachmentsFor(id);
    if (text.trim().isEmpty && files.isEmpty) return;
    if (before.length >= 100) throw StateError('此会话已暂存 100 条草稿，请先取回或删除一些草稿');
    if (!_editingStashes.add(id)) return;
    try {
      final stash = DesktopStashedDraft(_generateConversationId(), text, files);
      await _saveStash(id, [stash, ...before]);
      if (_disposed || !_ownsComposer(id)) return;
      final current = attachmentsFor(id);
      if (draftFor(id) == text &&
          current.length == files.length &&
          current.indexed.every((e) => e.$2.path == files[e.$1].path)) {
        _drafts.remove(id);
        _draftAttachments.remove(id);
        _persistDrafts();
        _changed();
      }
    } finally {
      _editingStashes.remove(id);
    }
  }

  Future<void> takeStash(
    String id,
    String stashId, {
    bool discard = false,
  }) async {
    final before = stashedDrafts(id);
    final item = before.where((v) => v.id == stashId).firstOrNull;
    if (item == null || !_editingStashes.add(id)) return;
    try {
      if (!discard) {
        _restoreInput(id, item.text, item.files);
        var saved = false;
        await _safeStoreWrite(() async {
          await store.saveDrafts(_drafts);
          await store.saveDraftAttachments(_draftAttachments);
          saved = true;
        });
        if (!saved) throw StateError('无法保存草稿，暂存条目已保留');
      }
      await _saveStash(id, [
        for (final old in before)
          if (old.id != stashId) old,
      ]);
    } finally {
      _editingStashes.remove(id);
    }
  }

  void _clearStash(String id) {
    _stashes.remove(id);
    unawaited(
      _safeStoreWrite(() => store.saveWorkbenchItems(_stashKey(id), const [])),
    );
  }
}
