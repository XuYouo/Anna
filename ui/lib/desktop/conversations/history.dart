part of '../desktop_controller.dart';

/// Only the displayed conversation tree needs a transcript at startup.
/// A disk read belongs to its conversation, independent of current selection.
extension DesktopConversationHistory on DesktopWorkbenchController {
  bool isLoadingHistory(String id) => _historyReads.containsKey(id);

  Future<void> ensureHistoryLoaded(String id) {
    if (_disposed || !_unloadedHistory.contains(id)) {
      if (_recentHistory.remove(id)) _recentHistory.add(id);
      return Future.value();
    }
    return _historyReads.putIfAbsent(
      id,
      () => _readHistory(id).whenComplete(() {
        _historyReads.remove(id);
      }),
    );
  }

  Future<void> _readHistory(String id) async {
    bool current() =>
        !_disposed && _unloadedHistory.contains(id) && recordById(id) != null;
    final messages = await store.loadMessages(id);
    if (!current()) return;
    final children = await store.historyStore.read('subagents:$id');
    if (!current()) return;
    _unloadedHistory.remove(id);
    if (messages.isNotEmpty) _cachedHistory[id] = messages;
    _restoreNativeHistory(id, children);
    if (messages.isNotEmpty || children.isNotEmpty) {
      _recentHistory.add(id);
      _trimHistory();
    }
  }

  void _preloadDisplayedHistory(String? id) {
    if (id == null || _disposed) return;
    _trackBackground(_loadDisplayedHistory(id));
  }

  Future<void> _loadDisplayedHistory(String id, {bool notify = true}) async {
    bool visible() =>
        !_disposed &&
        (id == selectedConversationId || id == sideConversation?.id);
    for (final target in [
      id,
      if (id == selectedConversationId && sideConversation != null)
        sideConversation!.id,
      ...delegatedDescendants(id).map((record) => record.id),
    ]) {
      if (!visible()) return;
      if (!_unloadedHistory.contains(target)) {
        if (_recentHistory.remove(target)) _recentHistory.add(target);
        continue;
      }
      try {
        await ensureHistoryLoaded(target);
      } on Object catch (error) {
        if (!_disposed && recordById(target) != null) {
          openErrors[target] = DesktopWorkbenchController._cleanErrorMessage(
            error,
          );
        }
      }
      if (notify && visible()) _changed();
    }
    _trimHistory();
  }

  // The cache only evicts durable, inactive snapshots. Writes in progress
  // and failed writes retain the last local copy, including after close.
  void _trimHistory() {
    const capacity = 8;
    if (_recentHistory.length <= capacity || _disposed) return;
    final selected = selectedConversationId;
    final side = sideConversation?.id;
    final protected = <String>{
      ?selected,
      ?side,
      if (selected != null) ...delegatedDescendants(selected).map((r) => r.id),
      if (side != null) ...delegatedDescendants(side).map((r) => r.id),
      for (final id in _sends.keys) ?recordById(id)?.thread.parentId,
    };
    for (final id in _recentHistory.toList()) {
      if (_recentHistory.length <= capacity) break;
      if (protected.contains(id) ||
          runtime.lookup(id) != null ||
          _historyReads.containsKey(id) ||
          _openingFutures.containsKey(id) ||
          _closing.contains(id) ||
          _switching.contains(id) ||
          _sends.containsKey(id) ||
          _dirtyHistoryIds.contains(id) ||
          _nativeHistory[id]?.needsStorage == true) {
        continue;
      }
      _recentHistory.remove(id);
      _cachedHistory.remove(id);
      _clearNativeHistory(id);
      _lastSavedHistoryRevision.remove(id);
      _unloadedHistory.add(id);
    }
  }

  List<ChatMessageModel> _captureHistory(
    String id,
    List<ChatMessageModel> messages,
  ) {
    final snapshot = List<ChatMessageModel>.unmodifiable(messages);
    _unloadedHistory.remove(id);
    _recentHistory.remove(id);
    _cachedHistory[id] = snapshot;
    return snapshot;
  }

  Future<void> _writeHistory(String id, List<ChatMessageModel> snapshot) async {
    final saved = await store.saveMessages(id, snapshot);
    if (_disposed || !identical(_cachedHistory[id], snapshot)) return;
    if (saved) {
      _recentHistory.add(id);
      _trimHistory();
    } else {
      _lastSavedHistoryRevision.remove(id);
    }
  }

  Future<void> _discardHistory(String id) async {
    _unloadedHistory.remove(id);
    _recentHistory.remove(id);
    _cachedHistory.remove(id);
    _clearNativeHistory(id);
    _dirtyHistoryIds.remove(id);
    _dirtyHistorySince.remove(id);
    _lastSavedHistoryRevision.remove(id);
    // A legacy preference read may itself be migrating a file. Invalidate
    // publication first, then serialize deletion after that possible write.
    final pending = _historyReads[id];
    if (pending != null) {
      try {
        await pending;
      } on Object {
        // A failed read must not block an explicit deletion.
      }
    }
    await _safeStoreWrite(() => store.clearMessages(id));
  }

  /// Search user-visible messages only. Reasoning, API data and raw tool
  /// payloads never participate in snippets.
  String? findTranscript(String id, String lowerQuery) =>
      _transcriptSnippet(timelineMessagesFor(id), lowerQuery);

  /// Search never hydrates the cache or migrates legacy storage. Once this
  /// lookup returns the transcript can be released, retaining only the excerpt.
  Future<String?> findStoredTranscript(String id, String lowerQuery) async {
    if (_disposed || !_unloadedHistory.contains(id) || lowerQuery.isEmpty) {
      return null;
    }
    final rows = await store.loadMessages(id, migrateLegacy: false);
    if (_disposed || recordById(id) == null) return null;
    return _unloadedHistory.contains(id)
        ? _transcriptSnippet(rows, lowerQuery)
        : findTranscript(id, lowerQuery);
  }

  String? _transcriptSnippet(
    Iterable<ChatMessageModel> rows,
    String lowerQuery,
  ) {
    if (lowerQuery.isEmpty) return null;
    for (final message in rows) {
      final text = DesktopHandoff.visibleText(message);
      if (text != null) {
        final index = text.toLowerCase().indexOf(lowerQuery);
        if (index >= 0) {
          var start = (index - 24).clamp(0, text.length);
          if (start > 0 &&
              start < text.length &&
              text.codeUnitAt(start) >= 0xdc00 &&
              text.codeUnitAt(start) <= 0xdfff) {
            start--;
          }
          final excerpt = DesktopHandoff.clipped(
            text.substring(start),
            124,
          ).replaceAll(RegExp(r'\s+'), ' ');
          return '${message.user == 1 ? '你' : '回复'} · ${start == 0 ? '' : '…'}$excerpt';
        }
      }
      for (final attachment in DesktopHandoff.attachmentsOf(message)) {
        final name = attachment['name'] ?? attachment['path'] ?? '';
        if (name.toLowerCase().contains(lowerQuery)) {
          final excerpt = DesktopHandoff.clipped(name, 124);
          return '${message.user == 1 ? '你' : '回复'} · 附件 $excerpt';
        }
      }
    }
    return null;
  }

  void _attachMessageList(
    String conversationId,
    ObservableChatMessageList list,
  ) {
    if (identical(_listenedMessageLists[conversationId], list)) return;
    _detachMessageList(conversationId);
    void listener() => _onSessionListChanged(conversationId);
    _listenedMessageLists[conversationId] = list;
    _listenedMessageCallbacks[conversationId] = listener;
    list.addListener(listener);
  }

  void _detachMessageList(String conversationId) {
    final list = _listenedMessageLists.remove(conversationId);
    final callback = _listenedMessageCallbacks.remove(conversationId);
    if (list != null && callback != null) {
      list.removeListener(callback);
    }
  }

  void _onSessionListChanged(String conversationId) {
    if (_disposed) return;
    final session = runtime.lookup(conversationId);
    if (session != null) {
      _dirtyHistoryIds.add(conversationId);
      _dirtyHistorySince.putIfAbsent(conversationId, DateTime.now);
      _ensureHistoryTimer();
      if (session.busy && session.messages.changedOnlyTranscript) return;
    }
    _changed();
  }

  void _ensureHistoryTimer([Duration? overrideDelay]) {
    if (_historySaveTimer != null || _dirtyHistoryIds.isEmpty || _disposed) {
      return;
    }
    _historySaveTimer = Timer(
      overrideDelay ?? historyQuietDebounce,
      _onHistoryTimerFired,
    );
  }

  void _onHistoryTimerFired() {
    _historySaveTimer = null;
    if (_disposed) return;
    final now = DateTime.now();
    final dueIds = <String>[];
    Duration? nextDelay;

    for (final id in _dirtyHistoryIds.toList(growable: false)) {
      final session = runtime.lookup(id);
      final since = _dirtyHistorySince[id] ?? now;
      final busyStreaming = session?.busy == true;
      final age = now.difference(since);
      final maxAgeExceeded = age >= historyMaxStreamingInterval;
      if (!busyStreaming || maxAgeExceeded) {
        dueIds.add(id);
      } else {
        final remaining = historyMaxStreamingInterval - age;
        final candidate = remaining < historyQuietDebounce
            ? (remaining.isNegative ? Duration.zero : remaining)
            : historyQuietDebounce;
        if (nextDelay == null || candidate < nextDelay) nextDelay = candidate;
      }
    }

    for (final id in dueIds) {
      _dirtyHistoryIds.remove(id);
      _dirtyHistorySince.remove(id);
      _persistConversationHistoryIfChanged(id);
    }

    if (_dirtyHistoryIds.isNotEmpty) {
      _ensureHistoryTimer(nextDelay ?? historyQuietDebounce);
    }
  }

  void _persistConversationHistoryIfChanged(
    String conversationId, {
    bool force = false,
  }) {
    if (recordById(conversationId) == null) return;
    final live = runtime.lookup(conversationId);
    if (live == null) return;
    _saveNativeHistory(conversationId);
    // Never replace a good local history with a transient empty replay.
    if (live.messages.isEmpty) return;
    final revision = live.messages.lastMutationRevision;
    if (!force && _lastSavedHistoryRevision[conversationId] == revision) {
      return;
    }
    _lastSavedHistoryRevision[conversationId] = revision;
    final snapshot = _captureHistory(conversationId, live.messages);
    unawaited(_safeStoreWrite(() => _writeHistory(conversationId, snapshot)));
  }

  Future<void> _saveHistorySnapshotNow(
    String conversationId,
    List<ChatMessageModel> messages,
  ) async {
    _dirtyHistoryIds.remove(conversationId);
    _dirtyHistorySince.remove(conversationId);
    _lastSavedHistoryRevision.remove(conversationId);
    _saveNativeHistory(conversationId, freeze: true);
    if (messages.isEmpty) return;
    final snapshot = _captureHistory(conversationId, messages);
    await _safeStoreWrite(() => _writeHistory(conversationId, snapshot));
  }
}
