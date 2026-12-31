import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:ui/desktop/desktop_models.dart';
import 'package:ui/desktop/desktop_window_chrome.dart';
import 'package:ui/theme/theme_context.dart';
import 'package:ui/widgets/agent_brand_icon.dart';
import 'package:ui/widgets/flclash/liquid_glass.dart';
import 'package:ui/widgets/omni_glass.dart';
import 'package:ui/widgets/omni_status_tag.dart';

/// Quick action item shown in the desktop command-palette search card.
class DesktopQuickSearchAction {
  const DesktopQuickSearchAction({
    required this.id,
    required this.label,
    required this.icon,
    required this.onSelected,
    this.shortcut,
    this.keywords = '',
  });

  final String id;
  final String label;
  final IconData icon;
  final String? shortcut;
  final String keywords;
  final FutureOr<void> Function() onSelected;
}

enum _QuickSearchTab {
  all('全部'),
  chats('会话'),
  actions('操作'),
  projects('项目'),
  content('内容');

  const _QuickSearchTab(this.label);
  final String label;
}

sealed class _PaletteRow {
  const _PaletteRow();
}

class _PaletteSectionHeader extends _PaletteRow {
  const _PaletteSectionHeader(this.title);
  final String title;
}

sealed class _PaletteSelectable extends _PaletteRow {
  const _PaletteSelectable();

  Object get target => switch (this) {
    _PaletteChatItem(:final record) => record,
    _PaletteActionItem(:final action) => action,
    _PaletteProjectItem(:final project) => project,
  };
}

class _PaletteActionItem extends _PaletteSelectable {
  const _PaletteActionItem(this.action);
  final DesktopQuickSearchAction action;
}

class _PaletteChatItem extends _PaletteSelectable {
  const _PaletteChatItem(this.record, {this.snippet});
  final DesktopConversationRecord record;
  final String? snippet;
}

class _PaletteProjectItem extends _PaletteSelectable {
  const _PaletteProjectItem(this.project);
  final DesktopProjectGroup project;
}

/// Presents a centered Liquid Glass quick-search / command-palette card.
///
/// Returns the selected conversation id when a chat row is picked, or `null`
/// when dismissed or when a quick action / project callback is triggered.
Future<String?> showDesktopQuickSearchDialog(
  BuildContext context, {
  required List<DesktopConversationRecord> conversations,
  required List<DesktopProjectGroup> projects,
  required Set<String> busyIds,
  Set<String> attentionIds = const <String>{},
  String? Function(String id, String query)? transcript,
  Future<String?> Function(String id, String query)? storedTranscript,
  List<DesktopQuickSearchAction> quickActions =
      const <DesktopQuickSearchAction>[],
  ValueChanged<String>? onSelectProject,
}) async {
  final result = await Navigator.of(context, rootNavigator: true).push(
    _QuickSearchRoute(
      context: context,
      child: DesktopQuickSearchDialog(
        conversations: conversations,
        projects: projects,
        busyIds: busyIds,
        attentionIds: attentionIds,
        transcript: transcript,
        storedTranscript: storedTranscript,
        quickActions: quickActions,
        showProjects: onSelectProject != null,
      ),
    ),
  );
  if (!context.mounted) return null;
  switch (result) {
    case _PaletteChatItem(:final record):
      return record.id;
    case _PaletteActionItem(:final action):
      await action.onSelected();
    case _PaletteProjectItem(:final project):
      onSelectProject?.call(project.cwd);
    case null:
      break;
  }
  return null;
}

class _QuickSearchRoute extends RawDialogRoute<_PaletteSelectable> {
  _QuickSearchRoute({required BuildContext context, required Widget child})
    : glass = LiquidGlassScope.of(context),
      super(
        barrierLabel: MaterialLocalizations.of(context)
            .modalBarrierDismissLabel,
        barrierColor: Theme.of(context).colorScheme.scrim
            .withValues(alpha: 0.24),
        transitionDuration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 160),
        pageBuilder: (context, _, _) => SafeArea(
          child: Padding(
            padding: EdgeInsets.only(
              bottom: MediaQuery.viewInsetsOf(context).bottom,
            ),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Center(
                child: SizedBox(width: 680, height: 492, child: child),
              ),
            ),
          ),
        ),
        transitionBuilder: (_, animation, _, child) {
          final curved = animation.drive(
            CurveTween(curve: Curves.easeOutCubic),
          );
          return FadeTransition(
            opacity: curved,
            child: ScaleTransition(
              scale: Tween<double>(begin: 0.97, end: 1).animate(curved),
              child: child,
            ),
          );
        },
      );

  final bool glass;

  @override
  Widget buildModalBarrier() {
    final barrier = super.buildModalBarrier();
    return glass ? wrapOmniGlassModalBarrier(barrier) : barrier;
  }
}

class DesktopQuickSearchDialog extends StatefulWidget {
  final List<DesktopConversationRecord> conversations;
  final List<DesktopProjectGroup> projects;
  final Set<String> busyIds;
  final Set<String> attentionIds;
  final String? Function(String id, String query)? transcript;
  final Future<String?> Function(String id, String query)? storedTranscript;
  final List<DesktopQuickSearchAction> quickActions;
  final bool showProjects;

  const DesktopQuickSearchDialog({
    super.key,
    required this.conversations,
    required this.projects,
    required this.busyIds,
    this.attentionIds = const <String>{},
    this.transcript,
    this.storedTranscript,
    this.quickActions = const <DesktopQuickSearchAction>[],
    this.showProjects = false,
  });

  @override
  State<DesktopQuickSearchDialog> createState() =>
      _DesktopQuickSearchDialogState();
}

class _DesktopQuickSearchDialogState extends State<DesktopQuickSearchDialog> {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focusNode = FocusNode();
  final ScrollController _scrollController = ScrollController();
  final _itemKeys = <GlobalKey>[];
  late final _projectNames = {for (final p in widget.projects) p.cwd: p.name};
  late final _sortedChats = [...widget.conversations]
    ..sort((a, b) {
      if (a.archived != b.archived) return a.archived ? 1 : -1;
      if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
      return b.updatedAt.compareTo(a.updatedAt);
    });

  String _lastQuery = '';
  Timer? _searchTimer;
  int _queryRevision = 0;
  final _snippets = <String, String?>{};
  _QuickSearchTab _tab = _QuickSearchTab.all;
  int _highlightIndex = 0;
  List<_PaletteRow> _rows = const <_PaletteRow>[];
  List<_PaletteSelectable> _selectables = const <_PaletteSelectable>[];

  List<_QuickSearchTab> get _availableTabs => <_QuickSearchTab>[
    _QuickSearchTab.all,
    _QuickSearchTab.chats,
    if (widget.quickActions.isNotEmpty) _QuickSearchTab.actions,
    if (widget.showProjects && widget.projects.isNotEmpty)
      _QuickSearchTab.projects,
    _QuickSearchTab.content,
  ];

  @override
  void initState() {
    super.initState();
    _rebuildRows('');
    _controller.addListener(_onControllerChanged);
  }

  @override
  void dispose() {
    _searchTimer?.cancel();
    _controller.removeListener(_onControllerChanged);
    _controller.dispose();
    _focusNode.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    if (_controller.text == _lastQuery) return;
    _rebuildRows(_controller.text);
  }

  String _projectLabel(String cwd) {
    return _projectNames[cwd] ?? desktopProjectDisplayName(cwd);
  }

  void _rebuildRows(String query, {bool addingMatches = false}) {
    if (!addingMatches) {
      _queryRevision++;
      _searchTimer?.cancel();
      _snippets.clear();
    }
    _lastQuery = query;
    final q = query.trim().toLowerCase();
    final pending = <String>[];

    final matchingActions = <_PaletteActionItem>[];
    if (_tab == _QuickSearchTab.all || _tab == _QuickSearchTab.actions) {
      for (final action in widget.quickActions) {
        if (_tab == _QuickSearchTab.all &&
            q.isEmpty &&
            matchingActions.length == 2) {
          break;
        }
        if (q.isEmpty ||
            action.label.toLowerCase().contains(q) ||
            action.keywords.toLowerCase().contains(q)) {
          matchingActions.add(_PaletteActionItem(action));
        }
      }
    }

    final matchingChats = <_PaletteChatItem>[];
    if (_tab == _QuickSearchTab.all ||
        _tab == _QuickSearchTab.chats ||
        _tab == _QuickSearchTab.content) {
      final contentOnly = _tab == _QuickSearchTab.content;
      final limit = _tab == _QuickSearchTab.all && q.isEmpty ? 5 : 40;
      for (final chat in _sortedChats) {
        if (matchingChats.length >= limit) break;
        if (!contentOnly &&
            (q.isEmpty ||
                chat.title.toLowerCase().contains(q) ||
                (!chat.projectless &&
                    (chat.cwd.toLowerCase().contains(q) ||
                        _projectLabel(chat.cwd).toLowerCase().contains(q))) ||
                chat.presetId.toLowerCase().contains(q) ||
                chat.thread.branch?.toLowerCase().contains(q) == true)) {
          matchingChats.add(_PaletteChatItem(chat));
          continue;
        }
        final preview = chat.lastPreview.trim();
        final match = q.isEmpty
            ? null
            : _snippets.putIfAbsent(chat.id, () => widget.transcript?.call(chat.id, q));
        if (!addingMatches && q.isNotEmpty && match == null && widget.storedTranscript != null) {
          pending.add(chat.id);
        }
        if (match != null ||
            (preview.isNotEmpty && preview.toLowerCase().contains(q))) {
          matchingChats.add(_PaletteChatItem(chat, snippet: match ?? preview));
        }
      }
    }

    final matchingProjects = <_PaletteProjectItem>[];
    if (widget.showProjects &&
        (_tab == _QuickSearchTab.all || _tab == _QuickSearchTab.projects)) {
      final limit = _tab == _QuickSearchTab.all && q.isEmpty ? 4 : 30;
      for (final project in widget.projects) {
        if (matchingProjects.length >= limit) break;
        if (q.isEmpty ||
            project.name.toLowerCase().contains(q) ||
            project.cwd.toLowerCase().contains(q)) {
          matchingProjects.add(_PaletteProjectItem(project));
        }
      }
    }

    final showHeaders =
        _tab == _QuickSearchTab.all &&
        (matchingActions.isNotEmpty || matchingProjects.isNotEmpty);
    final rows = <_PaletteRow>[
      if (showHeaders && matchingActions.isNotEmpty)
        const _PaletteSectionHeader('快捷操作'),
      ...matchingActions,
      if (showHeaders && matchingChats.isNotEmpty)
        const _PaletteSectionHeader('会话'),
      ...matchingChats,
      if (showHeaders && matchingProjects.isNotEmpty)
        const _PaletteSectionHeader('项目'),
      ...matchingProjects,
    ];
    final items = rows.whereType<_PaletteSelectable>().toList(growable: false);
    while (_itemKeys.length < items.length) {
      _itemKeys.add(GlobalKey());
    }
    final previous = addingMatches && _selectables.isNotEmpty
        ? _selectables[_highlightIndex].target
        : null;
    final next = previous == null ? -1 : items.indexWhere((item) => item.target == previous);
    if (!addingMatches && _scrollController.hasClients) _scrollController.jumpTo(0);
    setState(() {
      _rows = rows;
      _selectables = items;
      _highlightIndex = next < 0 ? 0 : next;
    });

    if (pending.isNotEmpty) {
      final revision = _queryRevision;
      _searchTimer = Timer(const Duration(milliseconds: 150), () {
        unawaited(_searchDisk(pending, q, revision));
      });
    }
  }

  // One file at a time bounds decoded history. Superseded searches stop at
  // the next await and cannot replace results or move keyboard selection.
  Future<void> _searchDisk(List<String> ids, String q, int revision) async {
    final lookup = widget.storedTranscript!;
    var matches = 0;
    var needsRefresh = false;
    for (final id in ids) {
      if (!mounted || revision != _queryRevision) return;
      String? match;
      try {
        match = await lookup(id, q);
      } on Object {
        continue;
      }
      if (!mounted || revision != _queryRevision) return;
      if (match == null) continue;
      _snippets[id] = match;
      matches++;
      needsRefresh = true;
      if (matches == 1 || matches % 8 == 0) {
        _rebuildRows(_lastQuery, addingMatches: true);
        needsRefresh = false;
      }
      if (matches == 40) break;
    }
    if (needsRefresh && mounted && revision == _queryRevision) {
      _rebuildRows(_lastQuery, addingMatches: true);
    }
  }

  void _selectTab(_QuickSearchTab next) {
    if (_tab == next) return;
    _tab = next;
    _rebuildRows(_controller.text);
    _focusNode.requestFocus();
  }

  void _activate(_PaletteSelectable item) {
    if (ModalRoute.isCurrentOf(context) == true) {
      Navigator.of(context).pop(item);
    }
  }

  void _moveHighlight(int delta) {
    if (_selectables.isEmpty) return;
    final next = (_highlightIndex + delta) % _selectables.length;
    final movingDown = next > _highlightIndex;
    setState(() => _highlightIndex = next);
    final ctx = _itemKeys[next].currentContext;
    if (ctx != null) {
      unawaited(
        Scrollable.ensureVisible(
          ctx,
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 100),
          alignmentPolicy: movingDown
              ? ScrollPositionAlignmentPolicy.keepVisibleAtEnd
              : ScrollPositionAlignmentPolicy.keepVisibleAtStart,
        ),
      );
    }
  }

  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (!_controller.value.composing.isCollapsed) {
      return KeyEventResult.skipRemainingHandlers;
    }
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isMetaPressed ||
        keyboard.isAltPressed ||
        keyboard.isControlPressed) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.tab) {
      final tabs = _availableTabs;
      final current = tabs.indexOf(_tab);
      final delta = keyboard.isShiftPressed ? -1 : 1;
      _selectTab(tabs[(current + delta + tabs.length) % tabs.length]);
      return KeyEventResult.handled;
    }
    if (keyboard.isShiftPressed) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
      _moveHighlight(1);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
      _moveHighlight(-1);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter) {
      if (event is KeyDownEvent && _selectables.isNotEmpty) {
        _activate(_selectables[_highlightIndex]);
      }
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      Navigator.of(context).maybePop();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final isDark = context.isDarkTheme;
    final highlightFill = palette.textPrimary.withValues(
      alpha: isDark ? 0.095 : 0.06,
    );
    final dividerColor = palette.borderSubtle.withValues(
      alpha: isDark ? 0.72 : 0.88,
    );
    final hintText = widget.quickActions.isNotEmpty
        ? '搜索会话、操作或项目…'
        : '搜索会话或消息内容…';
    final tabs = _availableTabs;
    var selectableCursor = 0;

    return FocusScope(
      autofocus: true,
      onKeyEvent: _onKeyEvent,
      child: OmniGlassPanel(
        key: const ValueKey('desktop-quick-search-card'),
        borderRadius: BorderRadius.circular(18),
        child: Material(
          type: MaterialType.transparency,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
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
                        key: const ValueKey('quick-search-field'),
                        controller: _controller,
                        focusNode: _focusNode,
                        autofocus: true,
                        autocorrect: false,
                        enableSuggestions: false,
                        style: TextStyle(
                          fontSize: 14.5,
                          height: 1.35,
                          color: palette.textPrimary,
                        ),
                        decoration: InputDecoration(
                          isDense: true,
                          filled: false,
                          border: InputBorder.none,
                          focusedBorder: InputBorder.none,
                          enabledBorder: InputBorder.none,
                          contentPadding: EdgeInsets.zero,
                          hintText: hintText,
                          hintStyle: TextStyle(
                            fontSize: 14.5,
                            color: palette.textTertiary,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 52),
                    if (_controller.text.isNotEmpty)
                      DesktopToolbarIconButton(
                        icon: LucideIcons.x,
                        tooltip: '清除',
                        size: 26,
                        iconSize: 14,
                        onPressed: () {
                          _controller.clear();
                          _focusNode.requestFocus();
                        },
                      ),
                  ],
                ),
              ),
              Divider(height: 1, thickness: 0.65, color: dividerColor),
              Expanded(
                child: _selectables.isEmpty
                    ? Center(
                        child: Text(
                          _tab == _QuickSearchTab.content &&
                                  _controller.text.trim().isEmpty
                              ? '输入关键词以搜索聊天记录内容'
                              : '未找到匹配的结果',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: palette.textTertiary,
                            fontSize: 13,
                          ),
                        ),
                      )
                    : SingleChildScrollView(
                        controller: _scrollController,
                        padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (final row in _rows)
                              if (row is _PaletteSectionHeader)
                                Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                    10,
                                    8,
                                    10,
                                    4,
                                  ),
                                  child: Text(
                                    row.title,
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w500,
                                      color: palette.textTertiary,
                                    ),
                                  ),
                                )
                              else if (row is _PaletteSelectable)
                                _buildSelectableRow(
                                  context,
                                  row: row,
                                  index: selectableCursor++,
                                  highlightFill: highlightFill,
                                ),
                          ],
                        ),
                      ),
              ),
              Divider(height: 1, thickness: 0.65, color: dividerColor),
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 7, 10, 8),
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final tab in tabs) ...[
                        _FilterPill(
                          key: ValueKey('quick-search-tab-${tab.name}'),
                          label: tab.label,
                          selected: tab == _tab,
                          onTap: () => _selectTab(tab),
                        ),
                        const SizedBox(width: 4),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSelectableRow(
    BuildContext context, {
    required _PaletteSelectable row,
    required int index,
    required Color highlightFill,
  }) {
    final highlighted = index == _highlightIndex;
    final palette = context.omniPalette;
    final Widget content;
    final Key? rowKey;

    switch (row) {
      case _PaletteActionItem(:final action):
        rowKey = ValueKey('quick-search-action-${action.id}');
        content = Row(
          children: [
            Icon(
              action.icon,
              size: 15,
              color: highlighted ? palette.textPrimary : palette.textSecondary,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                action.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w400,
                  color: palette.textPrimary,
                ),
              ),
            ),
            if (action.shortcut != null)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: palette.textPrimary.withValues(alpha: 0.06),
                  borderRadius: BorderRadius.circular(5),
                ),
                child: Text(
                  action.shortcut!,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: palette.textTertiary,
                    height: 1.15,
                  ),
                ),
              ),
          ],
        );
      case _PaletteChatItem(:final record, :final snippet):
        rowKey = ValueKey('quick-search-item-${record.id}');
        final busy = widget.busyIds.contains(record.id);
        final unread = widget.attentionIds.contains(record.id);
        final projectLabel = record.projectless
            ? null
            : _projectLabel(record.cwd);
        content = Row(
          crossAxisAlignment: snippet != null
              ? CrossAxisAlignment.start
              : CrossAxisAlignment.center,
          children: [
            Padding(
              padding: EdgeInsets.only(top: snippet != null ? 2 : 0),
              child: _ChatLeadingStatus(
                presetId: record.presetId,
                busy: busy,
                unread: unread,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    record.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w400,
                      color: palette.textPrimary,
                    ),
                  ),
                  if (snippet != null && snippet.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      snippet,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        color: palette.textSecondary,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (record.archived) ...[
              const SizedBox(width: 8),
              const OmniStatusTag(label: '已归档', tone: OmniStatusTone.neutral),
            ] else if (projectLabel != null && projectLabel.isNotEmpty) ...[
              const SizedBox(width: 12),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 136),
                child: Text(
                  projectLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: palette.textTertiary),
                ),
              ),
            ],
          ],
        );
      case _PaletteProjectItem(:final project):
        rowKey = ValueKey('quick-search-project-${project.cwd}');
        content = Row(
          children: [
            Icon(
              LucideIcons.folder,
              size: 15,
              color: highlighted ? palette.textPrimary : palette.textSecondary,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                project.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 13.5, color: palette.textPrimary),
              ),
            ),
            const SizedBox(width: 12),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 180),
              child: Text(
                desktopShortCwd(project.cwd, maxLength: 28),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: palette.textTertiary),
              ),
            ),
          ],
        );
    }

    return MouseRegion(
      key: _itemKeys[index],
      cursor: SystemMouseCursors.click,
      onHover: (_) {
        if (_highlightIndex != index) {
          setState(() => _highlightIndex = index);
        }
      },
      child: Material(
        key: rowKey,
        color: highlighted ? highlightFill : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          hoverColor: Colors.transparent,
          onTap: () => _activate(row),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: content,
          ),
        ),
      ),
    );
  }
}

class _ChatLeadingStatus extends StatelessWidget {
  const _ChatLeadingStatus({
    required this.presetId,
    required this.busy,
    required this.unread,
  });

  final String presetId;
  final bool busy;
  final bool unread;

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    if (busy) {
      return SizedBox.square(
        dimension: 15,
        child: CircularProgressIndicator(
          strokeWidth: 1.7,
          color: palette.brandPrimary,
        ),
      );
    }
    return SizedBox.square(
      dimension: 16,
      child: Stack(
        clipBehavior: Clip.none,
        alignment: Alignment.center,
        children: [
          AgentBrandIcon(
            agentId: presetId,
            size: 15,
            fallbackColor: palette.textSecondary,
          ),
          if (unread)
            Positioned(
              right: -2,
              bottom: -1,
              child: Container(
                width: 6.5,
                height: 6.5,
                decoration: BoxDecoration(
                  color: palette.brandPrimary,
                  shape: BoxShape.circle,
                  border: Border.all(color: palette.surfacePrimary, width: 1),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _FilterPill extends StatefulWidget {
  const _FilterPill({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  State<_FilterPill> createState() => _FilterPillState();
}

class _FilterPillState extends State<_FilterPill> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final isDark = context.isDarkTheme;
    final bg = widget.selected
        ? palette.textPrimary.withValues(alpha: isDark ? 0.13 : 0.085)
        : _hovered
        ? palette.textPrimary.withValues(alpha: isDark ? 0.06 : 0.04)
        : Colors.transparent;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4.5),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(
            widget.label,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: widget.selected ? FontWeight.w500 : FontWeight.w400,
              color: widget.selected
                  ? palette.textPrimary
                  : palette.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}
