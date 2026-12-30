import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:ui/desktop/desktop_models.dart';
import 'package:ui/features/home/widgets/home_search_header.dart';
import 'package:ui/theme/theme_context.dart';
import 'package:ui/widgets/agent_brand_icon.dart';
import 'package:ui/widgets/omni_glass.dart';
import 'package:ui/widgets/omni_menu.dart';
import 'package:ui/widgets/omni_status_tag.dart';

Future<String?> showDesktopQuickSearchDialog(
  BuildContext context, {
  required List<DesktopConversationRecord> conversations,
  required List<DesktopProjectGroup> projects,
  required Set<String> busyIds,
  String? Function(String id, String query)? transcript,
}) {
  return showOmniGlassBottomSheet<String>(
    context: context,
    backgroundColor: Colors.transparent,
    elevation: 0,
    isScrollControlled: true,
    isDismissible: true,
    enableDrag: true,
    useSafeArea: true,
    showDragHandle: false,
    constraints: const BoxConstraints(maxWidth: 680),
    builder: (_) => DesktopQuickSearchDialog(
      conversations: conversations,
      projects: projects,
      busyIds: busyIds,
      transcript: transcript,
    ),
  );
}

class DesktopQuickSearchDialog extends StatefulWidget {
  final List<DesktopConversationRecord> conversations;
  final List<DesktopProjectGroup> projects;
  final Set<String> busyIds;
  final String? Function(String id, String query)? transcript;

  const DesktopQuickSearchDialog({
    super.key,
    required this.conversations,
    required this.projects,
    required this.busyIds,
    this.transcript,
  });

  @override
  State<DesktopQuickSearchDialog> createState() =>
      _DesktopQuickSearchDialogState();
}

class _DesktopQuickSearchDialogState extends State<DesktopQuickSearchDialog> {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focusNode = FocusNode();
  String _lastQuery = '';
  final _snippets = <String, String>{};
  int _highlightIndex = 0;
  List<DesktopConversationRecord> _results =
      const <DesktopConversationRecord>[];

  @override
  void initState() {
    super.initState();
    _updateResults('');
    _controller.addListener(_onControllerChanged);
  }

  @override
  void dispose() {
    _controller.removeListener(_onControllerChanged);
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    if (_controller.text == _lastQuery) return;
    _updateResults(_controller.text);
  }

  void _updateResults(String query) {
    _lastQuery = query;
    _snippets.clear();
    final q = query.trim().toLowerCase();
    final list = <DesktopConversationRecord>[...widget.conversations]
      ..sort((a, b) {
        if (a.archived != b.archived) return a.archived ? 1 : -1;
        if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
        return b.updatedAt.compareTo(a.updatedAt);
      });
    if (!mounted) return;
    setState(() {
      _results = q.isEmpty
          ? list.take(30).toList(growable: false)
          : list
                .where((c) {
                  if (c.title.toLowerCase().contains(q) ||
                      c.cwd.toLowerCase().contains(q) ||
                      c.presetId.toLowerCase().contains(q) ||
                      c.thread.branch?.toLowerCase().contains(q) == true) {
                    return true;
                  }
                  final match = widget.transcript?.call(c.id, q);
                  if (match != null) _snippets[c.id] = match;
                  return match != null ||
                      c.lastPreview.toLowerCase().contains(q);
                })
                .take(40)
                .toList(growable: false);
      _highlightIndex = 0;
    });
  }

  void _confirmHighlighted() {
    if (_results.isEmpty) return;
    final index = _highlightIndex.clamp(0, _results.length - 1);
    Navigator.of(context).pop(_results[index].id);
  }

  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (!_controller.value.composing.isCollapsed) {
      return KeyEventResult.skipRemainingHandlers;
    }
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isMetaPressed ||
        keyboard.isAltPressed ||
        keyboard.isShiftPressed ||
        keyboard.isControlPressed) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
      if (_results.isNotEmpty) {
        setState(
          () => _highlightIndex = (_highlightIndex + 1) % _results.length,
        );
      }
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
      if (_results.isNotEmpty) {
        setState(
          () => _highlightIndex =
              (_highlightIndex - 1 + _results.length) % _results.length,
        );
      }
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter) {
      _confirmHighlighted();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      Navigator.of(context).maybePop();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  String _projectLabel(String cwd) {
    for (final project in widget.projects) {
      if (project.cwd == cwd) return project.name;
    }
    return desktopProjectDisplayName(cwd);
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final maxHeight = MediaQuery.sizeOf(context).height * 0.78;
    return FocusScope(
      autofocus: true,
      onKeyEvent: _onKeyEvent,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: OmniGlassSheet(
          child: Material(
            type: MaterialType.transparency,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                HomeSearchHeader(
                  searching: true,
                  agentSwitcher: const Text('搜索会话'),
                  updateIndicator: const SizedBox.shrink(),
                  controller: _controller,
                  focusNode: _focusNode,
                  isSearching: false,
                  searchFieldKey: const ValueKey('quick-search-field'),
                  onSearch: _focusNode.requestFocus,
                  onClose: () => Navigator.of(context).maybePop(),
                  menuButton: IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.of(context).maybePop(),
                    icon: const Icon(LucideIcons.x, size: 20),
                  ),
                ),
                Divider(
                  height: 1,
                  thickness: 0.65,
                  color: palette.borderSubtle,
                ),
                Flexible(
                  child: _results.isEmpty
                      ? Padding(
                          padding: const EdgeInsets.all(28),
                          child: Text(
                            '未找到匹配的会话',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: palette.textTertiary,
                              fontSize: 13,
                            ),
                          ),
                        )
                      : ListView.builder(
                          shrinkWrap: true,
                          padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
                          itemCount: _results.length,
                          itemBuilder: (context, index) {
                            final item = _results[index];
                            final highlighted = index == _highlightIndex;
                            final busy = widget.busyIds.contains(item.id);
                            return Padding(
                              padding: const EdgeInsets.only(bottom: 2),
                              child: Container(
                                key: ValueKey('quick-search-item-${item.id}'),
                                decoration: BoxDecoration(
                                  color: highlighted
                                      ? palette.accentPrimary.withValues(
                                          alpha: 0.1,
                                        )
                                      : null,
                                  borderRadius: BorderRadius.circular(14),
                                ),
                                child: MouseRegion(
                                  onEnter: (_) {
                                    if (_highlightIndex != index) {
                                      setState(() => _highlightIndex = index);
                                    }
                                  },
                                  child: OmniMenuItem(
                                    label: item.title,
                                    subtitle:
                                        _snippets[item.id] ??
                                        (item.projectless
                                            ? '无项目'
                                            : '${_projectLabel(item.cwd)} · ${desktopShortCwd(item.cwd, maxLength: 40)}'),
                                    selected: highlighted,
                                    leading: busy
                                        ? SizedBox.square(
                                            dimension: 16,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 1.8,
                                              color: palette.accentPrimary,
                                            ),
                                          )
                                        : AgentBrandIcon(
                                            agentId: item.presetId,
                                            size: 18,
                                            fallbackColor:
                                                palette.textSecondary,
                                          ),
                                    trailing: item.archived
                                        ? const OmniStatusTag(
                                            label: '已归档',
                                            tone: OmniStatusTone.neutral,
                                          )
                                        : highlighted
                                        ? Icon(
                                            LucideIcons.cornerDownLeft,
                                            size: 15,
                                            color: palette.textTertiary,
                                          )
                                        : null,
                                    onTap: () =>
                                        Navigator.of(context).pop(item.id),
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
