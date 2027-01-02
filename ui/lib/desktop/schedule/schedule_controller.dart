part of '../desktop_controller.dart';

extension DesktopSchedules on DesktopWorkbenchController {
  List<DesktopSchedule> get schedules => List.unmodifiable(_schedules.values);
  DesktopSchedule? scheduleById(String id) => _schedules[id];

  bool get backgroundSchedules => _backgroundSchedules;
  Future<void> setBackgroundSchedules(bool enabled) async {
    await DesktopWindowChrome.instance.setBackgroundSchedules(enabled);
    try {
      await store.saveWorkbenchItems('backgroundSchedules', [
        {'enabled': enabled},
      ]);
      _backgroundSchedules = enabled;
      _changed();
    } catch (_) {
      await DesktopWindowChrome.instance.setBackgroundSchedules(
        _backgroundSchedules,
      );
      rethrow;
    }
  }

  void _restoreSchedules() {
    final saved = store
        .loadWorkbenchItems('backgroundSchedules')
        .firstOrNull?['enabled'];
    final enabled = saved is bool ? saved : true;
    _backgroundSchedules = enabled;
    unawaited(
      DesktopWindowChrome.instance.setBackgroundSchedules(enabled).catchError((
        Object e,
      ) {
        if (_disposed) return;
        _backgroundSchedules = !enabled;
        _changed();
        onNotice?.call('窗口关闭后继续运行设置未能恢复');
      }),
    );
    var repaired = false;
    for (final value in store.loadWorkbenchItems('schedules')) {
      try {
        var job = DesktopSchedule.fromJson(value);
        final last = job.latest;
        if (last != null && last.status.pending) {
          final restored =
              last.conversationId != null &&
              queuedFor(last.conversationId!).any((p) => p.id == last.id);
          job = job.record(
            last.update(
              restored ? DesktopRunStatus.queued : DesktopRunStatus.failed,
              detail: restored ? '重启后需手动继续队列' : '上次运行被中断，请查看会话。未自动重复发送。',
            ),
          );
          repaired = true;
        }
        _schedules[job.id] = job;
      } catch (e) {
        onNotice?.call('有一项定时任务配置无法读取');
      }
    }
    if (repaired) {
      _trackBackground(_commitSchedules((_) {}).catchError(_scheduleError));
    }
    _armSchedules();
  }

  void _scheduleError(Object e) {
    if (!_disposed) {
      onNotice?.call(
        '定时任务保存失败：${DesktopWorkbenchController._cleanErrorMessage(e)}',
      );
    }
  }

  // A run is claimed on disk before its worktree or session is created. All
  // mutations see the last successful write and never overwrite other jobs.
  Future<void> _commitSchedules(
    void Function(Map<String, DesktopSchedule>) change,
  ) {
    final write = _scheduleWrites.then((_) async {
      if (_disposed) return;
      final next = {..._schedules};
      change(next);
      await store.saveWorkbenchItems('schedules', [
        for (final task in next.values) task.toJson(),
      ]);
      _schedules
        ..clear()
        ..addAll(next);
      _changed();
      _armSchedules();
    });
    _scheduleWrites = write.catchError((Object _) {});
    return write;
  }

  Future<void> saveSchedule(DesktopSchedule job) async {
    job.validate();
    if (!effectivePresets.any((preset) => preset.id == job.presetId)) {
      throw StateError('提供商不可用，请重新选择');
    }
    if (job.threadId != null) {
      final record = recordById(job.threadId);
      if (record == null ||
          record.cwd != job.cwd ||
          record.presetId != job.presetId ||
          record.archived) {
        throw StateError('目标会话或提供商已改变，请重新选择');
      }
    }
    final next = job.enabled ? job.timing.after(now()) : null;
    if (job.enabled && next == null) throw StateError('请选择未来的时间');
    await _commitSchedules((jobs) {
      final previous = jobs[job.id];
      if (previous?.pending == true) throw StateError('请先结束该任务');
      jobs[job.id] = job.scheduled(
        next: next,
        runs: previous?.runs ?? const [],
      );
    });
  }

  Future<void> enableSchedule(String id, bool enable) =>
      _commitSchedules((jobs) {
        final job = jobs[id];
        if (job == null) return;
        final next = enable ? job.timing.after(now()) : null;
        if (enable && next == null) throw StateError('执行时间已过，请编辑任务并选择未来时间');
        jobs[id] = job.scheduled(next: next);
      });

  Future<void> deleteSchedule(String id) => _commitSchedules((jobs) {
    if (jobs[id]?.pending == true) throw StateError('请先停止运行或移除待发消息');
    jobs.remove(id);
  });

  void _armSchedules() {
    _scheduleTimer?.cancel();
    if (_disposed || !scheduleTimers) return;
    final instant = now();
    Duration? wait;
    for (final job in _schedules.values) {
      if (!job.enabled ||
          job.pending ||
          job.next == null ||
          _claiming.contains(job.id)) {
        continue;
      }
      var delta = job.next!.difference(instant);
      if (delta.isNegative) delta = Duration.zero;
      if (delta == Duration.zero && _waitForIdle(job)) {
        delta = const Duration(seconds: 15);
      }
      if (wait == null || delta < wait) wait = delta;
    }
    if (wait == null) return;
    // Re-evaluate after a sleep or a wall-clock adjustment, coalescing missed
    // occurrences instead of replaying a burst of old prompts.
    _scheduleTimer = Timer(
      wait > const Duration(minutes: 1) ? const Duration(minutes: 1) : wait,
      () {
        if (!_disposed) _trackBackground(runDueSchedules());
      },
    );
  }

  bool _waitForIdle(DesktopSchedule job) =>
      job.destination == DesktopDestination.fresh &&
      job.threadId != null &&
      (isThreadOccupied(job.threadId!) || queuedFor(job.threadId!).isNotEmpty);

  Future<void> runDueSchedules() async {
    final instant = now();
    final due = schedules
        .where(
          (job) =>
              job.enabled &&
              !job.pending &&
              job.next != null &&
              !job.next!.isAfter(instant) &&
              !_waitForIdle(job),
        )
        .toList();
    try {
      await Future.wait([
        for (final job in due)
          runSchedule(job.id, manual: false).catchError((Object error) {
            _scheduleError(error);
            return false;
          }),
      ]);
    } finally {
      _armSchedules();
    }
  }

  bool _runPending(String runId) =>
      !_disposed &&
      !_stoppingRuns.contains(runId) &&
      _schedules.values.any((job) => job.pending && job.latest?.id == runId);

  Future<bool> runSchedule(String id, {bool manual = true}) async {
    if (_disposed || !_claiming.add(id)) return false;
    DesktopSchedule? claimed;
    final runId = 'scheduled-${_generateConversationId()}';
    try {
      final started = now();
      await _commitSchedules((jobs) {
        final job = jobs[id];
        if (job == null ||
            job.pending ||
            !manual &&
                (!job.enabled ||
                    job.next == null ||
                    job.next!.isAfter(started))) {
          return;
        }
        if (_waitForIdle(job)) {
          if (manual) throw StateError('目标会话仍在运行，无法重置上下文');
          return;
        }
        final next = manual ? job.next : job.timing.after(started);
        claimed = job
            .scheduled(next: next)
            .record(
              DesktopScheduleRun(
                id: runId,
                started: started,
                status: DesktopRunStatus.running,
                conversationId: job.threadId,
              ),
            );
        jobs[id] = claimed!;
      });
      final task = claimed;
      if (task == null || !_runPending(runId)) return false;
      try {
        final preset = effectivePresets
            .where((p) => p.id == task.presetId)
            .firstOrNull;
        if (preset == null) throw StateError('任务提供商已移除，请重新选择');
        if (task.cwd.isNotEmpty && !await Directory(task.cwd).exists()) {
          throw StateError('项目目录已不存在');
        }
        if (!_runPending(runId)) return false;
        String target;
        if (task.destination == DesktopDestination.separate) {
          final tree = task.worktree
              ? await prepareWorktree(task.cwd, task.title)
              : null;
          if (!_runPending(runId)) return false;
          target = (await createConversation(
            cwd: tree?.worktreePath ?? task.cwd,
            title: task.title,
            select: false,
            preset: preset,
            modelId: task.modelId,
            thread: DesktopThreadContext(
              kind: DesktopThreadKind.scheduled,
              taskId: id,
              branch: tree?.branch,
            ),
          ))!;
          await drainBackgroundWrites();
          await _setRun(
            runId,
            DesktopRunStatus.running,
            conversationId: target,
          );
        } else {
          final record = recordById(task.threadId);
          if (record == null ||
              record.archived ||
              task.cwd != record.cwd ||
              task.presetId != record.presetId) {
            throw StateError('目标会话、项目或提供商已变化，请重新选择');
          }
          target = record.id;
          if (task.destination == DesktopDestination.fresh) {
            await resetContext(target, carryHistory: false);
          }
        }
        if (!_runPending(runId)) return false;
        if (isThreadOccupied(target) || queuedFor(target).isNotEmpty) {
          await _setRun(runId, DesktopRunStatus.queued, conversationId: target);
          if (!_runPending(runId)) return false;
          if (!await queueMessage(
            target,
            task.prompt,
            fromComposer: false,
            submissionId: runId,
          )) {
            throw StateError('消息未能排队，请检查目标会话');
          }
          return true;
        }
        final sent = await sendMessage(
          target,
          task.prompt,
          fromComposer: false,
          queuedId: runId,
        );
        if (!sent && _runPending(runId)) {
          throw StateError(openErrors[target] ?? '任务未发出，请检查会话');
        }
        return _schedules[id]?.latest?.status == DesktopRunStatus.succeeded;
      } catch (e) {
        if (_runPending(runId)) {
          await _setRun(
            runId,
            DesktopRunStatus.failed,
            detail: DesktopWorkbenchController._cleanErrorMessage(e),
          );
        }
        return false;
      }
    } finally {
      _claiming.remove(id);
      _armSchedules();
    }
  }

  Future<void> _setRun(
    String runId,
    DesktopRunStatus status, {
    String? conversationId,
    String? detail,
  }) async {
    final job = _schedules.values
        .where((job) => job.latest?.id == runId && job.pending)
        .firstOrNull;
    if (job == null) return;
    await _commitSchedules((jobs) {
      final current = jobs[job.id];
      if (current == null || !current.pending || current.latest?.id != runId) {
        return;
      }
      jobs[job.id] = current.record(
        current.latest!.update(
          status,
          conversationId: conversationId,
          detail: detail == null ? null : DesktopHandoff.clipped(detail, 600),
        ),
      );
    });
    if (status == DesktopRunStatus.failed && !_disposed) {
      onNotice?.call('定时任务「${job.title}」未完成，${detail ?? '请查看会话'}');
    }
  }

  Future<void> _finishScheduled(
    String runId,
    DesktopSession session,
    bool succeeded,
  ) async {
    final cancelled = session.lastStopReason == 'cancelled';
    final status = succeeded
        ? DesktopRunStatus.succeeded
        : cancelled
        ? DesktopRunStatus.cancelled
        : DesktopRunStatus.failed;
    await _setRun(
      runId,
      status,
      detail: succeeded || cancelled
          ? null
          : session.error ?? session.lastStopReason ?? '连接已关闭',
    ).catchError(_scheduleError);
  }

  Future<void> stopScheduleRun(String id) async {
    final run = _schedules[id]?.latest;
    if (run == null || !run.status.pending || !_stoppingRuns.add(run.id)) {
      return;
    }
    final target = run.conversationId;
    try {
      if (target != null) {
        if (queuedFor(target).any((p) => p.id == run.id)) {
          await changeQueued(target, run.id, remove: true);
          return;
        }
        final session = runtime.lookup(target);
        // Only the owning prompt may be cancelled. In particular, a user
        // turn can still be running while the timer is trying to enqueue.
        if (session?.activePromptId == '${run.id}-ai') {
          await cancel(target);
          return;
        }
        final reservation = _sends[target];
        if (reservation?.submissionId == run.id) {
          _withdrawPendingSend(target);
          if (session?.isReady == true && session?.busy != true) {
            await runtime.cancel(target);
          }
        }
      }
      await _setRun(run.id, DesktopRunStatus.cancelled, detail: '发送前已取消');
    } finally {
      _stoppingRuns.remove(run.id);
    }
  }

  Future<DispatchWorktreePlan> prepareWorktree(String cwd, String label) async {
    const service = DispatchWorktreeService();
    final repo = await service.inspect(cwd);
    final plan = service
        .buildPlans(
          repoInfo: repo,
          agentIndices: [0],
          agents: [label],
          batchToken: DateTime.now().microsecondsSinceEpoch.toRadixString(36),
        )
        .single;
    final result = await service.createWorktrees([plan]);
    if (result.created.isEmpty) throw StateError(result.failures.first.message);
    return result.created.single;
  }
}
