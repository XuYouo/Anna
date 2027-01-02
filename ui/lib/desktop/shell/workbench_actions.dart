part of 'desktop_workbench_page.dart';

extension _DesktopActions on DesktopWorkbenchPageState {
  Future<void> _scratch() => _createConversationFlow();

  Future<void> _moveToProject(String id) async {
    String? target;
    try {
      target = await controller.pickWorkspace();
    } catch (e) {
      if (mounted) _showSnack('选择目录失败，${workbenchError(e)}');
      return;
    }
    if (!mounted || target == null || target.trim().isEmpty) return;
    await controller.ensureHistoryLoaded(id);
    if (!mounted) return;
    final conversation = controller.recordById(id);
    if (conversation == null || conversation.cwd == target) return;
    final fresh =
        conversation.projectless &&
        conversation.sessionId == null &&
        controller.messagesFor(id).isEmpty &&
        controller.schedules.every((job) => job.threadId != id);
    if (!fresh &&
        !await confirmWorkbenchAction(
          context,
          title: '将会话切换到这个目录？',
          message:
              '$target\n\n草稿和对话记录会保留，下次发送时携带上下文并重新审批。已有文件留在原位置，绑定此会话的定时任务会暂停。',
          action: '切换目录',
        )) {
      return;
    }
    try {
      await controller.moveThread(id, target);
      if (!mounted) return;
      _showPaneIndex(1);
      _focusThread(id);
    } catch (e) {
      if (mounted) _showSnack(workbenchError(e));
    }
  }

  Future<void> _reference(String id) async {
    final target = await showDesktopQuickSearchDialog(
      context,
      conversations: controller.conversations.where((t) => t.id != id).toList(),
      projects: controller.projects,
      busyIds: controller.busyConversationIds,
      transcript: controller.findTranscript,
      storedTranscript: controller.findStoredTranscript,
    );
    if (!mounted || target == null) return;
    await controller.ensureHistoryLoaded(target);
    if (!mounted) return;
    final source = controller.recordById(target);
    if (source == null) return;
    final value = DesktopHandoff.compose(
      controller.messagesFor(target),
      source.thread,
      maxChars: 16000,
      allowLookup: false,
    );
    if (value.isEmpty) {
      _showSnack('所选会话没有可引用的内容');
      return;
    }
    final previous = controller.draftFor(id);
    _draftMessage(
      id,
      [
        if (previous.trim().isNotEmpty) previous,
        '引用会话「${source.title}」\n$value\n',
      ].join('\n\n'),
    );
  }

  Future<void> _showThreadTools(DesktopConversationRecord record) async {
    final id = record.id;
    final actions = <ChatAppBarAction>[
      ChatAppBarAction(
        label: '新建侧聊',
        icon: LucideIcons.messagesSquare,
        onSelected: (_) => _newRelated(id),
      ),
      ChatAppBarAction(
        label: '新建会话分支',
        icon: LucideIcons.gitBranch,
        onSelected: (_) => _newRelated(id, kind: DesktopThreadKind.fork),
      ),
      ChatAppBarAction(
        label: '上下文与审批',
        icon: LucideIcons.settings2,
        onSelected: (_) => showDesktopContext(context, controller, id),
      ),
      ChatAppBarAction(
        label: '引用其他会话',
        icon: LucideIcons.quote,
        onSelected: (_) => _reference(id),
      ),
      ChatAppBarAction(
        label: '切换会话目录',
        icon: LucideIcons.folderInput,
        onSelected: (_) => _moveToProject(id),
      ),
      ChatAppBarAction(
        label: '新建独立会话',
        icon: LucideIcons.folderPlus,
        onSelected: (_) => _scratch(),
      ),
      ChatAppBarAction(
        label: '导入 Agent 会话',
        icon: LucideIcons.history,
        onSelected: (_) => showNativeSessions(context, controller, id),
      ),
      ChatAppBarAction(
        label: 'Git 与工作树',
        icon: LucideIcons.gitFork,
        onSelected: (_) async => _presentWorkspace(1),
      ),
      ChatAppBarAction(
        label: '定时任务',
        icon: LucideIcons.clock3,
        onSelected: (_) => _showSchedulePane(),
      ),
      ChatAppBarAction(
        label: '终端',
        icon: LucideIcons.terminal,
        onSelected: (_) async => _presentWorkspace(2),
      ),
      ChatAppBarAction(
        label: '打开目录',
        icon: LucideIcons.folderOpen,
        onSelected: (_) => _openDirectoryFlow(),
      ),
      ChatAppBarAction(
        label: '新建会话',
        icon: LucideIcons.squarePen,
        onSelected: (_) => _createConversationFlow(),
      ),
    ];
    final action = await showWorkbenchSheet<ChatAppBarAction>(
      context,
      (ctx) => WorkbenchSheet(
        title: '会话与工具',
        height: 460,
        child: ListView(
          children: [
            for (final a in actions)
              OmniSettingsTile(
                title: a.label,
                icon: a.icon,
                translateText: false,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 10,
                ),
                onTap: () => Navigator.pop(ctx, a),
              ),
          ],
        ),
      ),
      width: 480,
    );
    if (action != null && mounted) await action.onSelected(context);
  }

  Future<void> _openProviders([String? id, String? presetId]) async {
    final selected = await openDesktopSettings(
      context,
      controller: controller,
      conversationId: id,
      initialPresetId: presetId,
      initial: DesktopSettingsSection.providers,
    );
    if (!mounted || selected == null) return;
    await _choosePreset(id, selected);
  }

  Future<bool> _choosePreset(
    String? id,
    AgentCliPreset preset, {
    String? model,
  }) async {
    if (id == null) {
      return controller.selectModelForChat(preset, model);
    }
    await controller.ensureHistoryLoaded(id);
    if (!mounted) return false;
    final previous = controller.recordById(id);
    if (previous == null) return false;
    if (previous.presetId != preset.id &&
        controller.messagesFor(id).isNotEmpty) {
      final pending = DesktopHandoff.compose(
        controller.messagesFor(id),
        previous.thread,
        maxChars: controller.handoffBudget(preset.id),
        sinceItemId: previous.thread.bookmarks[preset.id]?.lastItemId,
      );
      if (pending.isNotEmpty &&
          !await confirmWorkbenchAction(
            context,
            title: '交接给 ${preset.name}？',
            message: '下一次发送将附带以下内容。切回原提供商时，可恢复该提供商自己的会话。\n\n$pending',
            action: '切换提供商',
          )) {
        return false;
      }
    }
    try {
      if (!mounted ||
          controller.recordById(id)?.presetId != previous.presetId) {
        return false;
      }
      final ok = await controller.selectModelForChat(
        preset,
        model,
        conversationId: id,
      );
      if (ok && previous.presetId != preset.id) {
        if (controller.selectedConversationId == id) {
          controller.setDefaultPreset(preset.id);
        }
        _showSnack('已选择 ${preset.name}');
      }
      return ok;
    } catch (e) {
      _showSnack(workbenchError(e));
      return false;
    }
  }

  void _focusThread(String id) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          _schedulesOpen ||
          ModalRoute.of(context)?.isCurrent == false) {
        return;
      }
      if (controller.sideConversation?.id == id &&
          controller.workspacePanelOpen) {
        _sideKey.currentState?.requestComposerFocus();
      } else if ((controller.selectedConversationId ?? _homeDraftKey) == id) {
        _composerKey.currentState?.requestComposerFocus();
      }
    });
  }

  Future<void> _newRelated(
    String id, {
    DesktopThreadKind kind = DesktopThreadKind.side,
    String? prompt,
    String? throughMessageId,
    ChatMessageModel? editFrom,
    bool send = false,
  }) async {
    if (kind == DesktopThreadKind.side &&
        (!send || prompt == null || prompt.trim().isEmpty)) {
      final parent = controller.recordById(id);
      if (parent == null || parent.thread.linked) return;
      _openPendingSideChat(
        parent,
        throughMessageId: throughMessageId,
        initialDraft: prompt ?? '',
      );
      return;
    }
    try {
      final child = await controller.startRelated(
        id,
        kind: kind,
        initialDraft: prompt,
        throughMessageId: throughMessageId,
        beforeMessageId: editFrom?.id,
        reveal: kind == DesktopThreadKind.fork,
      );
      if (child == null || !mounted) return;
      if (kind != DesktopThreadKind.fork) {
        _openAgent((owner: child, nativeKey: null));
      }
      if (editFrom != null) {
        _recallMessage(child, editFrom);
        _showSnack('已在新分支中打开问题，原会话和文件已保留');
      } else if (send && prompt != null && prompt.trim().isNotEmpty) {
        unawaited(controller.submitComposer(child, prompt));
      } else {
        unawaited(controller.ensureSessionOpen(child));
      }
      _focusThread(child);
    } catch (e) {
      _showSnack(workbenchError(e));
    }
  }

  void _openPendingSideChat(
    DesktopConversationRecord parent, {
    String? throughMessageId,
    String initialDraft = '',
    _RightPaneTab? replaceTab,
  }) {
    final pending = _PendingSideChat(
      id: _nextPendingSideId++,
      parentId: parent.id,
      throughMessageId: throughMessageId,
      initialDraft: initialDraft,
    );
    _pendingSideChats[pending.id] = pending;
    final tab = _RightPaneTab.pendingSide(pending.id);
    if (replaceTab != null) {
      _replaceOrSelectRightPaneTab(parent, parent.cwd, replaceTab, tab);
    } else {
      _selectRightPaneTab(parent, parent.cwd, tab, replaceActiveNewTab: true);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_schedulesOpen && controller.workspacePanelOpen) {
        _sideKey.currentState?.requestComposerFocus();
      }
    });
  }

  Future<void> _sendFromPendingSideChat(
    DesktopConversationRecord parent,
    _PendingSideChat pending,
  ) async {
    if (pending.sending) return;
    final text = pending.draft;
    final files = List<DesktopAttachment>.of(pending.attachments);
    if (text.trim().isEmpty && files.isEmpty) return;
    if (controller.recordById(parent.id) == null) return;
    final scope = _rightPaneScope(parent);
    final pendingTab = _RightPaneTab.pendingSide(pending.id);
    pending.sending = true;
    _updateAgentPanel(() {});
    try {
      final preset = pending.presetIdOverride == null
          ? null
          : controller.presetById(pending.presetIdOverride!);
      final childId = await controller.startRelated(
        parent.id,
        kind: DesktopThreadKind.side,
        preset: preset,
        model: pending.modelIdOverride,
        initialDraft: text,
        throughMessageId: pending.throughMessageId,
        reveal: false,
      );
      if (childId == null || !mounted) {
        pending.sending = false;
        _updateAgentPanel(() {});
        return;
      }
      if (pending.permissionOverride != null) {
        controller.setPermissionPolicy(childId, pending.permissionOverride!);
      }
      if (files.isNotEmpty) {
        controller.addAttachmentList(childId, files);
      }
      _pendingSideChats.remove(pending.id);
      final realTab = _RightPaneTab.agent((owner: childId, nativeKey: null));
      final list = _rightPaneTabs[scope];
      if (list != null) {
        final idx = list.indexOf(pendingTab);
        if (idx >= 0) {
          list[idx] = realTab;
        } else if (!list.contains(realTab)) {
          list.add(realTab);
        }
      }
      _activeRightTabs[scope] = realTab;
      _lastKnownSideIds[scope] = childId;
      controller.showRelated(childId);
      _updateAgentPanel(() {});
      unawaited(_sendFromComposer(childId, parseCommands: false));
      _focusThread(childId);
    } catch (error) {
      pending.sending = false;
      if (mounted) {
        _showSnack('创建侧聊失败：${workbenchError(error)}');
        _updateAgentPanel(() {});
      }
    }
  }

  Future<void> _addAttachmentsToPendingSide(_PendingSideChat pending) async {
    final picked = await controller.pickAttachments();
    if (!mounted ||
        picked.isEmpty ||
        !_pendingSideChats.containsKey(pending.id)) {
      return;
    }
    final existing = pending.attachments.map((f) => f.path).toSet();
    for (final file in picked) {
      if (existing.add(file.path)) pending.attachments.add(file);
    }
    _updateAgentPanel(() {});
  }

  Future<void> _receiveFilesForPendingSide(
    _PendingSideChat pending,
    List<String> paths,
  ) async {
    if (paths.isEmpty || !_pendingSideChats.containsKey(pending.id)) return;
    final added = <DesktopAttachment>[];
    for (final path in paths.toSet()) {
      final stat = await FileStat.stat(path);
      if (stat.type == FileSystemEntityType.directory) {
        added.add(
          DesktopAttachment(
            name: desktopFileName(path),
            path: path,
            kind: DesktopAttachmentKind.directory,
          ),
        );
      } else if (stat.type == FileSystemEntityType.file) {
        added.add(DesktopAttachment.fromPath(path, size: stat.size));
      }
    }
    if (!mounted ||
        added.isEmpty ||
        !_pendingSideChats.containsKey(pending.id)) {
      return;
    }
    final existing = pending.attachments.map((f) => f.path).toSet();
    for (final file in added) {
      if (existing.add(file.path)) pending.attachments.add(file);
    }
    _updateAgentPanel(() {});
  }

  Widget _buildPendingSideChatBody(
    DesktopConversationRecord parent,
    _PendingSideChat pending,
  ) {
    final palette = context.omniPalette;
    final contentWidth = controller.chatContentWidth;
    final composerFontSize = (controller.chatFontSize - 1).clamp(11.0, 21.0);
    final activePresetId = pending.presetIdOverride ?? parent.presetId;
    final effectivePermission =
        pending.permissionOverride ?? parent.permissionPolicy;
    final homeGreeting = HomeGreetingSettingsService.notifier.value;

    return DesktopFileDropTarget(
      onDrop: (paths) => unawaited(_receiveFilesForPendingSide(pending, paths)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: palette.surfaceSecondary,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      alignment: Alignment.center,
                      child: Icon(
                        LucideIcons.messagesSquare,
                        size: 19,
                        color: palette.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      '侧聊',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: palette.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      pending.throughMessageId != null
                          ? '基于所选消息之前的上下文展开临时讨论，发送首条消息后才会保存。'
                          : '基于「${parent.title}」的上下文展开临时讨论，发送首条消息后才会保存。',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 1.5,
                        color: palette.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          DesktopComposer(
            key: _sideKey,
            maxWidth: contentWidth,
            fontSize: composerFontSize,
            commands: const [],
            modelMentions: (query) =>
                controller.modelMentions(query, conversationId: parent.id),
            phrases: homeGreeting.quickPrompts,
            onMention: (path) {
              final normalized = normalizeDesktopPath(path);
              if (pending.attachments.every((a) => a.path != normalized)) {
                pending.attachments.add(DesktopAttachment.fromPath(normalized));
                _updateAgentPanel(() {});
              }
            },
            onPasteImages: (images) {
              final existing = pending.attachments.map((f) => f.path).toSet();
              for (final image in images) {
                if (existing.add(image.path)) pending.attachments.add(image);
              }
              _updateAgentPanel(() {});
            },
            queueEnabled: false,
            modelControl: DesktopModelPicker(
              controller: controller,
              conversationId: null,
              presetId: activePresetId,
              onSelect: (preset, model) async {
                pending.presetIdOverride = preset.id;
                pending.modelIdOverride = model;
                _updateAgentPanel(() {});
                return true;
              },
              onManage: (presetId) => _openProviders(null, presetId),
              onFocus: () => _sideKey.currentState?.requestComposerFocus(),
              readOnly: pending.sending,
            ),
            conversationId: pending.composerKey,
            initialDraft: pending.draft,
            onDraftChanged: (value) => pending.draft = value,
            attachments: List<DesktopAttachment>.unmodifiable(
              pending.attachments,
            ),
            onAddAttachments: () =>
                unawaited(_addAttachmentsToPendingSide(pending)),
            onRemoveAttachment: (path) {
              pending.attachments.removeWhere((a) => a.path == path);
              _updateAgentPanel(() {});
            },
            busy: pending.sending,
            sending: pending.sending,
            onSend: () => unawaited(_sendFromPendingSideChat(parent, pending)),
            onCancel: () {},
            sendWithEnter: controller.sendWithEnter,
            renderMarkdown: controller.composerMarkdown,
            preferSteer: controller.preferSteer,
            permissionControl: DesktopPermissionButton(
              key: ValueKey('permission-${pending.composerKey}'),
              controller: controller,
              overridePolicy: effectivePermission,
              overridePresetId: activePresetId,
              onOverrideSelected: (policy) {
                pending.permissionOverride = policy;
                controller.setDefaultPermissionPolicy(policy);
                _updateAgentPanel(() {});
              },
            ),
            externalFocusNode: _sideFocus,
            cwd: parent.cwd,
          ),
        ],
      ),
    );
  }

  Future<void> _openQueuedInSideChat(String id, String promptId) async {
    final item = controller
        .queuedFor(id)
        .where((prompt) => prompt.id == promptId)
        .firstOrNull;
    if (item == null) return;
    final files = item.attachments.map(DesktopAttachment.fromJson).toList();
    try {
      final child = await controller.startRelated(
        id,
        kind: DesktopThreadKind.side,
        initialDraft: item.text,
      );
      if (child == null || !mounted) return;
      if (files.isNotEmpty) {
        controller.addAttachmentList(child, files);
      }
      _openAgent((owner: child, nativeKey: null));
      await controller.changeQueued(id, promptId, remove: true);
      if (!mounted) return;
      if (item.text.trim().isNotEmpty || files.isNotEmpty) {
        unawaited(
          controller.submitComposer(child, item.text, attachments: files),
        );
      } else {
        unawaited(controller.ensureSessionOpen(child));
      }
      _focusThread(child);
    } catch (e) {
      if (mounted) _showSnack(workbenchError(e));
    }
  }

  void _selectMain(String id) {
    _showChatPane();
    controller.selectConversation(id);
    _showPaneIndex(1);
    _focusThread(id);
  }

  void _presentWorkspace(int tab) {
    if (_schedulesOpen) _showChatPane();
    final record = controller.selectedConversation;
    final cwd = record?.cwd ?? controller.newChatCwd;
    if (tab == 2) {
      final terminalCwd = cwd ?? _terminalFallbackCwd;
      if (launchDesktopPty != null) {
        final existing =
            _terminals.current(terminalCwd) ??
            _terminals.tabs(terminalCwd).lastOrNull;
        if (existing != null) {
          _selectRightPaneTab(
            record,
            cwd,
            _RightPaneTab.terminal(existing.id),
            replaceActiveNewTab: true,
          );
        } else {
          _openNewTerminalTab(record, cwd, replaceActiveNewTab: true);
        }
      } else if (cwd != null) {
        _selectRightPaneTab(
          record,
          cwd,
          _RightPaneTab.commandTerminal,
          replaceActiveNewTab: true,
        );
      } else {
        _showSnack('请先选择项目，或发送消息创建独立目录');
      }
      return;
    }
    if (cwd == null) {
      _showSnack('请先选择项目，或发送消息创建独立目录');
      return;
    }
    _selectRightPaneTab(
      record,
      cwd,
      tab == 1 ? _RightPaneTab.git : _RightPaneTab.files,
      replaceActiveNewTab: true,
    );
  }

  bool _isTerminalTabActive() {
    if (!controller.workspacePanelOpen || _schedulesOpen) {
      return false;
    }
    final record = controller.selectedConversation;
    final cwd = record?.cwd ?? controller.newChatCwd;
    final tabs = _liveRightPaneTabs(record, cwd);
    final active = _resolveActiveRightTab(record, cwd, tabs);
    return active.kind == _RightPaneTabKind.terminal ||
        active.kind == _RightPaneTabKind.commandTerminal;
  }

  void _toggleTerminal() {
    if (_isTerminalTabActive()) {
      _closeWorkspacePane();
      _focusThread(controller.selectedConversationId ?? _homeDraftKey);
      return;
    }
    _presentWorkspace(2);
  }

  void _toggleFiles() {
    _toggleRightPaneUser();
  }

  Future<void> _guardWorkspaceMutation(
    String cwd, {
    required bool removing,
  }) async {
    final base = await WorkspaceFs.canonicalize(cwd);
    Future<bool> within(String path) async {
      final location = await WorkspaceFs.canonicalize(path);
      return location == base || location.startsWith('$base/');
    }

    for (final r in controller.conversations) {
      if (await within(r.cwd) &&
          (controller.isThreadOccupied(r.id) ||
              controller.queuedFor(r.id).isNotEmpty)) {
        throw const WorkspaceGitException('目录里有正在执行或排队的会话，请先处理这些任务');
      }
    }
    if (removing) {
      for (final job in controller.schedules) {
        if (job.enabled && await within(job.cwd)) {
          throw const WorkspaceGitException('请先停用使用此目录的定时任务');
        }
      }
      for (final path in _terminals.runningDirectories.toList()) {
        if (await within(path)) {
          throw const WorkspaceGitException('请先关闭此目录中的终端');
        }
      }
    }
  }

  Future<void> _openWorktree(
    DesktopConversationRecord? record,
    WorkspaceWorktree tree,
  ) async {
    if (!await Directory(tree.path).exists() || !mounted) {
      if (mounted) _showSnack('工作树目录不存在');
      return;
    }
    if (record != null) {
      if (controller.launcherMissing(record)) {
        await _openProviders(record.id);
        return;
      }
      await controller.selectModelForChat(
        controller.presetById(record.presetId),
        record.modelId,
      );
    }
    if (!mounted) return;
    try {
      controller.beginNewChat(
        cwd: tree.path,
        modeId: record?.modeId,
        branch: tree.branch,
      );
      _showNewChat();
    } catch (error) {
      _showSnack(workbenchError(error));
    }
  }

  Future<void> _reviewTurn(
    DesktopConversationRecord record,
    ChatMessageModel message,
  ) async {
    try {
      final changes = await controller.store.turnChanges(record.id, message.id);
      if (changes == null) throw StateError('本轮文件历史已不可用');
      final fs = await WorkspaceFs.load(record.cwd);
      final git = WorkspaceGit(cwd: fs.root, fs: fs);
      final view = await git.compareTurn(changes);
      if (!mounted || controller.recordById(record.id) == null) return;
      await Navigator.of(context).push<void>(
        OmniPageRoute<void>(
          builder: (ctx) => WorkspaceReviewView(
            git: git,
            comparison: view,
            onBack: () => Navigator.of(ctx).pop(),
            onComment: (text) => _appendReviewComment(record.id, text),
            onRestore: !changes.canRestore || fs.root != changes.root
                ? null
                : (path, redo) async {
                    final current = controller.recordById(record.id);
                    if (current == null || current.cwd != record.cwd) {
                      throw StateError('会话目录已更改');
                    }
                    await _guardWorkspaceMutation(record.cwd, removing: false);
                    await git.restoreTurnFile(changes, path, redo: redo);
                  },
            restoreDeletes: (path, redo) => redo
                ? changes.files[path]?.after == null
                : changes.files[path]?.before == null,
          ),
        ),
      );
    } catch (error) {
      if (mounted) _showSnack(workbenchError(error));
    }
  }

  void _appendReviewComment(String id, String text) {
    if (!mounted) return;
    final draft = controller.draftFor(id);
    controller.setDraft(id, draft.isEmpty ? text : '$draft\n$text');
    if ((controller.selectedConversationId ?? _homeDraftKey) == id &&
        !_schedulesOpen) {
      _showPaneIndex(1);
      _focusThread(id);
    }
  }

  String _rightPaneScope(DesktopConversationRecord? record) =>
      record?.id ?? _homeDraftKey;

  List<_RightPaneTab> _liveRightPaneTabs(
    DesktopConversationRecord? record,
    String? cwd,
  ) {
    final scope = _rightPaneScope(record);
    final terminalCwd = cwd ?? _terminalFallbackCwd;
    final stored = _rightPaneTabs.putIfAbsent(scope, () => <_RightPaneTab>[]);
    final live = <_RightPaneTab>[];
    for (final tab in stored) {
      final valid = switch (tab.kind) {
        _RightPaneTabKind.newTab => true,
        _RightPaneTabKind.files ||
        _RightPaneTabKind.git ||
        _RightPaneTabKind.commandTerminal => cwd != null,
        _RightPaneTabKind.terminal =>
          _terminals.byId(terminalCwd, tab.terminalId!) != null,
        _RightPaneTabKind.pendingSide =>
          record != null &&
              _pendingSideChats[tab.pendingSideId!]?.parentId == record.id,
        _RightPaneTabKind.agent =>
          record != null &&
              controller.recordById(tab.agent!.owner)?.archived == false &&
              (tab.agent!.nativeKey == null ||
                  controller.nativeThread(
                        tab.agent!.owner,
                        tab.agent!.nativeKey!,
                      ) !=
                      null),
      };
      if (valid && !live.contains(tab)) live.add(tab);
    }
    if (cwd != null) {
      for (final session in _terminals.tabs(cwd)) {
        final tab = _RightPaneTab.terminal(session.id);
        if (!live.contains(tab)) live.add(tab);
      }
    }
    if (record != null) {
      final side = controller.sideConversation;
      if (side != null) {
        final tab = _RightPaneTab.agent((owner: side.id, nativeKey: null));
        if (!live.contains(tab)) live.add(tab);
      }
      final panel = _subagentPanels[record.id];
      if (panel != null &&
          controller.recordById(panel.owner)?.archived == false &&
          (panel.nativeKey == null ||
              controller.nativeThread(panel.owner, panel.nativeKey!) != null)) {
        final tab = _RightPaneTab.agent(panel);
        if (!live.contains(tab)) live.add(tab);
      }
    }
    if (live.isEmpty) {
      live.add(_RightPaneTab.newTab(_nextNewTabId++));
    }
    stored
      ..clear()
      ..addAll(live);
    return live;
  }

  _RightPaneTab _resolveActiveRightTab(
    DesktopConversationRecord? record,
    String? cwd,
    List<_RightPaneTab> tabs,
  ) {
    final scope = _rightPaneScope(record);
    final sideId = record == null ? null : controller.sideConversation?.id;
    final previousSideId = _lastKnownSideIds[scope];
    if (sideId != previousSideId) {
      _lastKnownSideIds[scope] = sideId;
      if (sideId != null) {
        final sideTab = _RightPaneTab.agent((owner: sideId, nativeKey: null));
        if (tabs.contains(sideTab)) {
          _activeRightTabs[scope] = sideTab;
          return sideTab;
        }
      }
    }
    final active = _activeRightTabs[scope];
    if (active != null && tabs.contains(active)) {
      return active;
    }
    if (record != null) {
      final panel = _subagentPanels[record.id];
      if (panel != null) {
        final panelTab = _RightPaneTab.agent(panel);
        if (tabs.contains(panelTab)) {
          _activeRightTabs[scope] = panelTab;
          return panelTab;
        }
      }
      if (sideId != null) {
        final sideTab = _RightPaneTab.agent((owner: sideId, nativeKey: null));
        if (tabs.contains(sideTab)) {
          _activeRightTabs[scope] = sideTab;
          return sideTab;
        }
      }
    }
    final fallback = tabs.first;
    _activeRightTabs[scope] = fallback;
    return fallback;
  }

  void _openNewRightPaneTab(DesktopConversationRecord? record, String? cwd) {
    final tab = _RightPaneTab.newTab(_nextNewTabId++);
    _selectRightPaneTab(record, cwd, tab);
  }

  void _replaceOrSelectRightPaneTab(
    DesktopConversationRecord? record,
    String? cwd,
    _RightPaneTab sourceNewTab,
    _RightPaneTab target,
  ) {
    final scope = _rightPaneScope(record);
    final tabs = _liveRightPaneTabs(record, cwd);
    final list = _rightPaneTabs[scope]!;
    final existingIdx = list.indexOf(target);
    final sourceIdx = list.indexOf(sourceNewTab);
    if (existingIdx >= 0) {
      if (sourceIdx >= 0 && sourceNewTab != target) {
        list.removeAt(sourceIdx);
      }
    } else if (sourceIdx >= 0) {
      list[sourceIdx] = target;
    } else if (!tabs.contains(target)) {
      list.add(target);
    }
    _selectRightPaneTab(record, cwd, target);
  }

  void _selectRightPaneTab(
    DesktopConversationRecord? record,
    String? cwd,
    _RightPaneTab tab, {
    bool replaceActiveNewTab = false,
  }) {
    final scope = _rightPaneScope(record);
    final terminalCwd = cwd ?? _terminalFallbackCwd;
    final tabs = _liveRightPaneTabs(record, cwd);
    final list = _rightPaneTabs[scope]!;
    final current = _activeRightTabs[scope];
    if (replaceActiveNewTab &&
        current != null &&
        current.kind == _RightPaneTabKind.newTab &&
        tab.kind != _RightPaneTabKind.newTab) {
      final existingIdx = list.indexOf(tab);
      final currentIdx = list.indexOf(current);
      if (existingIdx >= 0) {
        if (currentIdx >= 0) list.removeAt(currentIdx);
      } else if (currentIdx >= 0) {
        list[currentIdx] = tab;
      } else {
        list.add(tab);
      }
    } else if (!tabs.contains(tab)) {
      list.add(tab);
    }
    _activeRightTabs[scope] = tab;
    switch (tab.kind) {
      case _RightPaneTabKind.newTab:
      case _RightPaneTabKind.pendingSide:
        if (!controller.workspacePanelOpen) {
          controller.setWorkspacePanelOpen(true);
        }
      case _RightPaneTabKind.files:
        _workspaceTab.value = 0;
        if (!controller.workspacePanelOpen) {
          controller.setWorkspacePanelOpen(true);
        }
      case _RightPaneTabKind.git:
        _workspaceTab.value = 1;
        if (!controller.workspacePanelOpen) {
          controller.setWorkspacePanelOpen(true);
        }
      case _RightPaneTabKind.commandTerminal:
        _workspaceTab.value = 2;
        if (!controller.workspacePanelOpen) {
          controller.setWorkspacePanelOpen(true);
        }
      case _RightPaneTabKind.terminal:
        _terminals.selectById(terminalCwd, tab.terminalId!);
        if (!controller.workspacePanelOpen) {
          controller.setWorkspacePanelOpen(true);
        }
      case _RightPaneTabKind.agent:
        final target = tab.agent!;
        if (record != null) {
          final isIndex = target.owner == record.id && target.nativeKey == null;
          if (target.nativeKey == null && !isIndex) {
            _subagentPanels.remove(record.id);
            _lastKnownSideIds[scope] = target.owner;
            controller.showRelated(target.owner);
            _focusThread(target.owner);
          } else {
            _subagentPanels[record.id] = target;
            if (!controller.workspacePanelOpen) {
              controller.setWorkspacePanelOpen(true);
            }
          }
        }
    }
    _showPaneIndex(2);
    _updateAgentPanel(() {});
  }

  void _openNewTerminalTab(
    DesktopConversationRecord? record,
    String? cwd, {
    _RightPaneTab? replaceTab,
    bool replaceActiveNewTab = false,
  }) {
    final terminalCwd = cwd ?? _terminalFallbackCwd;
    if (launchDesktopPty != null) {
      try {
        final session = _terminals.start(terminalCwd);
        final tab = _RightPaneTab.terminal(session.id);
        if (replaceTab != null) {
          _replaceOrSelectRightPaneTab(record, cwd, replaceTab, tab);
        } else {
          _selectRightPaneTab(
            record,
            cwd,
            tab,
            replaceActiveNewTab: replaceActiveNewTab,
          );
        }
      } catch (error) {
        _showSnack('无法启动终端：${workbenchError(error)}');
      }
      return;
    }
    if (cwd == null) {
      _showSnack('请先选择项目，或发送消息创建独立目录');
      return;
    }
    if (replaceTab != null) {
      _replaceOrSelectRightPaneTab(
        record,
        cwd,
        replaceTab,
        _RightPaneTab.commandTerminal,
      );
    } else {
      _selectRightPaneTab(
        record,
        cwd,
        _RightPaneTab.commandTerminal,
        replaceActiveNewTab: replaceActiveNewTab,
      );
    }
  }

  Future<void> _closeRightPaneTab(
    DesktopConversationRecord? record,
    String? cwd,
    _RightPaneTab tab,
  ) async {
    final scope = _rightPaneScope(record);
    final terminalCwd = cwd ?? _terminalFallbackCwd;
    if (tab.kind == _RightPaneTabKind.terminal) {
      final session = _terminals.byId(terminalCwd, tab.terminalId!);
      if (session != null && session.running) {
        final confirmed = await confirmWorkbenchAction(
          context,
          title: '结束终端？',
          message: '将关闭当前 shell 和其中运行的前台进程。',
          action: '结束',
          destructive: true,
        );
        if (!confirmed || !mounted) return;
      }
      if (session != null) _terminals.close(session);
    }

    final tabs = _liveRightPaneTabs(record, cwd);
    final index = tabs.indexOf(tab);
    final wasActive = _resolveActiveRightTab(record, cwd, tabs) == tab;
    final remaining = tabs.where((t) => t != tab).toList();
    _rightPaneTabs[scope]?.remove(tab);

    if (tab.kind == _RightPaneTabKind.pendingSide) {
      _pendingSideChats.remove(tab.pendingSideId!);
    }

    if (tab.kind == _RightPaneTabKind.agent && record != null) {
      final target = tab.agent!;
      if (_subagentPanels[record.id] == target) {
        _subagentPanels.remove(record.id);
      }
      if (target.nativeKey == null &&
          controller.sideConversation?.id == target.owner) {
        _lastKnownSideIds[scope] = null;
        controller.hideRelated(revealWorkspace: remaining.isNotEmpty);
      }
    }

    if (remaining.isEmpty) {
      _activeRightTabs.remove(scope);
      _rightPaneTabs.remove(scope);
      _closeWorkspacePane();
      return;
    }
    if (wasActive) {
      final next = remaining[(index - 1).clamp(0, remaining.length - 1)];
      _selectRightPaneTab(record, cwd, next);
    } else {
      _updateAgentPanel(() {});
    }
  }

  DesktopRightPaneTabSpec _tabSpecFor(
    DesktopConversationRecord? record,
    _RightPaneTab tab, {
    required bool active,
    required int terminalCount,
    required int terminalOrdinal,
  }) {
    switch (tab.kind) {
      case _RightPaneTabKind.newTab:
        return DesktopRightPaneTabSpec(
          id: tab.id,
          tabKey: ValueKey('right-pane-tab-new-${tab.newTabId}'),
          label: '新标签页',
          icon: const Icon(LucideIcons.plus),
        );
      case _RightPaneTabKind.pendingSide:
        return DesktopRightPaneTabSpec(
          id: tab.id,
          tabKey: ValueKey('right-pane-tab-pending-side-${tab.pendingSideId}'),
          label: '侧聊',
          tooltip: '临时侧聊（发送消息后才会保存）',
          icon: const Icon(LucideIcons.messagesSquare),
        );
      case _RightPaneTabKind.files:
        return DesktopRightPaneTabSpec(
          id: tab.id,
          tabKey: const ValueKey('right-pane-tab-files'),
          label: '文件',
          icon: const Icon(LucideIcons.folderOpen),
        );
      case _RightPaneTabKind.git:
        return DesktopRightPaneTabSpec(
          id: tab.id,
          tabKey: const ValueKey('right-pane-tab-git'),
          label: 'Git',
          icon: const Icon(LucideIcons.gitBranch),
        );
      case _RightPaneTabKind.commandTerminal:
        return DesktopRightPaneTabSpec(
          id: tab.id,
          tabKey: const ValueKey('right-pane-tab-terminal'),
          label: '终端',
          icon: const Icon(LucideIcons.terminal),
        );
      case _RightPaneTabKind.terminal:
        final label = terminalCount <= 1 ? '终端' : '终端 $terminalOrdinal';
        return DesktopRightPaneTabSpec(
          id: tab.id,
          tabKey: ValueKey('right-pane-tab-terminal-${tab.terminalId}'),
          label: label,
          icon: const Icon(LucideIcons.terminal),
        );
      case _RightPaneTabKind.agent:
        final target = tab.agent!;
        final isIndex = record != null &&
            target.owner == record.id &&
            target.nativeKey == null;
        if (target.nativeKey != null) {
          final native = controller.nativeThread(
            target.owner,
            target.nativeKey!,
          )!;
          return DesktopRightPaneTabSpec(
            id: tab.id,
            tabKey: ValueKey('right-pane-tab-native-${native.key}'),
            closeButtonKey: active ? const ValueKey('native-close-side') : null,
            label: native.title,
            tooltip: native.title,
            icon: AgentBrandIcon(agentId: native.providerId, size: 14),
          );
        }
        if (isIndex) {
          return DesktopRightPaneTabSpec(
            id: tab.id,
            tabKey: const ValueKey('right-pane-tab-subagents'),
            label: '子智能体',
            icon: const Icon(LucideIcons.network),
          );
        }
        final conv = controller.recordById(target.owner)!;
        final isReadOnlyLinked = conv.thread.linked;
        return DesktopRightPaneTabSpec(
          id: tab.id,
          tabKey: ValueKey('right-pane-tab-side-${conv.id}'),
          closeButtonKey: active && isReadOnlyLinked
              ? const ValueKey('native-close-side')
              : null,
          label: conv.title,
          tooltip: '${conv.title}\n${conv.cwd}',
          icon: isReadOnlyLinked
              ? const Icon(LucideIcons.monitor)
              : conv.thread.kind == DesktopThreadKind.delegated
              ? AgentBrandIcon(agentId: conv.presetId, size: 14)
              : const Icon(LucideIcons.messagesSquare),
        );
    }
  }

  List<Widget> _trailingActionsForRightTab(
    DesktopConversationRecord? record,
    _RightPaneTab active,
  ) {
    if (active.kind != _RightPaneTabKind.agent || record == null) {
      return const <Widget>[];
    }
    final target = active.agent!;
    final isIndex = target.owner == record.id && target.nativeKey == null;
    if (isIndex) {
      final rows = _AgentRowData.collect(controller, record.id);
      if (controller.isThreadOccupied(record.id) ||
          rows.any((a) => a.native == null && a.running)) {
        return [
          DesktopToolbarIconButton(
            icon: LucideIcons.square,
            size: 28,
            iconSize: 14,
            tooltip: '停止父任务和委派任务',
            onPressed: () => unawaited(controller.cancel(record.id)),
          ),
        ];
      }
      return const <Widget>[];
    }
    final owner = controller.recordById(target.owner);
    if (owner == null) return const <Widget>[];
    final native = target.nativeKey == null
        ? null
        : controller.nativeThread(target.owner, target.nativeKey!);
    if (native != null || owner.thread.linked) {
      final row = _AgentRowData(
        controller,
        owner,
        native,
        0,
        native?.child.parentTurns ?? owner.thread.parentTurns,
      );
      final siblings = controller.nativeThreads(owner.id);
      final parent = native == null
          ? null
          : siblings.where((t) => t.isParentOf(native)).firstOrNull;
      return [
        if (parent != null || owner.id != record.id)
          DesktopToolbarIconButton(
            key: const ValueKey('native-back-false'),
            icon: LucideIcons.arrowLeft,
            size: 28,
            iconSize: 14,
            tooltip: '回到上级会话',
            onPressed: () {
              if (parent != null) {
                _openAgent((owner: owner.id, nativeKey: parent.key), main: false);
              } else {
                _openAgent((owner: owner.id, nativeKey: null), main: false);
              }
            },
          ),
        if (row.canStop)
          DesktopToolbarIconButton(
            icon: LucideIcons.square,
            size: 28,
            iconSize: 14,
            tooltip: '停止子智能体',
            onPressed: row.stop,
          ),
        DesktopToolbarIconButton(
          key: const ValueKey('native-open-main'),
          icon: LucideIcons.maximize2,
          size: 28,
          iconSize: 14,
          tooltip: '在主区域打开',
          onPressed: () => _openAgent(target, main: true),
        ),
      ];
    }
    return [
      DesktopToolbarIconButton(
        key: const ValueKey('bring-side-result'),
        icon: LucideIcons.cornerDownLeft,
        size: 28,
        iconSize: 14,
        tooltip: '把最新回复带回主对话草稿',
        onPressed:
            controller.resultFor(owner.id) == null ||
                controller.isThreadOccupied(owner.id)
            ? null
            : () {
                if (controller.bringResultToParent(owner.id)) {
                  _rightPaneTabs[record.id]?.remove(active);
                  _activeRightTabs.remove(record.id);
                  _lastKnownSideIds[record.id] = null;
                  _showPaneIndex(1);
                  _focusThread(record.id);
                }
              },
      ),
      DesktopToolbarIconButton(
        icon: LucideIcons.maximize2,
        size: 28,
        iconSize: 14,
        tooltip: '在主区域打开',
        onPressed: () => _selectMain(owner.id),
      ),
    ];
  }

  Widget _workspaceContent(
    DesktopConversationRecord? record, {
    bool narrow = false,
  }) {
    final cwd = record?.cwd ?? controller.newChatCwd;
    final terminalCwd = cwd ?? _terminalFallbackCwd;
    final inputId = record?.id ?? _homeDraftKey;
    final tabs = _liveRightPaneTabs(record, cwd);
    final active = _resolveActiveRightTab(record, cwd, tabs);

    if (active.kind == _RightPaneTabKind.files && _workspaceTab.value != 0) {
      _workspaceTab.value = 0;
    } else if (active.kind == _RightPaneTabKind.git &&
        _workspaceTab.value != 1) {
      _workspaceTab.value = 1;
    } else if (active.kind == _RightPaneTabKind.commandTerminal &&
        _workspaceTab.value != 2) {
      _workspaceTab.value = 2;
    }

    final terminalTabs = [
      for (final tab in tabs)
        if (tab.kind == _RightPaneTabKind.terminal) tab,
    ];
    final specs = <DesktopRightPaneTabSpec>[
      for (final tab in tabs)
        _tabSpecFor(
          record,
          tab,
          active: tab == active,
          terminalCount: terminalTabs.length,
          terminalOrdinal: terminalTabs.indexOf(tab) + 1,
        ),
    ];

    Widget? narrowLeading;
    if (narrow) {
      narrowLeading = ListenableBuilder(
        listenable: DesktopWindowChrome.instance,
        builder: (context, _) {
          final leftPad = DesktopWindowChrome.instance.hasIntegratedTrafficLights
              ? kDesktopTrafficLightInset - 8.0
              : 0.0;
          return Padding(
            padding: EdgeInsets.only(left: leftPad),
            child: DesktopToolbarIconButton(
              icon: LucideIcons.arrowLeft,
              tooltip: '返回对话',
              size: 28,
              iconSize: 15,
              onPressed: () => _showPaneIndex(1),
            ),
          );
        },
      );
    }

    final hasWorkspaceTab = tabs.any(
      (t) =>
          t.kind == _RightPaneTabKind.files ||
          t.kind == _RightPaneTabKind.git ||
          t.kind == _RightPaneTabKind.commandTerminal,
    );
    final workspaceTabActive =
        active.kind == _RightPaneTabKind.files ||
        active.kind == _RightPaneTabKind.git ||
        active.kind == _RightPaneTabKind.commandTerminal;
    if (cwd != null && workspaceTabActive) {
      _mountedWorkspaceCwd = cwd;
    } else if (cwd == null || !hasWorkspaceTab || _mountedWorkspaceCwd != cwd) {
      _mountedWorkspaceCwd = null;
    }
    final keepWorkspaceMounted =
        cwd != null && hasWorkspaceTab && _mountedWorkspaceCwd == cwd;
    final backgroundActive = AppBackgroundService.current.isActive;

    Widget? activeNonWorkspaceBody;
    switch (active.kind) {
      case _RightPaneTabKind.newTab:
        final existingSideChats = record == null
            ? const <DesktopConversationRecord>[]
            : controller
                  .childrenOf(record.id)
                  .where((c) => c.thread.kind == DesktopThreadKind.side)
                  .toList(growable: false);
        activeNonWorkspaceBody = DesktopRightPaneNewTab(
          key: ValueKey('new-tab-body-${active.newTabId}-${cwd ?? 'none'}'),
          cwd: cwd,
          transparentBackground: backgroundActive,
          projects: cwd == null
              ? controller.projects
              : const <DesktopProjectGroup>[],
          onOpenDirectory: () => unawaited(_openDirectoryFlow()),
          onSelectProject: (path) => unawaited(_chooseDraftProject(path)),
          onOpenFiles: cwd == null
              ? null
              : () => _replaceOrSelectRightPaneTab(
                  record,
                  cwd,
                  active,
                  _RightPaneTab.files,
                ),
          onOpenGit: cwd == null
              ? null
              : () => _replaceOrSelectRightPaneTab(
                  record,
                  cwd,
                  active,
                  _RightPaneTab.git,
                ),
          onOpenTerminal: () =>
              _openNewTerminalTab(record, cwd, replaceTab: active),
          onOpenFile: cwd == null
              ? null
              : (relativePath) {
                  _openFileRequest.value = relativePath;
                  _replaceOrSelectRightPaneTab(
                    record,
                    cwd,
                    active,
                    _RightPaneTab.files,
                  );
                },
          onOpenSideChat: record == null
              ? null
              : () => _openPendingSideChat(record, replaceTab: active),
          existingSideChats: existingSideChats,
          onSelectExistingSideChat: record == null
              ? null
              : (sideId) => _replaceOrSelectRightPaneTab(
                  record,
                  cwd,
                  active,
                  _RightPaneTab.agent((owner: sideId, nativeKey: null)),
                ),
        );
      case _RightPaneTabKind.pendingSide:
        final pending = _pendingSideChats[active.pendingSideId!];
        if (record != null && pending != null) {
          activeNonWorkspaceBody = _buildPendingSideChatBody(record, pending);
        }
      case _RightPaneTabKind.files:
      case _RightPaneTabKind.git:
      case _RightPaneTabKind.commandTerminal:
        break;
      case _RightPaneTabKind.terminal:
        final session = _terminals.byId(terminalCwd, active.terminalId!)!;
        activeNonWorkspaceBody = DesktopTerminalView(
          key: ObjectKey(session),
          session: session,
        );
      case _RightPaneTabKind.agent:
        final target = active.agent!;
        final isIndex = record != null &&
            target.owner == record.id &&
            target.nativeKey == null;
        if (isIndex) {
          activeNonWorkspaceBody = _agentList(record, showHeader: false);
        } else {
          final owner = controller.recordById(target.owner)!;
          final native = target.nativeKey == null
              ? null
              : controller.nativeThread(target.owner, target.nativeKey!);
          if (native != null || owner.thread.linked) {
            activeNonWorkspaceBody = _readOnlyAgentView(
              target,
              native,
              main: false,
              showHeader: false,
            );
          } else {
            activeNonWorkspaceBody = _buildChatColumnBody(
              record: owner,
              session: controller.runtime.lookup(owner.id),
              side: true,
            );
          }
        }
    }

    final body = Stack(
      fit: StackFit.expand,
      children: [
        if (keepWorkspaceMounted)
          Offstage(
            offstage: !workspaceTabActive,
            child: ExcludeFocus(
              excluding: !workspaceTabActive,
              child: TickerMode(
                enabled: workspaceTabActive,
                child: WorkspacePanel(
                  key: ValueKey('workspace-panel-$cwd'),
                  cwd: cwd,
                  embedded: true,
                  showChrome: false,
                  transparentBackground: backgroundActive,
                  terminals: _terminals,
                  activeTab: _workspaceTab,
                  openFileRequest: _openFileRequest,
                  guard: _guardWorkspaceMutation,
                  onOpenWorktree: (tree) => _openWorktree(record, tree),
                  onAskAgent: (text) => _appendReviewComment(inputId, text),
                  onAttach: (path) {
                    if ((controller.selectedConversationId ?? _homeDraftKey) !=
                        inputId) {
                      return;
                    }
                    controller.addAttachmentPath(inputId, path);
                    _showSnack('已添加文件引用：${desktopFileName(path)}');
                  },
                  onClose: _closeWorkspacePane,
                ),
              ),
            ),
          ),
        ?activeNonWorkspaceBody,
      ],
    );

    return ColoredBox(
      color: backgroundActive
          ? context.omniPalette.pageBackground.withValues(
              alpha: context.isDarkTheme ? 0.80 : 0.82,
            )
          : context.omniPalette.pageBackground,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DesktopRightPaneTabBar(
            tabs: specs,
            activeTabId: active.id,
            leading: narrowLeading,
            onAddTab: () => _openNewRightPaneTab(record, cwd),
            trailingActions: _trailingActionsForRightTab(record, active),
            onSelectTab: (id) {
              final target = tabs.where((t) => t.id == id).firstOrNull;
              if (target != null) _selectRightPaneTab(record, cwd, target);
            },
            onCloseTab: (id) {
              final target = tabs.where((t) => t.id == id).firstOrNull;
              if (target != null) {
                unawaited(_closeRightPaneTab(record, cwd, target));
              }
            },
            onClosePane: narrow ? null : _closeWorkspacePane,
          ),
          Expanded(child: body),
        ],
      ),
    );
  }

  Future<void> _steer(String id) async {
    final accepted = await controller.steerDraft(id);
    if (mounted && accepted && controller.draftFor(id).isEmpty) {
      final key = controller.selectedConversationId == id
          ? _composerKey
          : _sideKey;
      if (key.currentState?.widget.conversationId == id) {
        key.currentState?.setDraftText('');
      }
      _focusThread(id);
    }
  }

  void _recallMessage(String id, ChatMessageModel message) {
    var text = message.text ?? '';
    final attachments = message.content?['attachments'];
    if (message.user == 1 && attachments is List) {
      final files = <DesktopAttachment>[];
      for (final raw in attachments.whereType<Map>()) {
        try {
          files.add(DesktopAttachment.fromJson(Map<String, dynamic>.from(raw)));
        } catch (_) {
          continue;
        }
      }
      if (files.isNotEmpty) {
        text = stripLegacyAttachmentPathSuffix(text, files);
        controller.addAttachmentList(id, files);
      }
    }
    final previous = controller.draftFor(id);
    _draftMessage(
      id,
      previous.isEmpty || previous == text
          ? text
          : text.isEmpty
          ? previous
          : '$previous\n$text',
    );
  }

  String _quotedText(String text) =>
      '${text.trim().split('\n').map((row) => '> $row').join('\n')}\n\n';

  void _quote(String id, String selected) {
    final previous = controller.draftFor(id);
    _draftMessage(
      id,
      '${previous.isEmpty ? "" : "$previous\n\n"}${_quotedText(selected)}',
    );
  }

  void _draftMessage(String id, String text) {
    controller.setDraft(id, text);
    _focusThread(id);
  }

  Future<void> _useStash(String id, {bool browse = false}) async {
    try {
      final current =
          controller.draftFor(id).trim().isNotEmpty ||
          controller.attachmentsFor(id).isNotEmpty;
      final items = controller.stashedDrafts(id);
      if (!browse && current) {
        await controller.stashDraft(id);
        if (!mounted) return;
        final key = (controller.selectedConversationId ?? _homeDraftKey) == id
            ? _composerKey
            : _sideKey;
        if (controller.draftFor(id).isEmpty &&
            key.currentState?.widget.conversationId == id) {
          key.currentState?.setDraftText('');
        }
        _showSnack('草稿已暂存，输入框为空时按 ⌘S 取回');
      } else {
        if (items.isEmpty) {
          _showSnack('输入内容后按 ⌘S 暂存草稿');
          return;
        }
        final selected = items.length == 1 && !browse
            ? (items.single, false)
            : await showDialog<(DesktopStashedDraft, bool)>(
                context: context,
                builder: (ctx) => SimpleDialog(
                  title: const Text('暂存的草稿', style: TextStyle(fontSize: 16)),
                  children: [
                    SizedBox(
                      width: 460,
                      child: ListView.builder(
                        shrinkWrap: true,
                        itemCount: items.length,
                        itemBuilder: (_, index) {
                          final draft = items[index];
                          return ListTile(
                            dense: true,
                            title: Text(
                              draft.text.isEmpty ? '仅附件' : draft.text,
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: draft.files.isEmpty
                                ? null
                                : Text(
                                    draft.files.map((f) => f.name).join(' · '),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                            onTap: () => Navigator.pop(ctx, (draft, false)),
                            trailing: IconButton(
                              tooltip: '删除这条暂存',
                              icon: const Icon(LucideIcons.trash2, size: 15),
                              onPressed: () =>
                                  Navigator.pop(ctx, (draft, true)),
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                ),
              );
        if (!mounted || selected == null) return;
        if (selected.$2 &&
            !await confirmWorkbenchAction(
              context,
              title: '删除这条暂存？',
              message: DesktopHandoff.clipped(selected.$1.text, 360),
              action: '删除',
              destructive: true,
            )) {
          return;
        }
        await controller.takeStash(id, selected.$1.id, discard: selected.$2);
      }
      if (mounted) _focusThread(id);
    } catch (e) {
      if (mounted) _showSnack(workbenchError(e));
    }
  }

  Future<void> _forkAt(String id, ChatMessageModel message) => _newRelated(
    id,
    kind: DesktopThreadKind.fork,
    throughMessageId: message.user == 1 ? null : message.id,
    editFrom: message.user == 1 ? message : null,
  );

  Future<void> _messageActions(String id, ChatMessageModel message) async {
    final text = message.text ?? '';
    final hasText = text.trim().isNotEmpty;
    final action = await showWorkbenchSheet<String>(
      context,
      (ctx) => WorkbenchSheet(
        title: '消息操作',
        height: hasText ? 245 : 200,
        child: ListView(
          children: [
            for (final option in [
              if (hasText) ('copy', LucideIcons.copy, '复制消息'),
              ('edit', LucideIcons.pencil, '复制到输入框'),
              ('side', LucideIcons.messagesSquare, '从这里侧聊'),
              (
                'fork',
                LucideIcons.gitBranch,
                message.user == 1 ? '从这里修改问题并新建分支' : '从这里新建会话分支',
              ),
            ])
              OmniSettingsTile(
                title: option.$3,
                icon: option.$2,
                translateText: false,
                onTap: () => Navigator.pop(ctx, option.$1),
              ),
          ],
        ),
      ),
      width: 450,
    );
    if (!mounted || action == null) return;
    switch (action) {
      case 'copy':
        await Clipboard.setData(ClipboardData(text: text));
      case 'edit':
        _recallMessage(id, message);
      case 'side':
        await _newRelated(id, throughMessageId: message.id);
      case 'fork':
        await _forkAt(id, message);
    }
  }

  Future<bool> _handleLocalCommand(String id, String input) async {
    final pending =
        controller.selectedConversationId == null && id == _homeDraftKey;
    // Keep an actual command in the normal ACP send path, including the
    // durable queue. A draft on the home screen has no session to compact.
    if (DesktopHandoff.compactFocus(input) != null) {
      if (pending) _showSnack('请先发送一条消息或选择已有会话');
      return pending;
    }
    final match = RegExp(r'^/([a-z-]+)(?:\s+([\s\S]*))?$')
        .firstMatch(input.trim());
    if (match == null) return false;
    final name = match[1];
    final payload = match[2]?.trim() ?? '';
    if (!desktopCommands.containsKey(name)) return false;
    if (!const {
          'side',
          'btw',
          'agent',
          'fork',
          'new',
          'schedule',
        }.contains(name) &&
        payload.isNotEmpty) {
      return false;
    }
    if (pending &&
        !const {
          'new',
          'scratch',
          'stash',
          'move',
          'schedule',
          'models',
          'reference',
          'git',
          'terminal',
        }.contains(name)) {
      _showSnack('请先发送一条消息或选择已有会话');
      return true;
    }
    controller.setDraft(id, '');
    final composer = pending || controller.selectedConversationId == id
        ? _composerKey
        : _sideKey;
    if (composer.currentState?.widget.conversationId == id) {
      composer.currentState?.setDraftText('');
    }
    switch (name) {
      case 'context':
        await showDesktopContext(context, controller, id);
      case 'models':
        await _openProviders(pending ? null : id);
      case 'reference':
        await _reference(id);
      case 'move':
        if (pending) {
          await _openDirectoryFlow();
        } else {
          await _moveToProject(id);
        }
      case 'scratch':
        await _scratch();
      case 'stash':
        await _useStash(id, browse: true);
      case 'git':
        _presentWorkspace(1);
      case 'terminal':
        _presentWorkspace(2);
      case 'import':
        await showNativeSessions(context, controller, id);
      case 'schedule':
        if (payload.isEmpty) {
          _showSchedulePane();
        } else if (!await _proposeSchedule(id, payload)) {
          controller.setDraft(id, input);
        } else {
          _showSnack('定时任务已创建');
        }
      case 'btw':
      case 'side':
        await _newRelated(id, prompt: payload, send: payload.isNotEmpty);
      case 'agent':
        if (payload.isEmpty) {
          await _dispatchFromComposer();
        } else {
          await _newRelated(
            id,
            kind: DesktopThreadKind.delegated,
            prompt: payload,
            send: true,
          );
        }
      case 'fork':
        await _newRelated(id, kind: DesktopThreadKind.fork, prompt: payload);
      case 'new':
        final record = controller.recordById(id);
        if (record != null && controller.launcherMissing(record)) {
          controller.setDraft(id, input);
          await _openProviders(id);
          return true;
        }
        await _createConversationFlow(
          cwd: record == null
              ? controller.newChatCwd
              : record.projectless
              ? null
              : record.cwd,
          preset: record == null
              ? null
              : controller.presetById(record.presetId),
          initialDraft: payload,
        );
    }
    return true;
  }
}
