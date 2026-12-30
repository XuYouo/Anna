import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:ui/desktop/desktop_window_chrome.dart';
import 'package:ui/theme/theme_context.dart';
import 'package:ui/widgets/flclash/popup.dart';
import 'package:ui/widgets/glass_popup.dart';
import 'package:ui/widgets/omni_menu.dart';

/// Descriptor for one tab in the unified desktop right-pane tab strip.
class DesktopRightPaneTabSpec {
  const DesktopRightPaneTabSpec({
    required this.id,
    required this.label,
    required this.icon,
    this.tooltip,
    this.tabKey,
    this.closeButtonKey,
    this.closable = true,
  });

  final String id;
  final String label;
  final Widget icon;
  final String? tooltip;
  final Key? tabKey;
  final Key? closeButtonKey;
  final bool closable;
}

/// Option in the right-pane `+` menu.
class DesktopRightPaneAddOption {
  const DesktopRightPaneAddOption({
    required this.id,
    required this.label,
    required this.icon,
    required this.onSelected,
  });

  final String id;
  final String label;
  final IconData icon;
  final FutureOr<void> Function() onSelected;
}

/// Unified right-pane top tab strip hosting Files, Git, Terminal, Side Chat,
/// and Subagent views in a single macOS titlebar-aligned bar.
class DesktopRightPaneTabBar extends StatefulWidget {
  const DesktopRightPaneTabBar({
    super.key,
    required this.tabs,
    required this.activeTabId,
    required this.onSelectTab,
    required this.onCloseTab,
    required this.addOptions,
    this.leading,
    this.trailingActions = const <Widget>[],
    this.onClosePane,
  });

  final List<DesktopRightPaneTabSpec> tabs;
  final String activeTabId;
  final ValueChanged<String> onSelectTab;
  final ValueChanged<String> onCloseTab;
  final List<DesktopRightPaneAddOption> addOptions;
  final Widget? leading;
  final List<Widget> trailingActions;
  final VoidCallback? onClosePane;

  @override
  State<DesktopRightPaneTabBar> createState() => _DesktopRightPaneTabBarState();
}

class _DesktopRightPaneTabBarState extends State<DesktopRightPaneTabBar> {
  final _scrollController = ScrollController();
  final _tabKeys = <String, GlobalKey>{};

  @override
  void initState() {
    super.initState();
    _syncTabKeys();
    _scheduleEnsureActiveVisible(animate: false);
  }

  @override
  void didUpdateWidget(covariant DesktopRightPaneTabBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncTabKeys();
    if (oldWidget.activeTabId != widget.activeTabId ||
        oldWidget.tabs.length != widget.tabs.length ||
        oldWidget.trailingActions.length != widget.trailingActions.length) {
      _scheduleEnsureActiveVisible(animate: true);
    }
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _syncTabKeys() {
    final ids = {for (final tab in widget.tabs) tab.id};
    _tabKeys.removeWhere((id, _) => !ids.contains(id));
    for (final id in ids) {
      _tabKeys.putIfAbsent(id, GlobalKey.new);
    }
  }

  void _scheduleEnsureActiveVisible({required bool animate}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _ensureActiveTabVisible(animate: animate);
    });
  }

  void _ensureActiveTabVisible({required bool animate}) {
    final tabContext = _tabKeys[widget.activeTabId]?.currentContext;
    if (tabContext == null || !_scrollController.hasClients) return;
    final renderObject = tabContext.findRenderObject();
    if (renderObject == null || !renderObject.attached) return;
    final viewport = RenderAbstractViewport.maybeOf(renderObject);
    if (viewport == null) return;
    final leading = viewport.getOffsetToReveal(renderObject, 0.0).offset;
    final trailing = viewport.getOffsetToReveal(renderObject, 1.0).offset;
    final position = _scrollController.position;
    double? target;
    if (trailing > leading) {
      target = leading;
    } else if (position.pixels > leading) {
      target = leading;
    } else if (position.pixels < trailing) {
      target = trailing;
    }
    if (target == null) return;
    final clamped = target.clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if ((clamped - position.pixels).abs() < 0.5) return;
    if (!animate || MediaQuery.disableAnimationsOf(context)) {
      _scrollController.jumpTo(clamped);
    } else {
      unawaited(
        _scrollController.animateTo(
          clamped,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
        ),
      );
    }
  }

  void _handlePointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || !_scrollController.hasClients) return;
    final delta = event.scrollDelta.dx != 0
        ? event.scrollDelta.dx
        : event.scrollDelta.dy;
    if (delta == 0) return;
    final position = _scrollController.position;
    final next = (position.pixels + delta).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if (next != position.pixels) {
      _scrollController.jumpTo(next);
    }
  }

  Future<void> _openAddMenu(BuildContext anchorContext) async {
    if (widget.addOptions.isEmpty) return;
    final anchor = glassPopupAnchorFromContext(anchorContext);
    if (anchor == null) return;
    final selected = await showOmniMenu<int>(
      context: anchorContext,
      sourceContext: anchorContext,
      anchor: anchor,
      width: 188,
      requestFocus: true,
      items: [
        for (var i = 0; i < widget.addOptions.length; i++)
          OmniPopupMenuItem<int>(
            key: ValueKey('right-pane-add-${widget.addOptions[i].id}'),
            value: i,
            child: Row(
              children: [
                Icon(widget.addOptions[i].icon, size: 16),
                const SizedBox(width: OmniMenuStyle.iconGap),
                Expanded(child: Text(widget.addOptions[i].label)),
              ],
            ),
          ),
      ],
    );
    if (selected != null && anchorContext.mounted) {
      await widget.addOptions[selected].onSelected();
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final isDark = context.isDarkTheme;
    final tabs = widget.tabs;
    final activeIndex = tabs.indexWhere((t) => t.id == widget.activeTabId);

    return DesktopWindowDragArea(
      child: Container(
        key: const ValueKey('desktop-right-pane-tab-bar'),
        height: kDesktopTopBarHeight,
        decoration: BoxDecoration(
          color: palette.pageBackground,
          border: Border(
            bottom: BorderSide(
              color: palette.borderSubtle.withValues(alpha: isDark ? 0.55 : 0.7),
              width: 1,
            ),
          ),
        ),
        padding: const EdgeInsets.only(left: 8, right: 8),
        child: Row(
          children: [
            if (widget.leading != null) ...[
              widget.leading!,
              const SizedBox(width: 4),
            ],
            Expanded(
              child: Row(
                children: [
                  Flexible(
                    child: Listener(
                      onPointerSignal: _handlePointerSignal,
                      child: SingleChildScrollView(
                        controller: _scrollController,
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            for (var i = 0; i < tabs.length; i++) ...[
                              if (i > 0 &&
                                  i != activeIndex &&
                                  i - 1 != activeIndex)
                                Container(
                                  width: 1,
                                  height: 14,
                                  margin: const EdgeInsets.symmetric(
                                    horizontal: 2,
                                  ),
                                  color: palette.borderSubtle.withValues(
                                    alpha: isDark ? 0.65 : 0.85,
                                  ),
                                ),
                              _RightPaneTabItem(
                                key: _tabKeys[tabs[i].id],
                                spec: tabs[i],
                                active: tabs[i].id == widget.activeTabId,
                                onSelect: () => widget.onSelectTab(tabs[i].id),
                                onClose: tabs[i].closable
                                    ? () => widget.onCloseTab(tabs[i].id)
                                    : null,
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                  if (widget.addOptions.isNotEmpty) ...[
                    const SizedBox(width: 4),
                    FlClashPopupSource(
                      glass: false,
                      color: Colors.transparent,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                      builder: (anchorContext) => DesktopToolbarIconButton(
                        key: const ValueKey('right-pane-add-tab'),
                        icon: LucideIcons.plus,
                        tooltip: '新建标签页',
                        size: 28,
                        iconSize: 15,
                        onPressed: () => _openAddMenu(anchorContext),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (widget.trailingActions.isNotEmpty ||
                widget.onClosePane != null) ...[
              const SizedBox(width: 6),
              for (final action in widget.trailingActions) ...[
                action,
                const SizedBox(width: 2),
              ],
              if (widget.onClosePane != null)
                DesktopToolbarIconButton(
                  key: const ValueKey('right-pane-close-button'),
                  icon: LucideIcons.panelRightClose,
                  tooltip: '收起右侧面板',
                  size: 28,
                  iconSize: 15,
                  onPressed: widget.onClosePane,
                ),
            ],
          ],
        ),
      ),
    );
  }
}

class _RightPaneTabItem extends StatefulWidget {
  const _RightPaneTabItem({
    super.key,
    required this.spec,
    required this.active,
    required this.onSelect,
    this.onClose,
  });

  final DesktopRightPaneTabSpec spec;
  final bool active;
  final VoidCallback onSelect;
  final VoidCallback? onClose;

  @override
  State<_RightPaneTabItem> createState() => _RightPaneTabItemState();
}

class _RightPaneTabItemState extends State<_RightPaneTabItem> {
  bool _hovered = false;
  bool _closeHovered = false;

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final isDark = context.isDarkTheme;
    final active = widget.active;
    final showClose = widget.onClose != null && (active || _hovered);
    final backgroundColor = active
        ? palette.surfaceSecondary
        : _hovered
        ? palette.textPrimary.withValues(alpha: isDark ? 0.06 : 0.04)
        : Colors.transparent;
    final borderColor = active
        ? palette.borderSubtle.withValues(alpha: isDark ? 0.55 : 0.9)
        : Colors.transparent;
    final foregroundColor = active
        ? palette.textPrimary
        : _hovered
        ? palette.textPrimary.withValues(alpha: 0.88)
        : palette.textSecondary;

    Widget content = Listener(
      onPointerDown: (event) {
        if (event.buttons == kMiddleMouseButton && widget.onClose != null) {
          widget.onClose!();
        }
      },
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() {
          _hovered = false;
          _closeHovered = false;
        }),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onSelect,
          child: AnimatedContainer(
            key: widget.spec.tabKey,
            duration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : const Duration(milliseconds: 120),
            height: 30,
            margin: const EdgeInsets.symmetric(horizontal: 1),
            decoration: BoxDecoration(
              color: backgroundColor,
              borderRadius: BorderRadius.circular(9),
              border: Border.all(color: borderColor, width: 0.6),
            ),
            child: Padding(
              padding: EdgeInsets.only(
                left: 9,
                right: showClose ? 5 : 10,
              ),
              child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                IconTheme.merge(
                  data: IconThemeData(size: 14, color: foregroundColor),
                  child: widget.spec.icon,
                ),
                const SizedBox(width: 6),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 132),
                  child: Text(
                    widget.spec.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.15,
                      fontWeight: active ? FontWeight.w500 : FontWeight.w400,
                      color: foregroundColor,
                    ),
                  ),
                ),
                if (showClose) ...[
                  const SizedBox(width: 4),
                  MouseRegion(
                    cursor: SystemMouseCursors.click,
                    onEnter: (_) => setState(() => _closeHovered = true),
                    onExit: (_) => setState(() => _closeHovered = false),
                    child: GestureDetector(
                      key: widget.spec.closeButtonKey,
                      behavior: HitTestBehavior.opaque,
                      onTap: widget.onClose,
                      child: Tooltip(
                        message: '关闭标签页',
                        child: Container(
                          width: 20,
                          height: 20,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: _closeHovered
                                ? palette.textPrimary.withValues(
                                    alpha: isDark ? 0.12 : 0.08,
                                  )
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(5),
                          ),
                          child: Icon(
                            LucideIcons.x,
                            size: 12.5,
                            color: _closeHovered
                                ? palette.textPrimary
                                : palette.textTertiary,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          ),
        ),
      ),
    );

    if (widget.spec.tooltip != null && widget.spec.tooltip!.isNotEmpty) {
      content = Tooltip(
        message: widget.spec.tooltip!,
        waitDuration: const Duration(milliseconds: 500),
        child: content,
      );
    }
    return content;
  }
}
