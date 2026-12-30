part of 'desktop_workbench_page.dart';

extension _SubagentPanel on DesktopWorkbenchPageState {
  Widget _returnNotice(
    DesktopConversationRecord parent,
    List<Map<String, dynamic>> reports,
  ) {
    final p = context.omniPalette;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final report in reports)
            Builder(
              builder: (context) {
                final target = controller.recordById(report['taskId']);
                final canOpen =
                    target != null &&
                    !target.archived &&
                    target.thread.parentId == parent.id;
                final failed = report['status'] != 'completed';
                final preview = report['result'] ?? report['error'];
                return InkWell(
                  onTap: canOpen
                      ? () => _openAgent((owner: target.id, nativeKey: null))
                      : null,
                  borderRadius: BorderRadius.circular(8),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      vertical: 6,
                      horizontal: 4,
                    ),
                    child: Row(
                      children: [
                        Icon(
                          failed
                              ? LucideIcons.circleAlert
                              : LucideIcons.cornerDownLeft,
                          size: 14,
                          color: failed
                              ? Theme.of(context).colorScheme.error
                              : p.textSecondary,
                        ),
                        const SizedBox(width: 7),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '${report['title']} · ${failed ? '子任务未完成' : '已返回结果'}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: p.textSecondary,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                              if (preview is String && preview.isNotEmpty)
                                Text(
                                  DesktopHandoff.clipped(preview, 220),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13,
                                    height: 1.5,
                                    color: p.textPrimary,
                                  ),
                                ),
                            ],
                          ),
                        ),
                        if (canOpen)
                          Icon(
                            LucideIcons.chevronRight,
                            size: 14,
                            color: p.textTertiary,
                          ),
                      ],
                    ),
                  ),
                );
              },
            ),
        ],
      ),
    );
  }

  void _openAgent(_AgentRef target, {bool? main}) {
    final root = controller.selectedConversationId;
    if (root == null) return;
    final isIndex = target.owner == root && target.nativeKey == null;
    final owner = controller.recordById(target.owner);
    if (owner == null || owner.archived && !isIndex) return;
    final native = target.nativeKey == null
        ? null
        : controller.nativeThread(target.owner, target.nativeKey!);
    if (target.nativeKey != null && native == null) return;
    if (!isIndex && (main ?? controller.openRelatedInMain)) {
      if (native == null) {
        _selectMain(target.owner);
      } else {
        if (_subagentPanels[root] == target) _closeAgentTab(root, target);
        _updateAgentPanel(() {
          _mainNative = target;
          _nativeRoot = root;
        });
        _showPaneIndex(1);
        _workbenchFocusNode.requestScopeFocus();
      }
      return;
    }
    final tabs = _agentTabs.putIfAbsent(root, () => []);
    if (!tabs.contains(target)) tabs.add(target);
    if (native == null && !isIndex) {
      _revealSide(target.owner);
    } else {
      _updateAgentPanel(() => _subagentPanels[root] = target);
      controller.hideRelated();
      _showPaneIndex(2);
    }
  }

  List<_AgentRef> _tabsFor(String root) => [
    for (final tab in _agentTabs[root] ?? const <_AgentRef>[])
      if (controller.recordById(tab.owner)?.archived == false &&
          (tab.nativeKey == null ||
              controller.nativeThread(tab.owner, tab.nativeKey!) != null))
        tab,
  ];

  void _closeAgentTab(String root, _AgentRef target) {
    final active = controller.sideConversation?.id;
    final selected =
        target.nativeKey == null && target.owner == active ||
        _subagentPanels[root] == target;
    _updateAgentPanel(() => _agentTabs[root]?.remove(target));
    if (!selected) return;
    final other = _tabsFor(root).lastOrNull;
    if (other != null) {
      _openAgent(other, main: false);
    } else {
      _subagentPanels.remove(root);
      controller.hideRelated(revealWorkspace: false);
      _showPaneIndex(1);
    }
  }

  Widget _withAgentTabs(
    DesktopConversationRecord root,
    _AgentRef selected,
    Widget content,
  ) {
    final tabs = _tabsFor(root.id);
    if (tabs.length <= 1) return content;
    final p = context.omniPalette;
    return ColoredBox(
      color: p.pageBackground,
      child: Column(
        children: [
          SizedBox(
            height: 34,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
              children: [
                for (final tab in tabs)
                  Padding(
                    padding: const EdgeInsets.only(right: 4),
                    child: Material(
                      color: tab == selected
                          ? p.surfaceSecondary
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(7),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          TextButton(
                            style: TextButton.styleFrom(
                              minimumSize: Size.zero,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                              ),
                              foregroundColor: tab == selected
                                  ? p.textPrimary
                                  : p.textSecondary,
                            ),
                            onPressed: () => _openAgent(tab, main: false),
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 130),
                              child: Text(
                                tab.nativeKey != null
                                    ? controller
                                          .nativeThread(
                                            tab.owner,
                                            tab.nativeKey!,
                                          )!
                                          .title
                                    : tab.owner == root.id
                                    ? '子智能体'
                                    : controller.recordById(tab.owner)!.title,
                                overflow: TextOverflow.ellipsis,
                                maxLines: 1,
                                style: const TextStyle(fontSize: 12),
                              ),
                            ),
                          ),
                          DesktopToolbarIconButton(
                            icon: LucideIcons.x,
                            size: 22,
                            iconSize: 12,
                            tooltip: '关闭标签页',
                            onPressed: () => _closeAgentTab(root.id, tab),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
          Expanded(child: content),
        ],
      ),
    );
  }

  Widget _agentCount(String id, List<_AgentRowData> agents) {
    final active = agents.where((a) => a.running).length;
    final waiting = agents.where((a) => a.pending).length;
    final palette = context.omniPalette;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        TextButton.icon(
          key: ValueKey('subagents-$id'),
          onPressed: () =>
              _openAgent((owner: id, nativeKey: null), main: false),
          icon: Icon(
            waiting > 0 ? LucideIcons.shieldAlert : LucideIcons.network,
            size: 14,
          ),
          style: TextButton.styleFrom(
            foregroundColor: active > 0 || waiting > 0
                ? palette.accentPrimary
                : palette.textSecondary,
            minimumSize: Size.zero,
            padding: const EdgeInsets.symmetric(horizontal: 9),
          ),
          label: Text(
            [
              '子智能体 ${agents.length}',
              if (waiting > 0)
                '$waiting 个待处理'
              else if (active > 0)
                '$active 个进行中',
            ].join(' · '),
            style: const TextStyle(fontSize: 12),
          ),
        ),
        if (!controller.isThreadOccupied(id) &&
            agents.any((a) => a.native == null && a.running))
          DesktopToolbarIconButton(
            icon: LucideIcons.square,
            size: 25,
            iconSize: 13,
            tooltip: '停止所有委派任务',
            onPressed: () => unawaited(controller.cancel(id)),
          ),
      ],
    );
  }

  Widget _agentList(DesktopConversationRecord root) {
    final rows = _AgentRowData.collect(controller, root.id);
    final p = context.omniPalette;
    return ColoredBox(
      color: p.pageBackground,
      child: Column(
        children: [
          DesktopWindowDragArea(
            child: SizedBox(
              height: kDesktopTopBarHeight,
              child: Row(
                children: [
                  const SizedBox(width: 14),
                  Expanded(
                    child: Text(
                      '子智能体 · ${rows.length}',
                      style: TextStyle(
                        color: p.textPrimary,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (controller.isThreadOccupied(root.id) ||
                      rows.any((a) => a.native == null && a.running))
                    DesktopToolbarIconButton(
                      icon: LucideIcons.square,
                      tooltip: '停止父任务和委派任务',
                      onPressed: () => unawaited(controller.cancel(root.id)),
                    ),
                  DesktopToolbarIconButton(
                    icon: LucideIcons.folderOpen,
                    tooltip: '切回工作区',
                    onPressed: () => _presentWorkspace(_workspaceTab.value),
                  ),
                  DesktopToolbarIconButton(
                    icon: LucideIcons.x,
                    tooltip: '关闭子智能体列表',
                    onPressed: () => _closeAgentTab(root.id, (
                      owner: root.id,
                      nativeKey: null,
                    )),
                  ),
                  const SizedBox(width: 8),
                ],
              ),
            ),
          ),
          Expanded(
            child: rows.isEmpty
                ? Center(
                    child: Text(
                      '暂无子智能体',
                      style: TextStyle(color: p.textSecondary),
                    ),
                  )
                : ListView.builder(
                    key: ValueKey('agent-list-${root.id}'),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    itemCount: rows.length,
                    itemBuilder: (_, i) =>
                        _AgentItem(rows[i], _openAgent, expanded: true),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _agentRequestBar(
    DesktopConversationRecord root,
    List<_AgentRowData> agents, {
    DesktopNativeThread? only,
  }) {
    final requests = [
      for (final id in {
        root.id,
        if (only == null) ...agents.map((e) => e.owner.id),
      })
        for (final request
            in controller.runtime.lookup(id)?.pendingPermissions ??
                const <DesktopPermissionRequest>[])
          if (only == null ||
              agents.any(
                (a) =>
                    a.owner.id == id &&
                    identical(a.native, only) &&
                    a.owns(request),
              ))
            (id, request),
    ];
    if (requests.isEmpty) return const SizedBox.shrink();
    final selected = _requestSelection[root.id];
    final current =
        requests.where((e) => identical(e.$2, selected)).firstOrNull ??
        requests.first;
    final (owner, request) = current;
    final index = requests.indexOf(current);
    final source = agents
        .where((r) => r.owner.id == owner && r.owns(request))
        .firstOrNull;
    final approval = controller.approvalFor(owner, request: request);
    final p = context.omniPalette;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if ((source != null && only == null) || requests.length > 1)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 19),
            child: Row(
              children: [
                Expanded(
                  child: InkWell(
                    key: ValueKey('agent-request-source-$owner'),
                    onTap: source == null ? null : () => _openAgent(source.ref),
                    child: Text(
                      source == null ? root.title : '来自「${source.title}」',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                        color: p.accentPrimary,
                      ),
                    ),
                  ),
                ),
                if (requests.length > 1)
                  TextButton(
                    onPressed: () => _updateAgentPanel(() {
                      _requestSelection[root.id] =
                          requests[(index + 1) % requests.length].$2;
                    }),
                    child: Text(
                      '下一条  ${index + 1}/${requests.length}',
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
              ],
            ),
          ),
        if (request.question != null)
          DesktopQuestionBar(
            key: ObjectKey(request),
            runtime: controller.runtime,
            conversationId: owner,
            request: request,
          )
        else if (approval != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 6),
            child: DesktopApprovalCard(
              key: ObjectKey(request),
              request: approval,
              onReply: (option) async {
                if (controller.runtime
                        .lookup(owner)
                        ?.pendingPermissions
                        .contains(request) !=
                    true) {
                  _showSnack('该审批请求已失效');
                  return;
                }
                await _replyPermission(owner, option, request);
              },
            ),
          ),
      ],
    );
  }

  Widget _readOnlyAgentView(
    _AgentRef target,
    DesktopNativeThread? view, {
    required bool main,
    bool leftHidden = false,
  }) {
    final owner = controller.recordById(target.owner)!;
    final root = controller.selectedConversationId!;
    final child = view?.child;
    final p = context.omniPalette;
    final row = _AgentRowData(
      controller,
      owner,
      view,
      0,
      child?.parentTurns ?? owner.thread.parentTurns,
    );
    final siblings = controller.nativeThreads(owner.id);
    final parent = view == null
        ? null
        : siblings.where((t) => t.isParentOf(view)).firstOrNull;
    final nested = siblings
        .where(
          (t) => view == null
              ? t.child.parentSessionId == t.child.rootSessionId
              : view.isParentOf(t),
        )
        .toList();
    final upstream = controller.recordById(owner.thread.parentId);
    final localKey = view?.key ?? owner.id;
    void back() {
      if (parent != null) {
        _openAgent((owner: owner.id, nativeKey: parent.key), main: main);
      } else if (view == null) {
        if (main) {
          if (upstream != null) {
            _selectMain(upstream.id);
          } else {
            _toggleLeftPaneUser();
          }
        } else {
          _closeAgentTab(root, target);
          _focusThread(root);
        }
      } else if (owner.id != root) {
        _openAgent((owner: owner.id, nativeKey: null), main: main);
      } else if (main) {
        _showChatPane();
        _focusThread(root);
      } else {
        _closeAgentTab(root, target);
        _focusThread(root);
      }
    }

    return ColoredBox(
      key: ValueKey(
        '${view == null ? 'linked' : 'native'}-${main ? 'main' : 'side'}-$localKey',
      ),
      color: p.pageBackground,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DesktopWindowDragArea(
            child: SizedBox(
              height: kDesktopTopBarHeight,
              child: Row(
                children: [
                  SizedBox(
                    width:
                        main &&
                            leftHidden &&
                            DesktopWindowChrome
                                .instance
                                .hasIntegratedTrafficLights
                        ? kDesktopTrafficLightInset + 6
                        : 8,
                  ),
                  if (main || parent != null || owner.id != root)
                    DesktopToolbarIconButton(
                      key: ValueKey('native-back-$main'),
                      icon: LucideIcons.arrowLeft,
                      tooltip: '回到上级会话',
                      onPressed: back,
                    ),
                  if (view == null)
                    const Icon(LucideIcons.monitor, size: 16)
                  else
                    AgentBrandIcon(agentId: view.providerId, size: 16),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Tooltip(
                      message: row.title,
                      child: Text(
                        row.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: p.textPrimary,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                  if (row.canStop)
                    DesktopToolbarIconButton(
                      icon: LucideIcons.square,
                      tooltip: '停止子智能体',
                      onPressed: row.stop,
                    ),
                  if (main)
                    PopupMenuButton<String>(
                      key: const ValueKey('native-agent-menu'),
                      tooltip: '子智能体操作',
                      icon: const Icon(LucideIcons.ellipsis, size: 17),
                      itemBuilder: (_) => [
                        if (view != null || upstream != null)
                          const PopupMenuItem(
                            value: 'side',
                            child: Text('移到右侧面板'),
                          ),
                        PopupMenuItem(
                          value: 'delete',
                          enabled: !row.canStop && !row.running && !row.pending,
                          child: const Text('删除子智能体'),
                        ),
                      ],
                      onSelected: (value) async {
                        if (value == 'side') {
                          _showChatPane();
                          if (view == null && upstream != null) {
                            controller.selectConversation(upstream.id);
                          }
                          _openAgent(target, main: false);
                        } else if (view == null) {
                          await _confirmDeleteConversation(owner.id);
                        } else if (await confirmWorkbenchAction(
                              context,
                              title: '删除本地子智能体记录？',
                              message: '将移除「${row.title}」及其下级的本地时间线。父会话仍会保留。',
                              action: '删除',
                              destructive: true,
                            ) &&
                            mounted) {
                          if (controller.removeNativeThread(
                            owner.id,
                            view.key,
                          )) {
                            _agentTabs[root]?.remove(target);
                            back();
                          } else {
                            _showSnack('请先处理待确认请求或等待子任务结束');
                          }
                        }
                      },
                    )
                  else ...[
                    DesktopToolbarIconButton(
                      key: const ValueKey('native-open-main'),
                      icon: LucideIcons.maximize2,
                      tooltip: '在主区域打开',
                      onPressed: () => _openAgent(target, main: true),
                    ),
                    DesktopToolbarIconButton(
                      icon: LucideIcons.folderOpen,
                      tooltip: '切回工作区',
                      onPressed: () => _presentWorkspace(_workspaceTab.value),
                    ),
                    DesktopToolbarIconButton(
                      key: const ValueKey('native-close-side'),
                      icon: LucideIcons.x,
                      tooltip: '收起子智能体',
                      onPressed: () => _closeAgentTab(root, target),
                    ),
                  ],
                  const SizedBox(width: 7),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 0, 18, 6),
            child: Text(
              '${row.details} · ${row.status}',
              style: TextStyle(fontSize: 12, color: p.textSecondary),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (nested.isNotEmpty)
            SizedBox(
              height: 32,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                children: [
                  for (final item in nested)
                    TextButton.icon(
                      icon: const Icon(LucideIcons.cornerDownRight, size: 13),
                      onPressed: () => _openAgent((
                        owner: owner.id,
                        nativeKey: item.key,
                      ), main: main),
                      label: Text(
                        item.title,
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                ],
              ),
            ),
          if (row.error != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18),
              child: Text(
                row.error!,
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(context).colorScheme.error,
                ),
              ),
            ),
          Expanded(
            child: _AgentTranscript(
              key: ValueKey(localKey),
              row: row,
              openPeer: (peer) {
                if (peer == child?.parentSessionId) {
                  back();
                } else {
                  final sibling = siblings
                      .where(
                        (item) =>
                            item.providerId == view?.providerId &&
                            item.child.rootSessionId == child?.rootSessionId &&
                            item.child.sessionId == peer,
                      )
                      .firstOrNull;
                  if (sibling != null) {
                    _openAgent((
                      owner: owner.id,
                      nativeKey: sibling.key,
                    ), main: main);
                  }
                }
              },
            ),
          ),
          _agentRequestBar(owner, [row], only: view),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
              child: TextButton.icon(
                onPressed: back,
                icon: const Icon(LucideIcons.cornerLeftUp, size: 14),
                label: Text(
                  parent != null
                      ? '返回上级子智能体'
                      : view == null && upstream == null
                      ? '只读 · 打开会话列表'
                      : '只读 · 回到父会话发送消息',
                  style: const TextStyle(fontSize: 12),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _AgentTranscript extends StatefulWidget {
  const _AgentTranscript({
    super.key,
    required this.row,
    required this.openPeer,
  });
  final _AgentRowData row;
  final ValueChanged<String> openPeer;
  @override
  State<_AgentTranscript> createState() => _AgentTranscriptState();
}

class _AgentTranscriptState extends State<_AgentTranscript> {
  final _scroll = ScrollController();
  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final row = widget.row;
    final child = row.native?.child;
    final messages = row.transcript;
    if (messages.isEmpty) {
      return Center(
        child: Text(
          row.running ? '等待子智能体输出' : '没有可显示的消息',
          style: TextStyle(
            fontSize: 13,
            color: context.omniPalette.textTertiary,
          ),
        ),
      );
    }
    return ChatLinkScope(
      onOpen: (context, href) async {
        if (row.owner.thread.linked &&
            !const {
              'http',
              'https',
              'mailto',
            }.contains(Uri.tryParse(href)?.scheme)) {
          ScaffoldMessenger.of(context)
              .showSnackBar(const SnackBar(content: Text('请在远端电脑打开此文件')));
          return;
        }
        await openDesktopChatLink(
          context,
          href,
          cwd: child?.cwd ?? row.owner.cwd,
        );
      },
      child: ChatMessageList(
        messages: messages,
        scrollController: _scroll,
        onBeforeTaskExecute: () async {},
        showEmptyGreeting: false,
        useAcpPresentation: true,
        activeAcpAgentId: row.agent,
        activeAgentTurnIds: {
          if (row.running)
            ?(child == null
                ? row.session?.activePromptId
                : child.transcript.activeRunId),
        },
        messageDecorator: (message, body) => OmniContentWidth(
          maxWidth: DesktopComposer.maxContentWidth,
          child: message?.content?['sessionMessage'] == true && child != null
              ? _directedMessage(message!, child)
              : body,
        ),
      ),
    );
  }

  Widget _directedMessage(ChatMessageModel message, AcpSubagentSession child) {
    final content = message.content!;
    final from = content['senderSessionId'];
    final to = content['recipientSessionId'];
    final outgoing =
        from == child.sessionId || to != null && to != child.sessionId;
    final peer = outgoing ? to : from;
    final sibling = widget.row.controller
        .nativeThreads(widget.row.owner.id)
        .where(
          (item) =>
              item.providerId == widget.row.agent &&
              item.child.rootSessionId == child.rootSessionId &&
              item.child.sessionId == peer,
        )
        .firstOrNull;
    final name = peer == child.parentSessionId ? '父会话' : sibling?.title;
    final label = name == null ? '智能体间消息' : '${outgoing ? '发往' : '来自'}$name';
    final p = context.omniPalette;
    return Padding(
      padding: const EdgeInsets.fromLTRB(19, 10, 19, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            onTap: name == null ? null : () => widget.openPeer(peer as String),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  outgoing
                      ? LucideIcons.cornerRightUp
                      : LucideIcons.cornerDownRight,
                  size: 13,
                  color: p.textSecondary,
                ),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: p.textSecondary),
                  ),
                ),
              ],
            ),
          ),
          if (message.text?.isNotEmpty == true)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: SelectableText(
                message.text!,
                style: TextStyle(
                  fontSize: 14,
                  height: 1.5,
                  color: p.textPrimary,
                ),
              ),
            ),
          for (final block
              in (content['media'] as List? ?? const []).whereType<Map>())
            AgentToolSummaryCard(
              cardData: {
                'id': message.id,
                'status': 'success',
                ...Map<String, dynamic>.from(block),
              },
            ),
        ],
      ),
    );
  }
}
