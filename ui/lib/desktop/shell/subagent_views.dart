part of 'desktop_workbench_page.dart';

typedef _AgentRef = ({String owner, String? nativeKey});

/// A projection for the workbench. Delegated threads own a normal composer;
/// native sessions only expose the transcript under the owning conversation.
class _AgentRowData {
  const _AgentRowData(
    this.controller,
    this.owner,
    this.native,
    this.depth,
    this.turns, {
    this.continued = false,
  });
  final DesktopWorkbenchController controller;
  final DesktopConversationRecord owner;
  final DesktopNativeThread? native;
  final int depth;
  final Iterable<String> turns;
  final bool continued;

  // Older folds still open the same transcript. Live controls and approvals
  // belong only to the most recent prompt that addressed this child.
  _AgentRowData inTurn(String turn) => turn == turns.last
      ? this
      : _AgentRowData(controller, owner, native, depth, turns, continued: true);

  _AgentRef get ref => (owner: owner.id, nativeKey: native?.key);
  String get title => native?.title ?? owner.title;
  String get agent => native?.providerId ?? owner.presetId;
  DesktopSession? get session => controller.runtime.lookup(owner.id);
  bool owns(DesktopPermissionRequest request) =>
      request.childSessionId == native?.child.sessionId &&
      (native == null ||
          identical(session?.subagents[request.childSessionId], native!.child));
  DesktopPermissionRequest? get pendingRequest =>
      session?.pendingPermissions.where(owns).firstOrNull;
  bool get pending => !continued && pendingRequest != null;
  bool get running =>
      !continued &&
      (native?.child.active ??
          (controller.isThreadOccupied(owner.id) ||
              controller.queuedFor(owner.id).isNotEmpty &&
                  !controller.queuePaused(owner.id)));
  String? get stopReason => native != null
      ? native!.child.stopReason
      : session?.lastStopReason ?? owner.thread.lastStopReason;
  String? get error => native != null
      ? native!.child.error
      : controller.openErrors[owner.id] ??
            session?.error ??
            owner.thread.lastError;
  bool get canStop =>
      !continued &&
      (native != null
          ? controller.canStopNativeChild(owner.id, native!)
          : running || controller.hasActiveSubagents(owner.id));
  bool get failed =>
      !continued && !running && (error != null || stopReason == 'error');
  String get status {
    if (continued) return '后续已追加';
    if (pending) return pendingRequest!.question == null ? '待审批' : '待回答';
    if (running) {
      if (native?.child.state == 'requires_action') return '等待操作';
      if (native == null && controller.isConnecting(owner.id)) return '连接中';
      return '运行中';
    }
    if (failed) return '失败';
    if (native == null && controller.queuePaused(owner.id)) return '已暂停';
    return switch (stopReason) {
      'end_turn' => '已完成',
      'cancelled' => '已停止',
      'max_tokens' => '达到用量上限',
      'refusal' => '已拒绝',
      null when native?.child.state == 'idle' => '空闲',
      null when native != null => '状态未知',
      null => controller.hasActiveSubagents(owner.id) ? '等待子任务' : '未开始',
      _ => '已中断',
    };
  }

  List<ChatMessageModel> get transcript {
    if (native != null) return native!.child.transcript.messages;
    final messages = session?.messages;
    return messages != null && messages.isNotEmpty
        ? messages
        : controller.cachedMessagesFor(owner.id);
  }

  DateTime? get start => continued || turns.length > 1
      ? null
      : native != null
      ? native!.child.started
      : transcript.lastOrNull?.createAt;
  DateTime? get end => continued || turns.length > 1 || running
      ? null
      : native != null
      ? native!.child.ended
      : transcript.firstOrNull?.createAt;
  String get details {
    final model = native != null
        ? native!.child.model
        : session?.currentModelId ?? owner.modelId;
    final effort = native != null
        ? native!.child.effort
        : [
            'thought_level',
            'reasoning_effort',
            'effort',
          ].map((k) => owner.thread.config[k]).whereType<String>().firstOrNull;
    return [
      owner.thread.remoteLabel ??
          controller.effectivePresets
              .where((p) => p.id == agent)
              .firstOrNull
              ?.name ??
          agent,
      ?model,
      ?effort,
      ?owner.thread.branch,
    ].join(' · ');
  }

  String get preview {
    for (final row in transcript) {
      final text = row.text?.trim();
      if (text != null && text.isNotEmpty && text != title) {
        return DesktopHandoff.clipped(text, 200);
      }
      final tool = row.cardData?['title'];
      if (tool is String && tool.isNotEmpty) return tool;
    }
    return native?.child.description ?? owner.lastPreview;
  }

  void stop() {
    if (!canStop) return;
    if (native != null) {
      controller.stopNativeChild(owner.id, native!);
    } else {
      unawaited(controller.cancel(owner.id));
    }
  }

  static List<_AgentRowData> collect(
    DesktopWorkbenchController c,
    String root,
  ) {
    final rows = <_AgentRowData>[];
    final seen = <_AgentRef>{};
    void visit(String id, int depth, Iterable<String>? topTurns) {
      final owner = c.recordById(id);
      if (owner == null) return;
      final sessions = c.nativeThreads(id);
      void addNative(DesktopNativeThread t, int level, Iterable<String> turns) {
        final row = _AgentRowData(c, owner, t, level, turns);
        if (!seen.add(row.ref)) return;
        rows.add(row);
        for (final child in sessions.where(t.isParentOf)) {
          final ownTurns = child.child.parentTurns;
          addNative(
            child,
            level + 1,
            topTurns ?? (ownTurns.isEmpty ? turns : ownTurns),
          );
        }
      }

      for (final t in sessions) {
        if (t.child.parentSessionId == t.child.rootSessionId ||
            !sessions.any((s) => s.isParentOf(t))) {
          addNative(t, depth, topTurns ?? t.child.parentTurns);
        }
      }
      for (final child in c.childrenOf(id).reversed) {
        if (child.thread.kind != DesktopThreadKind.delegated ||
            child.id == root) {
          continue;
        }
        final turns = topTurns ?? child.thread.parentTurns;
        final row = _AgentRowData(c, child, null, depth, turns);
        if (!seen.add(row.ref)) continue;
        rows.add(row);
        visit(child.id, depth + 1, turns);
      }
    }

    visit(root, 0, null);
    return rows;
  }
}

bool get _openInAlternatePane =>
    HardwareKeyboard.instance.isMetaPressed ||
    HardwareKeyboard.instance.isControlPressed;

typedef _OpenAgent = void Function(_AgentRef target, {bool? main});

class _AgentItem extends StatelessWidget {
  const _AgentItem(this.data, this.open, {this.expanded = false});
  final _AgentRowData data;
  final _OpenAgent open;
  final bool expanded;

  @override
  Widget build(BuildContext context) {
    final messages = data.native == null ? data.session?.messages : null;
    if (messages == null || !data.running) return _buildItem(context);
    return ListenableBuilder(
      listenable: messages,
      builder: (context, _) => _buildItem(context),
    );
  }

  Widget _buildItem(BuildContext context) {
    final p = context.omniPalette;
    final color = data.failed
        ? Theme.of(context).colorScheme.error
        : data.pending || data.running
        ? p.accentPrimary
        : p.textSecondary;
    final preview = expanded || data.running || data.failed
        ? data.error ?? data.preview
        : '';
    final details = data.details;
    final status = data.status;
    return Padding(
      padding: EdgeInsets.only(left: data.depth.clamp(0, 4) * 12.0),
      child: Row(
        children: [
          Expanded(
            child: GestureDetector(
              onTertiaryTapUp: (_) => open(data.ref, main: true),
              child: InkWell(
                key: ValueKey('agent-row-${data.ref}'),
                onTap: () => open(
                  data.ref,
                  main: _openInAlternatePane
                      ? !data.controller.openRelatedInMain
                      : null,
                ),
                borderRadius: BorderRadius.circular(9),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 7,
                  ),
                  child: Row(
                    children: [
                      AgentBrandIcon(agentId: data.agent, size: 17),
                      const SizedBox(width: 9),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    data.title,
                                    overflow: TextOverflow.ellipsis,
                                    maxLines: 1,
                                    style: TextStyle(
                                      color: p.textPrimary,
                                      fontWeight: FontWeight.w500,
                                      fontSize: 13,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 5),
                                if (data.pending)
                                  Icon(
                                    LucideIcons.circleHelp,
                                    size: 13,
                                    color: color,
                                  )
                                else if (data.running)
                                  SizedBox.square(
                                    dimension: 11,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 1.4,
                                      color: color,
                                    ),
                                  ),
                                if (data.pending || data.running)
                                  const SizedBox(width: 5),
                                Text(
                                  status,
                                  style: TextStyle(
                                    color: color,
                                    fontSize: 11.5,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 2),
                            Text(
                              details,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: p.textTertiary,
                                fontSize: 11.5,
                              ),
                            ),
                            if (preview.isNotEmpty)
                              Text(
                                preview,
                                maxLines: expanded ? 2 : 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: p.textSecondary,
                                  fontSize: 12,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (data.canStop)
            DesktopToolbarIconButton(
              icon: LucideIcons.square,
              tooltip: '停止「${data.title}」',
              onPressed: data.stop,
            ),
        ],
      ),
    );
  }
}

class _AgentGroup extends StatefulWidget {
  const _AgentGroup({
    super.key,
    required this.rows,
    required this.open,
    this.duration,
    this.started,
  });
  final List<_AgentRowData> rows;
  final _OpenAgent open;
  final Duration? duration;
  final DateTime? started;
  @override
  State<_AgentGroup> createState() => _AgentGroupState();
}

class _AgentGroupState extends State<_AgentGroup> {
  bool? _expanded;
  bool _more = false;
  Timer? _timer;
  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final rows = widget.rows;
    final p = context.omniPalette;
    final live = rows.where((r) => r.running || r.pending).toSet();
    if (widget.duration != null || widget.started == null && live.isEmpty) {
      _timer?.cancel();
      _timer = null;
    } else {
      _timer ??= Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    }
    final expanded = _expanded ?? live.isNotEmpty;
    const limit = 3;
    final visible = !expanded
        ? live
        : _more
        ? rows
        : [...rows.take(limit), ...rows.skip(limit).where(live.contains)];
    final elapsed =
        widget.duration ??
        (widget.started != null
            ? DateTime.now().difference(widget.started!)
            : _childDuration(rows, live.isNotEmpty));
    final duration = elapsed == null || elapsed.isNegative
        ? null
        : elapsed.inSeconds < 60
        ? '${elapsed.inSeconds} 秒'
        : '${elapsed.inMinutes} 分 ${elapsed.inSeconds % 60} 秒';
    return Padding(
      padding: const EdgeInsets.fromLTRB(19, 4, 19, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              key: const ValueKey('toggle-turn-subagents'),
              style: TextButton.styleFrom(
                foregroundColor: p.textSecondary,
                minimumSize: Size.zero,
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onPressed: () => setState(() => _expanded = !expanded),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    expanded
                        ? LucideIcons.chevronDown
                        : LucideIcons.chevronRight,
                    size: 13,
                  ),
                  const SizedBox(width: 5),
                  Flexible(
                    child: Text(
                      [
                        '${rows.length} 个子智能体',
                        if (live.isNotEmpty) '${live.length} 个进行中',
                        ?duration,
                      ].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (visible.isNotEmpty)
            Container(
              margin: const EdgeInsets.only(left: 12, top: 3),
              padding: const EdgeInsets.only(left: 7),
              decoration: BoxDecoration(
                border: Border(left: BorderSide(color: p.borderSubtle)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final row in visible) _AgentItem(row, widget.open),
                  if (expanded && (_more || rows.length > visible.length))
                    TextButton(
                      key: const ValueKey('toggle-more-subagents'),
                      onPressed: () => setState(() => _more = !_more),
                      child: Text(
                        _more ? '收起' : '再显示 ${rows.length - visible.length} 个',
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  // Imported histories may lack the parent's measured prompt duration.
  Duration? _childDuration(List<_AgentRowData> rows, bool active) {
    final starts = rows.map((r) => r.start).whereType<DateTime>().toList()
      ..sort();
    if (starts.isEmpty) return null;
    final ends = rows.map((r) => r.end).whereType<DateTime>().toList()..sort();
    final end = active ? DateTime.now() : ends.lastOrNull;
    return end?.difference(starts.first);
  }
}
