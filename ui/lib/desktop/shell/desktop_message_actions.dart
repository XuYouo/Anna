import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:ui/desktop/desktop_window_chrome.dart';
import 'package:ui/desktop/conversations/thread_context.dart';
import 'package:ui/models/chat_message_model.dart';
import 'package:ui/theme/theme_context.dart';
import 'package:ui/widgets/streaming_text.dart';

/// Keeps the shared timeline row and its selection state mounted while the
/// pointer moves between the message and the actions.
class DesktopMessageActions extends StatefulWidget {
  const DesktopMessageActions({
    super.key,
    required this.message,
    required this.onQuote,
    this.onReview,
    required this.onSide,
    required this.onFork,
    required this.onRecall,
    required this.child,
  });
  final ChatMessageModel? message;
  final ValueChanged<String> onQuote;
  final VoidCallback? onReview;
  final ValueChanged<String?> onSide;
  final VoidCallback onFork;
  final VoidCallback onRecall;
  final Widget child;
  @override
  State<DesktopMessageActions> createState() => _DesktopMessageActionsState();
}

class _DesktopMessageActionsState extends State<DesktopMessageActions> {
  bool _hover = false;
  void _copy(String value) => Clipboard.setData(ClipboardData(text: value));
  @override
  Widget build(BuildContext context) {
    final message = widget.message;
    final text = message == null ? null : DesktopHandoff.visibleText(message);
    final user = message?.user == 1;
    final count = message?.content?['desktopChangedFiles'];
    final canReview =
        user && count is int && count > 0 && widget.onReview != null;
    final usage = user ? message?.turnUsage : null;
    final stats = [
      if (usage?['inputTokens'] is num) '输入 ${usage!['inputTokens']}',
      if (usage?['outputTokens'] is num) '输出 ${usage!['outputTokens']}',
    ];
    final palette = context.omniPalette;
    Widget action(
      String name,
      IconData icon,
      String label,
      VoidCallback callback,
    ) => DesktopToolbarIconButton(
      key: ValueKey('$name-${message?.id}'),
      icon: icon,
      tooltip: label,
      onPressed: callback,
      size: 26,
      iconSize: 14,
    );
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: StreamingSelectionActions(
        onCopy: _copy,
        actions: text == null
            ? const {}
            : {'引用': widget.onQuote, '侧聊': widget.onSide},
        child: Stack(
          children: [
            if (canReview || stats.isNotEmpty)
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  widget.child,
                  Padding(
                    padding: const EdgeInsets.only(right: 18, top: 2),
                    child: Wrap(
                      alignment: WrapAlignment.end,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 10,
                      runSpacing: 2,
                      children: [
                        if (stats.isNotEmpty)
                          Text(
                            '${stats.join(" · ")} tokens',
                            style: TextStyle(
                              fontSize: 11,
                              color: palette.textTertiary,
                            ),
                          ),
                        if (canReview)
                          TextButton.icon(
                            key: ValueKey('turn-files-${message!.id}'),
                            onPressed: widget.onReview,
                            icon: const Icon(LucideIcons.files, size: 13),
                            label: Text('本轮改动 · $count 个文件'),
                            style: TextButton.styleFrom(
                              foregroundColor: palette.textSecondary,
                              minimumSize: const Size(0, 24),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 5,
                              ),
                              textStyle: const TextStyle(fontSize: 11.5),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              )
            else
              widget.child,
            if (_hover && text != null)
              Positioned(
                top: user ? 2 : 5,
                left: user ? 18 : null,
                right: user ? null : 18,
                child: Material(
                  color: palette.pageBackground,
                  borderRadius: BorderRadius.circular(8),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      action(
                        'copy',
                        LucideIcons.copy,
                        '复制消息',
                        () => _copy(text),
                      ),
                      action(
                        'quote',
                        user ? LucideIcons.pencil : LucideIcons.quote,
                        user ? '复制到输入框' : '引用回复',
                        user ? widget.onRecall : () => widget.onQuote(text),
                      ),
                      action(
                        'ask-side',
                        LucideIcons.messagesSquare,
                        '从这里侧聊',
                        () => widget.onSide(null),
                      ),
                      action(
                        'fork',
                        LucideIcons.gitBranch,
                        user ? '从这里修改问题并新建分支' : '从这里新建会话分支',
                        widget.onFork,
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
