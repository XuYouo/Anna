part of '../desktop_controller.dart';

extension DesktopProviders on DesktopWorkbenchController {
  List<DesktopProvider> get providers => List.unmodifiable(_providers);
  DesktopProvider? providerFor(String id) =>
      _providers.where((p) => p.id == id).firstOrNull;

  int handoffBudget(String presetId) =>
      providerFor(presetId)?.handoffBudget ?? 64000;

  Map<String, String> registryFlagsFor(DesktopConversationRecord record) {
    final preset = effectivePresets
        .where(
          (p) => p.id == record.presetId && p.executable == record.executable,
        )
        .firstOrNull;
    if (preset == null) return const {};
    return {
      ...launcherFlags(preset),
      if (record.thread.autoCompact == true &&
          isCodexAdapter(record.executable, record.args))
        'OMNI_CODEX_BACKGROUND_COMPACTION': '1',
    };
  }

  Map<String, String> launcherFlags(AgentCliPreset preset) {
    return {
      ...preset.launchEnvironment,
      if (desktopAdapterName(preset.executable) == 'claude-agent-acp')
        'OMNI_CLAUDE_IDLE_COMPACTION': modelPreferences(preset.id)
            .idleCompaction
            .name,
      if (isCodexAdapter(preset.executable, preset.args) &&
          !modelPreferences(preset.id).suggestions)
        'CODEX_ACP_PROMPT_SUGGESTIONS': 'false',
    };
  }

  /// Registry installs, additional accounts and user commands all use the
  /// same persisted preset. Only store changes to built-in defaults.
  Future<void> saveAgentLauncher(AgentCliPreset item) async {
    final base = kDefaultAgentCliPresets
        .where((p) => p.id == item.id)
        .firstOrNull;
    if (item.id.trim().isEmpty ||
        DesktopProvider.isProviderId(item.id) ||
        (base != null) != item.builtIn) {
      throw StateError('无效的本机智能体标识');
    }
    if (item.executable.trim().isEmpty || item.name.trim().isEmpty) {
      throw StateError('请填写名称和启动命令');
    }
    final custom = [...customPresets];
    final overrides = {...presetOverrides}..remove(item.id);
    if (base == null) {
      final index = custom.indexWhere((p) => p.id == item.id);
      if (index < 0) {
        custom.add(item);
      } else {
        custom[index] = item;
      }
    } else if (item.name != base.name ||
        item.executable != base.executable ||
        !DesktopWorkbenchController._stringListEquals(item.args, base.args) ||
        item.configHome.isNotEmpty) {
      overrides[item.id] = {
        'name': item.name,
        'executable': item.executable,
        'args': item.args,
        if (item.configHome.isNotEmpty) 'configHome': item.configHome,
      };
    }
    await _applyLaunchers(custom, overrides);
    await probeCliPreset(item, force: true);
  }

  Future<void> removeAgentLauncher(String id) async {
    if (customPresets.every((p) => p.id != id)) {
      throw StateError('只能移除已添加的本机智能体');
    }
    await _applyLaunchers(
      customPresets.where((p) => p.id != id).toList(),
      {...presetOverrides}..remove(id),
    );
  }

  Future<void> _applyLaunchers(
    List<AgentCliPreset> custom,
    Map<String, Map<String, dynamic>> overrides,
  ) => applySettings(
    themeModeName: themeMode.name,
    sendWithEnterValue: sendWithEnter,
    defaultPresetIdValue: defaultPresetId,
    customPresetsValue: custom,
    presetOverridesValue: overrides,
  );

  void _restoreProviders() {
    for (final raw in store.loadWorkbenchItems('providers')) {
      try {
        final item = DesktopProvider.fromJson(raw);
        if (providerFor(item.id) == null) _providers.add(item);
      } catch (_) {
        continue;
      }
    }
  }

  Future<void> _pauseProviderSchedules(
    String id, {
    List<String>? validModels,
  }) async {
    bool affected(DesktopSchedule job) =>
        job.presetId == id &&
        (job.enabled || job.pending) &&
        (validModels == null ||
            job.modelId != null && !validModels.contains(job.modelId));
    if (!schedules.any(affected)) return;
    await _commitSchedules((jobs) {
      for (final job in jobs.values.where(affected).toList()) {
        if (job.pending || _claiming.contains(job.id)) {
          throw StateError('请先完成或停止使用此提供商的定时任务');
        }
        jobs[job.id] = job.scheduled(next: null);
      }
    });
    onNotice?.call('受影响的定时任务已暂停，请检查配置后再启用');
  }

  bool _forgetProviderBookmarks(String id, {List<String>? validModels}) {
    var changed = false;
    for (final r in _conversations.toList()) {
      final saved = r.thread.bookmarks[id];
      if (saved == null ||
          validModels != null && validModels.contains(saved.model)) {
        continue;
      }
      final bookmarks = {...r.thread.bookmarks}..remove(id);
      _updateRecord(
        r.id,
        (item) =>
            item.copyWith(thread: item.thread.copyWith(bookmarks: bookmarks)),
      );
      changed = true;
    }
    return changed;
  }

  Future<void> saveProvider(
    DesktopProvider profile, {
    String? key,
    bool makeDefault = false,
  }) async {
    profile.validate();
    final old = providerFor(profile.id);
    if (old != null && old.revision >= profile.revision) {
      throw StateError('提供商已更改，请重新打开后保存');
    }
    final using = conversations
        .where((record) => record.presetId == profile.id)
        .toList();
    if (using.any((r) => isThreadOccupied(r.id) || hasActiveSubagents(r.id))) {
      throw StateError('该提供商有会话正在运行，请等本轮结束再修改');
    }
    if (using.any((r) => queuedFor(r.id).isNotEmpty)) {
      throw StateError('请先处理该提供商的消息队列');
    }
    if (phoneBridge.providerId == profile.id) {
      throw StateError('该提供商还在为手机提供服务，请先停止桥接');
    }
    final routeChanged =
        old != null &&
        (old.api != profile.api || old.baseUrl != profile.baseUrl);
    final valid = routeChanged ? null : profile.models;
    if (profile.hasCredential && key == null) {
      await providerService.credential(profile);
    }
    if (old != null) {
      await _pauseProviderSchedules(profile.id, validModels: valid);
    }
    if (key != null || old?.hasCredential == true && !profile.hasCredential) {
      await providerService.saveCredential(profile, key);
    }
    final next = [
      for (final p in _providers)
        if (p.id != profile.id) p,
      profile,
    ];
    await store.saveWorkbenchItems('providers', [
      for (final p in next) p.toJson(),
    ]);
    _providers
      ..clear()
      ..addAll(next);
    final invalidated = _forgetProviderBookmarks(
      profile.id,
      validModels: valid,
    );
    if (makeDefault) setDefaultPreset(profile.id);
    for (final record in using) {
      final missingModel =
          record.modelId != null && !profile.models.contains(record.modelId);
      if (runtime.lookup(record.id) != null) await closeSession(record.id);
      if (old != null &&
          old.tools != profile.tools &&
          record.permissionPolicy != DesktopPermissionPolicy.ask) {
        setPermissionPolicy(
          record.id,
          DesktopPermissionPolicy.ask,
          remember: false,
        );
      }
      if (routeChanged || missingModel) {
        if (_unloadedHistory.contains(record.id)) await ensureHistoryLoaded(record.id);
        final history = messagesFor(record.id);
        _updateRecord(
          record.id,
          (r) => r.copyWith(
            clearSessionId: true,
            modeId: 'on-request',
            modelId: profile.models.first,
            permissionPolicy: DesktopPermissionPolicy.ask,
            thread: r.thread.copyWith(
              config: const {},
              usage: const DesktopContextUsage(),
              pendingThroughItemId: history.firstOrNull?.id,
              pendingContext: DesktopHandoff.compose(
                history,
                r.thread,
                maxChars: profile.handoffBudget,
              ),
            ),
          ),
        );
      }
    }
    if (using.isNotEmpty || invalidated) _persistConversations();
    _changed();
  }

  Future<void> removeProvider(String id) async {
    final item = providerFor(id);
    if (item == null) return;
    final using = conversations.where((r) => r.presetId == id).toList();
    if (using.any((r) => isThreadOccupied(r.id) || hasActiveSubagents(r.id))) {
      throw StateError('请先停止该提供商正在运行的会话');
    }
    if (using.any((r) => queuedFor(r.id).isNotEmpty)) {
      throw StateError('请先处理该提供商的消息队列');
    }
    if (phoneBridge.providerId == id) throw StateError('请先停止使用此提供商的手机桥接');
    await _pauseProviderSchedules(id);
    for (final r in using) {
      await closeSession(r.id);
    }
    if (item.hasCredential) await providerService.credentials.remove(id);
    final next = _providers.where((p) => p.id != id).toList();
    await store.saveWorkbenchItems('providers', [
      for (final p in next) p.toJson(),
    ]);
    _providers
      ..clear()
      ..addAll(next);
    if (_forgetProviderBookmarks(id)) _persistConversations();
    _resetCatalog(id, forgetPreferences: true);
    if (defaultPresetId == id) {
      setDefaultPreset(
        _pickBestInstalledPreset()?.id ?? effectivePresets.first.id,
      );
    }
    for (final r in using) {
      openErrors[r.id] = '提供商「${item.name}」已移除，请选择其他提供商继续';
    }
    _resolvedExecutableCache.clear();
    _changed();
  }

  /// Probe the real ACP handshake in the target directory, without sending a
  /// billable model request, replacing a chat, or touching the active runtime.
  Future<({int models, String? model, List<String> modes})> checkProvider(
    AgentCliPreset preset,
    String cwd,
  ) async {
    final runtime = DesktopRuntime();
    final profile = providerFor(preset.id);
    final launch = profile == null
        ? null
        : await providerService.launch(profile, null);
    const id = 'provider-check';
    try {
      await runtime.open(
        conversationId: id,
        cwd: cwd,
        executable: launch?.executable ?? preset.executable,
        args: profile == null ? preset.args : const [],
        resources: launch,
        environment: launch?.environment ?? preset.launchEnvironment,
      );
      final session = runtime.lookup(id);
      if (session == null || !session.isReady) {
        throw StateError(session?.error ?? 'Agent 未能建立会话');
      }
      return (
        models: session.models.length,
        model: session.currentModelId,
        modes: session.modes.map((m) => m.name).toList(),
      );
    } finally {
      await runtime.disposeAll();
      await launch?.close();
      runtime.dispose();
    }
  }

  /// An explicit live check uses an empty temporary workspace and a fresh
  /// process, never a user's current conversation. No tool is approved.
  Future<Duration> testProviderModel(
    DesktopProvider profile,
    String model,
  ) async => (await _requestModelText(
    profile,
    model,
    'Reply with just OK. Do not use tools.',
  )).elapsed;

  /// The temporary session has a private native history and no workspace
  /// tools, instructions, skills, MCP servers or conversation history.
  Future<({Duration elapsed, String text})> _requestModelText(
    DesktopProvider profile,
    String model,
    String prompt, {
    Completer<void>? cancelled,
    Duration timeout = const Duration(seconds: 75),
    int? maxOutput,
  }) async {
    if (providerFor(profile.id) != profile || !profile.models.contains(model)) {
      throw StateError('模型提供商已经变化，请重新选择');
    }
    final temp = await Directory.systemTemp.createTemp('omni-model-check-');
    final probe = DesktopRuntime.inspection();
    const id = 'model-check';
    DesktopProviderLaunch? launch;
    var requestedTool = false;
    void guard() {
      final session = probe.lookup(id);
      if (session?.permission != null && !requestedTool) {
        requestedTool = true;
        unawaited(probe.cancel(id));
      }
    }

    try {
      probe.addListener(guard);
      final chat = DesktopProvider.fromJson({
        ...profile.toJson(),
        'tools': false,
        if (maxOutput != null && profile.maxOutput > maxOutput)
          'maxOutput': maxOutput,
      });
      launch = await providerService.launch(chat, model);
      if (cancelled?.isCompleted == true) throw StateError('请求已取消');
      await probe.open(
        conversationId: id,
        cwd: temp.path,
        executable: launch.executable,
        args: const [],
        resources: launch,
        environment: {...launch.environment, 'PI_CODING_AGENT_DIR': temp.path},
      );
      final session = probe.lookup(id);
      if (session == null || !session.isReady) {
        throw StateError(session?.error ?? 'Agent 未能建立会话');
      }
      if (session.currentModelId != model) await probe.setModel(id, model);
      if (session.currentModeId != 'on-request') {
        await probe.setMode(id, 'on-request');
      }
      if (session.currentModeId != 'on-request' ||
          session.currentModelId != model) {
        throw StateError('Agent 未确认模型或审批模式');
      }
      if (cancelled?.isCompleted == true ||
          providerFor(profile.id) != profile) {
        throw StateError('请求已取消');
      }
      final watch = Stopwatch()..start();
      await Future.any<void>([
        probe.send(id, prompt),
        if (cancelled != null) cancelled.future,
      ]).timeout(timeout, onTimeout: () => throw StateError('模型请求超时'));
      watch.stop();
      if (cancelled?.isCompleted == true) throw StateError('请求已取消');
      if (requestedTool) throw StateError('测试请求尝试使用工具，已停止');
      final answer = DesktopHandoff.latestAnswer(session.messages);
      if (session.error != null ||
          session.lastStopReason != 'end_turn' ||
          answer == null) {
        throw StateError(session.error ?? '模型未返回文字回复');
      }
      return (elapsed: watch.elapsed, text: answer);
    } finally {
      probe.removeListener(guard);
      if (probe.lookup(id)?.busy == true) {
        try {
          await probe.cancel(id);
        } on Object {
          // Close still reaps a failed transport.
        }
      }
      await probe.close(id);
      probe.dispose();
      await launch?.close();
      try {
        await temp.delete(recursive: true);
      } on FileSystemException {
        /* temporary workspace */
      }
    }
  }

  Future<void> _changeLauncher(
    DesktopConversationRecord record,
    AgentCliPreset? preset,
  ) async {
    final id = record.id;
    _switching.add(id);
    try {
      if (runtime.lookup(id) != null) await closeSession(id);
      if (_unloadedHistory.contains(id)) await ensureHistoryLoaded(id);
      final history = messagesFor(id);
      final pending = DesktopHandoff.compose(history, record.thread);
      _updateRecord(
        id,
        (r) => r.copyWith(
          executable: preset?.executable ?? '',
          args: preset?.args ?? const [],
          clearSessionId: true,
          clearModelId: true,
          clearModeId: true,
          permissionPolicy: DesktopPermissionPolicy.ask,
          thread: r.thread.copyWith(
            config: const {},
            pendingContext: pending,
            usage: const DesktopContextUsage(),
            pendingThroughItemId: history.firstOrNull?.id,
          ),
        ),
      );
      if (preset == null) {
        openErrors[id] = '本地命令已移除，请选择其他提供商继续';
      } else {
        openErrors.remove(id);
      }
    } finally {
      _switching.remove(id);
    }
  }

  bool _canUseMode(String id, String value) {
    final record = recordById(id);
    if (record != null &&
        providerFor(record.presetId) != null &&
        value != 'on-request') {
      return false;
    }
    if (record?.thread.kind != DesktopThreadKind.delegated) return true;
    final parent = recordById(record?.thread.parentId);
    if (parent?.presetId == record?.presetId && parent?.modeId == value) {
      return true;
    }
    if (!const {
      'plan',
      'default',
      'on-request',
      'read-only',
      'ask',
    }.contains(value)) {
      onNotice?.call('子智能体不能自行扩大权限');
      return false;
    }
    return true;
  }

  bool isThreadOccupied(String id) =>
      isSending(id) ||
      _steeringIds.contains(id) ||
      runtime.lookup(id)?.busy == true ||
      _switching.contains(id) ||
      _configuring.contains(id) ||
      _compacting.contains(id) ||
      _closing.contains(id) ||
      _openingFutures.containsKey(id) ||
      _dequeueing.contains(id);

  bool isConnecting(String id) =>
      _openingFutures.containsKey(id) || _switching.contains(id);

  /// Selecting a new driver is an explicit session boundary. Never offer an
  /// ID issued by one CLI to a different CLI, including during cold restore.
  Future<bool> updateConversationPreset(
    String id,
    AgentCliPreset preset, {
    String? model,
  }) async {
    if (_unloadedHistory.contains(id)) await ensureHistoryLoaded(id);
    if (_disposed) return false;
    final record = recordById(id);
    if (record == null || record.thread.linked) return false;
    if (record.presetId == preset.id &&
        record.executable == preset.executable &&
        DesktopWorkbenchController._stringListEquals(
          record.args,
          preset.args,
        )) {
      return model == null ? true : setModel(id, model);
    }
    if (isThreadOccupied(id) ||
        hasActiveSubagents(id) ||
        queuedFor(id).isNotEmpty) {
      onNotice?.call('请先结束当前任务并处理队列，再切换提供商');
      return false;
    }
    _switching.add(id);
    _changed();
    try {
      final live = runtime.lookup(id);
      final history = messagesFor(id);
      final bookmarks = {...record.thread.bookmarks};
      if (!launcherMissing(record) &&
          record.hasResumableSession &&
          record.canResume != false &&
          history.isNotEmpty &&
          (record.thread.pendingContext.isEmpty ||
              record.thread.pendingSinceItemId != null)) {
        bookmarks[record.presetId] = DesktopSessionBookmark(
          id: record.sessionId!,
          lastItemId: record.thread.pendingSinceItemId ?? history.first.id,
          usage: _sessionUsage(record.thread, live),
          model: live?.currentModelId ?? record.modelId,
          mode: live?.currentModeId ?? record.modeId,
          config: record.thread.config,
        );
      }
      final savedTarget = bookmarks.remove(preset.id);
      final target = record.presetId == preset.id ? null : savedTarget;
      final profile = providerFor(preset.id);
      final saved = target?.model;
      final selected =
          model ??
          (profile != null && !profile.models.contains(saved)
              ? profile.models.first
              : saved);
      final context = DesktopHandoff.compose(
        history,
        record.thread,
        maxChars: handoffBudget(preset.id),
        sinceItemId: target?.lastItemId,
      );
      if (live != null) await closeSession(id);
      if (_disposed || recordById(id) == null) return false;
      _updateRecord(
        id,
        (r) => r.copyWith(
          presetId: preset.id,
          executable: preset.executable,
          args: preset.args,
          sessionId: target?.id,
          clearSessionId: target == null,
          canResume: target == null ? null : true,
          modelId: selected,
          clearModelId: selected == null,
          modeId: profile != null ? 'on-request' : target?.mode,
          clearModeId: profile == null && target?.mode == null,
          thread: r.thread.copyWith(
            bookmarks: bookmarks,
            pendingContext: context,
            pendingSinceItemId: context.isEmpty ? null : target?.lastItemId,
            pendingThroughItemId: context.isEmpty
                ? null
                : history.firstOrNull?.id,
            usage: target == null
                ? const DesktopContextUsage()
                : selected == saved
                ? target.usage
                : target.usage.forModel(profile?.contextSize),
            config: selected != saved && target != null
                ? _withoutModelOptions(preset.id, target.config)
                : target?.config ?? const {},
          ),
          permissionPolicy: DesktopPermissionPolicy.ask,
        ),
      );
      openErrors.remove(id);
      _persistConversations();
    } finally {
      _switching.remove(id);
      _changed();
    }
    // The destination is now fixed. Sends can share this opening future.
    final next = await ensureSessionOpen(id);
    return next?.isReady == true && openErrors[id] == null;
  }

  void setPermissionPolicy(
    String id,
    DesktopPermissionPolicy policy, {
    bool remember = true,
  }) {
    final record = recordById(id);
    if (record == null) return;
    if (record.thread.linked && policy != DesktopPermissionPolicy.ask) {
      onNotice?.call('远端工具请求需要逐次确认');
      return;
    }
    if (record.thread.kind == DesktopThreadKind.delegated) {
      final parent = recordById(record.thread.parentId);
      if (policy.index > (parent?.permissionPolicy.index ?? 0)) {
        onNotice?.call('子智能体的审批范围不能超过父会话');
        return;
      }
    }
    _updateRecord(id, (r) => r.copyWith(permissionPolicy: policy));
    final updated = recordById(id)!.permissionPolicy;
    runtime.lookup(id)?.permissionPolicy = updated;
    if (remember &&
        record.thread.kind != DesktopThreadKind.delegated &&
        !record.thread.linked &&
        providerFor(record.presetId)?.tools != false) {
      defaultPermissionPolicy = updated;
      _persistPreferences();
    }
    _persistConversations();
    _changed();
  }

  Map<String, dynamic> configFor(String id) {
    final session = runtime.lookup(id);
    if (session == null || !session.isReady) {
      throw StateError(openErrors[id] ?? 'Agent 尚未连接');
    }
    final managed = providerFor(recordById(id)?.presetId ?? '') != null;
    return {
      'sessionId': session.sessionId,
      'configOptions': [
        for (final option in session.configOptions)
          if (option['id'] != 'background_compaction' &&
              (!managed || (option['category'] ?? option['id']) != 'mode'))
            option,
      ],
    };
  }

  Future<Map<String, dynamic>> changeConfig(
    String id,
    String sessionId,
    String key,
    Object value,
  ) async {
    final session = runtime.lookup(id);
    if (recordById(id)?.thread.linked == true ||
        session == null ||
        session.sessionId != sessionId ||
        isThreadOccupied(id)) {
      throw StateError('会话正在运行或已切换');
    }
    final option = session.configOptions
        .where((o) => o['id'] == key)
        .firstOrNull;
    if (option == null) throw StateError('Agent 已移除此选项');
    if (queuedFor(id).isNotEmpty) throw StateError('请先处理待发队列');
    if ((option['category'] ?? key) == 'mode' &&
        !_canUseMode(id, value.toString())) {
      throw StateError('该模式超出当前会话的权限设置');
    }
    _configuring.add(id);
    _changed();
    try {
      await runtime.setConfig(id, key, value);
      if (runtime.lookup(id) != session) throw StateError('会话已切换');
      _updateRecord(
        id,
        (r) => r.copyWith(
          modelId: session.currentModelId,
          modeId: session.currentModeId,
          thread: r.thread.copyWith(
            autoCompact: key == 'background_compaction'
                ? value == 'on' || value == true
                : null,
            config: {
              ...r.thread.config,
              if (key != 'background_compaction' &&
                  !const {'mode', 'model'}.contains(option['category'] ?? key))
                key: value,
            },
          ),
        ),
      );
      _persistConversations();
      final record = recordById(id);
      if (record != null) _rememberSession(record.presetId, session);
      return configFor(id);
    } finally {
      _configuring.remove(id);
      _changed();
    }
  }
}
