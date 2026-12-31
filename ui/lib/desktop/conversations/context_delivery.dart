part of '../desktop_controller.dart';

extension DesktopContextDelivery on DesktopWorkbenchController {
  DesktopContextUsage _sessionUsage(
    DesktopThreadContext thread,
    DesktopSession? session, {
    bool compacted = false,
  }) {
    if (session == null || session.contextUsed == null) {
      return compacted ? const DesktopContextUsage() : thread.usage;
    }
    return DesktopContextUsage(
      used: session.contextUsed,
      size: session.contextLimit,
      threshold: session.autoCompactThreshold,
      resumeAtMs: compacted || !session.idleCompactionAllowed
          ? null
          : thread.usage.resumeAtMs,
    );
  }

  /// Admission is observed on the existing prompt reservation, before the
  /// wire response. Cancellation and process exit cannot deliver it twice.
  bool _observeContext(
    DesktopConversationRecord record,
    DesktopSession session,
  ) {
    final id = record.id;
    final thread = record.thread;
    final send = _sends[id];
    final admitted =
        session.busy &&
        send?.handoffPromptId != null &&
        session.lastPromptMessageId == send!.handoffPromptId &&
        (thread.pendingContext.isNotEmpty ||
            thread.sideAnchor != null && !thread.sideDelivered);
    final card = session.lastCompaction;
    final compacted =
        card != null &&
        card.sessionId == session.sessionId &&
        card.id != thread.lastCompactionId;
    final usage = _sessionUsage(thread, session, compacted: compacted);
    if (!admitted &&
        !compacted &&
        usage.used == thread.usage.used &&
        usage.size == thread.usage.size &&
        usage.resumeAtMs == thread.usage.resumeAtMs &&
        usage.threshold == thread.usage.threshold) {
      return false;
    }

    _updateRecord(
      id,
      (r) => r.copyWith(
        thread: r.thread.copyWith(
          pendingContext: admitted ? '' : null,
          inherited: admitted ? send.sideSnapshot : null,
          sideDelivered: admitted && thread.sideAnchor != null ? true : null,
          usage: usage,
          // Sessions from before a compaction can still hold discarded native
          // context. A return to them must start from visible conversation history.
          bookmarks: compacted ? const {} : null,
          lastCompactionId: compacted ? card.id : null,
        ),
      ),
    );
    return true;
  }

  DesktopContextUsage _usageAfterTurn(
    DesktopThreadContext thread,
    DesktopSession session,
    String text,
    String pending,
    List<DesktopAttachment> files,
    bool compacted,
  ) {
    if (session.contextUsed != null) {
      final offer =
          !compacted &&
          session.idleCompactionAllowed &&
          session.lastStopReason == 'end_turn' &&
          session.contextUsed! >= DesktopContextUsage.idleMinimum &&
          DesktopHandoff.compactFocus(text) == null;
      return DesktopContextUsage(
        used: session.contextUsed,
        size: session.contextLimit,
        threshold: session.autoCompactThreshold,
        resumeAtMs: offer
            ? now().millisecondsSinceEpoch +
                  (session.promptCacheTtlMs ??
                      const Duration(minutes: 70).inMilliseconds)
            : null,
      );
    }
    if (compacted) return const DesktopContextUsage();
    final response = session.messages
        .takeWhile((m) => m.id != session.lastPromptMessageId)
        .map(DesktopHandoff.visibleText)
        .whereType<String>();
    return DesktopContextUsage(
      size: thread.usage.size,
      threshold: thread.usage.threshold,
      estimate:
          (thread.usage.used ?? thread.usage.estimate) +
          DesktopContextUsage.estimateText(
            [pending, text, ...response].join('\n'),
          ) +
          DesktopContextUsage.attachmentTokens(files.map((f) => f.kind.name)),
    );
  }

  int? resumeCompactionDeadline(String id) {
    final record = recordById(id);
    if (record == null ||
        record.thread.usage.resumeAtMs == null ||
        record.thread.linked ||
        record.archived ||
        record.thread.pendingContext.isNotEmpty ||
        record.thread.lastStopReason != 'end_turn' ||
        (record.thread.usage.used ?? 0) < DesktopContextUsage.idleMinimum ||
        desktopAdapterName(record.executable) != 'claude-agent-acp' ||
        modelPreferences(record.presetId).idleCompaction ==
            DesktopIdleCompaction.off ||
        isThreadOccupied(id) ||
        queuedFor(id).isNotEmpty ||
        hasActiveSubagents(id)) {
      return null;
    }
    final session = runtime.lookup(id);
    if (session != null &&
        (!session.isReady ||
            session.permission != null ||
            session.contextUsed != null && !session.idleCompactionAllowed ||
            !DesktopHandoff.supportsCommand(session.commands, 'compact'))) {
      return null;
    }
    return record.thread.usage.resumeAtMs;
  }

  bool offerResumeCompaction(String id) {
    final deadline = resumeCompactionDeadline(id);
    return deadline != null && deadline <= now().millisecondsSinceEpoch;
  }

  bool keepOnResume(String id) =>
      _keepOnResume[id] == resumeCompactionDeadline(id) &&
      _keepOnResume.containsKey(id);

  void toggleResumeCompaction(String id) {
    final deadline = resumeCompactionDeadline(id);
    if (deadline == null) return;
    if (_keepOnResume[id] == deadline) {
      _keepOnResume.remove(id);
    } else {
      _keepOnResume[id] = deadline;
    }
    _changed();
  }

  DesktopConversationRecord? _liveSideParent(DesktopThreadContext thread) {
    if (thread.kind != DesktopThreadKind.side || thread.sideAnchor == null) {
      return null;
    }
    final parent = recordById(thread.parentId);
    if (parent == null ||
        parent.thread.clearedThrough != thread.sideParentClear) {
      return null;
    }
    return parent;
  }

  String _handoff(
    DesktopConversationRecord record,
    DesktopSession session,
    String input,
    List<DesktopAttachment> files, {
    bool fresh = false,
  }) {
    final thread = record.thread;
    final side = thread.sideAnchor != null && !thread.sideDelivered;
    if (!fresh && !side && thread.pendingContext.isEmpty) return '';
    final provider = providerFor(record.presetId);
    final usage = fresh
        ? const DesktopContextUsage()
        : _sessionUsage(thread, session);
    final budget = usage.budget(
      modelWindow:
          provider?.contextSize ?? (fresh ? session.contextLimit : null),
      userText: input,
      attachments: files.map((f) => f.kind.name),
    );
    if (side) {
      final parent = _liveSideParent(thread);
      final recent = parent == null
          ? const <ChatMessageModel>[]
          : messagesFor(parent.id).takeWhile(
              (m) =>
                  m.id != thread.sideAnchor &&
                  m.id != parent.thread.clearedThrough,
            );
      final snapshot = parent == null ? '' : thread.inherited;
      final digest = DesktopHandoff.digest(
        recent,
        budget: snapshot.isEmpty ? budget : (budget ~/ 2).clamp(0, 64000),
        allowLookup: parent != null && provider?.tools != false,
      );
      if (digest.isEmpty) return '';
      final head = DesktopHandoff.fitSnapshot(
        snapshot,
        budget - utf8.encode(jsonEncode(digest)).length - 4,
      );
      return [if (head.isNotEmpty) head, digest].join('\n\n');
    }
    final through = thread.pendingThroughItemId;
    if (through == null && !fresh) {
      return DesktopHandoff.fitSnapshot(thread.pendingContext, budget);
    }
    final history = session.messages;
    final start = fresh ? 0 : history.indexWhere((m) => m.id == through);
    if (start < 0) {
      return DesktopHandoff.fitSnapshot(thread.pendingContext, budget);
    }
    return DesktopHandoff.compose(
      history.skip(start).toList(),
      thread,
      sinceItemId: fresh ? null : thread.pendingSinceItemId,
      maxChars: budget,
      allowLookup: !thread.linked && provider?.tools != false,
    );
  }

  /// A full resumed session may have no space for the missing history.
  /// Check the fresh budget before closing it, before admitting any prompt.
  Future<DesktopSession> _freshForHandoff(
    DesktopConversationRecord record,
    DesktopSession session,
    String text,
    List<DesktopAttachment> files,
    Completer<void> withdrawn,
  ) async {
    final id = record.id;
    if (session.busy ||
        hasActiveSubagents(id) ||
        _hasNativeWork(id) ||
        record.thread.pendingSinceItemId == null ||
        _handoff(record, session, text, files).isNotEmpty) {
      return session;
    }
    final full = _handoff(record, session, text, files, fresh: true);
    if (full.isEmpty || withdrawn.isCompleted) return session;
    await _newContext(
      id,
      pending: full,
      summary: record.thread.summary,
      cutoff: record.thread.boundaryItemId,
      rotate: true,
    );
    if (withdrawn.isCompleted || _disposed) throw StateError('已取消发送');
    final opened = await ensureSessionOpen(id);
    if (opened == null || !opened.isReady || openErrors[id] != null) {
      throw StateError(openErrors[id] ?? '无法打开新会话');
    }
    return opened;
  }
}
