part of 'agent_event_reducer.dart';

const _associationUpdates = {
  'subagent_update',
  'session_message',
  'session_message_chunk',
};

/// A restricted session announced by the agent. The transcript has its own
/// item caches in the same conversation. It has no host prompt or process.
class AcpSubagentSession {
  AcpSubagentSession._({
    required this.rootSessionId,
    required this.parentSessionId,
    required this.sessionId,
    required this.transcript,
  });

  final String rootSessionId;
  final String parentSessionId;
  final String sessionId;
  final ChatConversationRuntimeState transcript;
  final _fields = <String, dynamic>{};
  final _turns = <String>{};
  final _views = <(String, String), String>{};
  final _messageIds = <String>{};
  final _savedMessages = <(String, String)>{};
  String? _reservation;
  bool _liveState = false;
  bool _liveCancel = false;
  DateTime? _started;
  DateTime? _ended;

  Set<String> get parentTurns => Set.unmodifiable(_turns);
  DateTime? get started => _started;
  DateTime? get ended => _ended;
  String? get title =>
      _firstString([_fields['title'], transcript.acpSessionInfo['title']]);
  String? get description => _string(_fields['description']);
  String? get cwd => _string(_fields['cwd']);
  String? get model => _option(const {'model'});
  String? get effort =>
      _option(const {'thought_level', 'reasoning_effort', 'effort'});
  String? _option(Set<String> categories) {
    for (final option in transcript.acpConfigOptions) {
      if (!categories.contains(option['category']) &&
          !categories.contains(option['id'])) {
        continue;
      }
      final value = option['currentValue'];
      return _string(value is Map ? value['value'] ?? value['id'] : value);
    }
    return null;
  }

  Map<String, dynamic>? get _state => _asStringMap(_fields['state']);
  String? get state => _string(_state?['state']);
  String? get stopReason => _string(_state?['stopReason']);
  String? get error => _string(_asStringMap(_state?['error'])?['message']);
  bool get active =>
      _liveState && (state == 'running' || state == 'requires_action');
  bool get canCancel =>
      _liveCancel && (active || state == 'unknown' || state == null);

  void disconnect() {
    _reservation = null;
    _liveState = false;
    _liveCancel = false;
  }

  /// A live announcement binds a previously saved display to its exact
  /// session. A history file cannot declare a session on a connection.
  void restoreTranscript(AcpSubagentSession saved) {
    if (rootSessionId != saved.rootSessionId ||
        parentSessionId != saved.parentSessionId ||
        sessionId != saved.sessionId ||
        identical(saved, this)) {
      return;
    }
    // Historical reservations precede any already received on this connection.
    final turns = {...saved._turns, ..._turns};
    _turns
      ..clear()
      ..addAll(turns);
    _started ??= saved._started;
    if (!active) _ended ??= saved._ended;
    for (final field in saved._fields.entries) {
      _fields.putIfAbsent(field.key, () => field.value);
    }
    if (transcript.acpConfigOptions.isEmpty) {
      transcript.acpConfigOptions = saved.transcript.acpConfigOptions;
    }
    if (transcript.messages.isEmpty) {
      transcript.messages.replaceAllMessages(
        saved.transcript.messages.toList(),
      );
      _views.addAll(saved._views);
      _savedMessages.addAll(saved._views.keys);
      _messageIds.addAll(saved._messageIds);
      _savedMessages.addAll(_messageIds.map((id) => (sessionId, id)));
      for (final row in saved.transcript.messages) {
        final id = _string(row.content?['messageId']);
        if (id != null) _savedMessages.add((sessionId, id));
      }
    }
  }

  /// Persist display data only. A recorded session or cancel grant is never
  /// sufficient to accept requests or send commands on a new connection.
  Map<String, dynamic> toJson() => {
    'root': rootSessionId,
    'parent': parentSessionId,
    'session': sessionId,
    'title': title,
    'description': description,
    'cwd': cwd,
    'model': model,
    'effort': effort,
    'turns': _turns.toList(),
    'start': _started?.millisecondsSinceEpoch,
    'end': _ended?.millisecondsSinceEpoch,
    if (state == 'idle')
      'state': {
        'state': 'idle',
        'stopReason': stopReason,
        if (error != null) 'error': {'message': error},
      },
    'messages': [for (final m in transcript.messages) m.toJson()],
    'messageIds': _messageIds.toList(),
    'views': [
      for (final entry in _views.entries)
        [entry.key.$1, entry.key.$2, entry.value],
    ],
  };

  factory AcpSubagentSession.fromJson(Map value) {
    final item = AcpSubagentSession._(
      rootSessionId: value['root'] as String,
      parentSessionId: value['parent'] as String,
      sessionId: value['session'] as String,
      transcript: ChatConversationRuntimeState(
        conversationId: 0,
        mode: kChatRuntimeModeAgent,
      ),
    );
    for (final key in ['title', 'description', 'cwd', 'state']) {
      if (value[key] != null) item._fields[key] = value[key];
    }
    item.transcript.acpConfigOptions = [
      for (final key in ['model', 'effort'])
        if (value[key] is String) {'id': key, 'currentValue': value[key]},
    ];
    item._messageIds.addAll(
      (value['messageIds'] as List? ?? const []).whereType<String>(),
    );
    item._turns.addAll((value['turns'] as List).whereType<String>());
    for (final entry
        in (value['views'] as List? ?? const []).whereType<List>()) {
      if (entry.length == 3) {
        item._views[(entry[0] as String, entry[1] as String)] =
            entry[2] as String;
      }
    }
    if (value['start'] is int) {
      item._started = DateTime.fromMillisecondsSinceEpoch(value['start']);
    }
    if (value['end'] is int) {
      item._ended = DateTime.fromMillisecondsSinceEpoch(value['end']);
    }
    item.transcript.messages.replaceAllMessages([
      for (final message in (value['messages'] as List).whereType<Map>())
        ChatMessageModel.fromJson(Map<String, dynamic>.from(message)),
    ]);
    return item;
  }
}

/// ACP gives each view its own session-scoped id. A sender and a recipient
/// may stream different content and link their views after either has started.
class AcpSessionMessage {
  AcpSessionMessage(this.sessionId, this.messageId);
  final String sessionId;
  final String messageId;
  final _fields = <String, String>{};
  String? get sender => _fields['senderSessionId'];
  String? get recipient => _fields['recipientSessionId'];
  String? get peer => sender == sessionId ? recipient : sender;
  (String, String) get key => (sessionId, messageId);
  (String, String)? get counterpart {
    final other = peer;
    final id =
        _fields[sender == sessionId ? 'recipientMessageId' : 'senderMessageId'];
    return other == null || id == null ? null : (other, id);
  }

  String text = '';
  final media = <Map<String, dynamic>>[];
  bool hasContent = false;
  bool apply(Map<String, dynamic> update) {
    final append = update['sessionUpdate'] == 'session_message_chunk';
    if (!append) {
      final values = <String, String>{..._fields};
      for (final field in [
        'senderSessionId',
        'recipientSessionId',
        'senderMessageId',
        'recipientMessageId',
      ]) {
        if (!update.containsKey(field)) continue;
        final value = update[field];
        if (value == null) {
          values.remove(field);
        } else if (value is String && value.isNotEmpty) {
          if (values[field] != null && values[field] != value) return false;
          values[field] = value;
        } else {
          return false;
        }
      }
      final from = values['senderSessionId'];
      final to = values['recipientSessionId'];
      if (from != null &&
          to != null &&
          (from == to || from != sessionId && to != sessionId)) {
        return false;
      }
      _fields
        ..clear()
        ..addAll(values);
    }
    if (update.containsKey('content')) {
      if (!append) {
        text = '';
        media.clear();
      }
      hasContent = true;
      final blocks = _acpContentItems(update['content']);
      for (final block in blocks) {
        switch (block['type']) {
          case 'text':
            if (block['text'] is String) text += block['text'] as String;
          case 'resource_link':
          case 'resource':
            final resource = _asStringMap(block['resource']) ?? block;
            final value = _firstString([
              resource['text'],
              resource['name'],
              resource['uri'],
            ]);
            if (value != null) text += value;
        }
      }
      media.addAll(_acpAssistantMedia(blocks));
    }
    return true;
  }
}

extension _AcpSubagentProjection on AgentEventReducer {
  AgentReduceResult _projectSubagent(
    ChatConversationRuntimeState root,
    String rootId,
    String source,
    Map<String, dynamic> update, {
    required String? hostPromptId,
    required String? wireTurnId,
    required bool replay,
  }) {
    const ignored = AgentReduceResult(handled: false, affectsActiveTurn: false);
    final sessions = root.acpSubagents;
    final sender = sessions[source];
    if (source != rootId && sender?.rootSessionId != rootId) return ignored;
    final kind = update['sessionUpdate'];
    final reservation = source == rootId ? hostPromptId : sender?._reservation;
    AgentReduceResult changed() {
      root.acpSubagentRevision++;
      return AgentReduceResult(
        handled: true,
        method: 'session/update',
        threadId: source,
        affectsActiveTurn: false,
      );
    }

    if (kind == 'subagent_update') {
      final id = update['sessionId'];
      if (id is! String ||
          id.trim().isEmpty ||
          id == rootId ||
          id == source ||
          sessions[id] != null && sessions[id]!.parentSessionId != source) {
        return ignored;
      }
      final acp.SubagentUpdate patch;
      try {
        patch = acp.SubagentUpdate.fromJson(update);
      } on Object {
        return ignored;
      }
      final child = sessions.putIfAbsent(
        id,
        () => AcpSubagentSession._(
          rootSessionId: rootId,
          parentSessionId: source,
          sessionId: id,
          transcript: ChatConversationRuntimeState(
            conversationId: root.conversationId,
            mode: root.mode,
          ),
        ),
      );
      final wasActive = child.active;
      for (final key in ['title', 'description', 'cwd', 'state']) {
        if (update.containsKey(key)) child._fields[key] = update[key];
      }
      if (update.containsKey('capabilities')) {
        child._liveCancel = !replay && patch.capabilities?.cancel != null;
      }
      if (!replay && child._reservation == null && child.state != 'idle') {
        child._reservation = reservation;
        if (reservation != null) child._turns.add(reservation);
      }
      if (update.containsKey('state')) {
        child._liveState = !replay;
        if (child.active && !wasActive) {
          child._started = DateTime.now();
          child._ended = null;
        }
        if (child.state == 'idle') {
          if (wasActive) child._ended = DateTime.now();
          // Finishing this display must not tombstone the parent's still
          // active prompt. The same child may be given more work in it.
          final run = child.transcript.activeRunId;
          if (run != null) {
            _completeTurn(
              child.transcript,
              run,
              cancelled: child.stopReason == 'cancelled',
              rememberTurn: false,
            );
          }
          child._reservation = null;
        }
      }
      return changed();
    }

    if (kind == 'session_message' || kind == 'session_message_chunk') {
      final id = update['messageId'];
      if (id is! String || id.isEmpty) return ignored;
      final messages = root.acpSessionMessages;
      final key = (source, id);
      final message = messages.putIfAbsent(
        key,
        () => AcpSessionMessage(source, id),
      );
      if (!message.apply(update)) return ignored;
      final peer = message.peer;
      final child =
          sender ??
          sessions[peer] ??
          sessions.values.where((s) => s._views.containsKey(key)).firstOrNull;
      // A root chunk can arrive before the upsert names its recipient.
      // Keep it scoped to this session. It is never an assistant answer.
      if (child == null || replay && child._savedMessages.contains(key)) {
        return ignored;
      }
      if (!replay &&
          hostPromptId != null &&
          message.sender == rootId &&
          message.recipient == child.sessionId) {
        child._turns.add(hostPromptId);
      }
      final other = messages[message.counterpart];
      final linked =
          other == null ||
          other.counterpart == null ||
          other.counterpart == key;
      _mergeSessionMessage(
        child,
        message,
        linked: linked ? message.counterpart : null,
      );
      return changed();
    }

    if (sender == null) return ignored;
    final childRuntime = sender.transcript;
    final turn = wireTurnId ?? sender._reservation;
    final sessionScoped = const {
      'config_option_update',
      'current_mode_update',
      'session_info_update',
      'available_commands_update',
      'usage_update',
    }.contains(kind);
    if (kind == 'user_message_chunk' ||
        kind == 'agent_message_chunk' &&
            turn == null &&
            (replay || sender.active)) {
      final id = _string(update['messageId']);
      if (id == null || id.isEmpty) return ignored;
      if (replay && sender._savedMessages.contains((source, id))) {
        return ignored;
      }
      final message = root.acpSessionMessages.putIfAbsent((
        source,
        id,
      ), () => AcpSessionMessage(source, id));
      final reply = kind == 'agent_message_chunk';
      message.apply({
        if (reply) 'senderSessionId': source else 'recipientSessionId': source,
      });
      message.apply({...update, 'sessionUpdate': 'session_message_chunk'});
      _mergeSessionMessage(sender, message, directed: !reply);
      return changed();
    }
    if (!sessionScoped && turn == null) return ignored;
    // Thoughts, replies, tools, plans and config all use the ordinary ACP
    // item projection, scoped by the enclosing child session.
    final result = reduce(
      runtime: childRuntime,
      event: {
        'method': 'session/update',
        'params': {
          'sessionId': source,
          if (!sessionScoped) 'turnId': turn,
          'update': update,
        },
        if (replay) 'replay': true,
        'allowImplicitTurnAdmission': true,
      },
    );
    if (result.handled &&
        kind == 'agent_message_chunk' &&
        update['messageId'] is String) {
      sender._messageIds.add(update['messageId'] as String);
    }
    return result.handled ? changed() : ignored;
  }

  void _mergeSessionMessage(
    AcpSubagentSession child,
    AcpSessionMessage view, {
    (String, String)? linked,
    bool directed = true,
  }) {
    final views = child._views;
    final messages = child.transcript.messages;
    // A child-to-child message belongs in each announced transcript. Only
    // collapse the root copy into the restricted session's own view.
    final key = view.key;
    final primary = views[key];
    final other =
        linked == null ||
            (linked.$1 != child.sessionId && linked.$1 != child.rootSessionId)
        ? null
        : linked;
    final alias = views[other];
    final id =
        primary ??
        alias ??
        'session-message:${jsonEncode([view.sessionId, view.messageId])}';
    if (primary != null && alias != null && primary != alias) {
      final duplicate = messages.where((m) => m.id == alias).firstOrNull;
      final keep = duplicate?.content?['sessionId'] == child.sessionId
          ? alias
          : primary;
      final drop = keep == primary ? alias : primary;
      messages.removeWhere((m) => m.id == drop);
      views.updateAll((k, v) => v == drop ? keep : v);
    }
    final rowId = views[key] ?? id;
    views[key] = rowId;
    if (other != null) views[other] = rowId;
    final index = messages.indexWhere((m) => m.id == rowId);
    final old = index < 0 ? null : messages[index];
    if (view.sessionId != child.sessionId &&
        old?.content?['sessionId'] == child.sessionId &&
        old?.content?['hasContent'] == true) {
      return;
    }
    final text = view.hasContent ? view.text : old?.text ?? '';
    final media = view.hasContent
        ? view.media
        : _acpContentItems(old?.content?['media']);
    if (text.isEmpty && media.isEmpty) {
      if (index >= 0) messages.removeAt(index);
      return;
    }
    final outgoing =
        view.sender == child.sessionId ||
        (view.sender == null &&
            view.recipient != null &&
            view.recipient != child.sessionId);
    final row = ChatMessageModel(
      id: rowId,
      type: 1,
      user: outgoing ? 2 : 1,
      content: {
        'id': rowId,
        'text': text,
        'messageId': view.messageId,
        'sessionId': view.sessionId,
        'hasContent': view.hasContent,
        if (directed) 'sessionMessage': true,
        if (view.sender != null) 'senderSessionId': view.sender,
        if (view.recipient != null) 'recipientSessionId': view.recipient,
        if (media.isNotEmpty) 'media': media.toList(),
      },
      createAt: old?.createAt,
    );
    if (index < 0) {
      messages.insert(0, row);
    } else {
      messages[index] = row;
    }
  }
}
