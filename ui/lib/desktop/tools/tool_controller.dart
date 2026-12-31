part of '../desktop_controller.dart';

/// Authenticated MCP calls resolve all IDs relative to the prompting
/// conversation. The only status source is the corresponding ACP session,
/// its outbox and its last committed PromptResponse.
extension DesktopAgentTools on DesktopWorkbenchController {
  Future<Map<String, dynamic>> runAgentTool(
    String parentId,
    String name,
    Map<String, dynamic> args,
  ) async {
    final parent = recordById(parentId);
    final origin = runtime.lookup(parentId);
    final active = origin?.activePromptId;
    bool valid() =>
        !_disposed &&
        active != null &&
        _cancelledPrompts[parentId] != active &&
        recordById(parentId) != null &&
        origin?.activePromptId == active &&
        origin?.busy == true &&
        runtime.lookup(parentId) == origin &&
        !_closing.contains(parentId) &&
        !_compacting.contains(parentId);
    if (!valid() || parent == null || origin == null || active == null) {
      throw StateError('当前会话没有活动的父任务');
    }

    String requiredText(String field) {
      final value = args[field]?.toString().trim() ?? '';
      if (value.isEmpty) throw FormatException('缺少 $field');
      if (value.length > 65536) throw FormatException('$field 过长');
      return value;
    }

    Future<void> authorize(String question, String details) async {
      if (!valid()) throw StateError('父任务已结束');
      final accepted = await confirmAgentAction?.call(
        parentId,
        question,
        details,
      );
      if (accepted != true || !valid()) throw StateError('未获批准或父任务已结束');
    }

    DesktopNativeThread? native(String id) {
      if (!id.startsWith('native:')) return null;
      final branch = nativeThread(parentId, id.substring('native:'.length));
      if (branch == null ||
          branch.providerId != parent.presetId ||
          branch.child.rootSessionId != origin.sessionId) {
        return null;
      }
      return branch;
    }

    DesktopConversationRecord child() {
      if (native(requiredText('taskId')) != null) {
        throw StateError('这是提供商的只读子智能体，请通过原生工具与它交互');
      }
      final record = recordById(requiredText('taskId'));
      if (record == null ||
          record.archived ||
          record.thread.parentId != parentId ||
          record.thread.kind != DesktopThreadKind.delegated) {
        throw StateError('这不是当前会话的子任务');
      }
      return record;
    }

    Future<Map<String, dynamic>> read(String id, {bool wait = false}) async {
      var timedOut = false;
      if (wait) {
        final timeout = ((args['timeoutMs'] as num?)?.toInt() ?? 30000).clamp(
          100,
          45000,
        );
        final done = Completer<void>();
        void check() {
          if (done.isCompleted) return;
          final report = _childReport(id, includeResult: false);
          if (!valid() ||
              report['workState'] == 'result_available' ||
              report['hasPendingQuestion'] == true ||
              report['pendingApproval'] != null ||
              const {'paused', 'removed', 'idle'}.contains(report['status'])) {
            done.complete();
          }
        }

        _subagentWaits.add(done);
        addListener(check);
        try {
          check();
          await done.future.timeout(
            Duration(milliseconds: timeout),
            onTimeout: () {
              timedOut = true;
            },
          );
        } finally {
          _subagentWaits.remove(done);
          removeListener(check);
        }
      }
      if (_unloadedHistory.contains(id)) await ensureHistoryLoaded(id);
      if (!valid()) throw StateError('父任务已结束');
      final report = _childReport(id);
      if (report['workState'] == 'result_available') {
        _pendingChildResults.remove(id);
      }
      return {...report, 'waitTimedOut': timedOut};
    }

    switch (name) {
      case 'context_read':
        if (args.keys.any(
              (key) => !const {
                'source',
                'before',
                'itemId',
                'limit',
                'offset',
              }.contains(key),
            ) ||
            !const {null, 'current', 'parent'}.contains(args['source'])) {
          throw const FormatException('仅可读取本会话或关联侧聊的主线');
        }
        final fromParent = args['source'] == 'parent';
        final source = fromParent ? _liveSideParent(parent.thread) : parent;
        if (source == null) throw StateError('当前会话无法读取主线');
        if (_unloadedHistory.contains(source.id)) {
          await ensureHistoryLoaded(source.id);
          if (!valid() || recordById(source.id) != source ||
              (fromParent && _liveSideParent(parent.thread)?.id != source.id)) {
            throw StateError('上下文已变化');
          }
        }
        final itemId = args['itemId'] as String?;
        final slice = DesktopHandoff.page(
          messagesFor(source.id),
          source.thread,
          before: args['before'] as String?,
          itemId: itemId,
          offset: (args['offset'] as num?)?.toInt() ?? 0,
          limit: (args['limit'] as num?)?.toInt() ?? 8,
        );
        final items = itemId == null ? slice['items'] as List : [slice];
        final preview = [
          for (final item in items) ...[
            if ((item['text'] as String).isNotEmpty) item['text'] as String,
            if (item['attachments'] is List)
              for (final f in item['attachments'] as List)
                '附件 · ${f['path'] ?? f['name']}',
          ],
        ].join('\n\n');
        if (preview.isNotEmpty) {
          await authorize(
            fromParent ? '向侧聊提供主线记录？' : '向当前模型提供此前的聊天记录？',
            '${source.title}\n\n$preview',
          );
          final current = recordById(parentId);
          final approved = fromParent && current != null
              ? _liveSideParent(current.thread)
              : current;
          if (approved?.id != source.id ||
              approved?.thread.clearedThrough != source.thread.clearedThrough) {
            throw StateError('授权期间会话范围已改变');
          }
        }
        return slice;
      case 'orchestrator_capabilities':
        final env = args['environmentId'];
        final link = env == null || env == 'local' ? null : _linkedAgents[env];
        if (env != null &&
            env != 'local' &&
            (link == null || link.endpoint.localProject != parent.cwd)) {
          throw StateError('未连接指定的环境');
        }
        if (args['refresh'] == true) {
          if (link != null) {
            await _refreshLink(link);
          } else {
            await refreshAllAgents();
          }
          if (!valid()) throw StateError('父任务已结束');
        }
        return _capabilities(
          parent,
          args['search']?.toString() ?? '',
          link: _linkedAgents[env],
        );
      case 'list_agents':
        return {
          'providers': [
            for (final p in effectivePresets.where(
              (p) => p.id == parent.presetId || isPresetInstalled(p),
            ))
              {
                'id': p.id,
                'name': p.name,
                'models': modelsFor(
                  p.id,
                  conversationId: parentId,
                ).map((m) => m.id).toList(),
                if (parent.presetId == p.id) 'current': true,
              },
          ],
          'children': [
            for (final item in childrenOf(parentId))
              if (item.thread.kind == DesktopThreadKind.delegated)
                _childReport(item.id, includeResult: false),
            for (final branch in nativeThreads(parentId))
              if (branch.providerId == parent.presetId &&
                  branch.child.rootSessionId == origin.sessionId)
                {
                  'taskId': 'native:${branch.key}',
                  'title': branch.title,
                  'readOnly': true,
                  'sessionId': branch.child.sessionId,
                  'parentSessionId': branch.child.parentSessionId,
                  'status': branch.child.state,
                  'stopReason': branch.child.stopReason,
                  'model': branch.child.model,
                },
          ],
        };
      case 'delegate_task':
        final id = await _delegateOnce(
          parent,
          origin,
          active,
          requiredText('task'),
          args,
          valid,
          authorize,
        );
        return read(id, wait: args['mode'] == 'wait');
      case 'task_status':
      case 'task_wait':
        return read(child().id, wait: name == 'task_wait');
      case 'task_read':
        final branch = native(requiredText('taskId'));
        final target = branch == null ? child() : null;
        if (target != null && _unloadedHistory.contains(target.id)) {
          await ensureHistoryLoaded(target.id);
          if (!valid() || child() != target) throw StateError('子任务已变化');
        }
        return DesktopHandoff.page(
          branch?.child.transcript.messages ?? messagesFor(target!.id),
          target?.thread ?? const DesktopThreadContext(),
          before: args['before'] as String?,
          itemId: args['itemId'] as String?,
          offset: (args['offset'] as num?)?.toInt() ?? 0,
          limit: (args['limit'] as num?)?.toInt() ?? 8,
        );
      case 'pending_request':
        final target = child();
        final questions =
            runtime
                .lookup(target.id)
                ?.pendingPermissions
                .where((r) => r.question != null && r.requestId != null)
                .toList() ??
            [];
        final requested = args['requestId'];
        if (args['action'] == 'read') {
          return {
            'questions': [
              for (final request in questions)
                if (requested == null || requested == request.requestId)
                  {
                    'requestId': request.requestId,
                    'message': request.question!.message,
                    if (request.childSessionId != null)
                      'sessionId': request.childSessionId,
                    'fields': [
                      for (final field in request.question!.fields)
                        {
                          'name': field.name,
                          'title': field.title,
                          'type': field.type,
                          'required': field.required,
                          if (field.choices.isNotEmpty)
                            'choices': field.choices,
                        },
                    ],
                  },
            ],
          };
        }
        final request = questions
            .where((p) => p.requestId == requested)
            .firstOrNull;
        final answers = args['answers'];
        if (args['action'] != 'respond' || request == null || answers is! Map) {
          throw StateError('请先读取仍在等待的提问。工具审批须由用户处理');
        }
        final response = request.question!.validate(
          Map<String, dynamic>.from(answers),
        );
        await authorize(
          '回复「${target.title}」的提问？',
          '${request.question!.message}\n\n${jsonEncode(response)}',
        );
        runtime.answerQuestion(target.id, request, content: response);
        return {'taskId': target.id, 'requestId': requested, 'answered': true};
      case 'task_send':
        final target = child();
        if (runtime
                .lookup(target.id)
                ?.pendingPermissions
                .any((p) => p.question != null) ==
            true) {
          throw StateError('子智能体正在等待回答，请先使用 pending_request 查看提问');
        }
        final peer = _linkedAgents[target.thread.environmentId];
        if (target.thread.linked && peer == null) throw StateError('请先重新连接电脑');
        final text = requiredText('message');
        if (parent.permissionPolicy != DesktopPermissionPolicy.allow ||
            parent.presetId != target.presetId ||
            target.thread.linked ||
            parent.thread.kind == DesktopThreadKind.delegated) {
          await authorize(
            '向「${target.title}」追加任务？',
            [
              if (target.thread.linked)
                '${target.thread.remoteLabel} · ${target.thread.remoteCwd}',
              text,
            ].join('\n'),
          );
        }
        final current = child();
        if (!valid() ||
            current.presetId != target.presetId ||
            current.cwd != target.cwd ||
            current.executable != target.executable ||
            !listEquals(current.args, target.args) ||
            !identical(peer, _linkedAgents[current.thread.environmentId]) ||
            current.permissionPolicy.index >
                (recordById(parentId)?.permissionPolicy.index ?? 0) ||
            current.permissionPolicy != target.permissionPolicy ||
            current.modelId != target.modelId) {
          throw StateError('子任务已切换，请重新确认');
        }
        _pendingChildResults[target.id] = origin;
        if (!await queueMessage(
          target.id,
          text,
          fromComposer: false,
          submissionId: 'delegated-${_generateConversationId()}',
        )) {
          _pendingChildResults.remove(target.id);
          throw StateError('追加失败');
        }
        _updateRecord(
          target.id,
          (r) => r.copyWith(
            thread: r.thread.copyWith(
              parentTurns: {...r.thread.parentTurns, active}.toList(),
            ),
          ),
        );
        _persistConversations();
        return read(target.id, wait: args['mode'] == 'wait');
      case 'task_cancel':
        final target = child();
        await cancel(target.id);
        if (_unloadedHistory.contains(target.id)) await ensureHistoryLoaded(target.id);
        if (!valid()) throw StateError('父任务已结束');
        final report = _childReport(target.id);
        return {
          ...report,
          if (report['workState'] != 'result_available')
            'status': 'cancel_requested',
        };
      case 'schedule_task':
        if (parent.thread.kind == DesktopThreadKind.delegated) {
          throw StateError('定时任务应由父会话创建');
        }
        final date = DateTime.tryParse(requiredText('start'))?.toLocal();
        if (date == null) throw const FormatException('任务开始时间无效');
        final repeat = DesktopRepeat.values.byName(requiredText('repeat'));
        final timing = DesktopTiming(
          start: date,
          repeat: repeat,
          minutes: (args['minutes'] as num?)?.toInt() ?? 60,
          weekdays: {date.weekday},
        );
        timing.validate();
        final title = args['title']?.toString().trim();
        final accepted = await proposeSchedule?.call(
          parentId,
          requiredText('prompt'),
          timing,
          title == null || title.isEmpty
              ? null
              : DesktopHandoff.clipped(title, 90),
        );
        if (accepted != true) throw StateError('用户未创建定时任务');
        return {'created': true};
      default:
        throw UnsupportedError(name);
    }
  }

  Map<String, dynamic> _childReport(
    String childId, {
    bool includeResult = true,
  }) {
    final record = recordById(childId);
    if (record == null) return {'taskId': childId, 'status': 'removed'};
    final session = runtime.lookup(childId);
    final error =
        openErrors[childId] ?? session?.error ?? record.thread.lastError;
    final stop = session?.lastStopReason ?? record.thread.lastStopReason;
    final requests =
        session?.pendingPermissions ?? const <DesktopPermissionRequest>[];
    final request = requests.where((p) => p.question == null).firstOrNull;
    final hasChildren = hasActiveSubagents(childId);
    final state = requests.isNotEmpty
        ? 'waiting'
        : isConnecting(childId)
        ? 'starting'
        : isThreadOccupied(childId)
        ? 'running'
        : queuedFor(childId).isNotEmpty
        ? (queuePaused(childId) ? 'paused' : 'queued')
        : error != null || _dispatchFailedIds.contains(childId)
        ? 'failed'
        : stop == 'end_turn'
        ? 'completed'
        : stop == 'cancelled'
        ? 'cancelled'
        : stop != null
        ? 'interrupted'
        : 'idle';
    final terminal = const {
      'completed',
      'failed',
      'cancelled',
      'interrupted',
    }.contains(state);
    final message = session?.lastPromptMessageId;
    final activeRun = session?.activePromptId;
    final run =
        activeRun ??
        (message?.endsWith('-user') == true
            ? '${message!.substring(0, message.length - 5)}-ai'
            : null);
    final answer = includeResult && state == 'completed' && !hasChildren
        ? resultFor(childId)
        : null;
    final summary = answer ?? (state == 'failed' ? error : null);
    final model = session?.currentModelId ?? record.modelId;
    return {
      'taskId': childId,
      'childThreadId': record.thread.linked ? null : childId,
      'childNodeId': childId,
      'childRunId': run,
      if (record.thread.linked)
        'remoteChild': {
          'threadId': childId,
          'environmentId': record.thread.environmentId,
          'label': record.thread.remoteLabel,
        },
      'title': record.title,
      'status': state,
      'cwd': record.thread.remoteCwd ?? record.cwd,
      'workState': terminal
          ? (hasChildren ? 'waiting_for_children' : 'result_available')
          : 'working',
      'hasPendingChildRuns': hasChildren,
      'latestTerminalRunId': terminal ? run : null,
      'latestTerminalStatus': terminal ? state : null,
      'latestTerminalSummary': summary == null
          ? null
          : DesktopHandoff.clipped(summary, 1200),
      'latestTerminalResultContextTransferId': null,
      'resultContextTransferId': null,
      'providerInstanceId': record.presetId,
      'model': model,
      'executedModel': session?.currentModelId,
      if (record.thread.config.isNotEmpty)
        'options': [
          for (final entry in record.thread.config.entries)
            {'id': entry.key, 'value': entry.value},
        ],
      'hasPendingQuestion': requests.any((p) => p.question != null),
      'pendingApproval': request == null
          ? null
          : {
              'requestId': request.requestId,
              'kind': request.toolKind,
              'runId': run,
            },
      'summary': summary == null ? null : DesktopHandoff.clipped(summary, 1200),
      'waitTimedOut': false,
      if (!terminal || hasChildren)
        'next': requests.isNotEmpty
            ? 'Wait for user input in the parent or child thread.'
            : 'Continue independent work. The result will be delivered when ready.',
      if (record.thread.branch != null) 'branch': record.thread.branch,
      if (state == 'failed' && error != null)
        'error': DesktopHandoff.clipped(error, 1200),
      if (answer != null) 'result': DesktopHandoff.clipped(answer, 24000),
    };
  }
}
