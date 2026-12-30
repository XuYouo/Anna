import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:ui/desktop/desktop_window_chrome.dart';
import 'package:ui/features/home/pages/chat/widgets/chat_widgets.dart';
import 'package:ui/theme/theme_context.dart';
import 'package:ui/widgets/agent_brand_icon.dart';
import 'package:ui/widgets/flclash/popup.dart';
import 'package:ui/widgets/glass_popup.dart';
import 'package:ui/widgets/omni_menu.dart';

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
    required this.activeAcpAgentId,
    required this.agentLabel,
    this.workspaceName,
    this.workspacePath,
    this.showMenuButton = false,
    this.showSidebarExpandButton = false,
    this.showTrafficLightInset = false,
    this.workspacePaneVisible = false,
    this.onMenuTap,
    this.onConversationPaneTap,
    this.onWorkspacePaneTap,
    this.onNewConversation,
    this.onProviders,
    this.onSideChat,
    this.onSchedules,
    this.actions = const <ChatAppBarAction>[],
  });

  final String? title;
  final String? activeAcpAgentId;
  final String agentLabel;
  final String? workspaceName;
  final String? workspacePath;
  final bool showMenuButton;
  final bool showSidebarExpandButton;
  final bool showTrafficLightInset;
  final bool workspacePaneVisible;
  final VoidCallback? onMenuTap;
  final VoidCallback? onConversationPaneTap;
  final VoidCallback? onWorkspacePaneTap;
  final VoidCallback? onNewConversation;
  final VoidCallback? onProviders;
  final VoidCallback? onSideChat;
  final VoidCallback? onSchedules;
  final List<ChatAppBarAction> actions;

  Future<void> _openActionsMenu(BuildContext anchorContext) async {
    final items = <ChatAppBarAction>[
      ...actions,
      if (onWorkspacePaneTap != null)
        ChatAppBarAction(
          label: workspacePaneVisible ? '收起工作区' : '展开工作区',
          icon: LucideIcons.folder,
          onSelected: (_) => onWorkspacePaneTap!(),
        ),
    ];
    final tapTarget = glassPopupAnchorFromContext(anchorContext);
    if (tapTarget == null) return;
    final selected = await showOmniMenu<int>(
      context: anchorContext,
      sourceContext: anchorContext,
      anchor: tapTarget,
      width: 224,
      requestFocus: true,
      items: [
        for (var index = 0; index < items.length; index++)
          OmniPopupMenuItem<int>(
            value: index,
            child: Row(
              children: [
                Icon(items[index].icon, size: 17),
                const SizedBox(width: OmniMenuStyle.iconGap),
                Expanded(child: Text(items[index].label)),
              ],
            ),
          ),
      ],
    );
    if (selected != null && anchorContext.mounted) {
      await items[selected].onSelected(anchorContext);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final isDark = context.isDarkTheme;
    final titleText = (title?.trim().isNotEmpty ?? false)
        ? title!.trim()
        : '新对话';
    final agentId = activeAcpAgentId?.trim().isNotEmpty == true
        ? activeAcpAgentId!
        : 'xiaowan-acp';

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
                  final showWorkspaceBadge =
                      (workspaceName?.trim().isNotEmpty ?? false) &&
                      constraints.maxWidth >= 760;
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
                          child: Row(
                            children: [
                              Flexible(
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
                              if (constraints.maxWidth >= 620)
                                const SizedBox(width: 8),
                              if (constraints.maxWidth >= 620)
                                _HeaderAgentPill(
                                  agentId: agentId,
                                  label: agentLabel,
                                  isDark: isDark,
                                ),
                              if (showWorkspaceBadge) ...[
                                const SizedBox(width: 6),
                                _HeaderWorkspacePill(
                                  name: workspaceName!.trim(),
                                  fullPath: workspacePath,
                                  active: workspacePaneVisible,
                                  onTap: onWorkspacePaneTap,
                                ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (onProviders != null &&
                                constraints.maxWidth >= 510)
                              DesktopToolbarIconButton(
                                key: const ValueKey('open-providers'),
                                icon: LucideIcons.boxes,
                                tooltip: '模型提供商',
                                onPressed: onProviders,
                              ),
                            if (onSchedules != null &&
                                constraints.maxWidth >= 560)
                              DesktopToolbarIconButton(
                                key: const ValueKey('open-schedules'),
                                icon: LucideIcons.clock3,
                                tooltip: '定时任务',
                                onPressed: onSchedules,
                              ),
                            if (onSideChat != null &&
                                constraints.maxWidth >= 470)
                              DesktopToolbarIconButton(
                                key: const ValueKey('side-chat'),
                                icon: LucideIcons.messagesSquare,
                                tooltip: '新建侧聊 (⇧⌘L)',
                                onPressed: onSideChat,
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
                              const SizedBox(width: 4),
                            ],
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

class _HeaderAgentPill extends StatelessWidget {
  const _HeaderAgentPill({
    required this.agentId,
    required this.label,
    required this.isDark,
  });

  final String agentId;
  final String label;
  final bool isDark;

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 150),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        decoration: BoxDecoration(
          color: palette.surfaceSecondary.withValues(alpha: isDark ? 0.9 : 0.8),
          borderRadius: BorderRadius.circular(7),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ExcludeSemantics(
              child: SizedBox.square(
                key: const ValueKey('chat-app-bar-mode-icon'),
                dimension: 13,
                child: AgentBrandIcon(
                  agentId: agentId,
                  size: 13,
                  fallbackColor: palette.textSecondary,
                ),
              ),
            ),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                label,
                key: const ValueKey('chat-app-bar-mode-label'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
                  height: 1.15,
                  fontWeight: FontWeight.w500,
                  color: palette.textSecondary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _HeaderWorkspacePill extends StatefulWidget {
  const _HeaderWorkspacePill({
    required this.name,
    this.fullPath,
    required this.active,
    this.onTap,
  });

  final String name;
  final String? fullPath;
  final bool active;
  final VoidCallback? onTap;

  @override
  State<_HeaderWorkspacePill> createState() => _HeaderWorkspacePillState();
}

class _HeaderWorkspacePillState extends State<_HeaderWorkspacePill> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final fg = widget.active
        ? palette.accentPrimary
        : (_hovered ? palette.textPrimary : palette.textTertiary);
    final bg = widget.active
        ? palette.accentPrimary.withValues(alpha: 0.1)
        : (_hovered
              ? palette.textPrimary.withValues(alpha: 0.05)
              : Colors.transparent);
    return Tooltip(
      message: widget.fullPath?.isNotEmpty == true
          ? widget.fullPath!
          : widget.name,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 160),
        child: MouseRegion(
          cursor: widget.onTap != null
              ? SystemMouseCursors.click
              : SystemMouseCursors.basic,
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: GestureDetector(
            onTap: widget.onTap,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
              decoration: BoxDecoration(
                color: bg,
                borderRadius: BorderRadius.circular(7),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(LucideIcons.folder, size: 12, color: fg),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      widget.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11.5, height: 1.15, color: fg),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
