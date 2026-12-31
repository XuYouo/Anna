import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:ui/desktop/desktop_window_chrome.dart';
import 'package:ui/features/home/pages/chat/widgets/chat_widgets.dart';
import 'package:ui/theme/theme_context.dart';
import 'package:ui/widgets/flclash/popup.dart';
import 'package:ui/widgets/glass_popup.dart';
import 'package:ui/widgets/omni_menu.dart';

/// Descriptor for an existing side chat listed inside the chat header's `...`
/// overflow menu.
class DesktopHeaderSideChatItem {
  const DesktopHeaderSideChatItem({
    required this.id,
    required this.title,
    required this.active,
    required this.busy,
    required this.waitingPermission,
    required this.onSelected,
  });

  final String id;
  final String title;
  final bool active;
  final bool busy;
  final bool waitingPermission;
  final VoidCallback onSelected;
}

/// Full-width integrated desktop top bar for the right-side chat column.
///
/// Matches the sidebar and workspace panel's 44pt window titlebar horizon,
/// leaves macOS traffic-light clearance only when the left sidebar is hidden,
/// and uses pointer-proportioned flat hover buttons instead of touch-sized
/// floating circular pills.
class DesktopChatHeader extends StatelessWidget {
  const DesktopChatHeader({
    super.key,
    required this.title,
    this.showMenuButton = false,
    this.showSidebarExpandButton = false,
    this.showTrafficLightInset = false,
    this.workspacePaneVisible = false,
    this.onMenuTap,
    this.onConversationPaneTap,
    this.onWorkspacePaneTap,
    this.onNewConversation,
    this.onSchedules,
    this.actions = const <ChatAppBarAction>[],
    this.sideChats = const <DesktopHeaderSideChatItem>[],
  });

  final String? title;
  final bool showMenuButton;
  final bool showSidebarExpandButton;
  final bool showTrafficLightInset;
  final bool workspacePaneVisible;
  final VoidCallback? onMenuTap;
  final VoidCallback? onConversationPaneTap;
  final VoidCallback? onWorkspacePaneTap;
  final VoidCallback? onNewConversation;
  final VoidCallback? onSchedules;
  final List<ChatAppBarAction> actions;
  final List<DesktopHeaderSideChatItem> sideChats;

  bool get _hasOverflowItems => actions.isNotEmpty || sideChats.isNotEmpty;

  Future<void> _openActionsMenu(BuildContext anchorContext) async {
    if (!_hasOverflowItems) return;
    final items = actions;
    final chats = sideChats;
    final tapTarget = glassPopupAnchorFromContext(anchorContext);
    if (tapTarget == null) return;
    final palette = anchorContext.omniPalette;
    final selected = await showOmniMenu<String>(
      context: anchorContext,
      sourceContext: anchorContext,
      anchor: tapTarget,
      width: chats.isNotEmpty ? 248 : 224,
      requestFocus: true,
      items: [
        for (var index = 0; index < items.length; index++)
          OmniPopupMenuItem<String>(
            value: 'action:$index',
            child: Row(
              children: [
                Icon(items[index].icon, size: 17),
                const SizedBox(width: OmniMenuStyle.iconGap),
                Expanded(child: Text(items[index].label)),
              ],
            ),
          ),
        if (chats.isNotEmpty) ...[
          if (items.isNotEmpty) const PopupMenuDivider(height: 8),
          PopupMenuItem<String>(
            enabled: false,
            height: 26,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Text(
              '侧聊 (${chats.length})',
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w500,
                color: palette.textTertiary,
              ),
            ),
          ),
          for (final chat in chats)
            OmniPopupMenuItem<String>(
              key: ValueKey('header-side-chat-${chat.id}'),
              value: 'side:${chat.id}',
              selected: chat.active,
              child: Row(
                children: [
                  if (chat.waitingPermission)
                    const Icon(LucideIcons.shieldAlert, size: 15)
                  else if (chat.busy)
                    const SizedBox.square(
                      dimension: 13,
                      child: CircularProgressIndicator(strokeWidth: 1.6),
                    )
                  else
                    const Icon(LucideIcons.messagesSquare, size: 15),
                  const SizedBox(width: OmniMenuStyle.iconGap),
                  Expanded(
                    child: Text(
                      chat.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (chat.active) ...[
                    const SizedBox(width: 6),
                    const Icon(LucideIcons.check, size: 14),
                  ],
                ],
              ),
            ),
        ],
      ],
    );
    if (selected == null || !anchorContext.mounted) return;
    if (selected.startsWith('action:')) {
      final index = int.tryParse(selected.substring('action:'.length));
      if (index != null && index >= 0 && index < items.length) {
        await items[index].onSelected(anchorContext);
      }
      return;
    }
    if (selected.startsWith('side:')) {
      final id = selected.substring('side:'.length);
      for (final chat in chats) {
        if (chat.id == id) {
          chat.onSelected();
          return;
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final titleText = (title?.trim().isNotEmpty ?? false)
        ? title!.trim()
        : '新对话';

    return TextFieldTapRegion(
      child: ListenableBuilder(
        listenable: DesktopWindowChrome.instance,
        builder: (context, _) {
          final reserveTrafficLights =
              showTrafficLightInset &&
              DesktopWindowChrome.instance.hasIntegratedTrafficLights;
          final hasLeadingButton =
              showMenuButton ||
              (showSidebarExpandButton && onConversationPaneTap != null);
          final leftPad = reserveTrafficLights
              ? kDesktopTrafficLightInset
              : (hasLeadingButton ? 10.0 : 18.0);
          final duration = MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 200);

          return DesktopWindowDragArea(
            child: SizedBox(
              key: const ValueKey('chat-app-bar-background'),
              height: kDesktopTopBarHeight,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  return AnimatedPadding(
                    duration: duration,
                    curve: Curves.easeOutCubic,
                    padding: EdgeInsets.only(left: leftPad, right: 10),
                    child: Row(
                      children: [
                        if (showMenuButton) ...[
                          DesktopToolbarIconButton(
                            key: const ValueKey('chat-app-bar-menu-button'),
                            icon: LucideIcons.panelLeft,
                            tooltip: '返回会话列表',
                            size: 30,
                            iconSize: 16,
                            onPressed: onMenuTap,
                          ),
                          const SizedBox(width: 8),
                        ] else if (showSidebarExpandButton &&
                            onConversationPaneTap != null) ...[
                          DesktopToolbarIconButton(
                            key: const ValueKey('chat-app-bar-sidebar-button'),
                            icon: LucideIcons.panelLeft,
                            tooltip: '展开会话侧栏 (⌘B)',
                            size: 30,
                            iconSize: 16,
                            semanticToggled: false,
                            onPressed: onConversationPaneTap,
                          ),
                          const SizedBox(width: 8),
                        ],
                        Expanded(
                          child: Tooltip(
                            message: titleText,
                            excludeFromSemantics: true,
                            child: Semantics(
                              header: true,
                              child: Text(
                                titleText,
                                key: const ValueKey('chat-app-bar-title'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 14.5,
                                  height: 1.2,
                                  fontWeight: FontWeight.w600,
                                  color: palette.textPrimary,
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (onSchedules != null &&
                                constraints.maxWidth >= 560)
                              DesktopToolbarIconButton(
                                key: const ValueKey('open-schedules'),
                                icon: LucideIcons.clock3,
                                tooltip: '定时任务',
                                onPressed: onSchedules,
                              ),
                            if (onWorkspacePaneTap != null) ...[
                              DesktopToolbarIconButton(
                                key: const ValueKey(
                                  'chat-app-bar-workspace-button',
                                ),
                                icon: LucideIcons.panelRight,
                                tooltip: workspacePaneVisible
                                    ? '收起工作区'
                                    : '展开工作区',
                                size: 30,
                                iconSize: 16,
                                active: workspacePaneVisible,
                                semanticToggled: workspacePaneVisible,
                                onPressed: onWorkspacePaneTap,
                              ),
                              const SizedBox(width: 4),
                            ],
                            if (onNewConversation != null) ...[
                              DesktopToolbarIconButton(
                                key: const ValueKey(
                                  'chat-app-bar-new-conversation-button',
                                ),
                                icon: LucideIcons.squarePen,
                                tooltip: '新建会话 (⌘N)',
                                size: 30,
                                iconSize: 15,
                                onPressed: onNewConversation,
                              ),
                              if (_hasOverflowItems) const SizedBox(width: 4),
                            ],
                            if (_hasOverflowItems)
                              FlClashPopupSource(
                                glass: false,
                                color: Colors.transparent,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                builder: (anchorContext) =>
                                    DesktopToolbarIconButton(
                                      key: const ValueKey(
                                        'chat-app-bar-more-button',
                                      ),
                                      icon: LucideIcons.ellipsis,
                                      tooltip: '对话选项',
                                      size: 30,
                                      iconSize: 16,
                                      onPressed: () =>
                                          _openActionsMenu(anchorContext),
                                    ),
                              ),
                          ],
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          );
        },
      ),
    );
  }
}
