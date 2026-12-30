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
    );
    if (!mounted || target == null) return;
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

  void _revealSide(String id) {
    _subagentPanels.remove(controller.selectedConversationId);
    controller.showRelated(id);
    _showPaneIndex(2);
    _focusThread(id);
  }

  void _selectMain(String id) {
    _showChatPane();
    controller.selectConversation(id);
    _showPaneIndex(1);
    _focusThread(id);
  }

  void _presentWorkspace(int tab) {
    if (_schedulesOpen) _showChatPane();
    if (!_hasWorkspace) {
      _showSnack('请先选择项目，或发送消息创建独立目录');
      return;
    }
    _workspaceTab.value = tab;
    _subagentPanels.remove(controller.selectedConversationId);
    controller.hideRelated();
    _showPaneIndex(2);
  }

  void _toggleFiles() {
    if (controller.sideConversation != null ||
        _subagentPanels.containsKey(controller.selectedConversationId)) {
      _presentWorkspace(_workspaceTab.value);
      return;
    }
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

  Widget _workspaceContent(DesktopConversationRecord? record) {
    if (record != null) {
      final panel = _subagentPanels[record.id];
      final side = controller.sideConversation;
      if (panel != null && side == null) {
        final native = panel.nativeKey == null
            ? null
            : controller.nativeThread(panel.owner, panel.nativeKey!);
        final view = native == null
            ? _agentList(record)
            : _readOnlyAgentView(panel, native, main: false);
        return _withAgentTabs(record, panel, view);
      }
      if (side != null) {
        final target = (owner: side.id, nativeKey: null);
        return _withAgentTabs(
          record,
          target,
          side.thread.linked
              ? _readOnlyAgentView(target, null, main: false)
              : _ordinaryWorkspace(record),
        );
      }
    }
    return _ordinaryWorkspace(record);
  }

  Widget _ordinaryWorkspace(DesktopConversationRecord? record) {
    final cwd = record?.cwd ?? controller.newChatCwd;
    if (cwd == null) return const SizedBox.shrink();
    final inputId = record?.id ?? _homeDraftKey;
    final side = controller.sideConversation;
    if (side == null || record == null) {
      return WorkspacePanel(
        key: ValueKey('workspace-panel-$cwd'),
        cwd: cwd,
        embedded: true,
        terminals: _terminals,
        activeTab: _workspaceTab,
        guard: _guardWorkspaceMutation,
        onOpenWorktree: (tree) => _openWorktree(record, tree),
        onAskAgent: (text) => _appendReviewComment(inputId, text),
        onAttach: (path) {
          if ((controller.selectedConversationId ?? _homeDraftKey) != inputId) {
            return;
          }
          controller.addAttachmentPath(inputId, path);
          _showSnack('已添加文件引用：${desktopFileName(path)}');
        },
        onClose: _closeWorkspacePane,
      );
    }
    return ColoredBox(
      color: context.omniPalette.pageBackground,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DesktopWindowDragArea(
            child: SizedBox(
              height: kDesktopTopBarHeight,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: Row(
                  children: [
                    if (side.thread.kind == DesktopThreadKind.delegated)
                      AgentBrandIcon(agentId: side.presetId, size: 15)
                    else
                      const Icon(LucideIcons.messagesSquare, size: 15),
                    const SizedBox(width: 7),
                    Expanded(
                      child: Tooltip(
                        message: '${side.title}\n${side.cwd}',
                        child: Text(
                          side.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                    DesktopToolbarIconButton(
                      key: const ValueKey('bring-side-result'),
                      icon: LucideIcons.cornerDownLeft,
                      tooltip: '把最新回复带回主对话草稿',
                      onPressed:
                          controller.resultFor(side.id) == null ||
                              controller.isThreadOccupied(side.id)
                          ? null
                          : () {
                              if (controller.bringResultToParent(side.id)) {
                                _showPaneIndex(1);
                                _focusThread(record.id);
                              }
                            },
                    ),
                    DesktopToolbarIconButton(
                      icon: LucideIcons.maximize2,
                      tooltip: '在主区域打开',
                      onPressed: () => _selectMain(side.id),
                    ),
                    DesktopToolbarIconButton(
                      icon: LucideIcons.folderOpen,
                      tooltip: '切回工作区',
                      onPressed: () => _presentWorkspace(_workspaceTab.value),
                    ),
                    DesktopToolbarIconButton(
                      icon: LucideIcons.x,
                      tooltip: '收起侧聊',
                      onPressed: () => _closeAgentTab(record.id, (
                        owner: side.id,
                        nativeKey: null,
                      )),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Expanded(
            child: _buildChatColumnBody(
              record: side,
              session: controller.runtime.lookup(side.id),
              side: true,
            ),
          ),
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
        final paths = buildPromptWithAttachments('', files);
        if (text.endsWith(paths)) {
          text = text.substring(0, text.length - paths.length).trimRight();
        }
        controller.addAttachmentList(id, files);
      }
    }
    final previous = controller.draftFor(id);
    _draftMessage(
      id,
      previous.isEmpty || previous == text ? text : '$previous\n$text',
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
    final action = await showWorkbenchSheet<String>(
      context,
      (ctx) => WorkbenchSheet(
        title: '消息操作',
        height: 245,
        child: ListView(
          children: [
            for (final option in [
              ('copy', LucideIcons.copy, '复制消息'),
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
    final text = message.text ?? '';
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
    final pending =
        controller.selectedConversationId == null && id == _homeDraftKey;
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
      case 'compact':
        if (!await controller.compactContext(id)) {
          _showSnack('当前无法压缩，请确认已有对话且任务已结束');
        }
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
