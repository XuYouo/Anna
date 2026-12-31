import 'dart:convert';

import 'package:ui/models/chat_message_model.dart';
import 'package:ui/services/agent_message_kinds.dart';

class AgentRunTimelineEntry {
  const AgentRunTimelineEntry.message(this.message) : group = null;

  const AgentRunTimelineEntry.group(this.group) : message = null;

  final ChatMessageModel? message;
  final AgentRunTimelineGroup? group;

  bool get isMessage => message != null;

  bool get isUserMessage => message?.user == 1;

  String get key => message?.id ?? 'agent-run-${group!.taskId}';
}

/// Whether an agent turn is still producing output.
///
/// Local ACP work is derived from the coordinator's in-flight task ids. Na
/// snapshots additionally carry the server's run status for work started on a
/// different device; it affects this presentation without admitting a local
/// prompt or changing ACP lifecycle ownership.
enum AgentRunStatus { running, finished, failed, cancelled }

/// One chronological slice of a turn: either a message that stays in the
/// conversation, or a contiguous run of process cards that folds as a unit.
///
/// A turn renders in the order the agent produced it. `runtime.messages` is
/// kept newest-first by every insert site, so list position is that order.
/// `streamMeta.seq` is not: a snapshot card — the built-in assistant's text
/// and thinking cards — rewrites its sequence on every delta, so whichever
/// card in a round streamed longest ends up holding the round's highest
/// sequence. Ordering by it puts a round's thinking card after the tools it
/// preceded.
class AgentRunTimelineSegment {
  const AgentRunTimelineSegment._(this.messages, this.isProcess);

  AgentRunTimelineSegment.visible(ChatMessageModel message)
    : this._(<ChatMessageModel>[message], false);

  AgentRunTimelineSegment.process(List<ChatMessageModel> messages)
    : this._(messages, true);

  /// Oldest first.
  final List<ChatMessageModel> messages;

  /// Whether this slice folds away with the run header.
  final bool isProcess;

  ChatMessageModel get message => messages.first;

  AgentRunTimelineSegment refreshed(ChatMessageModel? Function(String) lookup) {
    List<ChatMessageModel>? updated;
    for (var i = 0; i < messages.length; i++) {
      final original = messages[i];
      final latest = lookup(original.id);
      if (latest == null || identical(original, latest)) continue;
      updated ??= List.of(messages, growable: false);
      updated[i] = isProcess ? latest : _projectAgentRequestMessage(latest);
    }
    return updated == null
        ? this
        : AgentRunTimelineSegment._(updated, isProcess);
  }
}

class AgentRunTimelineGroup {
  const AgentRunTimelineGroup({
    required this.taskId,
    required this.status,
    required this.agentId,
    required this.startedAt,
    this.finishedAt,
    required this.segmentsOldestFirst,
  });

  final String taskId;

  /// Canonical UI run identity. [taskId] remains as a source-compatible
  /// compatibility name for expansion state and older callers.
  String get runId => taskId;
  final AgentRunStatus status;

  /// Resolved once, when the group is built, so the live and restored render
  /// paths cannot disagree about which agent produced the turn.
  final String agentId;

  /// Run boundaries, carried on the group so the header does not have to
  /// re-derive elapsed time by scanning message timestamps.
  final DateTime startedAt;
  final DateTime? finishedAt;

  /// The turn, in arrival order.
  final List<AgentRunTimelineSegment> segmentsOldestFirst;

  bool get isRunning => status == AgentRunStatus.running;

  bool get isEmpty => segmentsOldestFirst.isEmpty;

  bool get hasProcessMessages =>
      segmentsOldestFirst.any((segment) => segment.isProcess);

  Iterable<ChatMessageModel> get allMessagesOldestFirst =>
      segmentsOldestFirst.expand((segment) => segment.messages);

  Iterable<ChatMessageModel> get visibleMessagesOldestFirst =>
      segmentsOldestFirst
          .where((segment) => !segment.isProcess)
          .map((segment) => segment.message);

  Iterable<ChatMessageModel> get processMessagesOldestFirst =>
      segmentsOldestFirst
          .where((segment) => segment.isProcess)
          .expand((segment) => segment.messages);

  Iterable<ChatMessageModel> get visibleMessagesNewestFirst =>
      segmentsOldestFirst.reversed
          .where((segment) => !segment.isProcess)
          .map((segment) => segment.message);

  Iterable<ChatMessageModel> get processMessagesNewestFirst =>
      segmentsOldestFirst.reversed
          .where((segment) => segment.isProcess)
          .expand((segment) => segment.messages.reversed);

  String? get primaryVisibleMessageId => visibleMessagesNewestFirst
      .where((message) => !isAgentTurnFailureMessage(message))
      .firstOrNull
      ?.id;

  /// A single rule for the inline fold and the read-only detail sheet.
  bool isHistorical(AgentRunTimelineSegment segment, String? primaryId) {
    if (segment.isProcess) return true;
    final message = segment.message;
    return message.id != primaryId &&
        !isAgentTurnFailureMessage(message) &&
        !isPersistentAgentPlanMessage(message) &&
        !isAgentRequestMessage(message) &&
        message.cardData?['type'] != 'permission_section';
  }

  bool get hasDetails {
    final primary = primaryVisibleMessageId;
    return segmentsOldestFirst.any((segment) => isHistorical(segment, primary));
  }

  int get thinkingCount => processMessagesOldestFirst
      .where((message) => _cardType(message) == 'deep_thinking')
      .length;

  int get toolCount => processMessagesOldestFirst
      .where((message) => _cardType(message) == 'agent_tool_summary')
      .length;

  /// Swaps in the newest instance of each message without re-deriving the
  /// turn's shape, so a content-only stream update cannot reorder it.
  AgentRunTimelineGroup withRefreshedMessages(
    ChatMessageModel? Function(String) lookup,
  ) {
    List<AgentRunTimelineSegment>? updated;
    for (var i = 0; i < segmentsOldestFirst.length; i++) {
      final segment = segmentsOldestFirst[i];
      final latest = segment.refreshed(lookup);
      if (identical(segment, latest)) continue;
      updated ??= List.of(segmentsOldestFirst, growable: false);
      updated[i] = latest;
    }
    if (updated == null) return this;
    return AgentRunTimelineGroup(
      taskId: taskId,
      status: status,
      agentId: agentId,
      startedAt: startedAt,
      finishedAt: finishedAt,
      segmentsOldestFirst: updated,
    );
  }
}

List<AgentRunTimelineEntry> buildAgentRunTimelineEntries(
  List<ChatMessageModel> messages, {
  Set<String> activeTaskIds = const <String>{},
  String? conversationAgentId,
}) {
  if (messages.isEmpty) {
    return const <AgentRunTimelineEntry>[];
  }

  // Only compact request cards need a presentation copy. Ordinary timelines
  // can read the source list directly, including a paged observable history.
  var renderMessages = messages;
  final normalizedActiveTaskIds = activeTaskIds
      .map((item) => item.trim())
      .where((item) => item.isNotEmpty)
      .toSet();
  final emittedTaskIds = <String>{};
  final entries = <AgentRunTimelineEntry>[];
  // Index once: loading another history page must not rescan the entire
  // transcript for every turn (including turns with no visible group).
  final messagesByTask = <String, List<ChatMessageModel>>{};
  final taskIds = List<String?>.filled(messages.length, null);
  for (var index = 0; index < messages.length; index++) {
    final original = messages[index];
    final message = _projectAgentRequestMessage(original);
    if (!identical(message, original)) {
      if (identical(renderMessages, messages)) {
        renderMessages = List<ChatMessageModel>.of(messages, growable: false);
      }
      renderMessages[index] = message;
    }
    final taskId = agentRunId(message);
    taskIds[index] = taskId;
    if (taskId != null && _isAgentRunCandidateMessage(message)) {
      (messagesByTask[taskId] ??= []).add(message);
    }
  }
  final groups = <String, AgentRunTimelineGroup?>{};

  for (var index = 0; index < renderMessages.length; index++) {
    final message = renderMessages[index];
    // The tool card already renders this artifact's metadata.
    if (_cardType(message) == 'artifact_card') {
      continue;
    }
    final taskId = taskIds[index];
    if (taskId == null) {
      entries.add(AgentRunTimelineEntry.message(message));
      continue;
    }
    if (emittedTaskIds.contains(taskId)) {
      if (!_isAgentRunCandidateMessage(message)) {
        entries.add(AgentRunTimelineEntry.message(message));
      }
      continue;
    }

    final group = groups.putIfAbsent(
      taskId,
      () => _buildTimelineGroup(
        messagesByTask[taskId] ?? const [],
        taskId: taskId,
        isActive: normalizedActiveTaskIds.contains(taskId),
        conversationAgentId: conversationAgentId,
      ),
    );
    if (group == null) {
      entries.add(AgentRunTimelineEntry.message(message));
      continue;
    }

    entries.add(AgentRunTimelineEntry.group(group));
    emittedTaskIds.add(taskId);
  }

  // A turn that has been dispatched but has not streamed anything yet owns no
  // messages, so the loop above never reaches it. Surface exactly ONE header
  // for that state — "an agent is working and has produced nothing" is a single
  // condition, not one per in-flight id. Emitting one per id is what used to
  // stack up a column of avatars and "processing" rows.
  final hasRunningGroup = entries.any(
    (entry) =>
        (entry.group?.isRunning ?? false) &&
        normalizedActiveTaskIds.contains(entry.group!.taskId),
  );
  if (!hasRunningGroup) {
    final pendingTaskId = normalizedActiveTaskIds
        .where((taskId) => !emittedTaskIds.contains(taskId))
        .lastOrNull;
    if (pendingTaskId != null) {
      entries.insert(
        0,
        AgentRunTimelineEntry.group(
          AgentRunTimelineGroup(
            taskId: pendingTaskId,
            status: AgentRunStatus.running,
            agentId: resolveAgentRunAgentId(
              turnMessages: const <ChatMessageModel>[],
              conversationAgentId: conversationAgentId,
            ),
            startedAt: _pendingRunStartedAt(renderMessages, pendingTaskId),
            segmentsOldestFirst: const <AgentRunTimelineSegment>[],
          ),
        ),
      );
    }
  }

  return _stabilizeLegacyTurnEntriesNewestFirst(entries);
}

ChatMessageModel _projectAgentRequestMessage(ChatMessageModel message) {
  if (!isAgentRequestMessage(message)) {
    return message;
  }
  final card = message.cardData ?? const <String, dynamic>{};
  final kind = (card['requestKind'] ?? '').toString().trim();
  final rawParams = _decodeRequestParams(card['rawParamsJson']);
  final schema = _requestSchema(rawParams);
  final firstField = _firstSchemaField(schema);
  final storedTitle = (card['title'] ?? '').toString().trim();
  final title = _looksGenericInputTitle(storedTitle) && firstField != null
      ? _stringValue(firstField['title']) ?? storedTitle
      : storedTitle;
  final storedDetail = (card['detail'] ?? '').toString().trim();
  final detail = _requestDisplayDetail(
    storedDetail: storedDetail,
    schemaField: firstField,
    title: title,
  );
  final text = detail.isEmpty || detail == title
      ? title
      : (title.isEmpty ? detail : '$title\n$detail');
  final streamMeta = <String, dynamic>{...?message.streamMeta};
  final taskId = (card['runId'] ?? card['taskId'] ?? card['taskID'])
      ?.toString()
      .trim();
  if ((streamMeta['runId']?.toString().trim() ?? '').isEmpty &&
      taskId != null &&
      taskId.isNotEmpty) {
    streamMeta['runId'] = taskId;
  }
  final displayTitle = title.isEmpty
      ? (kind == 'approval' ? 'Permission requested' : 'Agent question')
      : title;
  final displayDetail = detail.isEmpty && text != displayTitle ? text : detail;
  final projectedCard = <String, dynamic>{
    ...card,
    'type': kAgentRequestCardType,
    'simplePresentation': true,
    'title': displayTitle,
    'detail': displayDetail,
  };
  final content = <String, dynamic>{
    'cardData': projectedCard,
    'id': message.contentId ?? message.id,
    if (card['agentId'] != null) 'agentId': card['agentId'],
    if (card['agentName'] != null) 'agentName': card['agentName'],
  };
  return message.copyWith(
    type: 2,
    user: 3,
    content: content,
    streamMeta: streamMeta.isEmpty ? message.streamMeta : streamMeta,
  );
}

Map<String, dynamic>? _decodeRequestParams(dynamic raw) {
  if (raw is Map) {
    return Map<String, dynamic>.from(raw.cast<String, dynamic>());
  }
  final text = raw?.toString().trim() ?? '';
  if (text.isEmpty) return null;
  try {
    final decoded = jsonDecode(text);
    if (decoded is Map) {
      return Map<String, dynamic>.from(decoded.cast<String, dynamic>());
    }
  } catch (_) {
    // A malformed producer payload should still render its title, never the
    // raw exception or a second form.
  }
  return null;
}

Map<String, dynamic>? _requestSchema(Map<String, dynamic>? params) {
  if (params == null) return null;
  for (final key in const <String>[
    'requestedSchema',
    'requested_schema',
    'schema',
    'inputSchema',
    'input_schema',
  ]) {
    final value = _decodeRequestParams(params[key]);
    if (value != null) return value;
  }
  for (final key in const <String>['request', 'elicitation', 'params']) {
    final nested = _decodeRequestParams(params[key]);
    final schema = _requestSchema(nested);
    if (schema != null) return schema;
  }
  return params['properties'] is Map ? params : null;
}

Map<String, dynamic>? _firstSchemaField(Map<String, dynamic>? schema) {
  final properties = schema?['properties'];
  if (properties is! Map || properties.isEmpty) return null;
  final value = properties.values.first;
  return value is Map
      ? Map<String, dynamic>.from(value.cast<String, dynamic>())
      : null;
}

String? _stringValue(dynamic value) {
  final text = value?.toString().trim() ?? '';
  return text.isEmpty ? null : text;
}

bool _looksGenericInputTitle(String value) {
  final normalized = value.toLowerCase();
  return value.isEmpty ||
      (normalized.contains('agent') &&
          (normalized.contains('input') || normalized.contains('question'))) ||
      (value.contains('需要') && value.contains('输入'));
}

String _requestDisplayDetail({
  required String storedDetail,
  required Map<String, dynamic>? schemaField,
  required String title,
}) {
  final description = _stringValue(schemaField?['description']);
  final choices = _schemaChoices(schemaField);
  final looksLikeJson =
      storedDetail.startsWith('{') ||
      storedDetail.startsWith('[') ||
      storedDetail.length > 600;
  if (looksLikeJson && description != null && description != title) {
    return _appendSchemaChoices(description, choices);
  }
  if (looksLikeJson && description == null) {
    return _appendSchemaChoices('', choices);
  }
  return _appendSchemaChoices(
    storedDetail == title ? '' : storedDetail,
    choices,
  );
}

List<String> _schemaChoices(Map<String, dynamic>? field) {
  final values = field?['oneOf'] ?? field?['enum'];
  if (values is! List) return const <String>[];
  return values
      .map((value) {
        if (value is Map) {
          return _stringValue(
            value['title'] ?? value['label'] ?? value['const'],
          );
        }
        return _stringValue(value);
      })
      .whereType<String>()
      .toList(growable: false);
}

String _appendSchemaChoices(String detail, List<String> choices) {
  if (choices.isEmpty) return detail;
  final optionLine = '可选：${choices.join('、')}';
  return detail.isEmpty ? optionLine : '$detail\n$optionLine';
}

/// Keeps the top-level timeline newest-first even if an asynchronously restored
/// Xiaowan snapshot briefly arrives oldest-first.
///
/// Built-in turns have a shared millisecond prefix (`<timestamp>-user` and
/// `<timestamp>-ai`). That gives us an exact turn boundary without guessing
/// from nearby timestamps. Only entries with that legacy identity participate,
/// so opaque ACP ids retain their reducer-defined arrival order.
List<AgentRunTimelineEntry> _stabilizeLegacyTurnEntriesNewestFirst(
  List<AgentRunTimelineEntry> entries,
) {
  final legacySlots = <int>[];
  final legacyEntries =
      <({AgentRunTimelineEntry entry, int anchor, int order})>[];
  for (var index = 0; index < entries.length; index += 1) {
    final entry = entries[index];
    final anchor = _legacyTurnAnchor(entry);
    if (anchor == null) {
      continue;
    }
    legacySlots.add(index);
    legacyEntries.add((entry: entry, anchor: anchor, order: index));
  }
  if (legacyEntries.length < 2) {
    return entries;
  }

  legacyEntries.sort((left, right) {
    final anchorCompare = right.anchor.compareTo(left.anchor);
    if (anchorCompare != 0) {
      return anchorCompare;
    }
    // `ChatMessageList` reverses this newest-first projection for display, so
    // the run must precede its user prompt here to render prompt -> response.
    final turnRankCompare = _legacyTurnNewestFirstRank(left.entry)
        .compareTo(_legacyTurnNewestFirstRank(right.entry));
    if (turnRankCompare != 0) {
      return turnRankCompare;
    }
    return left.order.compareTo(right.order);
  });

  final normalized = List<AgentRunTimelineEntry>.from(entries);
  for (var index = 0; index < legacySlots.length; index += 1) {
    normalized[legacySlots[index]] = legacyEntries[index].entry;
  }
  return normalized;
}

int? _legacyTurnAnchor(AgentRunTimelineEntry entry) {
  final groupTaskId = entry.group?.taskId;
  if (groupTaskId != null) {
    return _legacyTurnAnchorFromId(groupTaskId);
  }
  final message = entry.message;
  if (message == null) {
    return null;
  }
  return _legacyTurnAnchorFromId(message.id) ??
      _legacyTurnAnchorFromId(message.contentId);
}

int _legacyTurnNewestFirstRank(AgentRunTimelineEntry entry) {
  if (entry.group != null) {
    return 0;
  }
  return entry.isUserMessage ? 1 : 0;
}

int? _legacyTurnAnchorFromId(String? raw) {
  final id = raw?.trim() ?? '';
  if (id.isEmpty) {
    return null;
  }
  final match = _legacyTurnId.firstMatch(id);
  return match == null ? null : int.tryParse(match.group(1)!);
}

final RegExp _legacyTurnId = RegExp(
  r'^(\d{13})-(?:user|ai(?:-.+)?|assistant(?:-.+)?|clarify(?:-.+)?|permission(?:-.+)?|thinking(?:-.+)?|text(?:-.+)?|tool(?:-.+)?)$',
);

/// When a dispatched-but-silent turn started.
///
/// Prefers the user message minted alongside the dispatch id (`<x>-user` for a
/// `<x>-ai` task), then the newest user message, so the elapsed counter starts
/// from when the user actually sent the prompt.
DateTime _pendingRunStartedAt(List<ChatMessageModel> messages, String taskId) {
  if (taskId.endsWith('-ai')) {
    final expectedUserId = '${taskId.substring(0, taskId.length - 3)}-user';
    for (final message in messages) {
      if (message.id == expectedUserId) {
        return message.createAt;
      }
    }
  }
  for (final message in messages) {
    if (message.user == 1) {
      return message.createAt;
    }
  }
  return DateTime.now();
}

// Legacy providers sometimes reused tool ids across turns. Prefer content
// timestamps when available, falling back to tools for tool-only runs.
(DateTime?, DateTime?) _runBoundaries(List<ChatMessageModel> messages) {
  DateTime? start;
  DateTime? end;
  var hasContent = false;
  for (final message in messages) {
    final time = message.createAt;
    if (time.millisecondsSinceEpoch <= 0) continue;
    if (_cardType(message) == kAgentToolSummaryCardType) {
      if (hasContent) continue;
    } else if (!hasContent) {
      hasContent = true;
      start = end = time;
      continue;
    }
    if (start == null || time.isBefore(start)) start = time;
    if (end == null || time.isAfter(end)) end = time;
  }
  return (start, end);
}

String? agentRunId(ChatMessageModel message) {
  final normalized = message.runId?.trim() ?? '';
  if (normalized.isNotEmpty) {
    return normalized;
  }
  if (message.user == 1) {
    return null;
  }
  return _agentTaskIdFromEntryId(message.id) ??
      _agentTaskIdFromEntryId(message.contentId);
}

/// Content updates may reuse a timeline only while every input to grouping,
/// ordering, identity and terminal presentation is unchanged. A live item's
/// increasing seq is not its position in the stream.
bool timelineStructureChanged(ChatMessageModel before, ChatMessageModel after) {
  if (before.id != after.id ||
      before.user != after.user ||
      before.type != after.type ||
      before.isError != after.isError ||
      before.createAt != after.createAt ||
      before.agentId != after.agentId ||
      agentRunId(before) != agentRunId(after) ||
      agentRunKind(before) != agentRunKind(after) ||
      _cardType(before) != _cardType(after)) {
    return true;
  }
  final previous = before.streamMeta;
  final next = after.streamMeta;
  if (previous?['naRunStatus'] != next?['naRunStatus'] ||
      previous?['entrySeq'] != next?['entrySeq'] ||
      previous?['isFinal'] != next?['isFinal'] ||
      (previous?['isFinal'] == true && previous?['seq'] != next?['seq']) ||
      _isCancelledTurnItem(before) != _isCancelledTurnItem(after)) {
    return true;
  }
  return _cardType(before) == kAgentToolSummaryCardType &&
      (agentToolLayout(before) != agentToolLayout(after) ||
          isAgentTurnFailureMessage(before) !=
              isAgentTurnFailureMessage(after));
}

String agentRunKind(ChatMessageModel message) {
  return (message.streamMeta?['kind'] ?? '').toString().trim().toLowerCase();
}

AgentRunTimelineGroup? _buildTimelineGroup(
  List<ChatMessageModel> messages, {
  required String taskId,
  required bool isActive,
  String? conversationAgentId,
}) {
  if (messages.isEmpty) return null;
  final taskMessages = _stabilizeTaskMessagesNewestFirst(messages, taskId);
  final segments = _buildSegments(taskMessages);
  final agentId = resolveAgentRunAgentId(
    turnMessages: taskMessages,
    conversationAgentId: conversationAgentId,
  );
  final status = isActive
      ? AgentRunStatus.running
      : (taskMessages.any(isAgentTurnFailureMessage)
            ? AgentRunStatus.failed
            : taskMessages.any(_isCancelledTurnItem)
            ? AgentRunStatus.cancelled
            : AgentRunStatus.finished);
  if (!segments.any((segment) => !segment.isProcess) &&
      !isActive &&
      !taskMessages.any(_isCancelledTurnItem)) {
    return null;
  }

  final (start, end) = _runBoundaries(taskMessages);
  return AgentRunTimelineGroup(
    taskId: taskId,
    status: status,
    agentId: agentId,
    startedAt: start ?? DateTime.now(),
    finishedAt: status == AgentRunStatus.running ? null : end,
    segmentsOldestFirst: segments,
  );
}

/// A fully committed snapshot may use unique final sequence numbers. While
/// streaming, only the original entry sequence is a stable ordering key.
List<ChatMessageModel> _stabilizeTaskMessagesNewestFirst(
  List<ChatMessageModel> messages,
  String taskId,
) {
  if (messages.length < 2) return messages;
  final ordered =
      _orderedBySequence(messages, 'seq', requireFinal: true) ??
      _orderedBySequence(messages, 'entrySeq');
  if (ordered != null) return ordered;
  // Only this legacy id format uses creation time for partially sequenced
  // history. Opaque ACP turn ids keep the order supplied by the reducer.
  if (!_legacyAgentTaskId.hasMatch(taskId)) return messages;
  final indexed = <({ChatMessageModel message, int createdAt, int order})>[];
  for (var index = 0; index < messages.length; index += 1) {
    final message = messages[index];
    final createdAt = message.createAt.millisecondsSinceEpoch;
    if (createdAt <= 0) {
      return messages;
    }
    indexed.add((message: message, createdAt: createdAt, order: index));
  }
  indexed.sort((left, right) {
    final createdAtCompare = right.createdAt.compareTo(left.createdAt);
    if (createdAtCompare != 0) {
      return createdAtCompare;
    }
    return left.order.compareTo(right.order);
  });
  return indexed.map((item) => item.message).toList(growable: false);
}

/// The common case is already strictly decreasing. Only out-of-order
/// histories need an index, a uniqueness check and sorting.
List<ChatMessageModel>? _orderedBySequence(
  List<ChatMessageModel> messages,
  String key, {
  bool requireFinal = false,
}) {
  int? previous;
  var ordered = true;
  for (final message in messages) {
    final meta = message.streamMeta;
    if (requireFinal && meta?['isFinal'] != true) return null;
    final value = _wholeIntFromDynamic(meta?[key]);
    if (value == null || value == previous) return null;
    if (previous != null && value > previous) ordered = false;
    previous = value;
  }
  if (ordered) return messages;
  final bySequence = <int, ChatMessageModel>{
    for (final message in messages)
      _wholeIntFromDynamic(message.streamMeta![key])!: message,
  };
  if (bySequence.length != messages.length) return null;
  final keys = bySequence.keys.toList()..sort((a, b) => b.compareTo(a));
  return [for (final key in keys) bySequence[key]!];
}

final RegExp _legacyAgentTaskId = RegExp(r'^\d{13}-ai$');

int? _wholeIntFromDynamic(dynamic value) {
  if (value is int) {
    return value;
  }
  if (value is num) {
    final asDouble = value.toDouble();
    if (asDouble.isFinite && asDouble == asDouble.truncateToDouble()) {
      return value.toInt();
    }
  }
  if (value is String) {
    return int.tryParse(value.trim());
  }
  return null;
}

/// Preserve each prose entry so calls separated by narration never merge.
/// The group decides which entries appear inline after completion.
List<AgentRunTimelineSegment> _buildSegments(
  List<ChatMessageModel> taskMessagesNewestFirst,
) {
  final segments = <AgentRunTimelineSegment>[];
  var pendingProcess = <ChatMessageModel>[];

  void flushProcess() {
    if (pendingProcess.isEmpty) {
      return;
    }
    segments.add(AgentRunTimelineSegment.process(pendingProcess));
    pendingProcess = <ChatMessageModel>[];
  }

  for (final message in taskMessagesNewestFirst.reversed) {
    if (_isProcessMessage(message)) {
      pendingProcess.add(message);
      continue;
    }
    flushProcess();
    segments.add(AgentRunTimelineSegment.visible(message));
  }
  flushProcess();
  return List<AgentRunTimelineSegment>.unmodifiable(segments);
}

bool _isCancelledTurnItem(ChatMessageModel message) =>
    const {'cancelled', 'canceled'}.contains(message.streamMeta?['stopReason']);

/// Only the owning runtime's terminal failure card denotes a failed turn.
/// An individual tool error may be recovered within the same prompt.
bool isAgentTurnFailureMessage(ChatMessageModel message) {
  final card = message.cardData;
  return card?['type'] == 'agent_tool_summary' &&
      card?['toolType'] == 'status' &&
      card?['status'] == 'error' &&
      agentRunKind(message) == 'error';
}

bool _isProcessMessage(ChatMessageModel message) {
  final type = _cardType(message);
  // A turn-level ACP plan snapshot is mutable state rather than disposable tool
  // activity. Keeping it outside the fold lets later plan_update events replace
  // the same card in place, while repeated tool calls like `update_steps` fold
  // with the rest of the run trace once the turn finishes.
  return type == 'deep_thinking' ||
      (type == 'agent_tool_summary' &&
          !isPersistentAgentPlanMessage(message) &&
          !isAgentTurnFailureMessage(message));
}

/// The one rule for "which agent produced this turn".
///
/// Per-message identity first, then the conversation's bound agent, then a
/// neutral icon. The live and restored paths used to answer this differently —
/// the live header could fall back to page state while the restored header
/// could not — which is why a reloaded turn showed the built-in assistant
/// avatar instead of the agent's brand.
String resolveAgentRunAgentId({
  required Iterable<ChatMessageModel> turnMessages,
  String? conversationAgentId,
}) {
  for (final message in turnMessages) {
    final agentId = message.agentId?.trim() ?? '';
    if (agentId.isNotEmpty) {
      return agentId;
    }
  }
  final fallback = conversationAgentId?.trim() ?? '';
  return fallback.isNotEmpty ? fallback : kGenericAgentId;
}

const String kGenericAgentId = 'generic-agent';

bool _isAgentRunCandidateMessage(ChatMessageModel message) {
  if (message.user == 1) {
    return false;
  }
  if (message.type == 1) {
    return message.user == 2;
  }
  if (message.type != 2) {
    return false;
  }
  final type = _cardType(message);
  return type == 'deep_thinking' ||
      type == 'agent_tool_summary' ||
      type == 'permission_section' ||
      isAgentRequestCardType(type);
}

String _cardType(ChatMessageModel message) {
  return (message.cardData?['type'] ?? '').toString().trim();
}

String? _agentTaskIdFromEntryId(String? raw) {
  final id = raw?.trim() ?? '';
  if (id.isEmpty) {
    return null;
  }
  // Legacy Xiaowan final replies used the run id itself as the message id.
  // Keep that id intact so the reply rejoins its thinking/tool entries and is
  // rendered through the same review header as every other Harness run.
  if (_legacyAgentTaskId.hasMatch(id)) {
    return id;
  }
  const suffixes = <String>[
    '-assistant',
    '-clarify',
    '-permission',
    '-error',
    '-thinking',
    '-text',
  ];
  for (final suffix in suffixes) {
    if (id.endsWith(suffix)) {
      return id.substring(0, id.length - suffix.length);
    }
  }
  const markers = <String>['-thinking-', '-text-', '-tool-', '-permission-'];
  for (final marker in markers) {
    final index = id.indexOf(marker);
    if (index > 0) {
      return id.substring(0, index);
    }
  }
  return null;
}
