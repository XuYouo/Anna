import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:ui/desktop/conversations/thread_context.dart';
import 'package:ui/desktop/desktop_window_chrome.dart';
import 'package:ui/features/home/pages/command_overlay/widgets/message_bubble.dart';
import 'package:ui/models/chat_message_model.dart';
import 'package:ui/theme/theme_context.dart';
import 'package:ui/widgets/streaming_text.dart';

/// DesktopSession stores PromptResponse counters on the user message. The final
/// reply belongs to the matching Agent turn, even when tool calls separate the two rows.
Map<String, Map<String, dynamic>> desktopUsageByTurn(
  List<ChatMessageModel> messages,
) => {
  for (final m in messages)
    if (m.user == 1 && m.turnUsage != null && m.id.endsWith('-user'))
      '${m.id.substring(0, m.id.length - 5)}-ai': m.turnUsage!,
};

class DesktopMessageActions extends StatelessWidget {
  const DesktopMessageActions({
    super.key,
    required this.message,
    this.promptUsage,
    this.pending = false,
    required this.onQuote,
    this.onReview,
    required this.onSide,
    required this.onFork,
    required this.onRecall,
    required this.child,
  });
  final ChatMessageModel? message;
  final Map<String, dynamic>? promptUsage;
  final bool pending;
  final ValueChanged<String> onQuote;
  final VoidCallback? onReview;
  final ValueChanged<String?> onSide;
  final VoidCallback onFork;
  final VoidCallback onRecall;
  final Widget child;

  void _copy(String value) => Clipboard.setData(ClipboardData(text: value));

  Widget _actions(ChatMessageModel item, String? text) {
    final user = item.user == 1;
    Widget action(
      String name,
      IconData icon,
      String label,
      VoidCallback callback,
    ) => DesktopToolbarIconButton(
      key: ValueKey('$name-${item.id}'),
      icon: icon,
      tooltip: label,
      onPressed: callback,
      size: 26,
      iconSize: 14,
    );
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (text != null && text.isNotEmpty)
          action('copy', LucideIcons.copy, '复制消息', () => _copy(text)),
        if (user || (text != null && text.isNotEmpty))
          action(
            'quote',
            user ? LucideIcons.pencil : LucideIcons.quote,
            user ? '复制到输入框' : '引用回复',
            user ? onRecall : () => onQuote(text!),
          ),
        action(
          'ask-side',
          LucideIcons.messagesSquare,
          '从这里侧聊',
          () => onSide(null),
        ),
        action(
          'fork',
          LucideIcons.gitBranch,
          user ? '从这里修改问题并新建分支' : '从这里新建会话分支',
          onFork,
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final item = message;
    final text = item == null ? null : DesktopHandoff.visibleText(item);
    final hasAttachments =
        item != null && DesktopHandoff.attachmentsOf(item).isNotEmpty;
    final actions =
        !pending && item != null && (text != null || (item.user == 1 && hasAttachments))
        ? _actions(item, text)
        : null;
    return StreamingSelectionActions(
      onCopy: _copy,
      actions: actions == null ? const {} : {'引用': onQuote, '侧聊': onSide},
      child: item != null && item.user == 1
          ? _userRow(context, item, actions)
          : MessageFooterScope(
              builder: (reply, input, output, details) {
                final primary = reply.id == item?.id;
                final usage = primary ? promptUsage : null;
                final tokensIn = usage?['inputTokens'] ?? input;
                final tokensOut = usage?['outputTokens'] ?? output;
                final stats = [
                  if (tokensIn is num) '输入 $tokensIn',
                  if (tokensOut is num) '输出 $tokensOut',
                ];
                if ((!primary || actions == null) &&
                    details.isEmpty &&
                    stats.isEmpty) {
                  return const SizedBox.shrink();
                }
                return _HoverActions(
                  key: ValueKey('reply-footer-${reply.id}'),
                  child: Padding(
                    padding: const EdgeInsets.only(top: 6, bottom: 4),
                    child: SizedBox(
                      width: double.infinity,
                      child: Wrap(
                        spacing: 9,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          if (primary) ?actions,
                          if (stats.isNotEmpty)
                            Text(
                              '${stats.join(" · ")} tokens',
                              style: TextStyle(
                                fontSize: 11,
                                color: context.omniPalette.textTertiary,
                              ),
                            ),
                          ...details,
                        ],
                      ),
                    ),
                  ),
                );
              },
              child: child,
            ),
    );
  }

  Widget _userRow(
    BuildContext context,
    ChatMessageModel item,
    Widget? actions,
  ) {
    final count = item.content?['desktopChangedFiles'];
    final review = count is int && count > 0 && onReview != null;
    // The bubble already leaves 16 px below its text. Reserve the remaining
    // space for the 26 px controls even before the prompt is admitted.
    final content = Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: child,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (actions == null)
          content
        else
          _HoverActions(
            content: content,
            child: Padding(
              padding: const EdgeInsets.only(right: 18),
              child: actions,
            ),
          ),
        if (review)
          Padding(
            padding: const EdgeInsets.only(right: 18, top: 2),
            child: Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                key: ValueKey('turn-files-${item.id}'),
                onPressed: onReview,
                icon: const Icon(LucideIcons.files, size: 13),
                label: Text('本轮改动 · $count 个文件'),
                style: TextButton.styleFrom(
                  foregroundColor: context.omniPalette.textSecondary,
                  minimumSize: const Size(0, 24),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  padding: const EdgeInsets.symmetric(horizontal: 5),
                  textStyle: const TextStyle(fontSize: 11.5),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Keep the hover target and timeline geometry stable while the row fades.
class _HoverActions extends StatefulWidget {
  const _HoverActions({super.key, this.content, required this.child});
  final Widget? content;
  final Widget child;

  @override
  State<_HoverActions> createState() => _HoverActionsState();
}

class _HoverActionsState extends State<_HoverActions> {
  bool _hover = false;
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final visible = _hover || _focused;
    final actions = Focus(
      canRequestFocus: false,
      onFocusChange: (value) => setState(() => _focused = value),
      child: IgnorePointer(
        ignoring: !visible,
        child: AnimatedOpacity(
          opacity: visible ? 1 : 0,
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 120),
          child: widget.child,
        ),
      ),
    );
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: widget.content == null
          ? actions
          : Stack(
              alignment: Alignment.bottomRight,
              children: [widget.content!, actions],
            ),
    );
  }
}
