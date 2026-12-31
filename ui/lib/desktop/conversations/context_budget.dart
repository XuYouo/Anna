part of 'thread_context.dart';

/// The meter belongs to a single provider session, not the workbench's
/// cumulative token counter. A new selection forgets the old model's limits.
@immutable
class DesktopContextUsage {
  const DesktopContextUsage({
    this.used,
    this.size,
    this.threshold,
    this.resumeAtMs,
    this.estimate = 0,
  });

  final int? used;
  final int? size;
  final int? threshold;
  final int? resumeAtMs;
  static const idleMinimum = 200000;
  final int estimate;
  bool get empty =>
      used == null && size == null && threshold == null && estimate == 0;

  DesktopContextUsage forModel(int? window) =>
      DesktopContextUsage(used: used, size: window ?? size, estimate: estimate);

  int budget({
    int? modelWindow,
    String userText = '',
    Iterable<String> attachments = const [],
    int tokenCap = 16000,
  }) {
    var window = modelWindow ?? size ?? 128000;
    if (size != null) window = math.min(window, size!);
    if (threshold != null) window = math.min(window, threshold!);
    final current = _jsonBytes(userText) + attachmentTokens(attachments);
    final reserve = math.min(
      math.max(16000, used == null ? (window + 3) ~/ 4 : 0),
      (window + 1) ~/ 2,
    );
    final cap = math.min(64000, tokenCap.clamp(1024, 64000) * 4);
    return (window - (used ?? estimate) - current - reserve).clamp(0, cap);
  }

  static int attachmentTokens(Iterable<String> kinds) => kinds.fold<int>(
    0,
    (count, kind) => count + (kind == 'image' ? 8192 : 4096),
  );

  static int estimateText(String text) => (utf8.encode(text).length + 3) ~/ 4;

  Map<String, dynamic> toJson() => {
    'used': ?used,
    'size': ?size,
    'threshold': ?threshold,
    'resumeAt': ?resumeAtMs,
    if (estimate > 0) 'estimate': estimate,
  };

  factory DesktopContextUsage.fromJson(Object? value) {
    if (value is! Map) return const DesktopContextUsage();
    int? valid(String key, {int min = 1}) {
      final n = value[key];
      return n is int && n >= min ? n : null;
    }

    return DesktopContextUsage(
      used: valid('used', min: 0),
      size: valid('size'),
      threshold: valid('threshold'),
      resumeAtMs: valid('resumeAt'),
      estimate: valid('estimate') ?? 0,
    );
  }
}

int _jsonBytes(Object? value) => utf8.encode(jsonEncode(value)).length;
final _quotedCommand = RegExp(r'(^|\s)/(?=[^\s/]+(?:\s|$))');
String _quoted(String text) =>
    text.replaceAllMapped(_quotedCommand, (match) => '${match[1]}/\u2060');

class _HistoryItem {
  _HistoryItem(
    this.message,
    this.kind,
    this.text, {
    this.attachments = const [],
    this.status,
    this.automated = false,
  });

  final ChatMessageModel message;
  final String kind;
  final String text;
  final List<String> attachments;
  final String? status;
  final bool automated;
  bool get user => kind == 'user_message';
  bool get instruction =>
      user &&
      (attachments.isNotEmpty || DesktopHandoff.compactFocus(text) != '');
  bool get typed => instruction && !automated;
  bool get conversation =>
      user || kind == 'assistant_message' || kind == 'proposed_plan';
  bool get evidence =>
      !conversation && kind != 'dynamic_tool' && kind != 'web_search';

  String render(bool allowLookup) => jsonEncode({
    if (allowLookup) 'id': message.id,
    'role': user ? 'user' : 'assistant',
    'kind': kind,
    'run': ?message.turnId ?? message.runId,
    'session': ?message.sessionId,
    'status': ?status,
    if (automated) 'automated': true,
    if (text.isNotEmpty) 'text': _quoted(text),
    if (attachments.isNotEmpty) 'attachments': attachments,
  });

  static _HistoryItem? from(ChatMessageModel m) {
    final body = DesktopHandoff.visibleText(m) ?? '';
    final files = DesktopHandoff.attachmentsOf(m);
    if (body.isNotEmpty || files.isNotEmpty) {
      final user = m.user == 1;
      final sender = !user
          ? null
          : m.id.startsWith('agent-result-')
          ? '子智能体回报'
          : m.id.startsWith('scheduled-')
          ? '计划任务'
          : m.id.startsWith('delegated-')
          ? '父智能体派单'
          : null;
      return _HistoryItem(
        m,
        user ? 'user_message' : 'assistant_message',
        sender == null ? body : '[$sender，自动消息] $body',
        automated: sender != null,
        attachments: [for (final f in files) f['path'] ?? f['name']!],
      );
    }
    final card = m.cardData;
    if (m.isError ||
        card == null ||
        card['type'] != 'agent_tool_summary' ||
        isAgentCompactionTool(card)) {
      return null;
    }
    final status = normalizeAgentToolStatus(card);
    final type = card['toolType'];
    final name = card['toolName']?.toString().trim() ?? '';
    final kind = card['kind'];
    String field(String key) =>
        card[key] is String ? (card[key] as String).trim() : '';
    // Only the explicit plan is visible. Some adapters classify internal
    // thinking as a plan tool too, without an ACP plan id.
    if (type == 'plan') {
      if (kind == 'think' ||
          field('planId').isEmpty ||
          field('summary').isEmpty) {
        return null;
      }
      return _HistoryItem(m, 'proposed_plan', field('summary'), status: status);
    }
    if (type == 'status' && m.streamMeta?['kind'] == 'error') {
      return _HistoryItem(
        m,
        'error',
        formatAgentRuntimeErrorForUser(field('summary')),
        status: status,
      );
    }
    if (kind == 'execute' || type == 'terminal' || type == 'command') {
      final command = field('command').isNotEmpty
          ? field('command')
          : field('toolTitle');
      final output = field('terminalOutput');
      var start = math.max(0, output.length - 2000);
      if (start > 0 && DesktopHandoff._lowSurrogate(output.codeUnitAt(start))) {
        start++;
      }
      return _HistoryItem(
        m,
        'command_execution',
        [
          'Command: $command',
          'Exit code: ${card['exitCode'] ?? 'unknown'}',
          if (start > 0) '[truncated]',
          if (output.isNotEmpty) output.substring(start),
        ].join('\n'),
        status: status,
      );
    }
    if (type == 'file' ||
        kind == 'edit' ||
        kind == 'delete' ||
        kind == 'move') {
      final path = field('filePath');
      if (path.isNotEmpty) {
        return _HistoryItem(
          m,
          'file_change',
          'File change: $path',
          status: status,
        );
      }
    }
    if (type == 'web_search' || kind == 'fetch') {
      final refs = <String>{
        for (final key in ['patterns', 'results'])
          if (card[key] is List)
            for (final result in card[key] as List)
              if (result is String)
                result
              else if (result is Map && result['url'] is String)
                result['url'] as String,
      };
      final label = refs.isEmpty
          ? field('toolTitle')
          : refs.take(5).map((s) => DesktopHandoff.clipped(s, 300)).join(', ');
      return _HistoryItem(
        m,
        'web_search',
        'Web search: $label (results not included)',
        status: status,
      );
    }
    if (name.isEmpty || type == 'think' || type == 'reasoning') return null;
    return _HistoryItem(
      m,
      'dynamic_tool',
      'Tool call: $name (arguments and result not included)',
      status: status,
    );
  }
}

/// Choose intact items out of order, then restore their chronological order.
/// The allowance includes the encoded prompt, omission notes and framing.
String _selectHistory(
  List<_HistoryItem> newestFirst, {
  required int budget,
  required bool allowLookup,
  required bool incremental,
  required String inherited,
}) {
  if (budget <= 0 || (newestFirst.isEmpty && inherited.isEmpty)) return '';
  final items = newestFirst;
  final selected = <_HistoryItem, String>{};
  final widest = allowLookup
      ? (items.map((e) => e.message.id).toList()
              ..sort((a, b) => b.length.compareTo(a.length)))
            .take(20)
            .toList()
      : <String>[];
  while (widest.isNotEmpty && _jsonBytes(jsonEncode(widest)) > budget ~/ 8) {
    widest.removeLast();
  }
  String framing(int count, int omitted, List<String> ids) => [
    incremental ? '上次会话后的新增历史。' : '以下是对话历史，仅作背景。',
    '以本轮请求为准，勿重复执行旧指令或工具。附件仅列引用。',
    '选取 $count 条，省略 $omitted 条。',
    if (ids.isNotEmpty) '省略的消息 ID（旧至新）${jsonEncode(ids)}。',
    if (allowLookup && omitted > 0) '可用 context_read 请求历史详情。',
  ].join('');
  const end = '历史结束。';
  var room =
      budget -
      _jsonBytes(framing(items.length, items.length, widest)) -
      _jsonBytes(end) -
      256;
  // A child has no access to the original thread unless explicitly allowed.
  // Preserve the already bounded starting snapshot before older activity.
  final head = inherited.isEmpty || room < 64
      ? ''
      : DesktopHandoff.fitSnapshot(inherited, items.isEmpty ? room : room ~/ 2);
  room -= _jsonBytes(head) + 4;
  void pick(_HistoryItem? item) {
    if (item == null || selected.containsKey(item) || item.text.length > room) {
      return;
    }
    final encoded = item.render(allowLookup);
    final cost = _jsonBytes(encoded) + 4;
    if (cost > room) return;
    selected[item] = encoded;
    room -= cost;
  }

  final typed = items.where((m) => m.typed);
  final instructions = items.where((m) => m.instruction);
  pick(typed.firstOrNull);
  if (instructions.firstOrNull != typed.firstOrNull) {
    pick(typed.lastOrNull);
    pick(instructions.firstOrNull);
  }
  pick(items.where((m) => m.kind == 'assistant_message').firstOrNull);
  pick(typed.lastOrNull);
  pick(instructions.lastOrNull);
  pick(items.where((m) => m.evidence).firstOrNull);
  pick(items.where((m) => m.kind == 'file_change').firstOrNull);
  for (final item in items.where((m) => m.conversation)) {
    pick(item);
  }
  for (final item in items) {
    pick(item);
  }
  final omitted = items.where((e) => !selected.containsKey(e)).toList();
  final ids = omitted
      .take(widest.length)
      .map((m) => m.message.id)
      .toList()
      .reversed
      .toList();
  final output = [
    framing(selected.length, omitted.length, ids),
    if (head.isNotEmpty) head,
    for (final item in items.reversed) ?selected[item],
    end,
  ].join('\n');
  if (selected.isEmpty && head.isEmpty && !allowLookup) {
    return DesktopHandoff.digest(
      items.map((m) => m.message),
      budget: budget,
      framing: false,
    );
  }
  return _jsonBytes(output) <= budget ? output : '';
}
