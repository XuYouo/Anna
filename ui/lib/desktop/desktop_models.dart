import 'dart:convert';

import 'package:flutter/widgets.dart' show StringCharacters;
import 'package:ui/desktop/conversations/thread_context.dart';

List<String> parseCliArguments(String source) {
  final result = <String>[];
  final buffer = StringBuffer();
  var hasToken = false;
  var inSingle = false;
  var inDouble = false;

  void flush() {
    if (!hasToken) return;
    result.add(buffer.toString());
    buffer.clear();
    hasToken = false;
  }

  for (var i = 0; i < source.length; i++) {
    final ch = source[i];
    if (inSingle) {
      if (ch == "'") {
        inSingle = false;
      } else {
        buffer.write(ch);
      }
      continue;
    }
    if (inDouble) {
      if (ch == '"') {
        inDouble = false;
      } else if (ch == '\\' && i + 1 < source.length) {
        final next = source[i + 1];
        if (next == '"' || next == '\\' || next == '\$') {
          buffer.write(next);
          i += 1;
        } else if (next == 'n') {
          buffer.write('\n');
          i += 1;
        } else if (next == 't') {
          buffer.write('\t');
          i += 1;
        } else {
          buffer.write(ch);
        }
      } else {
        buffer.write(ch);
      }
      continue;
    }

    if (ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r') {
      flush();
      continue;
    }
    hasToken = true;
    if (ch == "'") {
      inSingle = true;
    } else if (ch == '"') {
      inDouble = true;
    } else if (ch == '\\' && i + 1 < source.length) {
      i += 1;
      buffer.write(source[i]);
    } else {
      buffer.write(ch);
    }
  }
  if (inSingle || inDouble) {
    throw const FormatException('启动参数中存在未闭合的引号');
  }
  flush();
  return result;
}

String formatCliArguments(List<String> args) {
  return args
      .map((arg) {
        if (arg.isEmpty) return '""';
        final needsQuotes =
            arg.contains(RegExp(r'\s')) ||
            arg.contains('"') ||
            arg.contains("'") ||
            arg.contains('\\');
        if (!needsQuotes) return arg;
        final escaped = arg.replaceAll('\\', '\\\\').replaceAll('"', '\\"');
        return '"$escaped"';
      })
      .join(' ');
}

String normalizeDesktopPath(String path) {
  final trimmed = path.trim();
  if (trimmed.isEmpty || trimmed == '/') return trimmed == '/' ? '/' : '';
  var result = trimmed.replaceAll('\\', '/');
  while (result.length > 1 && result.endsWith('/')) {
    result = result.substring(0, result.length - 1);
  }
  return result;
}

String desktopFileName(String path) {
  final normalized = path.replaceAll('\\', '/');
  final segments = normalized.split('/').where((s) => s.isNotEmpty).toList();
  return segments.isEmpty ? path : segments.last;
}

/// Official npm installations use the package entry point instead of the
/// bundled launcher name. Match the full package path, never an arbitrary
/// script with the same filename.
String desktopAdapterName(String executable) {
  for (final name in const ['codex-acp', 'claude-agent-acp']) {
    if (executable.endsWith(
      '/node_modules/@agentclientprotocol/$name/dist/index.js',
    )) {
      return name;
    }
  }
  return desktopFileName(executable);
}

String desktopProjectDisplayName(String cwd) {
  final name = desktopFileName(cwd).trim();
  return name.isEmpty ? cwd : name;
}

String desktopShortCwd(String cwd, {int maxLength = 44}) {
  final normalized = normalizeDesktopPath(cwd);
  if (normalized.length <= maxLength) return normalized;
  final segments = normalized.split('/').where((s) => s.isNotEmpty).toList();
  if (segments.length >= 2) {
    final tail = segments.sublist(segments.length - 2).join('/');
    if (tail.length <= maxLength) return '…/$tail';
  }
  return '…${normalized.substring(normalized.length - maxLength + 1)}';
}

String conversationTitleFromPrompt(String prompt, {int maxLength = 28}) {
  final compact = prompt.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (compact.isEmpty) return '新会话';
  if (compact.length <= maxLength) return compact;
  final prefix = compact.characters.take(maxLength).toString();
  return prefix.length < compact.length ? '$prefix…' : prefix;
}

class AgentCliPreset {
  final String id;
  final String name;
  final String description;
  final String executable;
  final List<String> args;
  final String monogram;
  final bool builtIn;

  /// Non-sensitive, public feature flags published with a registry entry.
  final Map<String, String> registryFlags;
  final String configHome;

  String get brandId => switch (desktopAdapterName(executable)) {
    'codex-acp' => 'codex',
    'claude-agent-acp' => 'claude-code',
    _ => id,
  };

  String? get homeVariable => switch (desktopAdapterName(executable)) {
    'codex-acp' => 'CODEX_HOME',
    'claude-agent-acp' => 'CLAUDE_CONFIG_DIR',
    _ => null,
  };

  Map<String, String> get launchEnvironment => {
    ...registryFlags,
    if (homeVariable != null && configHome.isNotEmpty)
      homeVariable!: configHome,
  };

  AgentCliPreset withOverrides(Map<String, dynamic>? settings) {
    if (settings == null) return this;
    final command = settings['executable']?.toString().trim() ?? '';
    final nameOverride = settings['name']?.toString().trim() ?? '';
    final arguments = settings['args'];
    return copyWith(
      executable: command.isEmpty ? executable : command,
      name: nameOverride.isEmpty ? name : nameOverride,
      args: arguments is List ? arguments.whereType<String>().toList() : args,
      configHome: settings['configHome']?.toString().trim(),
    );
  }

  const AgentCliPreset({
    required this.id,
    required this.name,
    required this.executable,
    this.args = const <String>[],
    this.description = '',
    this.monogram = 'AI',
    this.builtIn = false,
    this.registryFlags = const {},
    this.configHome = '',
  });

  String get shortCommandLabel {
    final exe = executable.trim();
    final base = exe.isEmpty ? 'CLI' : desktopFileName(exe);
    return args.isEmpty ? base : '$base ${args.take(2).join(' ')}';
  }

  AgentCliPreset copyWith({
    String? id,
    String? name,
    String? description,
    String? executable,
    List<String>? args,
    String? monogram,
    bool? builtIn,
    String? configHome,
  }) {
    return AgentCliPreset(
      id: id ?? this.id,
      name: name ?? this.name,
      description: description ?? this.description,
      executable: executable ?? this.executable,
      args: args != null ? List<String>.unmodifiable(args) : this.args,
      monogram: monogram ?? this.monogram,
      builtIn: builtIn ?? this.builtIn,
      configHome:
          configHome ??
          (executable == null || executable == this.executable
              ? this.configHome
              : ''),
      registryFlags: executable == null || executable == this.executable
          ? registryFlags
          : const {},
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'name': name,
    'description': description,
    'executable': executable,
    'args': args,
    'monogram': monogram,
    'builtIn': builtIn,
    if (registryFlags.isNotEmpty) 'registryFlags': registryFlags,
    if (configHome.isNotEmpty) 'configHome': configHome,
  };

  factory AgentCliPreset.fromJson(Map<String, dynamic> json) {
    final rawArgs = json['args'];
    return AgentCliPreset(
      id: (json['id'] ?? '').toString(),
      name: (json['name'] ?? 'Agent').toString(),
      description: (json['description'] ?? '').toString(),
      executable: (json['executable'] ?? '').toString(),
      args: rawArgs is List
          ? List<String>.unmodifiable(rawArgs.map((e) => e.toString()))
          : const <String>[],
      monogram: (json['monogram'] ?? 'AI').toString(),
      builtIn: json['builtIn'] as bool? ?? false,
      configHome: json['configHome']?.toString().trim() ?? '',
      registryFlags: json['registryFlags'] is Map
          ? Map<String, String>.from(json['registryFlags'])
          : const {},
    );
  }
}

const List<AgentCliPreset> kDefaultAgentCliPresets = <AgentCliPreset>[
  AgentCliPreset(
    id: 'claude-code',
    name: 'Claude Code',
    description: '通过 claude-agent-acp 连接 Claude Code',
    executable: 'claude-agent-acp',
    args: <String>[],
    monogram: 'CC',
    builtIn: true,
  ),
  AgentCliPreset(
    id: 'codex',
    name: 'Codex',
    description: '通过 codex-acp 连接 OpenAI Codex',
    executable: 'codex-acp',
    args: <String>[],
    monogram: 'CX',
    builtIn: true,
  ),
  AgentCliPreset(
    id: 'kimi-code',
    name: 'Kimi Code',
    description: 'kimi acp',
    executable: 'kimi',
    args: <String>['acp'],
    monogram: 'KM',
    builtIn: true,
  ),
  AgentCliPreset(
    id: 'opencode',
    name: 'OpenCode',
    description: 'opencode acp',
    executable: 'opencode',
    args: <String>['acp'],
    monogram: 'OC',
    builtIn: true,
  ),
  AgentCliPreset(
    id: 'gemini-cli',
    name: 'Gemini CLI',
    description: 'gemini --experimental-acp',
    executable: 'gemini',
    args: <String>['--experimental-acp'],
    monogram: 'GM',
    builtIn: true,
  ),
  AgentCliPreset(
    id: 'qwen-code',
    name: 'Qwen Code',
    description: 'qwen --acp',
    executable: 'qwen',
    args: <String>['--acp'],
    monogram: 'QW',
    builtIn: true,
  ),
];

class DesktopProjectGroup {
  final String cwd;
  final String name;
  final bool collapsed;
  final int createdAt;

  const DesktopProjectGroup({
    required this.cwd,
    required this.name,
    this.collapsed = false,
    required this.createdAt,
  });

  factory DesktopProjectGroup.create(String rawCwd, {String? customName}) {
    final cwd = normalizeDesktopPath(rawCwd);
    final now = DateTime.now().millisecondsSinceEpoch;
    return DesktopProjectGroup(
      cwd: cwd,
      name: (customName == null || customName.trim().isEmpty)
          ? desktopProjectDisplayName(cwd)
          : customName.trim(),
      createdAt: now,
    );
  }

  DesktopProjectGroup copyWith({String? name, bool? collapsed}) {
    return DesktopProjectGroup(
      cwd: cwd,
      name: name ?? this.name,
      collapsed: collapsed ?? this.collapsed,
      createdAt: createdAt,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'cwd': cwd,
    'name': name,
    'collapsed': collapsed,
    'createdAt': createdAt,
  };

  factory DesktopProjectGroup.fromJson(Map<String, dynamic> json) {
    final cwd = (json['cwd'] ?? '').toString();
    return DesktopProjectGroup(
      cwd: cwd,
      name: (json['name'] ?? desktopProjectDisplayName(cwd)).toString(),
      collapsed: json['collapsed'] as bool? ?? false,
      createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
    );
  }
}

enum DesktopPermissionPolicy {
  ask('逐次确认'),
  edits('允许项目内编辑'),
  allow('自动批准工具');

  const DesktopPermissionPolicy(this.label);
  final String label;
}

class DesktopConversationRecord {
  final String id;

  /// A managed working directory belongs to this conversation, not a project.
  final bool projectless;
  final String cwd;
  final String title;

  /// Only an untitled new conversation delegates its name to the session
  /// that admitted the first message. A manual rename revokes ownership.
  final bool autoTitle;
  final String? titleSessionId;
  final String presetId;
  final String executable;
  final List<String> args;
  final String? sessionId;
  final String? modelId;
  final String? modeId;
  final bool pinned;
  final bool archived;
  final int createdAt;
  final int updatedAt;
  final String lastPreview;
  final DesktopThreadContext thread;
  final DesktopPermissionPolicy permissionPolicy;
  final bool? canResume;

  const DesktopConversationRecord({
    required this.id,
    this.projectless = false,
    required this.cwd,
    required this.title,
    this.autoTitle = false,
    this.titleSessionId,
    required this.presetId,
    required this.executable,
    this.args = const <String>[],
    this.sessionId,
    this.modelId,
    this.modeId,
    this.pinned = false,
    this.archived = false,
    required this.createdAt,
    required this.updatedAt,
    this.lastPreview = '',
    this.thread = const DesktopThreadContext(),
    this.permissionPolicy = DesktopPermissionPolicy.ask,
    this.canResume,
  });

  bool get hasResumableSession =>
      sessionId != null && sessionId!.trim().isNotEmpty;

  DesktopConversationRecord copyWith({
    String? cwd,
    bool? projectless,
    String? title,
    bool? autoTitle,
    String? titleSessionId,
    String? presetId,
    String? executable,
    List<String>? args,
    String? sessionId,
    bool clearSessionId = false,
    String? modelId,
    bool clearModelId = false,
    String? modeId,
    bool clearModeId = false,
    bool? pinned,
    bool? archived,
    int? updatedAt,
    String? lastPreview,
    DesktopThreadContext? thread,
    DesktopPermissionPolicy? permissionPolicy,
    bool? canResume,
  }) {
    // Session IDs are local to each provider. Once the initial session is
    // replaced, no subsequent session may claim the conversation title.
    final nextSessionId = clearSessionId ? null : (sessionId ?? this.sessionId);
    final keepAutoTitle =
        (autoTitle ?? this.autoTitle) &&
        (this.titleSessionId == null ||
            (nextSessionId == this.titleSessionId &&
                (presetId ?? this.presetId) == this.presetId));
    return DesktopConversationRecord(
      id: id,
      projectless: projectless ?? this.projectless,
      cwd: cwd ?? this.cwd,
      title: title ?? this.title,
      autoTitle: keepAutoTitle,
      titleSessionId: keepAutoTitle
          ? titleSessionId ?? this.titleSessionId
          : null,
      presetId: presetId ?? this.presetId,
      executable: executable ?? this.executable,
      args: args != null ? List<String>.unmodifiable(args) : this.args,
      sessionId: nextSessionId,
      modelId: clearModelId ? null : (modelId ?? this.modelId),
      modeId: clearModeId ? null : (modeId ?? this.modeId),
      pinned: pinned ?? this.pinned,
      archived: archived ?? this.archived,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      lastPreview: lastPreview ?? this.lastPreview,
      thread: thread ?? this.thread,
      permissionPolicy: permissionPolicy ?? this.permissionPolicy,
      canResume: clearSessionId ? null : canResume ?? this.canResume,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'cwd': cwd,
    if (projectless) 'projectless': true,
    'title': title,
    'autoTitle': autoTitle,
    if (titleSessionId != null) 'titleSessionId': titleSessionId,
    'presetId': presetId,
    'executable': executable,
    'args': args,
    'sessionId': sessionId,
    'modelId': modelId,
    'modeId': modeId,
    'pinned': pinned,
    'archived': archived,
    'createdAt': createdAt,
    'updatedAt': updatedAt,
    'lastPreview': lastPreview,
    'thread': thread.toJson(),
    'permissionPolicy': permissionPolicy.name,
    if (canResume != null) 'canResume': canResume,
  };

  factory DesktopConversationRecord.fromJson(Map<String, dynamic> json) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final rawArgs = json['args'];
    String? nullableString(dynamic value) {
      final text = value?.toString().trim() ?? '';
      return text.isEmpty ? null : text;
    }

    return DesktopConversationRecord(
      id: (json['id'] ?? '').toString(),
      projectless: json['projectless'] == true,
      cwd: normalizeDesktopPath((json['cwd'] ?? '').toString()),
      title: (json['title'] ?? '新会话').toString(),
      autoTitle:
          json['autoTitle'] as bool? ??
          (const {'新会话', '未命名会话'}.contains(json['title']) &&
              nullableString(json['lastPreview']) == null &&
              nullableString(json['sessionId']) == null),
      titleSessionId: nullableString(json['titleSessionId']),
      presetId: (json['presetId'] ?? '').toString(),
      executable: (json['executable'] ?? '').toString(),
      args: rawArgs is List
          ? List<String>.unmodifiable(rawArgs.map((e) => e.toString()))
          : const <String>[],
      sessionId: nullableString(json['sessionId']),
      modelId: nullableString(json['modelId']),
      modeId: nullableString(json['modeId']),
      pinned: json['pinned'] as bool? ?? false,
      archived: json['archived'] as bool? ?? false,
      createdAt: (json['createdAt'] as num?)?.toInt() ?? now,
      updatedAt: (json['updatedAt'] as num?)?.toInt() ?? now,
      lastPreview: (json['lastPreview'] ?? '').toString(),
      thread: DesktopThreadContext.fromJson(json['thread']),
      permissionPolicy:
          DesktopPermissionPolicy.values
              .where((p) => p.name == json['permissionPolicy'])
              .firstOrNull ??
          DesktopPermissionPolicy.ask,
      canResume: json['canResume'] as bool?,
    );
  }
}

enum DesktopAttachmentKind { image, file, directory }

class DesktopAttachment {
  final String path;
  final String name;
  final int? size;
  final DesktopAttachmentKind kind;

  const DesktopAttachment({
    required this.path,
    required this.name,
    this.size,
    this.kind = DesktopAttachmentKind.file,
  });

  factory DesktopAttachment.fromPath(String rawPath, {int? size}) {
    final path = normalizeDesktopPath(rawPath);
    final ext = _extensionOf(desktopFileName(path)).toLowerCase();
    const imageExts = <String>{
      'png',
      'jpg',
      'jpeg',
      'gif',
      'webp',
      'bmp',
      'svg',
      'heic',
      'tif',
      'tiff',
      'icns',
    };
    return DesktopAttachment(
      path: path,
      name: desktopFileName(path),
      size: size,
      kind: imageExts.contains(ext)
          ? DesktopAttachmentKind.image
          : DesktopAttachmentKind.file,
    );
  }

  static String _extensionOf(String filename) {
    final index = filename.lastIndexOf('.');
    if (index <= 0 || index == filename.length - 1) return '';
    return filename.substring(index + 1);
  }

  String get sizeLabel {
    final value = size;
    if (value == null || value < 0) return '';
    if (value < 1024) return '$value B';
    if (value < 1024 * 1024) return '${(value / 1024).toStringAsFixed(1)} KB';
    return '${(value / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'path': path,
    'name': name,
    'size': size,
    'kind': kind.name,
  };

  factory DesktopAttachment.fromJson(Map<String, dynamic> json) {
    final kindName = (json['kind'] ?? 'file').toString();
    return DesktopAttachment(
      path: (json['path'] ?? '').toString(),
      name: (json['name'] ?? desktopFileName((json['path'] ?? '').toString()))
          .toString(),
      size: (json['size'] as num?)?.toInt(),
      kind: DesktopAttachmentKind.values.firstWhere(
        (e) => e.name == kindName,
        orElse: () => DesktopAttachmentKind.file,
      ),
    );
  }
}

String desktopAttachmentSummary(List<DesktopAttachment> attachments) {
  if (attachments.isEmpty) return '';
  if (attachments.length == 1) return attachments.first.name;
  return '${attachments.first.name} 等 ${attachments.length} 个附件';
}

/// Strips the legacy path footer appended to older persisted user messages
/// before desktop prompts switched exclusively to ACP ContentBlocks.
String stripLegacyAttachmentPathSuffix(
  String text,
  List<DesktopAttachment> attachments,
) {
  if (attachments.isEmpty || !text.contains('附件文件路径：')) return text;
  final buffer = StringBuffer('附件文件路径：\n');
  for (final attachment in attachments) {
    buffer.writeln('- ${attachment.path}');
  }
  final suffix = buffer.toString().trimRight();
  if (!text.endsWith(suffix)) return text;
  return text.substring(0, text.length - suffix.length).trimRight();
}

class DesktopChoiceOption {
  final String id;
  final String label;
  final String? description;

  const DesktopChoiceOption({
    required this.id,
    required this.label,
    this.description,
  });
}

class DesktopApprovalChoice {
  final String optionId;
  final String label;
  final String kind;
  final String? description;

  const DesktopApprovalChoice({
    required this.optionId,
    required this.label,
    this.kind = '',
    this.description,
  });

  bool get isApproveKind =>
      kind == 'allow_once' ||
      kind == 'allow_always' ||
      kind.startsWith('allow') ||
      kind == 'approve';
}

class DesktopApprovalData {
  final String title;
  final String detail;
  final String requestId;
  final List<DesktopApprovalChoice> options;
  final String status;
  final String kind;

  const DesktopApprovalData({
    required this.title,
    required this.detail,
    required this.requestId,
    required this.options,
    this.status = 'pending',
    this.kind = 'approval',
  });

  bool get isPending => status == 'pending';

  static DesktopApprovalData? fromDynamic(Object? raw) {
    if (raw == null) return null;
    Map<String, dynamic>? map;
    if (raw is Map) {
      map = raw.map((key, value) => MapEntry(key.toString(), value));
    } else {
      try {
        final encoded = jsonEncode(raw);
        final decoded = jsonDecode(encoded);
        if (decoded is Map) {
          map = decoded.map((key, value) => MapEntry(key.toString(), value));
        }
      } catch (_) {
        return null;
      }
    }
    if (map == null) return null;

    // Some ACP payloads wrap params under request/params.
    Map<String, dynamic> effective = map;
    for (final wrapper in const <String>['params', 'request']) {
      final nested = map[wrapper];
      if (nested is Map) {
        effective = <String, dynamic>{
          ...map,
          ...nested.map((key, value) => MapEntry(key.toString(), value)),
        };
      }
    }

    Map<String, dynamic>? decodeMap(dynamic value) {
      if (value is Map) {
        return value.map((key, v) => MapEntry(key.toString(), v));
      }
      if (value is String && value.trim().startsWith('{')) {
        try {
          final decoded = jsonDecode(value);
          if (decoded is Map) {
            return decoded.map((key, v) => MapEntry(key.toString(), v));
          }
        } catch (_) {}
      }
      return null;
    }

    final rawParams =
        decodeMap(effective['rawParamsJson']) ??
        decodeMap(effective['rawParams']);
    final merged = <String, dynamic>{...?rawParams, ...effective};

    final toolCall = merged['toolCall'] is Map
        ? (merged['toolCall'] as Map).cast<String, dynamic>()
        : null;
    final title = _firstNonEmpty(<dynamic>[
      effective['title'],
      merged['title'],
      toolCall?['title'],
      merged['summary'],
    ], fallback: '需要你的审批');
    final detail = _firstNonEmpty(<dynamic>[
      effective['detail'],
      merged['detail'],
      merged['description'],
      merged['command'],
      toolCall?['command'],
      if (merged['rawInput'] != null) _safePreview(merged['rawInput']),
    ], fallback: '');

    final requestId = _firstNonEmpty(<dynamic>[
      effective['requestId'],
      merged['requestId'],
      merged['id'],
    ], fallback: '');

    dynamic optionsSource =
        effective['options'] ??
        effective['availableOptions'] ??
        merged['options'] ??
        merged['choices'];
    if (optionsSource is Map) {
      optionsSource = optionsSource.values.toList();
    }

    final options = <DesktopApprovalChoice>[];
    final seen = <String>{};
    if (optionsSource is List) {
      for (final item in optionsSource) {
        String optionId = '';
        String label = '';
        String kind = '';
        String? description;
        if (item is String || item is num) {
          optionId = item.toString();
          label = optionId;
        } else if (item is Map) {
          final m = item.map((key, v) => MapEntry(key.toString(), v));
          optionId = _firstNonEmpty(<dynamic>[
            m['optionId'],
            m['option_id'],
            m['value'],
            m['id'],
          ], fallback: '');
          label = _firstNonEmpty(<dynamic>[
            m['name'],
            m['label'],
            m['title'],
            m['value'],
            optionId,
          ], fallback: optionId);
          kind = (m['kind'] ?? '').toString();
          description = m['description']?.toString();
        }
        if (optionId.isEmpty || !seen.add(optionId)) continue;
        options.add(
          DesktopApprovalChoice(
            optionId: optionId,
            label: label.isEmpty ? optionId : label,
            kind: kind,
            description: description,
          ),
        );
      }
    }

    if (options.isEmpty && optionsSource != null) return null;
    if (effective.isEmpty && rawParams == null) return null;
    // Avoid treating unrelated non-permission maps as pending requests.
    final status = (effective['status'] ?? merged['status'] ?? 'pending')
        .toString()
        .trim()
        .toLowerCase();
    final kind =
        (effective['requestKind'] ??
                effective['kind'] ??
                merged['kind'] ??
                'approval')
            .toString();
    return DesktopApprovalData(
      title: title,
      detail: detail,
      requestId: requestId,
      options: options,
      status: status,
      kind: kind,
    );
  }

  static String _safePreview(Object? value) {
    try {
      final text = value is String ? value : jsonEncode(value);
      return text.length > 1200 ? '${text.substring(0, 1200)}…' : text;
    } catch (_) {
      return value?.toString() ?? '';
    }
  }

  static String _firstNonEmpty(
    List<dynamic> values, {
    required String fallback,
  }) {
    for (final value in values) {
      final text = value?.toString().trim() ?? '';
      if (text.isNotEmpty && text != 'null') return text;
    }
    return fallback;
  }
}

DesktopApprovalData? permissionFromRequestCard(Map<String, dynamic>? card) {
  if (card == null) return null;
  return DesktopApprovalData.fromDynamic(card);
}

typedef DesktopPickExecutableFn = Future<String?> Function();

class DesktopCliProbeResult {
  final String presetId;
  final String presetName;
  final String executable;
  final String? resolvedPath;

  /// Whether the executable exists on this machine (安装状态).
  final bool installed;

  /// Whether the executable passed a basic launch/version probe (可用状态).
  final bool usable;
  final String? version;
  final String message;
  final String? installCommand;
  final String? baseCliInstalledPath;
  final int checkedAt;

  /// Compatibility alias for whether local executable check passed.
  bool get available => usable;

  const DesktopCliProbeResult({
    required this.presetId,
    required this.presetName,
    required this.executable,
    this.resolvedPath,
    required this.installed,
    required this.usable,
    this.version,
    required this.message,
    this.installCommand,
    this.baseCliInstalledPath,
    required this.checkedAt,
  });

  DesktopCliProbeResult copyWith({
    String? executable,
    String? resolvedPath,
    bool clearResolvedPath = false,
    bool? installed,
    bool? usable,
    String? version,
    String? message,
    String? installCommand,
    String? baseCliInstalledPath,
    int? checkedAt,
  }) {
    return DesktopCliProbeResult(
      presetId: presetId,
      presetName: presetName,
      executable: executable ?? this.executable,
      resolvedPath: clearResolvedPath
          ? null
          : (resolvedPath ?? this.resolvedPath),
      installed: installed ?? this.installed,
      usable: usable ?? this.usable,
      version: version ?? this.version,
      message: message ?? this.message,
      installCommand: installCommand ?? this.installCommand,
      baseCliInstalledPath: baseCliInstalledPath ?? this.baseCliInstalledPath,
      checkedAt: checkedAt ?? this.checkedAt,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'presetId': presetId,
    'presetName': presetName,
    'executable': executable,
    'resolvedPath': resolvedPath,
    'installed': installed,
    'usable': usable,
    'version': version,
    'message': message,
    'installCommand': installCommand,
    'baseCliInstalledPath': baseCliInstalledPath,
    'checkedAt': checkedAt,
  };

  factory DesktopCliProbeResult.fromJson(Map<String, dynamic> json) {
    String? str(dynamic value) {
      final text = value?.toString().trim() ?? '';
      return text.isEmpty ? null : text;
    }

    final legacyAvailable = json['available'] as bool? ?? false;
    final usable = json['usable'] as bool? ?? legacyAvailable;
    final installed =
        json['installed'] as bool? ?? (json['resolvedPath'] != null || usable);

    return DesktopCliProbeResult(
      presetId: (json['presetId'] ?? '').toString(),
      presetName: (json['presetName'] ?? '').toString(),
      executable: (json['executable'] ?? '').toString(),
      resolvedPath: str(json['resolvedPath']),
      installed: installed,
      usable: usable,
      version: str(json['version']),
      message: (json['message'] ?? '').toString(),
      installCommand: str(json['installCommand']),
      baseCliInstalledPath: str(json['baseCliInstalledPath']),
      checkedAt: (json['checkedAt'] as num?)?.toInt() ?? 0,
    );
  }
}

class DesktopCliInstallMetadata {
  final String installCommand;
  final String? baseCliCommand;

  const DesktopCliInstallMetadata({
    required this.installCommand,
    this.baseCliCommand,
  });
}

const Map<String, DesktopCliInstallMetadata> kDesktopCliInstallMetadata =
    <String, DesktopCliInstallMetadata>{
      'claude-code': DesktopCliInstallMetadata(
        installCommand: 'npm install -g @anthropic-ai/claude-code',
        baseCliCommand: 'claude',
      ),
      'codex': DesktopCliInstallMetadata(
        installCommand: 'npm install -g @openai/codex',
        baseCliCommand: 'codex',
      ),
      'opencode': DesktopCliInstallMetadata(
        installCommand: 'npm install -g opencode-ai',
      ),
      'kimi-code': DesktopCliInstallMetadata(
        installCommand: 'npm install -g @moonshot-ai/kimi-code',
      ),
      'gemini-cli': DesktopCliInstallMetadata(
        installCommand: 'npm install -g @google/gemini-cli',
      ),
      'qwen-code': DesktopCliInstallMetadata(
        installCommand: 'npm install -g @qwen-code/qwen-code',
      ),
    };
