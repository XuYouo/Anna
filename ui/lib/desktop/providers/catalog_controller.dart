part of '../desktop_controller.dart';

extension DesktopAgentCatalogs on DesktopWorkbenchController {
  DesktopAgentCatalog? catalogFor(String id) => _catalog[id];
  bool inspectingAgent(String id) => _inspections.containsKey(id);
  bool get refreshingAgents => _refreshingAgents;
  String? agentFailure(String id) => _agentFailures[id];
  DesktopModelPreferences modelPreferences(String id) =>
      _modelPreferences[id] ?? const DesktopModelPreferences();

  void _restoreCatalog() {
    final presets = {for (final p in effectivePresets) p.id: p};
    for (final row in store.loadWorkbenchItems('agentCatalog')) {
      try {
        final preset = presets[row['id']];
        if (preset == null || row['key'] != agentLaunchKey(preset)) continue;
        if (row['preferences'] is Map) {
          _modelPreferences[preset.id] = DesktopModelPreferences.fromJson(
            row['preferences'],
          );
        }
        if (row['catalog'] is Map && providerFor(preset.id) == null) {
          final cache = DesktopAgentCatalog.fromJson(row['catalog']);
          if (cache.launchKey == row['key']) _catalog[preset.id] = cache;
        }
      } catch (_) {
        // A malformed entry does not invalidate other local profiles.
        continue;
      }
    }
  }

  void _saveCatalog() {
    unawaited(
      _safeStoreWrite(
        () => store.saveWorkbenchItems('agentCatalog', [
          for (final preset in effectivePresets)
            if (_catalog.containsKey(preset.id) ||
                _modelPreferences.containsKey(preset.id))
              {
                'id': preset.id,
                'key': agentLaunchKey(preset),
                if (_catalog[preset.id] != null)
                  'catalog': _catalog[preset.id]!.toJson(),
                if (_modelPreferences[preset.id] != null)
                  'preferences': _modelPreferences[preset.id]!.toJson(),
              },
        ]),
      ),
    );
  }

  void _resetCatalog(String id, {bool forgetPreferences = false}) {
    _inspections.remove(id);
    _catalog.remove(id);
    _agentFailures.remove(id);
    if (forgetPreferences) _modelPreferences.remove(id);
    _saveCatalog();
  }

  void _rememberSession(
    String presetId,
    DesktopSession session, {
    bool captureDefaults = false,
  }) {
    if (!session.isReady || _disposed || providerFor(presetId) != null) return;
    final preset = effectivePresets.where((e) => e.id == presetId).firstOrNull;
    if (preset == null ||
        session.models.isEmpty && session.currentModelId == null) {
      return;
    }
    _catalog[presetId] = DesktopAgentCatalog.fromSession(
      session,
      checkedAt: now(),
      launchKey: agentLaunchKey(preset),
      previous: _catalog[presetId],
      preserveDefaults: !captureDefaults,
    );
    _agentFailures.remove(presetId);
    _saveCatalog();
  }

  /// No prompt or project access. The temporary runtime uses the normal
  /// session setup path, including grouped options and negotiated close.
  Future<DesktopAgentCatalog> _inspectAgent(
    AgentCliPreset preset,
    String? model,
  ) async {
    final temp = await Directory.systemTemp.createTemp('omni-catalog-');
    final probe = DesktopRuntime.inspection();
    const id = 'catalog-check';
    try {
      await probe
          .open(
            conversationId: id,
            cwd: await temp.resolveSymbolicLinks(),
            executable: preset.executable,
            args: preset.args,
            environment: preset.launchEnvironment,
          )
          .timeout(const Duration(seconds: 24));
      final session = probe.lookup(id);
      if (session == null ||
          !session.isReady &&
              (session.authStatus.state != 'unauthenticated' ||
                  session.error != null)) {
        throw StateError(session?.error ?? '智能体没有返回会话信息');
      }
      final initialModel = session.currentModelId;
      if (model != null && session.isReady && initialModel != model) {
        await probe.setModel(id, model).timeout(const Duration(seconds: 12));
        if (session.currentModelId != model) throw StateError('智能体未确认选择的模型');
      }
      return DesktopAgentCatalog.fromSession(
        session,
        launchKey: agentLaunchKey(preset),
        checkedAt: now(),
        discovery: true,
        initialModel: initialModel,
        previous: _catalog[preset.id],
      );
    } finally {
      await probe.close(id);
      probe.dispose();
      if (await temp.exists()) await temp.delete(recursive: true);
    }
  }

  Future<void> inspectAgent(AgentCliPreset preset, {String? model}) {
    final id = preset.id;
    if (_disposed || providerFor(id) != null) return Future.value();
    final pending = _inspections[id];
    if (pending != null) {
      if (model == null) return pending;
      return pending.then<void>((_) async {
        if (_catalog[id]?.model(model)?.inspected == true ||
            _agentFailures.containsKey(id)) {
          return;
        }
        await inspectAgent(preset, model: model);
      });
    }
    late final Future<void> run;
    bool current() =>
        !_disposed &&
        identical(_inspections[id], run) &&
        effectivePresets.any(
          (p) => p.id == id && agentLaunchKey(p) == agentLaunchKey(preset),
        );
    run = Future.microtask(() async {
      try {
        final path = await probeCliPreset(preset, force: true);
        if (!current() || !path.installed) return;
        final result = await _inspectAgent(preset, model);
        if (!current()) return;
        _catalog[id] = result;
        _saveCatalog();
      } catch (e) {
        if (current()) {
          _agentFailures[id] = e is TimeoutException
              ? '检测超时，请检查启动命令'
              : DesktopWorkbenchController._cleanErrorMessage(e);
        }
      } finally {
        if (identical(_inspections[id], run)) _inspections.remove(id);
        _changed();
      }
    });
    _inspections[id] = run;
    _agentFailures.remove(id);
    _changed();
    return run;
  }

  /// Render the cache synchronously. On first visit only, fill in missing
  /// bundled adapters. User commands run only on an explicit probe or launch.
  Future<void> fillBundledCatalog({String? only}) async {
    for (final preset in effectivePresets) {
      if (_disposed) return;
      if (only != null && preset.id != only ||
          !preset.builtIn ||
          _presetOverrides.containsKey(preset.id) ||
          _catalog.containsKey(preset.id) ||
          _agentFailures.containsKey(preset.id) ||
          _inspections.containsKey(preset.id)) {
        continue;
      }
      final path = bundledDesktopAgent(preset.executable);
      if (path == null || resolveCliExecutablePath(preset.executable) != path) {
        continue;
      }
      try {
        if (await DesktopNodeRuntime.shared.inspect() == null) return;
        if (!_disposed && !_catalog.containsKey(preset.id)) {
          await inspectAgent(preset);
        }
      } catch (_) {
        // Node can be prepared on demand from the runtime page.
      }
    }
  }

  Future<void> refreshAllAgents() async {
    if (_refreshingAgents || _disposed) return;
    _refreshingAgents = true;
    _changed();
    try {
      final queue = effectivePresets
          .where((p) => providerFor(p.id) == null)
          .iterator;
      Future<void> worker() async {
        while (!_disposed && queue.moveNext()) {
          await inspectAgent(queue.current);
        }
      }

      await Future.wait([worker(), worker(), worker()]);
    } finally {
      _refreshingAgents = false;
      _changed();
    }
  }

  bool canManageAccount(String id) =>
      !inspectingAgent(id) &&
      !_updatingLaunchers.contains(id) &&
      phoneBridge.providerId != id &&
      !conversations.any(
        (r) =>
            r.presetId == id &&
            (isThreadOccupied(r.id) || queuedFor(r.id).isNotEmpty),
      );

  Future<AgentCliPreset> addAgentAccount(
    AgentCliPreset source,
    String name,
  ) async {
    if (source.homeVariable == null || name.trim().isEmpty) {
      throw StateError('请填写账号显示名称');
    }
    final home = Platform.environment['HOME'];
    if (home == null || home.isEmpty) throw StateError('无法定位用户目录');
    final folder = Directory('$home/$desktopSupportPath/Accounts');
    await folder.create(recursive: true);
    final account = await folder.createTemp('${source.brandId}-');
    final item = source.copyWith(
      id: 'account-${desktopFileName(account.path)}',
      name: name.trim(),
      builtIn: false,
      configHome: account.path,
    );
    try {
      await saveAgentLauncher(item);
    } catch (_) {
      if (await account.list().isEmpty) await account.delete();
      rethrow;
    }
    return item;
  }

  Future<void> accountChanged(AgentCliPreset preset) async {
    _resetCatalog(preset.id);
    await Future.wait([
      for (final record in conversations.toList())
        if (record.presetId == preset.id &&
            !isThreadOccupied(record.id) &&
            runtime.lookup(record.id) != null)
          closeSession(record.id),
    ]);
    await inspectAgent(preset);
  }

  /// The composer rebuilds while streaming. Only the open menu needs a
  /// complete model list. A hidden active model still labels its own chat.
  DesktopAgentModel? activeModelFor(
    String presetId,
    String? id,
    String? modelId,
  ) {
    if (modelId == null) return null;
    final cache = _catalog[presetId];
    final live = id == null ? null : runtime.lookup(id);
    if (live == null ||
        !live.isReady ||
        live.currentModelId != modelId ||
        recordById(id)?.presetId != presetId) {
      return cache?.model(modelId);
    }
    return DesktopAgentCatalog.fromSession(
      live,
      checkedAt: now(),
      launchKey: cache?.launchKey ?? '',
      previous: cache,
      activeOnly: true,
    ).model(modelId);
  }

  List<DesktopAgentModel> modelsFor(
    String id, {
    String? conversationId,
    bool includeHidden = false,
  }) {
    final preferences = modelPreferences(id);
    final profile = providerFor(id);
    final record = recordById(conversationId);
    final live = record?.presetId == id ? runtime.lookup(record!.id) : null;
    final cache = _catalog[id];
    final active =
        live != null &&
            live.isReady &&
            (live.models.isNotEmpty || live.currentModelId != null)
        ? DesktopAgentCatalog.fromSession(
            live,
            checkedAt: now(),
            launchKey: cache?.launchKey ?? '',
            previous: cache,
          )
        : cache;
    final allowed = profile?.models.toSet();
    final models = <String, DesktopAgentModel>{
      if (allowed != null)
        for (final model in allowed) model: DesktopAgentModel(model, model),
      if (active != null)
        for (final model in active.models)
          if (allowed == null || allowed.contains(model.id)) model.id: model,
    };
    if (profile == null) {
      for (final id in preferences.custom) {
        models.putIfAbsent(id, () => DesktopAgentModel(id, id));
      }
    }
    return [
      for (final m in models.values)
        if (includeHidden || !preferences.hidden.contains(m.id)) m,
    ];
  }

  void saveModelPreferences(String id, DesktopModelPreferences value) {
    _modelPreferences[id] = value.hidden.contains(value.selected)
        ? value.copyWith(clear: true)
        : value;
    _saveCatalog();
    _changed();
  }

  String? newChatModel(String id) {
    final prefs = modelPreferences(id);
    final selected = prefs.selected;
    final profile = providerFor(id);
    if (selected != null &&
        !prefs.hidden.contains(selected) &&
        (profile != null
            ? profile.models.contains(selected)
            : prefs.custom.contains(selected) ||
                  _catalog[id]?.model(selected) != null)) {
      return selected;
    }
    final fallback = profile?.models.first ?? _catalog[id]?.defaultModel;
    if (prefs.hidden.contains(fallback)) {
      return modelsFor(id).firstOrNull?.id;
    }
    // Do not pin an agent default unless the user made a choice.
    return null;
  }

  Set<String> _modelOptionKeys(String id) => {
    'reasoning_effort',
    'thought_level',
    'effort',
    'fast-mode',
    for (final model in _catalog[id]?.models ?? const <DesktopAgentModel>[])
      for (final option in model.options) option.id,
  };

  Map<String, Object> _withoutModelOptions(
    String id,
    Map<String, Object> config,
  ) {
    if (config.isEmpty) return config;
    final keys = _modelOptionKeys(id);
    return {...config}..removeWhere((key, _) => keys.contains(key));
  }

  Map<String, String> _newChatConfig(String id) {
    final prefs = modelPreferences(id);
    if (prefs.selected == null || prefs.selected != newChatModel(id)) {
      return const {};
    }
    final model = _catalog[id]?.model(prefs.selected);
    if (model == null) return const {};
    return {
      for (final option in model.options)
        if (option.values.containsKey(prefs.values[option.id]))
          option.id: prefs.values[option.id]!,
    };
  }

  Future<bool> selectModelForChat(
    AgentCliPreset preset,
    String? model, {
    String? conversationId,
  }) async {
    if (conversationId != null) {
      return updateConversationPreset(conversationId, preset, model: model);
    }
    final prefs = modelPreferences(preset.id);
    if (model != null && prefs.selected != model) {
      saveModelPreferences(
        preset.id,
        prefs.copyWith(selected: model, values: const {}),
      );
    }
    setDefaultPreset(preset.id);
    return true;
  }

  Future<void> setModelOption(
    AgentCliPreset preset,
    DesktopAgentModel model,
    DesktopModelOption option,
    String value, {
    String? conversationId,
  }) async {
    if (!option.values.containsKey(value) ||
        !model.options.any((item) => item.id == option.id)) {
      throw StateError('此模型不支持该选项');
    }
    final id = preset.id;
    if (conversationId == null) {
      final prefs = modelPreferences(id);
      saveModelPreferences(
        id,
        prefs.copyWith(
          selected: model.id,
          values: {
            if (prefs.selected == model.id) ...prefs.values,
            option.id: value,
          },
        ),
      );
      setDefaultPreset(id);
      return;
    }
    final record = recordById(conversationId);
    if (record?.presetId != id ||
        isThreadOccupied(conversationId) ||
        queuedFor(conversationId).isNotEmpty) {
      throw StateError('会话已切换或有待完成的任务');
    }
    final live = runtime.lookup(conversationId);
    if (live?.isReady == true) {
      if (live!.currentModelId != model.id || live.sessionId == null) {
        throw StateError('模型已切换，请重新选择');
      }
      await changeConfig(conversationId, live.sessionId!, option.id, value);
      return;
    }
    _updateRecord(
      conversationId,
      (r) => r.copyWith(
        modelId: model.id,
        thread: r.thread.copyWith(
          config: {...r.thread.config, option.id: value},
        ),
      ),
    );
    _persistConversations();
    _changed();
  }
}
