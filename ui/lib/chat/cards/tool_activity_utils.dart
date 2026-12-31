import 'dart:convert';

import 'package:ui/chat/cards/terminal_output_utils.dart';
import 'package:ui/l10n/legacy_text_localizer.dart';
import 'package:ui/services/agent_diff_parser.dart';

const String kAgentToolTitleField = 'toolTitle';

String resolveAgentToolTitle(Map<String, dynamic> cardData) {
  final explicit = (cardData[kAgentToolTitleField] ?? '').toString().trim();
  if (explicit.isNotEmpty) {
    return LegacyTextLocalizer.localize(explicit);
  }

  final fromArgs = _extractToolTitleFromArgs(
    (cardData['argsJson'] ?? '').toString(),
  );
  if (fromArgs.isNotEmpty) {
    return LegacyTextLocalizer.localize(fromArgs);
  }

  final summary = (cardData['summary'] ?? '').toString().trim();
  if (summary.isNotEmpty) {
    return LegacyTextLocalizer.localize(summary);
  }

  final displayName = (cardData['displayName'] ?? '工具调用').toString().trim();
  final serverName = (cardData['serverName'] ?? '').toString().trim();
  if ((cardData['toolType'] ?? '').toString() == 'mcp' &&
      serverName.isNotEmpty) {
    return '${LegacyTextLocalizer.localize(displayName)} · $serverName';
  }
  return LegacyTextLocalizer.localize(
    displayName.isEmpty ? '工具调用' : displayName,
  );
}

/// Returns the user-facing label for the tool that is currently executing.
///
/// ACP already provides the tool lifecycle and title. This is only a display
/// projection for the live UI: it must not become another status source. In
/// particular, keep the action visible even when the model emits no reasoning
/// text (which is valid for a tool-only turn).
String resolveAgentToolProgressTitle(
  Map<String, dynamic> cardData, {
  required bool isEnglish,
}) {
  final status = (cardData['status'] ?? '').toString().trim().toLowerCase();
  final title = resolveAgentToolTitle(cardData);
  // ACP pending may be streaming input. It does not prove execution or approval.
  if (status == 'pending') return title;
  if (status != 'running' && status != 'pending') {
    return title;
  }

  final toolType = (cardData['toolType'] ?? '').toString().trim().toLowerCase();
  final toolName = (cardData['toolName'] ?? '').toString().trim().toLowerCase();
  if (toolType != 'file' &&
      !toolName.contains('file_write') &&
      !toolName.contains('file_edit') &&
      !toolName.endsWith('/write') &&
      !toolName.endsWith('/edit')) {
    return title;
  }

  final titleLower = title.toLowerCase();
  final isWrite =
      toolName.contains('write') ||
      titleLower.contains('写入') ||
      titleLower.contains('write');
  final isEdit =
      toolName.contains('edit') ||
      toolName.contains('patch') ||
      titleLower.contains('编辑') ||
      titleLower.contains('修改') ||
      titleLower.contains('edit');
  final action = isWrite
      ? (isEnglish ? 'Writing file' : '正在写入文件')
      : isEdit
      ? (isEnglish ? 'Editing file' : '正在编辑文件')
      : title;
  if (action == title) {
    return action;
  }

  final fileName = _agentToolFileName(cardData);
  final actionWithTarget = fileName.isEmpty
      ? action
      : '$action${isEnglish ? ': ' : '：'}$fileName';
  return actionWithTarget;
}

String _agentToolFileName(Map<String, dynamic> cardData) {
  final directPath = (cardData['filePath'] ?? '').toString().trim();
  final argsJson = (cardData['argsJson'] ?? '').toString().trim();
  dynamic decoded;
  if (argsJson.isNotEmpty) {
    try {
      decoded = jsonDecode(argsJson);
    } catch (_) {
      decoded = null;
    }
  }
  final args = decoded is Map ? Map<String, dynamic>.from(decoded) : null;
  final path = directPath.isNotEmpty
      ? directPath
      : (args?['path'] ??
                    args?['filePath'] ??
                    args?['file_path'] ??
                    args?['filename'] ??
                    args?['fileName'])
                ?.toString()
                .trim() ??
            '';
  if (path.isEmpty) {
    return '';
  }
  final normalized = path.replaceAll('\\', '/');
  final segments = normalized.split('/').where((part) => part.isNotEmpty);
  return segments.isEmpty ? normalized : segments.last;
}

String resolveAgentToolTerminalOutput(Map<String, dynamic> cardData) {
  return TerminalOutputUtils.buildDisplayOutput(
    terminalOutput: (cardData['terminalOutput'] ?? '').toString(),
    rawResultJson: (cardData['rawResultJson'] ?? '').toString(),
    resultPreviewJson: (cardData['resultPreviewJson'] ?? '').toString(),
  );
}

String resolveAgentToolPreview(Map<String, dynamic> cardData) {
  if (isAgentToolAwaitingConfirmation(cardData)) {
    final question = (cardData['question'] ?? '').toString().trim();
    if (question.isNotEmpty) {
      return LegacyTextLocalizer.localize(question);
    }
  }
  final toolType = (cardData['toolType'] ?? '').toString();
  if (toolType == 'terminal') {
    final output = resolveAgentToolTerminalOutput(cardData).trim();
    if (output.isNotEmpty) {
      final nonEmptyLines = output
          .split('\n')
          .map((line) => line.trimRight())
          .where((line) => line.trim().isNotEmpty)
          .toList(growable: false);
      if (nonEmptyLines.isNotEmpty) {
        return nonEmptyLines.last;
      }
      return output;
    }
  }
  if (toolType == 'file') {
    final additions = _asNonNegativeInt(cardData['additions']);
    final deletions = _asNonNegativeInt(cardData['deletions']);
    final changedFiles = _asNonNegativeInt(cardData['changedFiles']);
    if (changedFiles > 0 || additions > 0 || deletions > 0) {
      final fileLabel = changedFiles <= 1
          ? LegacyTextLocalizer.localize('1 个文件')
          : LegacyTextLocalizer.localize('$changedFiles 个文件');
      return '$fileLabel · ${formatAgentDiffStat(additions: additions, deletions: deletions)}';
    }
    final filePath = (cardData['filePath'] ?? '').toString().trim();
    if (filePath.isNotEmpty) {
      return filePath;
    }
  }

  final progress = (cardData['progress'] ?? '').toString().trim();
  final summary = (cardData['summary'] ?? '').toString().trim();
  final title = resolveAgentToolTitle(cardData);
  if (progress.isNotEmpty && progress != title) {
    return LegacyTextLocalizer.localize(progress);
  }
  if (summary.isNotEmpty && summary != title) {
    return LegacyTextLocalizer.localize(summary);
  }
  return resolveAgentToolStatusLabel(cardData);
}

String resolveAgentToolStatusLabel(Map<String, dynamic> cardData) {
  final explicitStatusLabel = (cardData['statusLabel'] ?? '').toString().trim();
  if (explicitStatusLabel.isNotEmpty) {
    return LegacyTextLocalizer.localize(explicitStatusLabel);
  }
  final status = (cardData['status'] ?? 'running').toString();
  final toolType = (cardData['toolType'] ?? 'builtin').toString();
  if (status == 'timeout') {
    return LegacyTextLocalizer.localize('超时');
  }
  if (status == 'interrupted') {
    return LegacyTextLocalizer.localize('中断');
  }
  if (status == 'pending') {
    return LegacyTextLocalizer.localize('准备中');
  }
  switch (status) {
    case 'success':
      return LegacyTextLocalizer.localize('成功');
    case 'error':
      return LegacyTextLocalizer.localize('失败');
    default:
      if (isAgentToolAwaitingConfirmation(cardData)) {
        return LegacyTextLocalizer.localize('等待确认');
      }
      if (toolType == 'compaction' && status == 'running') return 'compacting';
      if (toolType == 'terminal') return LegacyTextLocalizer.localize('运行中');
      if (toolType == 'browser') return LegacyTextLocalizer.localize('浏览中');
      if (toolType == 'search') return LegacyTextLocalizer.localize('搜索中');
      if (toolType == 'image') return LegacyTextLocalizer.localize('查看中');
      if (toolType == 'mcp') return LegacyTextLocalizer.localize('响应中');
      if (toolType == 'memory') return LegacyTextLocalizer.localize('处理中');
      if (toolType == 'review') return LegacyTextLocalizer.localize('审阅中');
      return LegacyTextLocalizer.localize('执行中');
  }
}

/// ACP pending alone is not evidence of approval. Official permission requests
/// have their own request card; only recognize explicit legacy confirmation here.
bool isAgentToolAwaitingConfirmation(Map<String, dynamic> cardData) {
  final toolType = (cardData['toolType'] ?? '').toString().trim().toLowerCase();
  final status = (cardData['status'] ?? '').toString().trim().toLowerCase();
  if (toolType != 'clarify' || (status != 'running' && status != 'pending')) {
    return false;
  }
  final question = (cardData['question'] ?? '').toString().trim();
  if (question.isEmpty) return false;
  final fields = <String>[
    if (cardData['missingFields'] is Iterable)
      ...(cardData['missingFields'] as Iterable).map(
        (value) => value.toString(),
      ),
    if (cardData['missing_fields'] is Iterable)
      ...(cardData['missing_fields'] as Iterable).map(
        (value) => value.toString(),
      ),
  ];
  return fields.any(
    (field) => field.trim().toLowerCase().endsWith('confirmed'),
  );
}

String resolveAgentToolTypeLabel(Map<String, dynamic> cardData) {
  final explicitTypeLabel = (cardData['toolTypeLabel'] ?? '').toString().trim();
  if (explicitTypeLabel.isNotEmpty) {
    return LegacyTextLocalizer.localize(explicitTypeLabel);
  }
  switch ((cardData['toolType'] ?? '').toString()) {
    case 'compaction':
      return LegacyTextLocalizer.localize('上下文');
    case 'terminal':
      return LegacyTextLocalizer.localize('终端');
    case 'browser':
      return LegacyTextLocalizer.localize('浏览器');
    case 'search':
      return LegacyTextLocalizer.localize('搜索');
    case 'image':
      return LegacyTextLocalizer.localize('图像');
    case 'workspace':
      return LegacyTextLocalizer.localize('工作区');
    case 'file':
      return LegacyTextLocalizer.localize('文件');
    case 'plan':
      return LegacyTextLocalizer.localize('计划');
    case 'account':
      return LegacyTextLocalizer.localize('账户');
    case 'status':
      return LegacyTextLocalizer.localize('状态');
    case 'schedule':
      return LegacyTextLocalizer.localize('定时');
    case 'alarm':
      return LegacyTextLocalizer.localize('提醒');
    case 'calendar':
      return LegacyTextLocalizer.localize('日历');
    case 'memory':
      return LegacyTextLocalizer.localize('记忆');
    case 'skill':
      return 'Skill';
    case 'subagent':
      return LegacyTextLocalizer.localize('子任务');
    case 'review':
      return LegacyTextLocalizer.localize('审阅');
    case 'mcp':
      return 'MCP';
    default:
      return LegacyTextLocalizer.localize('工具');
  }
}

String _extractToolTitleFromArgs(String argsJson) {
  final text = argsJson.trim();
  if (text.isEmpty) {
    return '';
  }
  try {
    final decoded = jsonDecode(text);
    if (decoded is! Map) {
      return '';
    }
    final map = decoded.map((key, value) => MapEntry(key.toString(), value));
    final explicit = (map['tool_title'] ?? map['toolTitle'] ?? '')
        .toString()
        .trim();
    if (explicit.isNotEmpty) {
      return explicit;
    }
    for (final key in const <String>[
      'command',
      'cmd',
      'query',
      'q',
      'url',
      'path',
      'filePath',
      'file_path',
    ]) {
      final value = map[key]?.toString().trim() ?? '';
      if (value.isNotEmpty) {
        return _compactToolTitle(value);
      }
    }
  } catch (_) {
    return '';
  }
  return '';
}

String _compactToolTitle(String value) {
  final normalized = value
      .trim()
      .split('\n')
      .first
      .trim()
      .replaceAll(RegExp(r'\s+'), ' ');
  if (normalized.length <= 48) {
    return normalized;
  }
  return '${normalized.substring(0, 48)}...';
}

int _asNonNegativeInt(dynamic value) {
  final parsed = value is int
      ? value
      : value is num
      ? value.toInt()
      : int.tryParse(value?.toString() ?? '') ?? 0;
  return parsed < 0 ? 0 : parsed;
}
