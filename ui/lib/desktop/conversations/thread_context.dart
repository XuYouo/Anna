import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:ui/models/chat_message_model.dart';
import 'package:ui/services/agent_runtime_service.dart';
import 'package:ui/services/agent_tool_call_parser.dart';

part 'context_budget.dart';

enum DesktopThreadKind { main, side, delegated, fork, scheduled }

/// A previous provider's own session and the exact local item it last saw.
/// A handoff is never a second user turn, or a replay of tool invocations.
@immutable
class DesktopSessionBookmark {
  const DesktopSessionBookmark({
    required this.id,
    required this.lastItemId,
    this.model,
    this.mode,
    this.config = const {},
    this.usage = const DesktopContextUsage(),
  });
  final String id;
  final String lastItemId;
  final String? model;
  final String? mode;
  final DesktopContextUsage usage;
  final Map<String, Object> config;

  Map<String, dynamic> toJson() => {
    'id': id,
    'last': lastItemId,
    if (!usage.empty) 'usage': usage.toJson(),
    'model': model,
    'mode': mode,
    'config': config,
  };
  factory DesktopSessionBookmark.fromJson(Map value) => DesktopSessionBookmark(
    id: value['id'] as String,
    lastItemId: value['last'] as String,
    usage: DesktopContextUsage.fromJson(value['usage']),
    model: value['model'] as String?,
    mode: value['mode'] as String?,
    config: desktopConfigValues(value['config']),
  );
}

Map<String, Object> desktopConfigValues(Object? raw) => {
  if (raw is Map)
    for (final entry in raw.entries)
      if (entry.key is String && (entry.value is String || entry.value is bool))
        entry.key as String: entry.value as Object,
};

/// Durable thread metadata. Links are always local conversation IDs, never
/// CLI session IDs. The latter can change during a handoff or a compaction.
@immutable
class DesktopThreadContext {
  const DesktopThreadContext({
    this.parentId,
    this.kind = DesktopThreadKind.main,
    this.branch,
    this.taskId,
    this.parentTurns = const [],
    this.clientRequestId,
    this.originSession,
    this.role,
    this.environmentId,
    this.remoteCwd,
    this.remoteLabel,
    this.inherited = '',
    this.summary = '',
    this.boundaryItemId,
    this.clearedThrough,
    this.bookmarks = const {},
    this.pendingContext = '',
    this.pendingSinceItemId,
    this.pendingThroughItemId,
    this.usage = const DesktopContextUsage(),
    this.lastCompactionId,
    this.sideAnchor,
    this.sideParentClear,
    this.sideDelivered = false,
    this.config = const {},
    this.inputTokens = 0,
    this.outputTokens = 0,
    this.autoCompact,
    this.importHistory = false,
    this.lastStopReason,
    this.lastError,
  });
  final String? parentId;
  final DesktopThreadKind kind;
  final String? branch;
  final String? taskId;
  final List<String> parentTurns;
  final String? clientRequestId;
  final String? originSession;
  final String? role;
  final String? environmentId;
  final String? remoteCwd;
  final String? remoteLabel;
  bool get linked => environmentId != null;
  final String inherited;
  final String summary;
  final String? boundaryItemId;

  /// Explicitly forgotten history must stay outside any later recovery,
  /// including after a model-generated compaction replaces the summary.
  final String? clearedThrough;
  final Map<String, DesktopSessionBookmark> bookmarks;
  final String pendingContext;
  final String? pendingSinceItemId;
  final String? pendingThroughItemId;
  final DesktopContextUsage usage;
  final String? lastCompactionId;

  /// An empty ID means the parent had no completed item at fork time. Null
  /// disables live parent context, including after an explicit clear.
  final String? sideAnchor;
  final String? sideParentClear;
  final bool sideDelivered;
  final Map<String, Object> config;
  final int inputTokens;
  final int outputTokens;

  /// Null leaves the agent's own background preparation setting untouched.
  final bool? autoCompact;
  final bool importHistory;
  final String? lastStopReason;
  final String? lastError;

  DesktopThreadContext copyWith({
    List<String>? parentTurns,
    String? summary,
    String? boundaryItemId,
    Map<String, DesktopSessionBookmark>? bookmarks,
    String? inherited,
    String? pendingContext,
    String? pendingSinceItemId,
    String? pendingThroughItemId,
    DesktopContextUsage? usage,
    String? lastCompactionId,
    bool? sideDelivered,
    Map<String, Object>? config,
    int? inputTokens,
    int? outputTokens,
    String? lastStopReason,
    String? lastError,
    bool finished = false,
    bool? autoCompact,
    bool? importHistory,
    String? branch,
    bool detach = false,
    bool resetHistory = false,
    bool clearLocation = false,
  }) => DesktopThreadContext(
    parentId: detach ? null : parentId,
    kind: detach ? DesktopThreadKind.main : kind,
    branch: clearLocation ? null : branch ?? this.branch,
    taskId: clearLocation ? null : taskId,
    parentTurns: detach ? const [] : parentTurns ?? this.parentTurns,
    clientRequestId: detach ? null : clientRequestId,
    originSession: detach ? null : originSession,
    role: detach ? null : role,
    environmentId: environmentId,
    remoteCwd: remoteCwd,
    remoteLabel: remoteLabel,
    inherited: resetHistory ? '' : inherited ?? this.inherited,
    sideAnchor: resetHistory || detach ? null : sideAnchor,
    sideParentClear: resetHistory || detach ? null : sideParentClear,
    sideDelivered:
        !resetHistory && !detach && (sideDelivered ?? this.sideDelivered),
    summary: summary ?? this.summary,
    boundaryItemId: boundaryItemId ?? this.boundaryItemId,
    clearedThrough: resetHistory ? boundaryItemId : clearedThrough,
    bookmarks: bookmarks ?? this.bookmarks,
    pendingContext: pendingContext ?? this.pendingContext,
    pendingSinceItemId: pendingContext == null
        ? this.pendingSinceItemId
        : pendingSinceItemId,
    pendingThroughItemId: pendingContext == null
        ? this.pendingThroughItemId
        : pendingThroughItemId,
    usage: resetHistory ? const DesktopContextUsage() : usage ?? this.usage,
    lastCompactionId: resetHistory
        ? null
        : lastCompactionId ?? this.lastCompactionId,
    config: config ?? this.config,
    inputTokens: inputTokens ?? this.inputTokens,
    outputTokens: outputTokens ?? this.outputTokens,
    lastStopReason: finished ? lastStopReason : this.lastStopReason,
    lastError: finished ? lastError : this.lastError,
    autoCompact: autoCompact ?? this.autoCompact,
    importHistory: importHistory ?? this.importHistory,
  );

  Map<String, dynamic> toJson() => {
    if (parentId != null) 'parent': parentId,
    'kind': kind.name,
    if (branch != null) 'branch': branch,
    if (taskId != null) 'task': taskId,
    if (parentTurns.isNotEmpty) 'parentTurns': parentTurns,
    if (clientRequestId != null) 'clientRequestId': clientRequestId,
    if (originSession != null) 'originSession': originSession,
    if (role != null) 'role': role,
    if (environmentId != null) 'environmentId': environmentId,
    if (remoteCwd != null) 'remoteCwd': remoteCwd,
    if (remoteLabel != null) 'remoteLabel': remoteLabel,
    if (inherited.isNotEmpty) 'inherited': inherited,
    if (summary.isNotEmpty) 'summary': summary,
    if (boundaryItemId != null) 'boundary': boundaryItemId,
    if (clearedThrough != null) 'clearedThrough': clearedThrough,
    if (bookmarks.isNotEmpty)
      'sessions': bookmarks.map((id, item) => MapEntry(id, item.toJson())),
    if (pendingContext.isNotEmpty) 'pending': pendingContext,
    if (pendingSinceItemId != null) 'pendingSince': pendingSinceItemId,
    if (pendingThroughItemId != null) 'pendingThrough': pendingThroughItemId,
    if (!usage.empty) 'usage': usage.toJson(),
    if (lastCompactionId != null) 'lastCompaction': lastCompactionId,
    if (sideAnchor != null) 'sideAnchor': sideAnchor,
    if (sideParentClear != null) 'sideParentClear': sideParentClear,
    if (sideDelivered) 'sideDelivered': true,
    if (config.isNotEmpty) 'config': config,
    if (inputTokens != 0) 'inputTokens': inputTokens,
    if (outputTokens != 0) 'outputTokens': outputTokens,
    if (lastStopReason != null) 'stopReason': lastStopReason,
    if (lastError != null) 'error': lastError,
    'autoCompact': ?autoCompact,
    if (importHistory) 'importHistory': true,
  };

  factory DesktopThreadContext.fromJson(Object? raw) {
    if (raw is! Map) return const DesktopThreadContext();
    final sessions = <String, DesktopSessionBookmark>{};
    final saved = raw['sessions'];
    if (saved is Map) {
      for (final entry in saved.entries) {
        if (entry.key is! String || entry.value is! Map) continue;
        try {
          sessions[entry.key as String] = DesktopSessionBookmark.fromJson(
            entry.value as Map,
          );
        } catch (_) {
          continue;
        }
      }
    }
    String? field(String key) => raw[key] is String ? raw[key] as String : null;
    return DesktopThreadContext(
      kind:
          DesktopThreadKind.values
              .where((k) => k.name == field('kind'))
              .firstOrNull ??
          DesktopThreadKind.main,
      parentId: field('parent'),
      branch: field('branch'),
      taskId: field('task'),
      parentTurns: raw['parentTurns'] is List
          ? List.unmodifiable((raw['parentTurns'] as List).whereType<String>())
          : const [],
      clientRequestId: field('clientRequestId'),
      originSession: field('originSession'),
      role: field('role'),
      environmentId: field('environmentId'),
      remoteCwd: field('remoteCwd'),
      remoteLabel: field('remoteLabel'),
      inherited: field('inherited') ?? '',
      summary: field('summary') ?? '',
      boundaryItemId: field('boundary'),
      clearedThrough:
          field('clearedThrough') ??
          ((field('summary') ?? '').isEmpty ? field('boundary') : null),
      bookmarks: sessions,
      pendingContext: field('pending') ?? '',
      pendingSinceItemId: field('pendingSince'),
      pendingThroughItemId: field('pendingThrough'),
      usage: DesktopContextUsage.fromJson(raw['usage']),
      lastCompactionId: field('lastCompaction'),
      sideAnchor: field('sideAnchor'),
      sideParentClear: field('sideParentClear'),
      sideDelivered: raw['sideDelivered'] == true,
      config: desktopConfigValues(raw['config']),
      inputTokens: raw['inputTokens'] is int ? raw['inputTokens'] as int : 0,
      outputTokens: raw['outputTokens'] is int ? raw['outputTokens'] as int : 0,
      lastStopReason: field('stopReason'),
      lastError: field('error'),
      autoCompact: raw['autoCompact'] is bool ? raw['autoCompact'] : null,
      importHistory: raw['importHistory'] == true,
    );
  }
}

/// A bounded transcript of messages and selected activity. Tool arguments,
/// hidden thoughts and transport state never become historical messages.
class DesktopHandoff {
  static final _compact = RegExp(
    r'^/compact(?:\s+([\s\S]*))?$',
    caseSensitive: false,
  );

  /// Null means ordinary input. Empty means a bare command.
  static String? compactFocus(String input) {
    final match = _compact.firstMatch(input.trim());
    return match == null ? null : match[1]?.trim() ?? '';
  }

  static bool supportsCommand(
    Iterable<Map<String, dynamic>> commands,
    String name,
  ) => commands.any(
    (c) =>
        c['name']
            ?.toString()
            .trim()
            .replaceFirst(RegExp(r'^/'), '')
            .toLowerCase() ==
        name.toLowerCase(),
  );

  static bool isNativeCommand(
    String input,
    Iterable<Map<String, dynamic>> commands,
  ) {
    final token = RegExp(r'^\s*/([^\s]+)').firstMatch(input)?[1];
    if (token == null) return false;
    return !token.contains('/') || supportsCommand(commands, token);
  }

  static String clipped(String value, int limit) {
    if (value.length <= limit) return value;
    if (limit <= 2) return '…';
    var cut = limit - 1;
    if (value.codeUnitAt(cut - 1) >= 0xd800 &&
        value.codeUnitAt(cut - 1) <= 0xdbff) {
      cut--;
    }
    return '${value.substring(0, cut)}…';
  }

  static Iterable<ChatMessageModel> visibleSinceClear(
    Iterable<ChatMessageModel> messages,
    DesktopThreadContext thread,
  ) sync* {
    for (final message in messages) {
      if (message.id == thread.clearedThrough) break;
      if (hasVisibleContent(message)) yield message;
    }
  }

  static String compose(
    List<ChatMessageModel> newestFirst,
    DesktopThreadContext thread, {
    String? sinceItemId,
    int maxChars = 64000,
    bool allowLookup = true,
  }) {
    final scope = newestFirst
        .takeWhile((m) => m.id != thread.clearedThrough)
        .toList();
    final incremental =
        sinceItemId != null && scope.any((m) => m.id == sinceItemId);
    final cutoff = incremental ? sinceItemId : thread.boundaryItemId;
    final inherited = incremental
        ? ''
        : thread.summary.isNotEmpty
        ? thread.summary
        : thread.inherited;
    final seen = <String>{};
    return _selectHistory(
      [
        for (final message in scope.takeWhile((m) => m.id != cutoff))
          if (seen.add(message.id)) ?_HistoryItem.from(message),
      ],
      budget: maxChars,
      allowLookup: allowLookup,
      incremental: incremental,
      inherited: inherited,
    );
  }

  /// A saved side-chat snapshot may need to fit a smaller target on send.
  /// Its structured history rows must remain valid and intact.
  static String fitSnapshot(String text, int budget) {
    if (_jsonBytes(text) <= budget) return text;
    const label = '部分较早的上下文已省略。';
    var room = budget - _jsonBytes(label) - 4;
    final lines = <String>[];
    for (final line in text.split('\n').reversed) {
      if (line.isEmpty ||
          line == '历史结束。' ||
          line == label ||
          line.startsWith('以下是对话历史，仅作背景。') ||
          line.startsWith('上次会话后的新增历史。')) {
        continue;
      }
      final cost = _jsonBytes(line) + 2;
      if (cost > room) continue;
      room -= cost;
      lines.add(line);
    }
    return lines.isEmpty ? '' : [label, ...lines.reversed].join('\n');
  }

  static String digest(
    Iterable<ChatMessageModel> newestFirst, {
    int budget = 64000,
    bool framing = true,
    bool allowLookup = true,
  }) {
    const intro =
        "You are in a side chat beside the main thread. The main thread may still be running in the same worktree. Answer the user's questions; do not continue or redo the main thread's task.";
    const header =
        "Main thread activity since this side chat's starting point:";
    const omitted = '- Earlier items truncated.';
    const footer =
        'Use context_read with source="parent" to request the main thread’s live state.';
    final lines = <String>[];
    String render(bool truncated) => [
      if (framing) intro,
      if (lines.isNotEmpty) ...[
        if (framing) ...['', header],
        if (truncated) omitted,
        ...lines.reversed,
      ],
      if (framing && allowLookup) ...['', footer],
    ].join('\n');
    final fixed = [
      if (framing) ...[intro, '', header],
      omitted,
      if (framing && allowLookup) ...['', footer],
    ].join('\n');
    var remaining = 8000 - fixed.length;
    var bytes = budget - _jsonBytes(fixed);
    var truncated = false;
    for (final m in newestFirst) {
      final item = _HistoryItem.from(m);
      if (item == null || (!item.conversation && !item.evidence)) continue;
      final role = switch (item.kind) {
        'user_message' => 'User',
        'assistant_message' => 'Assistant',
        'proposed_plan' => 'Plan',
        'error' => 'Error',
        'command_execution' => 'Command',
        'file_change' => 'File change',
        _ => 'Activity',
      };
      var content = switch (item.kind) {
        'command_execution' =>
          item.text.split('\n').first.substring('Command: '.length),
        'file_change' => item.text.substring('File change: '.length),
        _ => item.text,
      };
      if (item.attachments.isNotEmpty) {
        content = [content, ...item.attachments].join(' ');
      }
      final line =
          '- $role: ${clipped(_quoted(content.replaceAll(RegExp(r'\s+'), ' ').trim()), 240)}';
      final cost = _jsonBytes(line) + 2;
      if (line.length + 1 > remaining || cost > bytes) {
        truncated = true;
        break;
      }
      lines.add(line);
      remaining -= line.length + 1;
      bytes -= cost;
    }
    final result = render(truncated);
    return _jsonBytes(result) <= budget ? result : '';
  }

  /// Paging is local to this conversation. A message can be read in parts
  /// using the returned offset, without trusting caller-supplied thread IDs.
  static Map<String, dynamic> page(
    Iterable<ChatMessageModel> history,
    DesktopThreadContext thread, {
    String? before,
    String? itemId,
    int offset = 0,
    int limit = 8,
  }) {
    final messages = history
        .takeWhile((m) => m.id != thread.clearedThrough)
        .map(_HistoryItem.from)
        .whereType<_HistoryItem>()
        .toList();
    String readable(_HistoryItem item) =>
        visibleText(item.message) ?? item.text;
    Map<String, dynamic> fields(_HistoryItem item) {
      final files = attachmentsOf(item.message);
      return {
        'id': item.message.id,
        'role': item.user ? 'user' : 'assistant',
        if (item.message.type != 1) 'kind': item.kind,
        if (files.isNotEmpty) 'attachments': files,
      };
    }

    if (itemId != null) {
      final item = messages.where((m) => m.message.id == itemId).firstOrNull;
      if (item == null) throw const FormatException('此消息不在当前可用的历史范围内');
      final value = readable(item);
      if (value.isEmpty) {
        if (offset != 0) throw const FormatException('无效的文字起始位置');
        return {...fields(item), 'text': ''};
      }
      if (offset < 0 ||
          offset >= value.length ||
          offset > 0 && _lowSurrogate(value.codeUnitAt(offset))) {
        throw const FormatException('无效的文字起始位置');
      }
      var end = (offset + 12000).clamp(0, value.length);
      if (end < value.length && _lowSurrogate(value.codeUnitAt(end))) end--;
      return {
        ...fields(item),
        'text': value.substring(offset, end),
        if (end < value.length) 'nextOffset': end,
      };
    }
    final start = before == null
        ? 0
        : messages.indexWhere((m) => m.message.id == before) + 1;
    if (before != null && start == 0) {
      throw const FormatException('请使用当前会话返回的消息 ID');
    }
    final page = messages.skip(start).take(limit.clamp(1, 12)).toList();
    return {
      'items': [
        for (final m in page)
          () {
            final value = readable(m);
            return {
              ...fields(m),
              'text': clipped(value, 900),
              if (value.length > 900) 'truncated': true,
            };
          }(),
      ],
      if (page.isNotEmpty && start + page.length < messages.length)
        'nextBefore': page.last.message.id,
    };
  }

  static bool _lowSurrogate(int u) => u >= 0xdc00 && u <= 0xdfff;

  static String? visibleText(ChatMessageModel message) {
    if (message.user != 1 && message.user != 2) return null;
    if (message.type != 1 || message.isError) return null;
    final text = message.text?.trim() ?? '';
    if (text.isEmpty) return null;
    return text;
  }

  static List<Map<String, String>> attachmentsOf(ChatMessageModel message) {
    if (message.user != 1 && message.user != 2) return const [];
    if (message.type != 1 || message.isError) return const [];
    final raw = message.content?['attachments'];
    if (raw is! List) return const [];
    final result = <Map<String, String>>[];
    for (final item in raw.whereType<Map>()) {
      final path = (item['path'] ?? '').toString().trim();
      var name = (item['name'] ?? '').toString().trim();
      if (name.isEmpty && path.isNotEmpty) {
        final normalized = path.replaceAll('\\', '/');
        final parts = normalized.split('/').where((s) => s.isNotEmpty).toList();
        if (parts.isNotEmpty) name = parts.last;
      }
      final kind = (item['kind'] ?? '').toString().trim();
      if (name.isEmpty && path.isEmpty) continue;
      result.add({
        if (name.isNotEmpty) 'name': name,
        if (path.isNotEmpty) 'path': path,
        if (kind.isNotEmpty) 'kind': kind,
      });
    }
    return result;
  }

  static bool hasVisibleContent(ChatMessageModel message) =>
      visibleText(message) != null || attachmentsOf(message).isNotEmpty;

  static String? latestAnswer(
    Iterable<ChatMessageModel> newestFirst, {
    String? untilId,
  }) {
    final pieces = <String>[];
    for (final message in newestFirst) {
      if (message.id == untilId || message.user == 1) break;
      final value = visibleText(message);
      if (value != null) pieces.add(value);
    }
    return pieces.isEmpty ? null : pieces.reversed.join('\n');
  }
}
