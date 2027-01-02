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
                              if (i > 0)
                                Container(
                                  width: 1,
                                  height: 14,
                                  margin: const EdgeInsets.symmetric(
                                    horizontal: 2,
                                  ),
                                  color:
                                      (i != activeIndex &&
                                          i - 1 != activeIndex)
                                      ? palette.borderSubtle.withValues(
                                          alpha: isDark ? 0.65 : 0.85,
                                        )
                                      : Colors.transparent,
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
    final hasClose = widget.onClose != null;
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
    final closeIconColor = _closeHovered
        ? palette.textPrimary
        : (active || _hovered)
        ? palette.textTertiary
        : palette.textTertiary.withValues(alpha: isDark ? 0.65 : 0.7);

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
                right: hasClose ? 5 : 10,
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
                        fontWeight: FontWeight.w500,
                        color: foregroundColor,
                      ),
                    ),
                  ),
                  if (hasClose) ...[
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
                              color: closeIconColor,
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
    required this.onOpenTerminal,
    this.onOpenFiles,
    this.onOpenGit,
    this.onOpenFile,
    this.onOpenDirectory,
    this.projects = const <DesktopProjectGroup>[],
    this.onSelectProject,
    this.onOpenSideChat,
    this.existingSideChats = const <DesktopConversationRecord>[],
    this.onSelectExistingSideChat,
    this.transparentBackground = false,
  });

  final String? cwd;
  final VoidCallback? onOpenFiles;
  final VoidCallback? onOpenGit;
  final VoidCallback onOpenTerminal;
  final ValueChanged<String>? onOpenFile;
  final VoidCallback? onOpenDirectory;
  final List<DesktopProjectGroup> projects;
  final ValueChanged<String>? onSelectProject;
  final VoidCallback? onOpenSideChat;
  final List<DesktopConversationRecord> existingSideChats;
  final ValueChanged<String>? onSelectExistingSideChat;
  final bool transparentBackground;

  @override
  State<DesktopRightPaneNewTab> createState() => _DesktopRightPaneNewTabState();
}

class _DesktopRightPaneNewTabState extends State<DesktopRightPaneNewTab> {
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();
  WorkspaceSearchController? _search;
  bool _loadingFs = false;
  bool _searchHovered = false;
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
    final cwd = widget.cwd;
    if (cwd == null) return;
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
      final fs = await WorkspaceFs.load(cwd);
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

  Widget _buildSearchBar(
    BuildContext context, {
    required List<WorkspaceSearchResult> results,
    required bool hasQuery,
  }) {
    final palette = context.omniPalette;
    final isDark = context.isDarkTheme;
    final focused = _searchFocusNode.hasFocus;
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 140);

    final Color fillColor;
    final Color borderColor;
    final List<BoxShadow>? shadows;
    if (isDark) {
      fillColor = focused
          ? Color.lerp(palette.surfacePrimary, palette.surfaceSecondary, 0.55)!
          : _searchHovered
          ? palette.surfaceSecondary
          : palette.surfaceSecondary.withValues(alpha: 0.76);
      borderColor = focused
          ? palette.borderStrong.withValues(alpha: 0.92)
          : _searchHovered
          ? palette.borderStrong.withValues(alpha: 0.58)
          : palette.borderSubtle.withValues(alpha: 0.52);
      shadows = focused
          ? [
              BoxShadow(
                color: palette.textPrimary.withValues(alpha: 0.055),
                blurRadius: 0,
                spreadRadius: 2,
              ),
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.24),
                blurRadius: 12,
                offset: const Offset(0, 3),
              ),
            ]
          : null;
    } else {
      fillColor = focused
          ? palette.surfacePrimary
          : _searchHovered
          ? palette.surfaceSecondary
          : palette.surfaceSecondary.withValues(alpha: 0.74);
      borderColor = focused
          ? palette.borderStrong.withValues(alpha: 0.95)
          : _searchHovered
          ? palette.borderStrong.withValues(alpha: 0.65)
          : palette.borderSubtle.withValues(alpha: 0.85);
      shadows = focused
          ? [
              BoxShadow(
                color: palette.textPrimary.withValues(alpha: 0.04),
                blurRadius: 0,
                spreadRadius: 2,
              ),
              BoxShadow(
                color: palette.shadowColor.withValues(alpha: 0.09),
                blurRadius: 12,
                offset: const Offset(0, 3),
              ),
            ]
          : [
              BoxShadow(
                color: palette.shadowColor.withValues(alpha: 0.03),
                blurRadius: 6,
                offset: const Offset(0, 1),
              ),
            ];
    }

    return MouseRegion(
      cursor: SystemMouseCursors.text,
      onEnter: (_) => setState(() => _searchHovered = true),
      onExit: (_) => setState(() => _searchHovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _searchFocusNode.requestFocus,
        child: AnimatedContainer(
          duration: duration,
          curve: Curves.easeOutCubic,
          height: 42,
          decoration: BoxDecoration(
            color: fillColor,
            borderRadius: BorderRadius.circular(21),
            border: Border.all(
              color: borderColor,
              width: focused ? 1.0 : 0.8,
            ),
            boxShadow: shadows,
          ),
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: Row(
            children: [
              Icon(
                LucideIcons.search,
                size: 15.5,
                color: (focused || hasQuery)
                    ? palette.textSecondary
                    : palette.textTertiary,
              ),
              const SizedBox(width: 9),
              Expanded(
                child: TextField(
                  key: const ValueKey('right-pane-new-tab-search'),
                  controller: _searchController,
                  focusNode: _searchFocusNode,
                  onChanged: (value) => unawaited(_handleQueryChanged(value)),
                  onSubmitted: (_) {
                    final openFile = widget.onOpenFile;
                    if (openFile != null && results.isNotEmpty) {
                      openFile(results.first.relativePath);
                    }
                  },
                  cursorWidth: 1.5,
                  cursorColor: palette.accentPrimary,
                  style: TextStyle(
                    fontSize: 13.5,
                    height: 1.35,
                    color: palette.textPrimary,
                  ),
                  decoration: InputDecoration(
                    filled: false,
                    fillColor: Colors.transparent,
                    hoverColor: Colors.transparent,
                    isDense: true,
                    isCollapsed: true,
                    contentPadding: EdgeInsets.zero,
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    disabledBorder: InputBorder.none,
                    errorBorder: InputBorder.none,
                    focusedErrorBorder: InputBorder.none,
                    hintText: '搜索工作区文件…',
                    hintStyle: TextStyle(
                      fontSize: 13.5,
                      height: 1.35,
                      color: palette.textTertiary,
                    ),
                  ),
                ),
              ),
              if (hasQuery) ...[
                const SizedBox(width: 6),
                DesktopToolbarIconButton(
                  tooltip: '清空搜索',
                  icon: LucideIcons.x,
                  size: 24,
                  iconSize: 13.5,
                  borderRadius: 12,
                  foregroundColor: palette.textTertiary,
                  onPressed: () {
                    _searchController.clear();
                    unawaited(_handleQueryChanged(''));
                    _searchFocusNode.requestFocus();
                  },
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final isDark = context.isDarkTheme;
    final hasWorkspace = widget.cwd != null;
    final query = hasWorkspace ? _searchController.text.trim() : '';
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
      if (hasWorkspace && widget.onOpenFiles != null)
        (
          key: const ValueKey('right-pane-new-tab-files'),
          icon: LucideIcons.folderOpen,
          label: '文件',
          tooltip: '浏览和编辑工作区文件',
          onTap: widget.onOpenFiles!,
        ),
      if (hasWorkspace && widget.onOpenGit != null)
        (
          key: const ValueKey('right-pane-new-tab-git'),
          icon: LucideIcons.gitBranch,
          label: 'Git',
          tooltip: '查看更改、分支和提交树 (⇧⌘G)',
          onTap: widget.onOpenGit!,
        ),
      if (!hasWorkspace && widget.onOpenDirectory != null)
        (
          key: const ValueKey('right-pane-new-tab-open-directory'),
          icon: LucideIcons.folderPlus,
          label: '选择项目目录',
          tooltip: '选择本机目录作为当前会话工作区 (⌘O)',
          onTap: widget.onOpenDirectory!,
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
      color: widget.transparentBackground
          ? Colors.transparent
          : palette.pageBackground,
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
                    if (hasWorkspace) ...[
                      _buildSearchBar(
                        context,
                        results: results,
                        hasQuery: hasQuery,
                      ),
                      const SizedBox(height: 28),
                    ] else ...[
                      Padding(
                        padding: const EdgeInsets.only(left: 2, bottom: 20),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '尚未选择项目目录',
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                                color: palette.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 5),
                            Text(
                              '选择项目目录即可浏览文件与 Git，或直接打开终端。',
                              style: TextStyle(
                                fontSize: 12.5,
                                height: 1.45,
                                color: palette.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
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
                                  onTap: () => widget.onOpenFile?.call(
                                    result.relativePath,
                                  ),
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
                      if (!hasWorkspace &&
                          widget.projects.isNotEmpty &&
                          widget.onSelectProject != null) ...[
                        const SizedBox(height: 24),
                        Padding(
                          padding: const EdgeInsets.only(left: 2, bottom: 10),
                          child: Text(
                            '已有项目',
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
                            for (final project in widget.projects)
                              Tooltip(
                                message: project.cwd,
                                waitDuration: const Duration(milliseconds: 500),
                                child: ActionChip(
                                  key: ValueKey(
                                    'right-pane-new-tab-project-${project.cwd}',
                                  ),
                                  avatar: Icon(
                                    LucideIcons.folder,
                                    size: 13.5,
                                    color: palette.textSecondary,
                                  ),
                                  label: ConstrainedBox(
                                    constraints: const BoxConstraints(
                                      maxWidth: 180,
                                    ),
                                    child: Text(
                                      project.name,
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
                                      widget.onSelectProject!(project.cwd),
                                ),
                              ),
                          ],
                        ),
                      ],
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
