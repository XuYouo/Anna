part of '../desktop_controller.dart';

class DesktopLinkedAgent {
  const DesktopLinkedAgent(this.name, this.endpoint, this.catalog);
  final String name;
  final DesktopBridgeEndpoint endpoint;
  final DesktopAgentCatalog catalog;
  String get id => endpoint.id;
  AgentCliPreset get preset =>
      AgentCliPreset(id: id, name: name, executable: '');
  Map<String, dynamic> toJson() => {
    'name': name,
    'endpoint': endpoint.toJson(),
    'catalog': catalog.toJson(),
  };
}

extension DesktopLinkedAgents on DesktopWorkbenchController {
  List<DesktopLinkedAgent> linkedAgentsFor(String project) => [
    for (final link in _linkedAgents.values)
      if (link.endpoint.localProject == project) link,
  ];

  void _restoreLinkedAgents() {
    for (final item in store.loadWorkbenchItems('linkedAgents')) {
      try {
        final endpoint = DesktopBridgeEndpoint.fromJson(item['endpoint']);
        final catalog = DesktopAgentCatalog.fromJson(item['catalog']);
        if (catalog.launchKey == endpoint.id) {
          _linkedAgents[endpoint.id] = DesktopLinkedAgent(
            item['name'] as String,
            endpoint,
            catalog,
          );
        }
      } on Object {
        continue;
      }
    }
  }

  Future<void> _saveLinkedAgents() => store.saveWorkbenchItems('linkedAgents', [
    for (final link in _linkedAgents.values) link.toJson(),
  ]);

  Future<DesktopAgentCatalog> _inspectLink(
    DesktopBridgeEndpoint endpoint,
    String token,
  ) async {
    final probe = DesktopRuntime.inspection();
    final id = endpoint.id;
    try {
      await probe
          .open(
            conversationId: id,
            cwd: endpoint.cwd,
            executable: endpoint.executable,
            args: const [],
            resources: DesktopBridgeLaunch(endpoint, token),
          )
          .timeout(const Duration(seconds: 30));
      final session = probe.lookup(id);
      if (session == null || !session.isReady) {
        throw StateError('远端智能体未就绪，请检查登录状态和项目授权');
      }
      return DesktopAgentCatalog.fromSession(
        session,
        launchKey: id,
        checkedAt: now(),
        discovery: true,
      );
    } finally {
      await probe.disposeAll();
      probe.dispose();
    }
  }

  Future<void> linkAgent({
    required String project,
    required String name,
    required String pairing,
  }) async {
    if (name.trim().isEmpty || name.length > 80 || name.contains('\n')) {
      throw const FormatException('请输入电脑名称');
    }
    await DesktopBridgeEndpoint.verify(
      pairing,
      project,
      save: (endpoint, token) async {
        if (_disposed) throw StateError('工作台已关闭');
        final catalog = await _inspectLink(endpoint, token);
        if (_disposed) throw StateError('工作台已关闭');
        await providerService.credentials.write(endpoint.credentialId, token);
        _linkedAgents[endpoint.id] = DesktopLinkedAgent(
          name.trim(),
          endpoint,
          catalog,
        );
        await _saveLinkedAgents();
        _changed();
      },
    );
  }

  Future<void> unlinkAgent(DesktopLinkedAgent agent) async {
    final owners = _conversations
        .where((r) => r.thread.environmentId == agent.id)
        .toList();
    if (owners.any(
      (r) =>
          isThreadOccupied(r.id) ||
          queuedFor(r.id).isNotEmpty ||
          hasActiveSubagents(r.id),
    )) {
      throw StateError('请先停止远端任务并处理队列');
    }
    if (!identical(_linkedAgents[agent.id], agent)) return;
    _linkedAgents.remove(agent.id);
    _changed();
    for (final record in owners) {
      await closeSession(record.id);
    }
    try {
      await providerService.credentials.remove(agent.endpoint.credentialId);
    } finally {
      await _saveLinkedAgents();
    }
  }

  Future<String> _grantFor(DesktopLinkedAgent agent) async {
    final value = await providerService.credentials.read(
      agent.endpoint.credentialId,
    );
    if (value == null ||
        value.isEmpty ||
        _disposed ||
        !identical(agent, _linkedAgents[agent.id])) {
      throw StateError('配对失效，请重新连接电脑');
    }
    return value;
  }

  Future<void> _refreshLink(DesktopLinkedAgent agent) async {
    final catalog = await _inspectLink(agent.endpoint, await _grantFor(agent));
    if (!identical(_linkedAgents[agent.id], agent) || _disposed) return;
    _linkedAgents[agent.id] = DesktopLinkedAgent(
      agent.name,
      agent.endpoint,
      catalog,
    );
    await _saveLinkedAgents();
    _changed();
  }

  Future<DesktopBridgeLaunch> _linkedLaunch(DesktopConversationRecord r) async {
    final agent = _linkedAgents[r.thread.environmentId];
    if (agent == null ||
        agent.id != r.presetId ||
        agent.endpoint.localProject != r.cwd ||
        agent.endpoint.cwd != r.thread.remoteCwd) {
      throw StateError('工作目录或配对信息已变化，请在父会话重新连接电脑');
    }
    return DesktopBridgeLaunch(agent.endpoint, await _grantFor(agent));
  }
}
