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
        recordById(parentId) != null &&
        origin?.activePromptId == active &&
        origin?.busy == true &&
        runtime.lookup(parentId) == origin &&
        !_closing.contains(parentId) &&
        !_compacting.contains(parentId);
    if (!valid() ||
        parent == null ||
        parent.thread.kind == DesktopThreadKind.delegated) {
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

    DesktopConversationRecord child() {
      final record = recordById(requiredText('taskId'));
      if (record == null ||
          record.archived ||
          record.thread.parentId != parentId ||
          record.thread.kind != DesktopThreadKind.delegated) {
        throw StateError('这不是当前会话的子任务');
      }
      return record;
    }

    switch (name) {
      case 'context_read':
        if (args.keys.any(
          (key) => !const {'before', 'itemId', 'limit', 'offset'}.contains(key),
        )) {
          throw const FormatException('仅可读取当前会话的可见消息');
        }
        final itemId = args['itemId'] as String?;
        final slice = DesktopHandoff.page(
          messagesFor(parentId),
          parent.thread,
          before: args['before'] as String?,
          itemId: itemId,
          offset: (args['offset'] as num?)?.toInt() ?? 0,
          limit: (args['limit'] as num?)?.toInt() ?? 8,
        );
        final preview = itemId == null
            ? (slice['items'] as List).map((m) => m['text']).join('\n\n')
            : slice['text'] as String;
        if (preview.isNotEmpty) {
          await authorize('向当前模型提供此前的聊天记录？', '仅包括当前会话中的文字。\n\n$preview');
        }
        return slice;
      case 'list_agents':
        return {
          'providers': [
            for (final p in installedPresets)
              {
                'id': p.id,
                'name': p.name,
                if (providerFor(p.id) != null)
                  'models': providerFor(p.id)!.models,
                if (parent.presetId == p.id) 'current': true,
              },
          ],
          'children': [
            for (final item in childrenOf(parentId))
              if (item.thread.kind == DesktopThreadKind.delegated)
                _childReport(item.id, includeResult: false),
          ],
        };
      case 'delegate_task':
        final task = requiredText('task');
        final isolate = args['isolation'] == 'worktree';
        final inherit = args['inheritContext'] == true;
        final providerId = args['provider']?.toString() ?? parent.presetId;
        final provider = effectivePresets
            .where((p) => p.id == providerId)
            .firstOrNull;
        if (provider == null) throw StateError('未找到指定提供商');
        final model = args['model']?.toString().trim();
        final label = args['title']?.toString().trim();
        final title = label != null && label.isNotEmpty
            ? DesktopHandoff.clipped(label, 90)
            : conversationTitleFromPrompt(task);
        final launching = _childStarts[parentId] ?? 0;
        final running = childrenOf(parentId)
            .where(
              (j) =>
                  j.thread.kind == DesktopThreadKind.delegated &&
                  isThreadOccupied(j.id),
            )
            .length;
        if (launching + running >= 6) {
          throw StateError('已有 6 个子任务在启动或运行，请先等待其中一个完成');
        }
        _childStarts[parentId] = launching + 1;
        try {
          if (parent.permissionPolicy != DesktopPermissionPolicy.allow ||
              providerId != parent.presetId ||
              isolate) {
            await authorize(
              '启动子智能体「$title」？',
              [
                '提供商 · ${provider.name}${model == null ? '' : ' / $model'}',
                '工作目录 · ${parent.cwd}',
                if (isolate) '将基于已提交的 HEAD 创建新工作树并保留分支。',
                if (inherit) '将包含本轮之前的可见对话。',
                '',
                task,
              ].join('\n'),
            );
          }
          final tree = isolate
              ? await prepareWorktree(parent.cwd, title)
              : null;
          if (!valid()) throw StateError('父任务已结束');
          final id = await startRelated(
            parentId,
            kind: DesktopThreadKind.delegated,
            initialDraft: task,
            title: title,
            preset: provider,
            model: model?.isNotEmpty == true ? model : null,
            cwd: tree?.worktreePath,
            branch: tree?.branch,
            inherit: inherit,
            reveal: false,
          );
          if (id == null || !valid()) throw StateError('子任务启动已取消');
          _trackBackground(
            _launchDispatchedConversation(conversationId: id, prompt: task),
          );
          return _childReport(id);
        } finally {
          final left = (_childStarts[parentId] ?? 1) - 1;
          if (left > 0) {
            _childStarts[parentId] = left;
          } else {
            _childStarts.remove(parentId);
          }
        }
      case 'task_status':
        return _childReport(child().id);
      case 'task_wait':
        final target = child().id;
        final timeout = ((args['timeoutMs'] as num?)?.toInt() ?? 30000).clamp(
          100,
          45000,
        );
        final done = Completer<void>();
        void check() {
          final state = _childReport(target, includeResult: false)['status'];
          if (!done.isCompleted &&
              (!valid() ||
                  !const {'running', 'queued', 'connecting'}.contains(state))) {
            done.complete();
          }
        }
        _subagentWaits.add(done);
        addListener(check);
        try {
          check();
          await done.future.timeout(
            Duration(milliseconds: timeout),
            onTimeout: () {},
          );
          if (!valid()) throw StateError('父任务已结束');
          return _childReport(target);
        } finally {
          _subagentWaits.remove(done);
          removeListener(check);
        }
      case 'task_send':
        final target = child();
        final text = requiredText('message');
        if (parent.permissionPolicy != DesktopPermissionPolicy.allow ||
            parent.presetId != target.presetId) {
          await authorize('向「${target.title}」追加任务？', text);
        }
        final current = child();
        if (!valid() ||
            current.presetId != target.presetId ||
            current.cwd != target.cwd ||
            current.executable != target.executable ||
            current.modelId != target.modelId) {
          throw StateError('子任务已切换，请重新确认');
        }
        if (!await queueMessage(target.id, text, fromComposer: false)) {
          throw StateError('追加失败');
        }
        return _childReport(target.id);
      case 'task_cancel':
        final target = child();
        await cancel(target.id);
        return _childReport(target.id);
      case 'schedule_task':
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
    final state = hasPendingPermission(childId)
        ? 'waiting_for_permission'
        : isConnecting(childId)
        ? 'connecting'
        : isThreadOccupied(childId)
        ? 'running'
        : queuedFor(childId).isNotEmpty
        ? (queuePaused(childId) ? 'paused' : 'queued')
        : error != null
        ? 'failed'
        : stop == 'end_turn'
        ? 'completed'
        : stop == 'cancelled'
        ? 'cancelled'
        : stop ?? 'idle';
    final answer = includeResult && state == 'completed'
        ? resultFor(childId)
        : null;
    return {
      'taskId': childId,
      'title': record.title,
      'status': state,
      'cwd': record.cwd,
      if (record.thread.branch != null) 'branch': record.thread.branch,
      if (state == 'failed' && error != null)
        'error': DesktopHandoff.clipped(error, 1200),
      if (answer != null) 'result': DesktopHandoff.clipped(answer, 24000),
    };
  }
}
