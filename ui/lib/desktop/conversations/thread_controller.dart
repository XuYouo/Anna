part of '../desktop_controller.dart';

extension DesktopThreads on DesktopWorkbenchController {
  String? get _scratchRoot {
    if (scratchDirectory != null) return scratchDirectory;
    final home = Platform.environment['HOME'];
    if (home == null || home.isEmpty) return null;
    return '$home/$desktopSupportPath/Scratch';
  }

  bool _isScratchPath(String cwd) {
    if (_conversations.any((r) => r.projectless && r.cwd == cwd)) return true;
    final root = _scratchRoot;
    return root != null &&
        cwd.startsWith('$root/Chat-') &&
        !cwd.substring(root.length + 1).contains('/');
  }

  // Migrate folders created by the former standalone-conversation action.
  // Keep every path and its files intact, only remove synthetic project rows.
  void _restoreScratchDirectories() {
    final root = _scratchRoot;
    if (root == null) return;
    final paths = {
      for (final r in _conversations)
        if (r.cwd.startsWith('$root/Chat-') &&
            !r.cwd.substring(root.length + 1).contains('/'))
          r.cwd,
    };
    if (paths.isEmpty) return;
    _projects.removeWhere((p) => paths.contains(p.cwd));
    for (var i = 0; i < _conversations.length; i++) {
      final row = _conversations[i];
      if (!row.projectless && paths.contains(row.cwd)) {
        _conversations[i] = row.copyWith(projectless: true);
      }
    }
  }

  String _newScratchDirectory(String? override) {
    final root = override ?? _scratchRoot;
    if (root == null) throw StateError('无法定位用户目录');
    final base = Directory(root)..createSync(recursive: true);
    // Atomic allocation keeps simultaneous sends and restarts independent.
    return base.createTempSync('Chat-').path;
  }

  Future<String?> startScratch({String? root, String? draft}) =>
      createConversation(scratchRoot: root, initialDraft: draft);

  Future<String?> pickWorkspace() => _pickDirectory();

  /// A move changes only the conversation's execution directory. Local
  /// history and drafts follow the conversation; files stay where they are.
  Future<void> moveThread(String id, String directory) async {
    final previous = recordById(id);
    if (previous == null) return;
    if (previous.thread.linked) throw StateError('远端任务使用配对时授权的项目');
    final path = normalizeDesktopPath(directory);
    if (path == previous.cwd) return;
    if (_isScratchPath(path)) throw StateError('请选择其他项目目录');
    if (!path.startsWith('/') || !await Directory(path).exists()) {
      throw StateError('目标目录不可用');
    }
    if (_disposed ||
        recordById(id) != previous ||
        isThreadOccupied(id) ||
        hasActiveSubagents(id) ||
        queuedFor(id).isNotEmpty) {
      throw StateError('请先结束当前任务并处理队列');
    }
    _switching.add(id);
    try {
      final pending = DesktopHandoff.compose(
        messagesFor(id),
        previous.thread,
        maxChars: handoffBudget(previous.presetId),
      );
      if (schedules.any((job) => job.threadId == id)) {
        await _commitSchedules((jobs) {
          for (final task
              in jobs.values.where((j) => j.threadId == id).toList()) {
            if (task.pending || _claiming.contains(task.id)) {
              throw StateError('请先停止此会话的定时任务');
            }
            if (task.enabled) jobs[task.id] = task.scheduled(next: null);
          }
        });
      }
      await closeSession(id);
      if (_disposed || recordById(id) == null) return;
      ensureProject(path);
      _sidePanes.removeWhere((parent, side) => parent == id || side == id);
      final modelKeys = _modelOptionKeys(previous.presetId);
      _updateRecord(
        id,
        (r) => r.copyWith(
          cwd: path,
          projectless: false,
          clearSessionId: true,
          clearModeId: true,
          permissionPolicy: DesktopPermissionPolicy.ask,
          archived: false,
          thread: r.thread.copyWith(
            clearLocation: true,
            bookmarks: const {},
            // Preserve the model controls, while dropping workspace-specific
            // permissions and session settings at the directory boundary.
            config: {
              for (final entry in r.thread.config.entries)
                if (modelKeys.contains(entry.key)) entry.key: entry.value,
            },
            pendingContext: pending,
            detach: true,
            importHistory: false,
          ),
        ),
      );
      openErrors.remove(id);
      _persistConversations();
      await drainBackgroundWrites();
      if (!_disposed) selectConversation(id, ensureOpen: false);
    } finally {
      _switching.remove(id);
      _changed();
    }
  }

  /// Search user-visible messages only. Reasoning, API data and raw tool
  /// payloads never participate in snippets.
  String? findTranscript(String id, String lowerQuery) {
    if (lowerQuery.isEmpty) return null;
    for (final message in messagesFor(id)) {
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

  List<DesktopConversationRecord> childrenOf(String parentId) => [
    for (final record in _conversations)
      if (record.thread.parentId == parentId && !record.archived) record,
  ];

  DesktopConversationRecord? get sideConversation {
    final main = selectedConversationId;
    if (main == null) return null;
    final child = recordById(_sidePanes[main]);
    if (child == null ||
        child.archived ||
        child.thread.parentId != main &&
            !delegatedDescendants(main).any((c) => c.id == child.id)) {
      return null;
    }
    return child;
  }

  void showRelated(String id) {
    final child = recordById(id);
    if (child == null || child.archived) return;
    final selected = selectedConversationId;
    final parent =
        selected != null &&
            delegatedDescendants(selected).any((c) => c.id == id)
        ? selectedConversation
        : recordById(child.thread.parentId);
    if (parent == null || parent.archived) {
      selectConversation(id);
      return;
    }
    if (parent.id != selectedConversationId) {
      selectConversation(parent.id, ensureOpen: false);
    }
    _sidePanes[parent.id] = id;
    _attentionIds.remove(id);
    setWorkspacePanelOpen(true);
  }

  void hideRelated({bool revealWorkspace = true}) {
    _sidePanes.remove(selectedConversationId);
    setWorkspacePanelOpen(revealWorkspace);
  }

  void _discardThreadLinks(String id) {
    _clearStash(id);
    _sidePanes.removeWhere((main, side) => main == id || side == id);
    _pausedQueues.remove(id);
    _runNextAfterCancel.remove(id);
    openErrors.remove(id);
    for (final job in schedules.where(
      (job) => job.pending && job.latest?.conversationId == id,
    )) {
      _trackBackground(
        _setRun(
          job.latest!.id,
          DesktopRunStatus.cancelled,
          detail: '目标会话已删除',
        ).catchError(_scheduleError),
      );
    }
    if (_outbox.remove(id) != null) _trackBackground(_saveQueue(id));
    for (final child
        in _conversations.where((c) => c.thread.parentId == id).toList()) {
      _updateRecord(
        child.id,
        (r) => r.copyWith(thread: r.thread.copyWith(detach: true)),
      );
    }
  }

  Future<String?> startRelated(
    String id, {
    DesktopThreadKind kind = DesktopThreadKind.side,
    String? cwd,
    String? title,
    AgentCliPreset? preset,
    String? branch,
    String? model,
    String? initialDraft,
    bool inherit = true,
    bool reveal = true,
    String? throughMessageId,
    String? beforeMessageId,
    String? clientRequestId,
    String? role,
    String? parentTurn,
    String? originSession,
    String? childMode,
    Map<String, Object>? childConfig,
    DesktopPermissionPolicy? childPolicy,
    DesktopLinkedAgent? linkedAgent,
  }) async {
    final parent = recordById(id);
    if (parent == null || parent.thread.linked) return null;
    if (linkedAgent != null &&
        (kind != DesktopThreadKind.delegated ||
            preset?.id != linkedAgent.id ||
            !identical(_linkedAgents[linkedAgent.id], linkedAgent) ||
            linkedAgent.endpoint.localProject != parent.cwd)) {
      throw StateError('配对或授权目录已变化');
    }
    if (throughMessageId != null && beforeMessageId != null) {
      throw ArgumentError('请选择一个分支起点');
    }
    final history = messagesFor(id);
    final anchor = beforeMessageId ?? throughMessageId;
    final index = anchor == null
        ? 0
        : history.indexWhere((m) => m.id == anchor);
    if (index < 0) throw StateError('所选消息不在当前会话中');
    if (beforeMessageId != null && history[index].user != 1) {
      throw StateError('只能从已发送的问题开始修改');
    }
    // Apply the clear boundary before slicing. Starting at an older message
    // must not reintroduce history the user removed from the model context.
    final scope = history
        .takeWhile((m) => m.id != parent.thread.clearedThrough)
        .skip(index + (beforeMessageId == null ? 0 : 1))
        .toList();
    final hasSummary = scope.any((m) => m.id == parent.thread.boundaryItemId);
    final childPreset = preset ?? presetById(parent.presetId);
    final inherited = inherit
        ? DesktopHandoff.compose(
            scope,
            anchor == null || hasSummary
                ? parent.thread
                : DesktopThreadContext(inherited: parent.thread.inherited),
            maxChars: handoffBudget(childPreset.id),
            allowLookup: false,
          )
        : '';
    if (preset == null && childPreset.id != parent.presetId) {
      throw StateError('原提供商已移除，请先切换');
    }
    final label = switch (kind) {
      DesktopThreadKind.side => '侧聊',
      DesktopThreadKind.fork => '分支',
      _ => '子智能体',
    };
    final sameModel = model == null || model == parent.modelId;
    final inheritedConfig = sameModel
        ? parent.thread.config
        : _withoutModelOptions(parent.presetId, parent.thread.config);
    final child = await createConversation(
      cwd: cwd ?? parent.cwd,
      preset: childPreset,
      title: title ?? '$label · ${parent.title}',
      select: reveal && kind == DesktopThreadKind.fork,
      initialDraft: initialDraft,
      permissionPolicy:
          kind == DesktopThreadKind.delegated &&
              childPolicy != null &&
              childPolicy.index <= parent.permissionPolicy.index
          ? childPolicy
          : DesktopPermissionPolicy.ask,
      modelId:
          model ?? (parent.presetId == childPreset.id ? parent.modelId : null),
      modeId: kind == DesktopThreadKind.delegated
          ? childMode
          : kind != DesktopThreadKind.delegated &&
                parent.presetId == childPreset.id
          ? parent.modeId
          : null,
      thread: DesktopThreadContext(
        parentId: id,
        parentTurns: [?parentTurn],
        clientRequestId: clientRequestId,
        originSession: originSession,
        role: role,
        environmentId: linkedAgent?.id,
        remoteLabel: linkedAgent?.name,
        remoteCwd: linkedAgent?.endpoint.cwd,
        kind: kind,
        branch: branch,
        inherited: inherited,
        pendingContext: inherited,
        config:
            childConfig ??
            (parent.presetId == childPreset.id
                ? {
                    for (final e in inheritedConfig.entries)
                      if (kind != DesktopThreadKind.delegated ||
                          const {
                            'thought_level',
                            'reasoning_effort',
                            'effort',
                          }.contains(e.key))
                        e.key: e.value,
                  }
                : const {}),
      ),
    );
    if (child != null && reveal && kind != DesktopThreadKind.fork) {
      showRelated(child);
    }
    return child;
  }

  String? resultFor(String childId) =>
      DesktopHandoff.latestAnswer(messagesFor(childId));

  bool bringResultToParent(String childId) {
    final child = recordById(childId);
    final parent = recordById(child?.thread.parentId);
    if (parent == null || child == null) return false;
    final result = resultFor(childId);
    if (result == null || isThreadOccupied(childId)) return false;
    final previous = draftFor(parent.id);
    setDraft(
      parent.id,
      [
        if (previous.isNotEmpty) previous,
        '「${child.title}」的回复${child.thread.branch == null ? '' : '（${child.thread.branch}）'}',
        result,
      ].join('\n\n'),
    );
    selectConversation(parent.id, ensureOpen: false);
    hideRelated(revealWorkspace: false);
    return true;
  }

  bool isCompacting(String id) => _compacting.contains(id);
  void setAutoCompact(String id, bool enabled) {
    _updateRecord(
      id,
      (r) => r.copyWith(thread: r.thread.copyWith(autoCompact: enabled)),
    );
    _persistConversations();
    _changed();
  }

  /// A model-authored summary uses a normal prompt on the existing session.
  /// No local boundary is moved until its official successful response and a
  /// new visible assistant item exist. Local history is never shortened.
  Future<bool> compactContext(String id) async {
    if (isThreadOccupied(id) ||
        hasActiveSubagents(id) ||
        queuedFor(id).isNotEmpty ||
        messagesFor(id).isEmpty) {
      return false;
    }
    final record = recordById(id);
    if (record == null || record.thread.pendingContext.isNotEmpty) return false;
    _compacting.add(id);
    _changed();
    try {
      final session = await ensureSessionOpen(id);
      if (session == null || !session.isReady || openErrors.containsKey(id)) {
        return false;
      }
      final boundary = session.messages.firstOrNull?.id;
      await runtime.send(
        id,
        '压缩对话上下文',
        context: '为下一次上下文窗口撰写精简的工作交接。保留目标、用户最新要求、关键决策、已完成内容、修改的文件、验证证据和待办。不要执行工具，不要复述密钥，只返回交接摘要。',
      );
      if (_disposed ||
          runtime.lookup(id) != session ||
          session.error != null ||
          session.lastStopReason != 'end_turn') {
        return false;
      }
      final summary = DesktopHandoff.latestAnswer(
        session.messages,
        untilId: boundary,
      );
      if (summary == null || summary.trim().isEmpty) {
        throw StateError('Agent 没有返回摘要，仍保留原上下文');
      }
      final item = session.messages.first.id;
      final clipped = DesktopHandoff.clipped(
        summary,
        (handoffBudget(record.presetId) - 100).clamp(1, 16000),
      );
      await _newContext(
        id,
        summary: clipped,
        cutoff: item,
        pending: '以下是上一段会话的交接摘要，仅作背景。以用户本轮请求为准。\n$clipped',
      );
      onNotice?.call('上下文已压缩，完整记录仍可查看');
      return true;
    } catch (error) {
      onNotice?.call(
        '压缩未完成：${DesktopWorkbenchController._cleanErrorMessage(error)}',
      );
      return false;
    } finally {
      _compacting.remove(id);
      _changed();
    }
  }

  Future<void> resetContext(String id, {required bool carryHistory}) async {
    if (isThreadOccupied(id) ||
        hasActiveSubagents(id) ||
        queuedFor(id).isNotEmpty) {
      throw StateError('请先结束当前任务并处理队列');
    }
    final record = recordById(id);
    if (record == null) return;
    _switching.add(id);
    _changed();
    try {
      final history = messagesFor(id);
      await _newContext(
        id,
        pending: carryHistory
            ? DesktopHandoff.compose(
                history,
                record.thread,
                maxChars: handoffBudget(record.presetId),
              )
            : '',
        summary: carryHistory ? record.thread.summary : '',
        cutoff: carryHistory
            ? record.thread.boundaryItemId
            : history.firstOrNull?.id,
        resetHistory: !carryHistory,
      );
    } finally {
      _switching.remove(id);
      _changed();
    }
  }

  Future<void> _newContext(
    String id, {
    required String pending,
    required String summary,
    String? cutoff,
    bool resetHistory = false,
  }) async {
    await closeSession(id);
    _updateRecord(
      id,
      (r) => r.copyWith(
        clearSessionId: true,
        thread: r.thread.copyWith(
          pendingContext: pending,
          summary: summary,
          boundaryItemId: cutoff,
          bookmarks: const {},
          resetHistory: resetHistory,
        ),
      ),
    );
    openErrors.remove(id);
    _persistConversations();
    await drainBackgroundWrites();
    _changed();
  }

  Future<List<Map<String, dynamic>>> nativeSessions(String id) async {
    final record = recordById(id);
    if (record == null) return const [];
    final session = await ensureSessionOpen(id);
    if (session?.isReady != true) {
      throw StateError(openErrors[id] ?? '请先连接 Agent');
    }
    return runtime.listSessions(id, record.cwd);
  }

  Future<String?> importSession(String id, Map<String, dynamic> native) async {
    final record = recordById(id);
    final sessionId = native['sessionId']?.toString().trim() ?? '';
    if (record == null || sessionId.isEmpty || native['cwd'] != record.cwd) {
      throw StateError('会话目录不匹配');
    }
    final existing = _conversations
        .where(
          (c) =>
              c.cwd == record.cwd &&
              (c.presetId == record.presetId && c.sessionId == sessionId ||
                  c.thread.bookmarks[record.presetId]?.id == sessionId),
        )
        .firstOrNull;
    if (existing != null) {
      if (existing.archived) setConversationArchived(existing.id, false);
      selectConversation(existing.id);
      if (existing.presetId != record.presetId) {
        await updateConversationPreset(
          existing.id,
          presetById(record.presetId),
        );
      }
      return existing.id;
    }
    final created = await createConversation(
      cwd: record.cwd,
      preset: presetById(record.presetId),
      nativeSessionId: sessionId,
      thread: const DesktopThreadContext(importHistory: true),
      title: native['title']?.toString() ?? '导入的会话',
    );
    if (created != null) await ensureSessionOpen(created);
    return created;
  }
}
