part of 'agent_event_reducer.dart';

const _compactionUpdates = {'compaction_update', 'compaction_summary_chunk'};

// Some agents acknowledge an advertised /compact only by PromptResponse.
// That response may confirm a single item, never a second turn terminal.
void _confirmCompactCommand(
  ChatConversationRuntimeState runtime,
  String sessionId,
  String taskId,
) {
  final reported = runtime.messages
      .where(
        (m) =>
            m.runId == taskId &&
            m.sessionId == sessionId &&
            m.cardData != null &&
            isAgentCompactionTool(m.cardData!),
      )
      .firstOrNull;
  if (reported != null) return;
  final id = 'acp-compact-command:${jsonEncode([sessionId, taskId])}';
  final card = _compactionCard(
    sessionId,
    id,
    {'status': 'completed'},
    null,
    turnId: taskId,
  )!;
  runtime.messages.insert(0, card);
  _rememberCompaction(runtime, card);
}

void _rememberCompaction(
  ChatConversationRuntimeState runtime,
  ChatMessageModel card,
) {
  runtime.lastAcpCompaction = card;
  runtime.conversation = runtime.conversation?.copyWith(
    latestPromptTokens: 0,
    latestPromptTokensUpdatedAt: 0,
  );
}

String? _compactionCardId(String sessionId, Map<String, dynamic> update) {
  if (!_compactionUpdates.contains(update['sessionUpdate'])) return null;
  final id = update['compactionId'];
  if (id is! String || id.trim().isEmpty || sessionId.isEmpty) return null;
  return 'acp-compaction:${jsonEncode([sessionId, id])}';
}

/// Compactions can start between prompts. Their identity and terminal state
/// belong to the agent, independently of the enclosing prompt's stop reason.
ChatMessageModel? _compactionCard(
  String sessionId,
  String cardId,
  Map<String, dynamic> update,
  ChatMessageModel? previous, {
  String? turnId,
  String? runId,
}) {
  final old = previous?.cardData;
  final chunk = update['sessionUpdate'] == 'compaction_summary_chunk';
  final status = switch (chunk ? 'in_progress' : update['status']) {
    'in_progress' => 'running',
    'completed' => 'success',
    'cancelled' => 'interrupted',
    'failed' => 'failed',
    _ => null,
  };
  if (status == null ||
      (old != null && old['status'] != 'running' && old['status'] != status)) {
    return null;
  }
  final owner = previous == null ? turnId : previous.turnId;
  final run = previous == null ? runId ?? owner : previous.runId;
  final blocks = <Map<String, dynamic>>[];
  final source = update.containsKey('summary') && !chunk
      ? update['summary']
      : old?['summaryBlocks'];
  if (source is List) {
    blocks.addAll(source.whereType<Map>().map(Map<String, dynamic>.from));
  }
  if (chunk) {
    final block = _asStringMap(update['content']);
    if (block == null) return null;
    blocks.add(block);
  }
  final meta = <String, dynamic>{
    'sessionId': sessionId,
    'itemId': cardId,
    'cardId': cardId,
    'toolCallId': cardId,
    'turnId': ?owner,
    'runId': ?run,
  };
  final data = <String, dynamic>{
    ...?old,
    ...meta,
    'type': 'agent_tool_summary',
    'uiStyle': kAgentToolUiStyle,
    'toolType': 'compaction',
    if (update['compactionId'] != null) 'compactionId': update['compactionId'],
    'toolTitle': '压缩上下文',
    'title': '压缩上下文',
    'status': status,
    'summaryBlocks': blocks,
    'summary': blocks
        .where((b) => b['type'] == 'text')
        .map((b) => b['text'] ?? '')
        .join(),
    for (final key in ['error', '_meta'])
      if (update.containsKey(key)) key: update[key],
  };
  return previous?.copyWith(
        content: {'id': cardId, 'cardData': data},
        streamMeta: meta,
      ) ??
      ChatMessageModel.cardMessage(data, id: cardId, streamMeta: meta);
}

AgentReduceResult _applyAcpCompaction(
  ChatConversationRuntimeState runtime,
  Map<String, dynamic> event,
  Map<String, dynamic> params,
  Map<String, dynamic> update,
) {
  final sessionId =
      _firstString([params['sessionId'], event['sessionId']]) ?? '';
  final id = _compactionCardId(sessionId, update);
  final active = runtime.activeAcpSessionId;
  const ignored = AgentReduceResult(handled: true, affectsActiveTurn: false);
  if (id == null ||
      (active != null && active.isNotEmpty && active != sessionId) ||
      runtime.retiredAcpSessionIds.contains(sessionId)) {
    return ignored;
  }

  final index = runtime.messages.indexWhere((m) => m.id == id);
  final previous = index < 0 ? null : runtime.messages[index];
  // Explicit imports assemble chunks in importAcpHistory. A reconnect must
  // never append the same summary to the local transcript a second time.
  final replay = event['replay'] == true;
  if (replay &&
      (previous == null ||
          update['sessionUpdate'] == 'compaction_summary_chunk')) {
    return ignored;
  }
  final turnId = _firstString([
    event['turnId'],
    params['turnId'],
    params['turn_id'],
    update['turnId'],
    update['turn_id'],
  ]);
  final card = _compactionCard(
    sessionId,
    id,
    update,
    previous,
    turnId: turnId,
    runId: turnId == null
        ? null
        : runtime.resolveKnownRunId(sessionId: sessionId, turnId: turnId),
  );
  if (card == null) return ignored;
  if (index < 0) {
    runtime.messages.insert(0, card);
  } else {
    runtime.messages[index] = card;
  }
  if (card.cardData?['status'] == 'success' && !replay) {
    if (previous?.cardData?['status'] != 'success') {
      _rememberCompaction(runtime, card);
    } else if (runtime.lastAcpCompaction?.id == id) {
      runtime.lastAcpCompaction = card;
    }
  }
  return AgentReduceResult(
    handled: true,
    method: 'session/update',
    threadId: sessionId,
    turnId: card.turnId,
    affectsActiveTurn: false,
  );
}
