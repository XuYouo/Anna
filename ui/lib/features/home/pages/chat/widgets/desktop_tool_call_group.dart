import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:ui/features/home/pages/chat/tool_activity_utils.dart';
import 'package:ui/features/home/pages/command_overlay/widgets/cards/agent_tool_transcript.dart';
import 'package:ui/models/chat_message_model.dart';
import 'package:ui/services/agent_tool_call_parser.dart';
import 'package:ui/theme/theme_context.dart';

/// A bounded view of consecutive calls. Keep the original cards intact for
/// detail, copy and diff actions, without formatting their output per frame.
class DesktopToolCallGroup extends StatelessWidget {
  const DesktopToolCallGroup({
    super.key,
    required this.groupKey,
    required this.messages,
    required this.expanded,
    required this.onToggle,
  });

  final String groupKey;
  final List<ChatMessageModel> messages;
  final bool expanded;
  final VoidCallback onToggle;

  Map<String, dynamic> get _representative {
    Map<String, dynamic>? problem;
    for (final message in messages.reversed) {
      final card = message.cardData!;
      switch (normalizeAgentToolStatus(card)) {
        case 'running':
        case 'pending':
          return card;
        case 'error':
        case 'timeout':
        case 'interrupted':
          problem ??= card;
      }
    }
    return problem ?? messages.first.cardData!;
  }

  @override
  Widget build(BuildContext context) {
    final height = MediaQuery.textScalerOf(context).scale(13) * 1.4 + 12;
    final card = _representative;
    return Material(
      type: MaterialType.transparency,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Semantics(
            expanded: expanded,
            child: InkWell(
              key: ValueKey('agent-tool-call-group-toggle-$groupKey'),
              borderRadius: BorderRadius.circular(6),
              onTap: onToggle,
              child: SizedBox(
                height: height,
                child: _ToolLine(card: card, expanded: expanded),
              ),
            ),
          ),
          if (expanded)
            Container(
              margin: const EdgeInsets.only(left: 7, top: 4, bottom: 4),
              padding: const EdgeInsets.only(left: 15),
              decoration: BoxDecoration(
                border: Border(
                  left: BorderSide(color: context.omniPalette.borderSubtle),
                ),
              ),
              height: messages.length.clamp(1, 5) * height,
              child: SelectionArea(
                child: ListView.builder(
                  key: PageStorageKey('desktop-tool-list-$groupKey'),
                  primary: false,
                  padding: EdgeInsets.zero,
                  itemExtent: height,
                  itemCount: messages.length,
                  itemBuilder: (context, index) {
                    final item = messages[index];
                    final data = item.cardData!;
                    return InkWell(
                      key: ValueKey('desktop-tool-row-${item.id}'),
                      borderRadius: BorderRadius.circular(5),
                      onTap: () =>
                          showAgentToolDetailSheet(context, cardData: data),
                      child: _ToolLine(card: data),
                    );
                  },
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _ToolLine extends StatelessWidget {
  const _ToolLine({required this.card, this.expanded});

  final Map<String, dynamic> card;
  final bool? expanded;

  String? _command() {
    final raw = card['argsJson'];
    if (raw is! String || raw.isEmpty) return null;
    try {
      final args = jsonDecode(raw);
      if (args is Map) {
        final value = args['command'] ?? args['cmd'];
        final command = value is List ? value.join(' ') : value;
        if (command is String && command.trim().isNotEmpty) {
          return command.trim().replaceAll(RegExp(r'[\r\n]+'), ' ');
        }
      }
    } on FormatException {
      // Streaming input can be incomplete until the next tool update.
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final english = Localizations.maybeLocaleOf(context)?.languageCode == 'en';
    final palette = context.omniPalette;
    final type = isAgentCompactionTool(card)
        ? 'compaction'
        : card['toolType']?.toString() ?? '';
    final status = normalizeAgentToolStatus(card);
    final compacting = type == 'compaction' && status == 'running';
    final color = switch (status) {
      'success' => palette.textSecondary,
      'running' || 'pending' => palette.accentPrimary,
      _ => resolveAgentToolStatusColor(status),
    };
    final command = expanded == null && type == 'terminal' ? _command() : null;
    final label =
        command ?? resolveAgentToolProgressTitle(card, isEnglish: english);
    final prefix = compacting
        ? ''
        : status != 'success'
        ? '${resolveAgentToolStatusLabel({...card, 'status': status})} '
        : command == null
        ? ''
        : english
        ? 'Ran '
        : '已执行 ';
    return Row(
      children: [
        Icon(resolveAgentToolStatusIcon(status, type), size: 15, color: color),
        const SizedBox(width: 7),
        Flexible(
          child: Text(
            '$prefix$label',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: palette.textSecondary,
              fontSize: 13,
              height: 1.4,
            ),
          ),
        ),
        if (compacting) ...[
          const SizedBox(width: 8),
          Text('compacting', style: TextStyle(color: color, fontSize: 11)),
        ],
        if (expanded != null) ...[
          const SizedBox(width: 4),
          AnimatedRotation(
            turns: expanded! ? 0 : -0.25,
            duration: const Duration(milliseconds: 150),
            child: Icon(
              LucideIcons.chevronDown,
              size: 14,
              color: palette.textSecondary,
            ),
          ),
        ],
      ],
    );
  }
}
