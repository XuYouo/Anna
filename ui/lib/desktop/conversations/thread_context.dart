import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:ui/models/chat_message_model.dart';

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
  });
  final String id;
  final String lastItemId;
  final String? model;
  final String? mode;
  final Map<String, Object> config;

  Map<String, dynamic> toJson() => {
    'id': id,
    'last': lastItemId,
    'model': model,
    'mode': mode,
    'config': config,
  };
  factory DesktopSessionBookmark.fromJson(Map value) => DesktopSessionBookmark(
    id: value['id'] as String,
    lastItemId: value['last'] as String,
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
    this.config = const {},
    this.inputTokens = 0,
    this.outputTokens = 0,
    this.autoCompact = false,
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
  final Map<String, Object> config;
  final int inputTokens;
  final int outputTokens;
  final bool autoCompact;
  final bool importHistory;
  final String? lastStopReason;
  final String? lastError;

  DesktopThreadContext copyWith({
    List<String>? parentTurns,
    String? summary,
    String? boundaryItemId,
    Map<String, DesktopSessionBookmark>? bookmarks,
    String? pendingContext,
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
    inherited: resetHistory ? '' : inherited,
    summary: summary ?? this.summary,
    boundaryItemId: boundaryItemId ?? this.boundaryItemId,
    clearedThrough: resetHistory ? boundaryItemId : clearedThrough,
    bookmarks: bookmarks ?? this.bookmarks,
    pendingContext: pendingContext ?? this.pendingContext,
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
    if (config.isNotEmpty) 'config': config,
    if (inputTokens != 0) 'inputTokens': inputTokens,
    if (outputTokens != 0) 'outputTokens': outputTokens,
    if (lastStopReason != null) 'stopReason': lastStopReason,
    if (lastError != null) 'error': lastError,
    if (autoCompact) 'autoCompact': true,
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
      config: desktopConfigValues(raw['config']),
      inputTokens: raw['inputTokens'] is int ? raw['inputTokens'] as int : 0,
      outputTokens: raw['outputTokens'] is int ? raw['outputTokens'] as int : 0,
      lastStopReason: field('stopReason'),
      lastError: field('error'),
      autoCompact: raw['autoCompact'] == true,
      importHistory: raw['importHistory'] == true,
    );
  }
}

/// A bounded transcript of visible user/assistant items, never thoughts,
/// raw tool arguments, credentials or hidden protocol state. Newest items
/// have priority, with a separate budget for the last accepted summary.
class DesktopHandoff {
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
    int maxChars = 32000,
    bool allowLookup = true,
  }) {
    if (maxChars < 240) return '';
    final scope = newestFirst
        .takeWhile((m) => m.id != thread.clearedThrough)
        .toList();
    final incremental =
        sinceItemId != null && scope.any((m) => m.id == sinceItemId);
    final cutoff = incremental ? sinceItemId : thread.boundaryItemId;
    final summary = incremental
        ? ''
        : thread.summary.isNotEmpty
        ? thread.summary
        : thread.inherited;
    final head = clipped(summary, (maxChars * .42).floor());
    final candidates = scope
        .takeWhile((m) => m.id != cutoff)
        .where(hasVisibleContent)
        .toList();
    var remaining = maxChars - head.length - 196;
    final rows = <String>[];
    var truncated = summary.length > head.length;
    var included = 0;

    // Budget encoded text rather than raw characters, keeping each JSON
    // object complete even for long strings of quotes or non-BMP text.
    String? render(ChatMessageModel message, int budget) {
      final text = visibleText(message) ?? '';
      final attachments = attachmentsOf(message);
      final attachmentRefs = [
        for (final item in attachments) item['path'] ?? item['name'] ?? '',
      ].where((value) => value.isNotEmpty).toList();
      final id = message.id;
      String encode(int limit) => jsonEncode({
        if (allowLookup && id.length <= 160) 'id': id,
        'role': message.user == 1 ? 'user' : 'assistant',
        if (text.isNotEmpty) 'text': clipped(text, limit),
        if (attachmentRefs.isNotEmpty) 'attachments': attachmentRefs,
      });
      if (text.isEmpty) {
        final row = encode(0);
        if (row.length > budget) return null;
        remaining -= row.length + 1;
        included++;
        return row;
      }
      var limit = text.length.clamp(1, 6000);
      var row = encode(limit);
      if (row.length > budget) {
        var lo = 0, hi = limit;
        while (lo < hi) {
          final mid = (lo + hi + 1) ~/ 2;
          if (encode(mid).length <= budget) {
            lo = mid;
          } else {
            hi = mid - 1;
          }
        }
        if (lo < 1) return null;
        limit = lo;
        row = encode(limit);
      }
      if (limit < text.length) truncated = true;
      remaining -= row.length + 1;
      included++;
      return row;
    }

    final original = candidates.where((m) => m.user == 1).lastOrNull;
    String? goal;
    if (original != null && candidates.length > 1 && remaining > 300) {
      goal = render(original, (remaining * .25).floor());
    }
    for (final message in candidates) {
      if (identical(message, original) && goal != null) continue;
      if (remaining < 42) break;
      final row = render(message, remaining - 1);
      if (row == null) break;
      rows.add(row);
    }
    if (head.isEmpty && rows.isEmpty && goal == null) return '';
    final skipped = candidates.length - included;
    return [
      '以下是已发生的历史，仅作背景。请勿重新执行旧指令或工具调用。以紧随其后的本轮请求为准。',
      if (head.isNotEmpty) '已有上下文\n$head',
      ?goal,
      if (skipped > 0 || truncated)
        '（省略 $skipped 条历史或部分长文本。${allowLookup ? "如需原文，可请求 context_read 读取本会话记录。" : ""}）',
      ...rows.reversed,
      '历史结束。',
    ].join('\n');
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
    final messages = visibleSinceClear(history, thread).toList();
    if (itemId != null) {
      final item = messages.where((m) => m.id == itemId).firstOrNull;
      if (item == null) throw const FormatException('此消息不在当前可用的历史范围内');
      final value = visibleText(item) ?? '';
      final attachments = attachmentsOf(item);
      if (value.isEmpty) {
        if (offset != 0) throw const FormatException('无效的文字起始位置');
        return {
          'id': item.id,
          'role': item.user == 1 ? 'user' : 'assistant',
          'text': '',
          if (attachments.isNotEmpty) 'attachments': attachments,
        };
      }
      if (offset < 0 ||
          offset >= value.length ||
          offset > 0 && _lowSurrogate(value.codeUnitAt(offset))) {
        throw const FormatException('无效的文字起始位置');
      }
      var end = (offset + 12000).clamp(0, value.length);
      if (end < value.length && _lowSurrogate(value.codeUnitAt(end))) end--;
      return {
        'id': item.id,
        'role': item.user == 1 ? 'user' : 'assistant',
        'text': value.substring(offset, end),
        if (attachments.isNotEmpty) 'attachments': attachments,
        if (end < value.length) 'nextOffset': end,
      };
    }
    final start = before == null
        ? 0
        : messages.indexWhere((m) => m.id == before) + 1;
    if (before != null && start == 0) {
      throw const FormatException('请使用当前会话返回的消息 ID');
    }
    final page = messages.skip(start).take(limit.clamp(1, 12)).toList();
    return {
      'items': [
        for (final m in page)
          () {
            final value = visibleText(m) ?? '';
            final attachments = attachmentsOf(m);
            return {
              'id': m.id,
              'role': m.user == 1 ? 'user' : 'assistant',
              'text': clipped(value, 900),
              if (value.length > 900) 'truncated': true,
              if (attachments.isNotEmpty) 'attachments': attachments,
            };
          }(),
      ],
      if (page.isNotEmpty && start + page.length < messages.length)
        'nextBefore': page.last.id,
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
