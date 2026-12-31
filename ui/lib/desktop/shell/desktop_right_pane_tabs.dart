import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:ui/desktop/desktop_models.dart';
import 'package:ui/desktop/desktop_window_chrome.dart';
import 'package:ui/desktop/workspace/workspace_fs.dart';
import 'package:ui/desktop/workspace/workspace_search.dart';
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
    this.onAddTab,
    this.addOptions = const <DesktopRightPaneAddOption>[],
    this.leading,
    this.trailingActions = const <Widget>[],
    this.onClosePane,
  });

  final List<DesktopRightPaneTabSpec> tabs;
  final String activeTabId;
  final ValueChanged<String> onSelectTab;
  final ValueChanged<String> onCloseTab;
  final VoidCallback? onAddTab;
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
                  if (widget.onAddTab != null) ...[
                    const SizedBox(width: 4),
                    DesktopToolbarIconButton(
                      key: const ValueKey('right-pane-add-tab'),
                      icon: LucideIcons.plus,
                      tooltip: '新建标签页',
                      size: 28,
                      iconSize: 15,
                      onPressed: widget.onAddTab,
                    ),
                  ] else if (widget.addOptions.isNotEmpty) ...[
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

/// Launcher page shown inside a fresh right-pane "新标签页" tab: lets the user
/// search workspace files or open Files, Git, Terminal, or a Side Chat.
class DesktopRightPaneNewTab extends StatefulWidget {
  const DesktopRightPaneNewTab({
    super.key,
    required this.cwd,
    required this.onOpenFiles,
    required this.onOpenGit,
    required this.onOpenTerminal,
    required this.onOpenFile,
    this.onOpenSideChat,
    this.existingSideChats = const <DesktopConversationRecord>[],
    this.onSelectExistingSideChat,
  });

  final String cwd;
  final VoidCallback onOpenFiles;
  final VoidCallback onOpenGit;
  final VoidCallback onOpenTerminal;
  final ValueChanged<String> onOpenFile;
  final VoidCallback? onOpenSideChat;
  final List<DesktopConversationRecord> existingSideChats;
  final ValueChanged<String>? onSelectExistingSideChat;

  @override
  State<DesktopRightPaneNewTab> createState() => _DesktopRightPaneNewTabState();
}

class _DesktopRightPaneNewTabState extends State<DesktopRightPaneNewTab> {
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();
  WorkspaceSearchController? _search;
  bool _loadingFs = false;
  String? _fsError;
  int _fsToken = 0;

  @override
  void initState() {
    super.initState();
    _searchFocusNode.addListener(_onSearchChanged);
  }

  @override
  void didUpdateWidget(covariant DesktopRightPaneNewTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.cwd != widget.cwd) {
      _resetSearch();
    }
  }

  void _resetSearch() {
    _fsToken++;
    _search?.removeListener(_onSearchChanged);
    _search?.dispose();
    _search = null;
    _loadingFs = false;
    _fsError = null;
    _searchController.clear();
  }

  void _onSearchChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _handleQueryChanged(String value) async {
    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      _search?.setQuery('');
      setState(() => _fsError = null);
      return;
    }
    if (_search != null) {
      _search!.setQuery(trimmed);
      setState(() {});
      return;
    }
    if (_loadingFs) return;
    final token = ++_fsToken;
    setState(() {
      _loadingFs = true;
      _fsError = null;
    });
    try {
      final fs = await WorkspaceFs.load(widget.cwd);
      if (!mounted || token != _fsToken) return;
      final controller = WorkspaceSearchController(fs: fs, maxResults: 60);
      controller.addListener(_onSearchChanged);
      _search = controller;
      _loadingFs = false;
      final latest = _searchController.text.trim();
      if (latest.isNotEmpty) controller.setQuery(latest);
      setState(() {});
    } catch (error) {
      if (!mounted || token != _fsToken) return;
      setState(() {
        _loadingFs = false;
        _fsError = error.toString();
      });
    }
  }

  @override
  void dispose() {
    _fsToken++;
    _search?.removeListener(_onSearchChanged);
    _search?.dispose();
    _searchFocusNode.removeListener(_onSearchChanged);
    _searchController.dispose();
    _searchFocusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final isDark = context.isDarkTheme;
    final query = _searchController.text.trim();
    final hasQuery = query.isNotEmpty;
    final results = _search?.results ?? const <WorkspaceSearchResult>[];
    final searching = _loadingFs || (_search?.searching ?? false);

    final cards = <({
      Key key,
      IconData icon,
      String label,
      String? tooltip,
      VoidCallback onTap,
    })>[
      (
        key: const ValueKey('right-pane-new-tab-files'),
        icon: LucideIcons.folderOpen,
        label: '文件',
        tooltip: '浏览和编辑工作区文件',
        onTap: widget.onOpenFiles,
      ),
      (
        key: const ValueKey('right-pane-new-tab-git'),
        icon: LucideIcons.gitBranch,
        label: 'Git',
        tooltip: '查看更改、分支和提交树 (⇧⌘G)',
        onTap: widget.onOpenGit,
      ),
      (
        key: const ValueKey('right-pane-new-tab-terminal'),
        icon: LucideIcons.terminal,
        label: '终端',
        tooltip: '打开交互式终端 (⌘J)',
        onTap: widget.onOpenTerminal,
      ),
      if (widget.onOpenSideChat != null)
        (
          key: const ValueKey('right-pane-new-tab-side-chat'),
          icon: LucideIcons.messagesSquare,
          label: '侧聊',
          tooltip: '开启临时侧聊，发送消息后才保存 (⇧⌘L)',
          onTap: widget.onOpenSideChat!,
        ),
    ];

    return ColoredBox(
      key: const ValueKey('desktop-right-pane-new-tab'),
      color: palette.pageBackground,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final topGap = hasQuery
              ? 24.0
              : (constraints.maxHeight * 0.22).clamp(24.0, 170.0);
          return SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(22, topGap, 22, 28),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 468),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Container(
                      height: 44,
                      decoration: BoxDecoration(
                        color: isDark
                            ? palette.surfacePrimary
                            : palette.pageBackground,
                        borderRadius: BorderRadius.circular(22),
                        border: Border.all(
                          color: _searchFocusNode.hasFocus
                              ? palette.borderStrong
                              : palette.borderSubtle,
                          width: 1,
                        ),
                        boxShadow: isDark
                            ? null
                            : [
                                BoxShadow(
                                  color: palette.shadowColor.withValues(
                                    alpha: 0.06,
                                  ),
                                  blurRadius: 10,
                                  offset: const Offset(0, 2),
                                ),
                              ],
                      ),
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      child: Row(
                        children: [
                          Icon(
                            LucideIcons.search,
                            size: 16,
                            color: palette.textTertiary,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: TextField(
                              key: const ValueKey('right-pane-new-tab-search'),
                              controller: _searchController,
                              focusNode: _searchFocusNode,
                              onChanged: (value) =>
                                  unawaited(_handleQueryChanged(value)),
                              onSubmitted: (_) {
                                if (results.isNotEmpty) {
                                  widget.onOpenFile(results.first.relativePath);
                                }
                              },
                              style: TextStyle(
                                fontSize: 13.5,
                                color: palette.textPrimary,
                              ),
                              decoration: InputDecoration(
                                isCollapsed: true,
                                border: InputBorder.none,
                                hintText: '搜索工作区文件…',
                                hintStyle: TextStyle(
                                  fontSize: 13.5,
                                  color: palette.textTertiary,
                                ),
                              ),
                            ),
                          ),
                          if (hasQuery)
                            IconButton(
                              tooltip: '清空搜索',
                              visualDensity: VisualDensity.compact,
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints.tightFor(
                                width: 24,
                                height: 24,
                              ),
                              icon: Icon(
                                LucideIcons.x,
                                size: 14,
                                color: palette.textTertiary,
                              ),
                              onPressed: () {
                                _searchController.clear();
                                unawaited(_handleQueryChanged(''));
                              },
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 28),
                    if (hasQuery) ...[
                      if (searching && results.isEmpty)
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 20),
                          child: Center(
                            child: SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                          ),
                        )
                      else if (_fsError != null)
                        Text(
                          _fsError!,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: Theme.of(context).colorScheme.error,
                          ),
                        )
                      else if (results.isEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 16),
                          child: Center(
                            child: Text(
                              '未找到匹配的文件',
                              style: TextStyle(
                                fontSize: 13,
                                color: palette.textSecondary,
                              ),
                            ),
                          ),
                        )
                      else
                        DecoratedBox(
                          decoration: BoxDecoration(
                            color: palette.surfaceSecondary.withValues(
                              alpha: isDark ? 0.65 : 0.7,
                            ),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: palette.borderSubtle,
                              width: 0.8,
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              for (final result in results.take(15))
                                InkWell(
                                  borderRadius: BorderRadius.circular(10),
                                  onTap: () =>
                                      widget.onOpenFile(result.relativePath),
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 9,
                                    ),
                                    child: Row(
                                      children: [
                                        Icon(
                                          LucideIcons.fileText,
                                          size: 14.5,
                                          color: palette.textSecondary,
                                        ),
                                        const SizedBox(width: 9),
                                        Expanded(
                                          child: Text.rich(
                                            TextSpan(
                                              children: [
                                                TextSpan(
                                                  text: result.name,
                                                  style: TextStyle(
                                                    fontSize: 13,
                                                    color: palette.textPrimary,
                                                  ),
                                                ),
                                                if (result.directory.isNotEmpty)
                                                  TextSpan(
                                                    text:
                                                        '  ${result.directory}',
                                                    style: TextStyle(
                                                      fontSize: 11.5,
                                                      color:
                                                          palette.textTertiary,
                                                    ),
                                                  ),
                                              ],
                                            ),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                    ] else ...[
                      Padding(
                        padding: const EdgeInsets.only(left: 2, bottom: 12),
                        child: Text(
                          '打开',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                            color: palette.textSecondary,
                          ),
                        ),
                      ),
                      LayoutBuilder(
                        builder: (context, cardBox) {
                          const spacing = 10.0;
                          final cols = cardBox.maxWidth >= 380
                              ? cards.length.clamp(1, 4)
                              : 2;
                          final tileWidth =
                              (cardBox.maxWidth - spacing * (cols - 1)) / cols;
                          return Wrap(
                            spacing: spacing,
                            runSpacing: spacing,
                            children: [
                              for (final card in cards)
                                SizedBox(
                                  width: tileWidth,
                                  height: 92,
                                  child: _NewTabActionCard(
                                    key: card.key,
                                    icon: card.icon,
                                    label: card.label,
                                    tooltip: card.tooltip,
                                    onTap: card.onTap,
                                  ),
                                ),
                            ],
                          );
                        },
                      ),
                      if (widget.existingSideChats.isNotEmpty &&
                          widget.onSelectExistingSideChat != null) ...[
                        const SizedBox(height: 24),
                        Padding(
                          padding: const EdgeInsets.only(left: 2, bottom: 10),
                          child: Text(
                            '已有侧聊',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w500,
                              color: palette.textSecondary,
                            ),
                          ),
                        ),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (final side in widget.existingSideChats)
                              ActionChip(
                                avatar: Icon(
                                  LucideIcons.messagesSquare,
                                  size: 13.5,
                                  color: palette.textSecondary,
                                ),
                                label: ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxWidth: 180,
                                  ),
                                  child: Text(
                                    side.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: palette.textPrimary,
                                    ),
                                  ),
                                ),
                                backgroundColor: palette.surfaceSecondary,
                                side: BorderSide(
                                  color: palette.borderSubtle,
                                  width: 0.7,
                                ),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                onPressed: () =>
                                    widget.onSelectExistingSideChat!(side.id),
                              ),
                          ],
                        ),
                      ],
                    ],
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _NewTabActionCard extends StatefulWidget {
  const _NewTabActionCard({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.tooltip,
  });

  final IconData icon;
  final String label;
  final String? tooltip;
  final VoidCallback onTap;

  @override
  State<_NewTabActionCard> createState() => _NewTabActionCardState();
}

class _NewTabActionCardState extends State<_NewTabActionCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final isDark = context.isDarkTheme;
    final bg = _hovered
        ? (isDark ? palette.surfaceElevated : const Color(0xFFEBEBEF))
        : palette.surfaceSecondary;
    final border = _hovered
        ? palette.borderStrong.withValues(alpha: isDark ? 0.8 : 0.7)
        : palette.borderSubtle.withValues(alpha: isDark ? 0.45 : 0.55);

    Widget tile = MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 120),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: border, width: 0.8),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Icon(
                widget.icon,
                size: 18,
                color: palette.textPrimary.withValues(alpha: 0.85),
              ),
              Text(
                widget.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w500,
                  color: palette.textPrimary,
                ),
              ),
            ],
          ),
        ),
      ),
    );

    if (widget.tooltip != null && widget.tooltip!.isNotEmpty) {
      tile = Tooltip(
        message: widget.tooltip!,
        waitDuration: const Duration(milliseconds: 500),
        child: tile,
      );
    }
    return tile;
  }
}
