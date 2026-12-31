part of '../desktop_controller.dart';

/// The desktop outbox stores submitted drafts by the durable conversation ID.
/// Only the ACP runtime admits a turn. Restored, stopped and failed queues
/// require explicit resume, including after an unclean application exit.
extension DesktopOutbox on DesktopWorkbenchController {
  bool _agentQueueItem(String item) =>
      item.startsWith('delegated-') || item.startsWith('agent-result-');

  void _stopQueuedDelegations(String id) {
    final list = _outbox[id];
    if (_dequeueing.contains(id) || list?.isNotEmpty == true) pauseOutbox(id);
    if (list == null || !list.any((e) => _agentQueueItem(e.id))) return;
    list.removeWhere((item) => _agentQueueItem(item.id));
    if (list.isEmpty && !_dequeueing.contains(id)) _pausedQueues.remove(id);
    _trackBackground(
      _saveQueue(id).catchError((Object _) {
        onNotice?.call('已停止派发，未能更新本地队列');
      }),
    );
  }

  List<ChatQueuedPrompt> queuedFor(String id) =>
      List.unmodifiable(_outbox[id] ?? const <ChatQueuedPrompt>[]);
  Set<String> get queuedConversationIds => {
    for (final entry in _outbox.entries)
      if (entry.value.isNotEmpty) entry.key,
  };
  bool queuePaused(String id) => _pausedQueues.contains(id);

  void _restoreOutbox() {
    for (final record in _conversations) {
      final items = <ChatQueuedPrompt>[];
      for (final raw in store.loadWorkbenchItems('outbox.${record.id}')) {
        try {
          final item = ChatQueuedPrompt.fromMap(raw);
          if (item.id.isEmpty || items.any((p) => p.id == item.id)) continue;
          items.add(item);
        } catch (_) {
          continue;
        }
      }
      if (items.isNotEmpty) {
        _outbox[record.id] = items;
        _pausedQueues.add(record.id);
      }
    }
  }

  Future<void> _saveQueue(String id) {
    final data = [for (final prompt in queuedFor(id)) prompt.toMap()];
    final previous = _queueWrites[id] ?? Future<void>.value();
    final task = previous
        .catchError((Object _) {})
        .then((_) => store.saveWorkbenchItems('outbox.$id', data));
    _queueWrites[id] = task;
    return task.whenComplete(() {
      if (identical(task, _queueWrites[id])) _queueWrites.remove(id);
    });
  }

  Future<bool> queueMessage(
    String id,
    String text, {
    List<DesktopAttachment>? attachments,
    bool fromComposer = true,
    bool first = false,
    String? submissionId,
  }) async {
    final record = recordById(id);
    if (record == null || _closing.contains(id) || _switching.contains(id)) {
      return false;
    }
    if (record.thread.linked &&
        (fromComposer ||
            attachments?.isNotEmpty == true ||
            submissionId?.startsWith('delegated-') != true)) {
      return false;
    }
    final files =
        attachments ??
        (fromComposer ? attachmentsFor(id) : const <DesktopAttachment>[]);
    if (text.trim().isEmpty && files.isEmpty) return false;
    final item = ChatQueuedPrompt(
      id: submissionId ?? 'queued-${_generateConversationId()}',
      sessionId: record.sessionId ?? '',
      agentId: record.presetId,
      model: record.modelId,
      text: text,
      conversationMode: 'agent',
      attachments: files.map((f) => f.toJson()).toList(),
    );
    final list = _outbox.putIfAbsent(id, () => []);
    list.insert(first ? 0 : list.length, item);
    if (fromComposer) {
      _drafts.remove(id);
      _draftAttachments.remove(id);
    }
    final write = _saveQueue(id);
    _changed();
    try {
      await write;
      if (fromComposer) _persistDrafts();
      _kickOutbox(id);
      return true;
    } catch (error) {
      list.remove(item);
      _pausedQueues.add(id);
      if (fromComposer) _restoreInput(id, text, files);
      onNotice?.call('追加内容保存失败，队列已暂停');
      _changed();
      return false;
    }
  }

  bool isSteering(String id) => _steeringIds.contains(id);

  Future<bool> steerDraft(String id) async {
    if (recordById(id)?.thread.linked == true) return false;
    final session = runtime.lookup(id);
    final turn = session?.activePromptId;
    final text = draftFor(id);
    if (session == null ||
        turn == null ||
        !session.busy ||
        !session.supportsSteering ||
        text.trim().isEmpty ||
        attachmentsFor(id).isNotEmpty ||
        _compacting.contains(id) ||
        text.trimLeft().startsWith('/') ||
        !_steeringIds.add(id)) {
      return false;
    }
    final receipt = 'steer-${_generateConversationId()}';
    _changed();
    try {
      await flushDrafts();
      if (_disposed ||
          runtime.lookup(id) != session ||
          session.activePromptId != turn) {
        return false;
      }
      final accepted = await runtime.steer(
        id,
        expectedTurnId: turn,
        requestId: receipt,
        text: text,
      );
      if (!accepted) {
        onNotice?.call('当前任务已结束，补充内容仍在草稿中');
        return false;
      }
      if (_disposed || recordById(id) == null) return true;
      await _saveHistorySnapshotNow(id, session.messages);
      if (draftFor(id) == text) {
        setDraft(id, '');
        _persistDrafts();
      }
      return true;
    } catch (e) {
      if (!_disposed) {
        onNotice?.call(
          '请检查当前对话，已保留草稿。${DesktopWorkbenchController._cleanErrorMessage(e)}',
        );
      }
      return false;
    } finally {
      _steeringIds.remove(id);
      _changed();
      _kickOutbox(id);
    }
  }

  Future<bool> submitComposer(
    String id,
    String text, {
    List<DesktopAttachment>? attachments,
  }) async {
    if (_switching.contains(id) ||
        _configuring.contains(id) ||
        isSteering(id)) {
      return false;
    }
    if (_compacting.contains(id) ||
        isSending(id) ||
        runtime.lookup(id)?.busy == true ||
        _dequeueing.contains(id) ||
        queuedFor(id).isNotEmpty) {
      return queueMessage(id, text, attachments: attachments);
    }
    if (offerResumeCompaction(id) &&
        !keepOnResume(id) &&
        !text.trimLeft().startsWith('/') &&
        (text.trim().isNotEmpty ||
            (attachments ?? attachmentsFor(id)).isNotEmpty)) {
      // Reserve the native command first. Its official response releases
      // the regular outbox, or pauses it with the user's draft still intact.
      final compact = compactContext(id);
      if (!isSending(id)) return compact;
      _trackBackground(compact.then<void>((_) {}));
      return queueMessage(id, text, attachments: attachments);
    }
    return sendMessage(id, text, attachments: attachments);
  }

  void _restoreInput(String id, String text, List<DesktopAttachment> files) {
    if (_disposed || !_ownsComposer(id)) return;
    final current = draftFor(id);
    _drafts[id] = [
      text,
      if (current.isNotEmpty && current != text) current,
    ].where((s) => s.isNotEmpty).join('\n');
    final paths = <String>{};
    _draftAttachments[id] = [
      for (final file in [...files, ...attachmentsFor(id)])
        if (paths.add(file.path)) file,
    ];
    _persistDrafts();
    _changed();
  }

  /// Hold automatic delivery through an edit or drag without changing the
  /// user's pause setting. Always release on completion or cancellation.
  VoidCallback? beginQueueEdit(String id) {
    if (!_editingQueues.add(id)) return null;
    var released = false;
    return () {
      if (released) return;
      released = true;
      _editingQueues.remove(id);
      _kickOutbox(id);
    };
  }

  Future<void> returnQueuedToDraft(String id, String promptId) async {
    final item = queuedFor(id).where((p) => p.id == promptId).firstOrNull;
    if (item == null) return;
    final release = beginQueueEdit(id);
    if (release == null) return;
    try {
      // Hold delivery while an unrelated draft is being saved. Editing must
      // never append the user's other text or attachments to this prompt.
      if (_hasInput(id)) {
        await stashDraft(id);
        if (_disposed || recordById(id) == null) return;
        if (_hasInput(id)) {
          onNotice?.call('草稿已变化，请再次取回待发消息');
          return;
        }
        onNotice?.call('原草稿已暂存，清空输入框后按 ⌘S 取回');
      }
      if (!queuedFor(id).contains(item)) return;
      _restoreInput(
        id,
        item.text,
        item.attachments.map(DesktopAttachment.fromJson).toList(),
      );
      await changeQueued(id, promptId, remove: true);
    } finally {
      release();
    }
  }

  void pauseOutbox(String id) {
    _pausedQueues.add(id);
    _runNextAfterCancel.remove(id);
    _changed();
  }

  void resumeOutbox(String id) {
    _pausedQueues.remove(id);
    _changed();
    _kickOutbox(id);
  }

  Future<void> changeQueued(
    String id,
    String promptId, {
    String? text,
    int? position,
    bool remove = false,
  }) async {
    final list = _outbox[id];
    if (list == null) return;
    final index = list.indexWhere((p) => p.id == promptId);
    if (index < 0) return;
    final original = list[index];
    if (!remove &&
        text != null &&
        text.trim().isEmpty &&
        original.attachments.isEmpty) {
      return;
    }
    list.removeAt(index);
    if (!remove) {
      final updated = text == null
          ? original
          : ChatQueuedPrompt.fromMap({...original.toMap(), 'text': text});
      list.insert((position ?? index).clamp(0, list.length), updated);
    }
    if (list.isEmpty) _pausedQueues.remove(id);
    final save = _saveQueue(id);
    _changed();
    try {
      await save;
      if (remove && promptId.startsWith('scheduled-')) {
        await _setRun(promptId, DesktopRunStatus.cancelled);
      }
      _kickOutbox(id);
    } catch (error) {
      pauseOutbox(id);
      onNotice?.call('队列保存失败，已暂停');
    }
  }

  /// Steer a queued prompt directly into the active turn when supported;
  /// otherwise fall back to stopping the current turn and sending it next.
  Future<bool> steerQueued(String id, String promptId) async {
    final item = queuedFor(id).where((p) => p.id == promptId).firstOrNull;
    if (item == null) return false;
    final session = runtime.lookup(id);
    final turn = session?.activePromptId;
    final canSteerInTurn =
        recordById(id)?.thread.linked != true &&
        session != null &&
        turn != null &&
        session.busy &&
        session.supportsSteering &&
        item.text.trim().isNotEmpty &&
        item.attachments.isEmpty &&
        !_compacting.contains(id) &&
        !item.text.trimLeft().startsWith('/');
    if (!canSteerInTurn) {
      await prioritizeQueued(id, promptId);
      return true;
    }
    if (!_steeringIds.add(id)) return false;
    final receipt = 'steer-${_generateConversationId()}';
    _changed();
    try {
      if (_disposed ||
          runtime.lookup(id) != session ||
          session.activePromptId != turn) {
        return false;
      }
      final accepted = await runtime.steer(
        id,
        expectedTurnId: turn,
        requestId: receipt,
        text: item.text,
      );
      if (!accepted) {
        onNotice?.call('当前任务已结束，将按队列继续发送');
        return false;
      }
      if (_disposed || recordById(id) == null) return true;
      await _saveHistorySnapshotNow(id, session.messages);
      await changeQueued(id, promptId, remove: true);
      return true;
    } catch (e) {
      if (!_disposed) {
        onNotice?.call(
          '未能补充到当前任务，已保留在队列中。${DesktopWorkbenchController._cleanErrorMessage(e)}',
        );
      }
      return false;
    } finally {
      _steeringIds.remove(id);
      _changed();
      _kickOutbox(id);
    }
  }

  /// Explicit "stop and send next" never replays or overlaps the running
  /// prompt. The official PromptResponse owns the release of its reservation.
  Future<void> prioritizeQueued(String id, String promptId) async {
    if (!queuedFor(id).any((p) => p.id == promptId)) return;
    pauseOutbox(id);
    await changeQueued(id, promptId, position: 0);
    if (queuedFor(id).firstOrNull?.id != promptId) return;
    if (runtime.lookup(id)?.busy == true) {
      _runNextAfterCancel.add(id);
      try {
        await runtime.cancel(id);
      } catch (error) {
        pauseOutbox(id);
        onNotice?.call('未能停止当前任务');
      }
    } else {
      resumeOutbox(id);
    }
  }

  void _settleOutbox(String id, {required bool succeeded}) {
    final runNext = _runNextAfterCancel.remove(id);
    if (queuedFor(id).isEmpty) {
      _pausedQueues.remove(id);
      return;
    }
    if (runNext) {
      _pausedQueues.remove(id);
    } else if (!succeeded) {
      _pausedQueues.add(id);
    }
    _kickOutbox(id);
  }

  void _kickOutbox(String id) {
    if (_disposed ||
        queuedFor(id).isEmpty ||
        _pausedQueues.contains(id) ||
        isThreadOccupied(id) ||
        _editingQueues.contains(id) ||
        _queueWrites.containsKey(id) ||
        recordById(id)?.archived != false) {
      return;
    }
    _dequeueing.add(id);
    _trackBackground(_deliverNext(id));
  }

  Future<void> _deliverNext(String id) async {
    final item = _outbox[id]!.removeAt(0);
    var submitted = false;
    var handedOff = false;
    try {
      final record = recordById(id);
      if (record == null ||
          item.agentId != record.presetId ||
          (item.sessionId.isNotEmpty && record.sessionId != item.sessionId)) {
        throw StateError('会话已改变，请将待发内容取回草稿');
      }
      // Remove from durable storage before handing the request to the CLI.
      await _saveQueue(id);
      if (_disposed || recordById(id) == null || queuePaused(id)) return;
      if (item.id.startsWith('scheduled-')) {
        if (!_runPending(item.id)) return;
        await _setRun(item.id, DesktopRunStatus.running);
        if (!_runPending(item.id)) return;
        if (_disposed || recordById(id) == null || queuePaused(id)) return;
      }
      _dequeueing.remove(id);
      handedOff = true;
      submitted = await sendMessage(
        id,
        item.text,
        attachments: item.attachments.map(DesktopAttachment.fromJson).toList(),
        fromComposer: false,
        queuedId: item.id,
        requestedModel: item.model,
      );
    } catch (error) {
      onNotice?.call(DesktopWorkbenchController._cleanErrorMessage(error));
    } finally {
      if (!handedOff) _dequeueing.remove(id);
      if (!submitted &&
          !_disposed &&
          recordById(id) != null &&
          !(_agentQueueItem(item.id) && queuePaused(id)) &&
          (!item.id.startsWith('scheduled-') || _runPending(item.id))) {
        _pausedQueues.add(id);
        _outbox.putIfAbsent(id, () => []).insert(0, item);
        if (item.id.startsWith('scheduled-')) {
          await _setRun(
            item.id,
            DesktopRunStatus.queued,
            detail: '等待手动继续队列',
          ).catchError(_scheduleError);
        }
        await _saveQueue(id).catchError((Object _) {
          onNotice?.call('队列写入失败，请先取回草稿');
        });
      }
      if (_agentQueueItem(item.id) && queuedFor(id).isEmpty) {
        _pausedQueues.remove(id);
      }
      _changed();
      _kickOutbox(id);
    }
  }
}
