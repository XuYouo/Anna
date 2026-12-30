import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:ui/features/home/pages/chat/tool_activity_utils.dart';
import 'package:ui/features/home/pages/chat/widgets/hover_reveal_chevron.dart';
import 'package:ui/features/home/pages/command_overlay/widgets/cards/agent_tool_transcript.dart';
import 'package:ui/features/home/pages/command_overlay/widgets/cards/bot_status.dart'
    show ShimmeringStatusText;
import 'package:ui/models/chat_message_model.dart';
import 'package:ui/services/agent_tool_call_parser.dart';
import 'package:ui/theme/theme_context.dart';

/// A bounded view of consecutive calls. Keep the original cards intact for
/// detail, copy and diff actions, without formatting their output per frame.
class DesktopToolCallGroup extends StatefulWidget {
  const DesktopToolCallGroup({
    super.key,
    required this.groupKey,
    required this.messages,
    required this.expanded,
    required this.onToggle,
    this.textScale = 1.0,
  });

  final String groupKey;
  final List<ChatMessageModel> messages;
  final bool expanded;
  final VoidCallback onToggle;
  final double textScale;

  @override
  State<DesktopToolCallGroup> createState() => _DesktopToolCallGroupState();
}

class _DesktopToolCallGroupState extends State<DesktopToolCallGroup> {
  static const double _kRowHorizontalPadding = 8;
  bool _headerHovered = false;
  bool _headerFocused = false;

  Map<String, dynamic> get _representative {
    Map<String, dynamic>? waiting;
    Map<String, dynamic>? problem;
    for (final message in widget.messages.reversed) {
      final card = message.cardData!;
      switch (normalizeAgentToolStatus(card)) {
        case 'running':
          if (!isAgentToolAwaitingConfirmation(card)) return card;
          waiting ??= card;
        case 'pending':
          waiting ??= card;
        case 'error':
        case 'timeout':
        case 'interrupted':
          problem ??= card;
      }
    }
    return waiting ?? problem ?? widget.messages.first.cardData!;
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final isDark = context.isDarkTheme;
    final hoverColor = palette.textPrimary.withValues(
      alpha: isDark ? 0.08 : 0.05,
    );
    final highlightColor = palette.textPrimary.withValues(
      alpha: isDark ? 0.12 : 0.08,
    );
    final height =
        MediaQuery.textScalerOf(context).scale(13 * widget.textScale) * 1.4 +
        12;
    final card = _representative;
    return Material(
      type: MaterialType.transparency,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: Semantics(
              expanded: widget.expanded,
              child: InkWell(
                key: ValueKey('agent-tool-call-group-toggle-${widget.groupKey}'),
                borderRadius: BorderRadius.circular(8),
                hoverColor: hoverColor,
                highlightColor: highlightColor,
                splashColor: hoverColor,
                onTap: widget.onToggle,
                onHover: (value) {
                  if (_headerHovered != value) {
                    setState(() => _headerHovered = value);
                  }
                },
                onFocusChange: (value) {
                  if (_headerFocused != value) {
                    setState(() => _headerFocused = value);
                  }
                },
                child: SizedBox(
                  height: height,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: _kRowHorizontalPadding,
                    ),
                    child: _ToolLine(
                      card: card,
                      expanded: widget.expanded,
                      showChevron: _headerHovered || _headerFocused,
                      textScale: widget.textScale,
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (widget.expanded)
            Container(
              margin: const EdgeInsets.only(left: 15, top: 4, bottom: 4),
              padding: const EdgeInsets.only(left: 8),
              decoration: BoxDecoration(
                border: Border(left: BorderSide(color: palette.borderSubtle)),
              ),
              height: widget.messages.length.clamp(1, 5) * height,
              child: SelectionArea(
                child: ListView.builder(
                  key: PageStorageKey('desktop-tool-list-${widget.groupKey}'),
                  primary: false,
                  padding: EdgeInsets.zero,
                  itemExtent: height,
                  itemCount: widget.messages.length,
                  itemBuilder: (context, index) {
                    final item = widget.messages[index];
                    final data = item.cardData!;
                    return Align(
                      alignment: Alignment.centerLeft,
                      child: InkWell(
                        key: ValueKey('desktop-tool-row-${item.id}'),
                        borderRadius: BorderRadius.circular(8),
                        hoverColor: hoverColor,
                        highlightColor: highlightColor,
                        splashColor: hoverColor,
                        onTap: () =>
                            showAgentToolDetailSheet(context, cardData: data),
                        child: SizedBox(
                          height: height,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: _kRowHorizontalPadding,
                            ),
                            child: _ToolLine(
                              card: data,
                              textScale: widget.textScale,
                            ),
                          ),
                        ),
                      ),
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
  const _ToolLine({
    required this.card,
    this.expanded,
    this.showChevron = false,
    this.textScale = 1.0,
  });

  final Map<String, dynamic> card;
  final bool? expanded;
  final bool showChevron;
  final double textScale;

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
    final type = card['toolType']?.toString() ?? '';
    final status = normalizeAgentToolStatus(card);
    final color = switch (status) {
      'success' => palette.textSecondary,
      'running' || 'pending' => palette.accentPrimary,
      _ => resolveAgentToolStatusColor(status),
    };
    final command = expanded == null && type == 'terminal' ? _command() : null;
    final label =
        command ?? resolveAgentToolProgressTitle(card, isEnglish: english);
    final prefix = status != 'success'
        ? '${resolveAgentToolStatusLabel({...card, 'status': status})} '
        : command == null
        ? ''
        : english
        ? 'Ran '
        : '已执行 ';
    final title = Text(
      '$prefix$label',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: palette.textSecondary,
        fontSize: 13 * textScale,
        height: 1.4,
        leadingDistribution: TextLeadingDistribution.even,
      ),
    );
    // Keep one sweep on the header, even with multiple visible running calls.
    final shimmer =
        expanded != null &&
        status == 'running' &&
        !isAgentToolAwaitingConfirmation(card) &&
        !MediaQuery.disableAnimationsOf(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Icon(resolveAgentToolStatusIcon(status, type), size: 15, color: color),
        const SizedBox(width: 7),
        Flexible(
          child: shimmer
              ? RepaintBoundary(
                  child: ShimmeringStatusText(
                    baseColor: palette.textSecondary,
                    highlightColor: palette.textPrimary,
                    child: title,
                  ),
                )
              : title,
        ),
        if (expanded != null) ...[
          const SizedBox(width: 4),
          HoverRevealChevron(
            visible: showChevron,
            child: AnimatedRotation(
              turns: expanded! ? 0 : -0.25,
              duration: const Duration(milliseconds: 150),
              child: Icon(
                LucideIcons.chevronDown,
                size: 14,
                color: palette.textSecondary,
              ),
            ),
          ),
        ],
      ],
    );
  }
}
