part of '../desktop_controller.dart';

/// A child belongs to one provider connection and root session. Its identifier
/// is not a conversation ID and cannot be opened via session/load.
class DesktopNativeThread {
  const DesktopNativeThread(this.providerId, this.child);
  final String providerId;
  final AcpSubagentSession child;
  String get key =>
      jsonEncode([providerId, child.rootSessionId, child.sessionId]);
  String get title =>
      child.title ??
      child.description ??
      DesktopHandoff.clipped(
        child.transcript.messages.reversed
                .where((m) => m.user == 1 && m.text?.isNotEmpty == true)
                .firstOrNull
                ?.text ??
            '子智能体',
        52,
      );
  bool isParentOf(DesktopNativeThread other) =>
      providerId == other.providerId &&
      child.rootSessionId == other.child.rootSessionId &&
      child.sessionId == other.child.parentSessionId;
}

class _NativeHistory {
  final threads = <String, DesktopNativeThread>{};
  final removed = <String>{};
  DesktopSession? live;
  int revision = -1;
  bool dirty = false;
  Object? pendingWrite;

  bool get needsStorage => dirty || pendingWrite != null;
}

extension DesktopNativeThreads on DesktopWorkbenchController {
  List<DesktopNativeThread> nativeThreads(String id) =>
      _nativeHistory[id]?.threads.values.toList(growable: false) ?? const [];

  DesktopNativeThread? nativeThread(String id, String key) =>
      _nativeHistory[id]?.threads[key];

  void _restoreNativeHistory(String id, List<ChatMessageModel> rows) {
    if (rows.isEmpty || _nativeHistory.containsKey(id)) return;
    final history = _NativeHistory();
    for (final row in rows) {
      final content = row.content;
      if (content == null) continue;
      if (content['removed'] == true) {
        history.removed.add(row.id);
        continue;
      }
      try {
        final view = DesktopNativeThread(
          content['provider'] as String,
          AcpSubagentSession.fromJson(content['child'] as Map),
        );
        if (view.key == row.id) history.threads[view.key] = view;
      } on Object {
        // One damaged transcript does not invalidate sibling histories.
      }
    }
    if (history.threads.isNotEmpty || history.removed.isNotEmpty) {
      _nativeHistory[id] = history;
    }
  }

  void _clearNativeHistory(String id) {
    final history = _nativeHistory.remove(id);
    if (history == null) return;
    for (final item in history.threads.values) {
      if (!identical(
        runtime.lookup(id)?.subagents[item.child.sessionId],
        item.child,
      )) {
        item.child.transcript.dispose();
      }
    }
  }

  void _observeNativeHistory(
    DesktopConversationRecord owner,
    DesktopSession session,
  ) {
    if (session.subagentRevision == 0) return;
    final history = _nativeHistory.putIfAbsent(owner.id, _NativeHistory.new);
    // A permission reply can unblock an already idle child without changing
    // the transcript. Check for it before the revision short circuit.
    if (_pendingChildResults.containsKey(owner.id) &&
        !isThreadOccupied(owner.id) &&
        !_hasNativeWork(owner.id)) {
      scheduleMicrotask(() {
        if (!_disposed &&
            identical(runtime.lookup(owner.id), session) &&
            _pendingChildResults.containsKey(owner.id) &&
            !isThreadOccupied(owner.id)) {
          _settleChildResults(
            owner.id,
            succeeded: session.lastStopReason == 'end_turn',
          );
        }
      });
    }
    var revealed = false;
    if (history.removed.isNotEmpty) {
      for (final request in session.pendingPermissions) {
        final child = session.subagents[request.childSessionId];
        if (child == null) continue;
        if (history.removed.remove(
          DesktopNativeThread(owner.presetId, child).key,
        )) {
          revealed = true;
        }
      }
    }
    if (!revealed &&
        history.live == session &&
        history.revision == session.subagentRevision) {
      return;
    }
    history.live = session;
    history.revision = session.subagentRevision;
    for (final item in session.subagents.values) {
      final view = DesktopNativeThread(owner.presetId, item);
      if (item.active) history.removed.remove(view.key);
      if (history.removed.contains(view.key)) continue;
      final previous = history.threads[view.key];
      if (previous != null && !identical(previous.child, item)) {
        item.restoreTranscript(previous.child);
        previous.child.transcript.dispose();
      }
      history.threads[view.key] = view;
    }
    history.dirty = true;
    _dirtyHistoryIds.add(owner.id);
    _dirtyHistorySince.putIfAbsent(owner.id, DateTime.now);
    _ensureHistoryTimer();
  }

  void _saveNativeHistory(String id, {bool freeze = false}) {
    final history = _nativeHistory[id];
    if (history == null || (!history.dirty && !freeze)) return;
    final rows = <ChatMessageModel>[];
    for (final view in history.threads.values.toList()) {
      final child = view.child.toJson();
      rows.add(
        ChatMessageModel(
          id: view.key,
          type: 1,
          user: 3,
          content: {'provider': view.providerId, 'child': child},
        ),
      );
      if (freeze &&
          identical(
            history.live?.subagents[view.child.sessionId],
            view.child,
          )) {
        history.threads[view.key] = DesktopNativeThread(
          view.providerId,
          AcpSubagentSession.fromJson(child),
        );
      }
    }
    if (freeze) history.live = null;
    rows.addAll(
      history.removed.map(
        (key) => ChatMessageModel(
          id: key,
          type: 1,
          user: 3,
          content: const {'removed': true},
        ),
      ),
    );
    history.dirty = false;
    final write = history.pendingWrite = Object();
    unawaited(
      _safeStoreWrite(() async {
        final saved = await store.saveMessages(
          'subagents:$id',
          rows,
          allowEmpty: true,
        );
        if (!identical(history.pendingWrite, write)) return;
        history.pendingWrite = null;
        // Keep the frozen child transcripts available if only the parent's
        // write succeeded. A later snapshot will include these children.
        if (!saved) history.dirty = true;
        if (identical(_nativeHistory[id], history)) _trimHistory();
      }),
    );
  }

  bool canStopNativeChild(String id, DesktopNativeThread thread) {
    if (!thread.child.canCancel) return false;
    final session = runtime.lookup(id);
    return session != null &&
        session.isReady &&
        identical(session.subagents[thread.child.sessionId], thread.child);
  }

  void stopNativeChild(String id, DesktopNativeThread thread) {
    if (!canStopNativeChild(id, thread)) return;
    runtime.cancelSubagent(id, thread.child);
  }

  bool removeNativeThread(String id, String key) {
    final history = _nativeHistory[id];
    final view = history?.threads[key];
    if (history == null || view == null) return false;
    final branch = [view];
    for (var i = 0; i < branch.length; i++) {
      for (final item in history.threads.values) {
        if (branch[i].isParentOf(item) && !branch.contains(item)) {
          branch.add(item);
        }
      }
    }
    if (branch.any(
      (t) =>
          t.child.active ||
          runtime
                  .lookup(id)
                  ?.pendingPermissions
                  .any((p) => p.childSessionId == t.child.sessionId) ==
              true,
    )) {
      return false;
    }
    for (final item in branch) {
      history.threads.remove(item.key);
      history.removed.add(item.key);
    }
    history.dirty = true;
    _saveNativeHistory(id);
    _changed();
    return true;
  }
}
