import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:ui/desktop/shell/desktop_detail.dart';
import 'package:ui/desktop/shell/desktop_notifications.dart';
import 'package:ui/desktop/shell/desktop_input_field.dart';
import 'package:ui/desktop/shell/workbench_sheet.dart';
import 'package:ui/theme/theme_context.dart';

import 'workspace_git.dart';
import 'workspace_theme.dart';

class WorkspaceReviewView extends StatefulWidget {
  const WorkspaceReviewView({
    super.key,
    required this.git,
    required this.comparison,
    required this.onBack,
    this.initialPath,
    this.onComment,
    this.onRestore,
    this.restoreDeletes,
  });
  final WorkspaceGit git;
  final WorkspaceComparison comparison;
  final VoidCallback onBack;
  final String? initialPath;
  final ValueChanged<String>? onComment;
  final Future<void> Function(String path, bool redo)? onRestore;
  final bool Function(String path, bool redo)? restoreDeletes;
  @override
  State<WorkspaceReviewView> createState() => _WorkspaceReviewViewState();
}

class _WorkspaceReviewViewState extends State<WorkspaceReviewView> {
  final _filter = TextEditingController();
  final _search = FocusNode();
  final _scroll = ScrollController();
  String? _error;
  String? _path;
  int? _anchor;
  int? _end;
  int _added = 0;
  final _undone = <String>{};
  bool _restoring = false;
  int _generation = 0;
  bool _loading = false;
  List<WorkspaceReviewLine> _lines = const [];
  List<int> _indices = const [];

  @override
  void initState() {
    super.initState();
    _filter.addListener(_match);
    if (widget.comparison.files.isNotEmpty) {
      final preferred = widget.initialPath;
      final initial =
          preferred != null &&
              widget.comparison.files.any((f) => f.path == preferred)
          ? preferred
          : widget.comparison.files.first.path;
      _load(initial);
    }
  }

  @override
  void dispose() {
    _filter.dispose();
    _search.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _match() {
    final q = _filter.text.toLowerCase();
    setState(() {
      _anchor = null;
      _end = null;
      _indices = [
        for (var i = 0; i < _lines.length; i++)
          if (q.isEmpty || _lines[i].line.text.toLowerCase().contains(q)) i,
      ];
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  Future<void> _load(String path) async {
    final request = ++_generation;
    setState(() {
      _path = path;
      _lines = const [];
      _indices = const [];
      _loading = true;
      _error = null;
      _anchor = null;
      _end = null;
    });
    try {
      final data = await widget.git.readComparison(widget.comparison, path);
      if (!mounted || request != _generation) return;
      final raw = WorkspaceGit.parseDiffLines(data);
      _lines = WorkspaceReviewLine.number(raw.take(20000).toList());
      _match();
      if (raw.length > _lines.length) _error = '当前显示前 20,000 行，完整补丁请在终端查看。';
    } catch (e) {
      if (mounted && request == _generation) _error = workbenchError(e);
    } finally {
      if (mounted && request == _generation) setState(() => _loading = false);
    }
  }

  Future<void> _restore() async {
    final path = _path;
    if (path == null || widget.onRestore == null || _restoring) return;
    final redo = _undone.contains(path);
    final remove = widget.restoreDeletes?.call(path, redo) == true;
    final action = redo ? '重做' : '撤销';
    final accepted = await confirmWorkbenchAction(
      context,
      title: '$action「$path」的改动？',
      message:
          '${remove ? "将移除此文件。" : "将此文件还原到本轮${redo ? "结束后" : "开始前"}的内容。"}只处理这一个文件。当前会话、暂存区和提交保持不变。',
      action: remove ? '移除文件' : action,
      destructive: true,
    );
    if (!accepted || !mounted) return;
    setState(() {
      _restoring = true;
      _error = null;
    });
    try {
      await widget.onRestore!(path, redo);
      if (!mounted) return;
      setState(() {
        if (redo) {
          _undone.remove(path);
        } else {
          _undone.add(path);
        }
        _anchor = null;
        _end = null;
      });
      showDesktopNotification(
        context,
        '已$action $path',
        tone: DesktopNotificationTone.success,
      );
    } catch (e) {
      if (mounted) setState(() => _error = workbenchError(e));
    } finally {
      if (mounted) setState(() => _restoring = false);
    }
  }

  Future<void> _comment() async {
    if (_anchor == null || _end == null) return;
    final start = math.min(_anchor!, _end!);
    final end = math.max(_anchor!, _end!);
    try {
      String create(String instruction) => WorkspaceReviewLine.comment(
        path: _path!,
        source: widget.comparison.range,
        instruction: instruction,
        lines: _lines,
        start: start,
        end: end,
      );
      create('');
      final text = await editWorkbenchText(
        context,
        title: '添加审阅意见 · ${end - start + 1} 行',
        hint: '将意见和选中的差异加入当前会话草稿',
        action: '加入草稿',
        lines: 4,
      );
      if (!mounted || text == null || text.trim().isEmpty) return;
      widget.onComment?.call(create(text));
      setState(() {
        _added++;
        _anchor = null;
        _end = null;
        _error = null;
      });
    } catch (e) {
      if (mounted) setState(() => _error = workbenchError(e));
    }
  }

  Widget _row(int index) {
    final item = _lines[index];
    final scheme = Theme.of(context).colorScheme;
    final selected =
        _anchor != null &&
        _end != null &&
        index >= math.min(_anchor!, _end!) &&
        index <= math.max(_anchor!, _end!);
    final gutter = WorkspaceStyle.mono(
      fontSize: 11,
      color: scheme.onSurfaceVariant,
    );
    final canSelect = widget.onComment != null && item.canComment;
    return ColoredBox(
      color: selected
          ? scheme.primary.withValues(alpha: .16)
          : WorkspaceStyle.diffLineBackground(item.line.kind, scheme) ??
                Colors.transparent,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Tooltip(
            message: canSelect ? '点击行号选择，按住 ⇧ 点击可选多行' : '',
            child: InkWell(
              key: ValueKey('review-line-$index'),
              onTap: !canSelect
                  ? null
                  : () {
                      setState(() {
                        if (!HardwareKeyboard.instance.isShiftPressed ||
                            _anchor == null) {
                          _anchor = index;
                        }
                        _end = index;
                        _error = null;
                      });
                    },
              child: Container(
                width: 94,
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        item.before?.toString() ?? '',
                        textAlign: TextAlign.right,
                        style: gutter,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        item.after?.toString() ?? '',
                        textAlign: TextAlign.right,
                        style: gutter,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              child: Text(
                item.line.text,
                style: WorkspaceStyle.mono(
                  fontSize: 12,
                  color: WorkspaceStyle.diffLineText(item.line.kind, scheme),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final view = widget.comparison;
    final turn = view.turnDiffs != null;
    final redo = _undone.contains(_path);
    final prefix = turn
        ? '${widget.onRestore == null ? "仅查看 · " : ""}本轮期间的工作区变化，可能包含其他编辑'
        : view.range;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyF, meta: true):
            _search.requestFocus,
      },
      child: Focus(
        autofocus: true,
        child: DesktopDetailPane(
          key: const ValueKey('git-review'),
          maxWidth: 1180,
          title: view.label,
          leading: DesktopBackButton(
            label: turn ? '返回会话' : 'Git 与工作树',
            onTap: widget.onBack,
          ),
          insetTrafficLights: true,
          subtitle:
              '$prefix · ${view.files.length} 个文件${_added == 0 ? "" : " · 已向会话草稿添加 $_added 条意见"}',
          error: _error,
          busy: _loading || _restoring,
          actions: [
            if (widget.onRestore != null)
              TextButton.icon(
                key: const ValueKey('turn-restore-file'),
                onPressed: _loading || _restoring || _path == null
                    ? null
                    : _restore,
                icon: Icon(
                  redo ? LucideIcons.redo2 : LucideIcons.undo2,
                  size: 15,
                ),
                label: Text(redo ? '重做此文件改动' : '撤销此文件改动'),
              ),
            if (!turn)
              IconButton(
                tooltip: '复制提交 ID',
                icon: const Icon(LucideIcons.copy, size: 15),
                onPressed: () =>
                    Clipboard.setData(ClipboardData(text: view.target)),
              ),
            if (widget.onComment != null)
              FilledButton.icon(
                onPressed: _anchor == null ? null : _comment,
                icon: const Icon(LucideIcons.messageSquarePlus, size: 15),
                label: const Text('添加评论'),
              ),
            if (!turn)
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('返回会话'),
              ),
          ],
          child: view.files.isEmpty
              ? const Center(child: Text('没有文件变化'))
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: DropdownButtonHideUnderline(
                            child: DropdownButton<String>(
                              isExpanded: true,
                              value: _path,
                              menuMaxHeight: 420,
                              onChanged: _restoring
                                  ? null
                                  : (value) {
                                      if (value != null) _load(value);
                                    },
                              items: [
                                for (final file in view.files)
                                  DropdownMenuItem(
                                    value: file.path,
                                    child: Row(
                                      children: [
                                        Expanded(
                                          child: Text(
                                            file.path,
                                            overflow: TextOverflow.ellipsis,
                                            maxLines: 1,
                                            style: const TextStyle(
                                              fontSize: 13,
                                            ),
                                          ),
                                        ),
                                        const SizedBox(width: 8),
                                        Text(
                                          file.binary
                                              ? '二进制'
                                              : '+${file.added}  −${file.removed}',
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: palette.textSecondary,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(width: 16),
                        SizedBox(
                          width: 200,
                          child: DesktopSearchField(
                            controller: _filter,
                            focusNode: _search,
                            hintText: '查找差异  ⌘F',
                            height: 32,
                            fontSize: 12.5,
                            iconSize: 14,
                            horizontalPadding: 10,
                            unfocusOnTapOutside: true,
                          ),
                        ),
                      ],
                    ),
                    if (widget.onComment != null)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: Text(
                          '点击行号选择代码，按住 ⇧ 点击另一行可选择范围。',
                          style: TextStyle(
                            fontSize: 12,
                            color: palette.textSecondary,
                          ),
                        ),
                      ),
                    Divider(height: 1, color: palette.borderSubtle),
                    Expanded(
                      child: _indices.isEmpty
                          ? Center(child: Text(_loading ? '正在读取…' : '没有匹配的行'))
                          : SelectionArea(
                              child: ListView.builder(
                                controller: _scroll,
                                itemCount: _indices.length,
                                padding: const EdgeInsets.only(
                                  top: 8,
                                  bottom: 28,
                                ),
                                itemBuilder: (_, i) => _row(_indices[i]),
                              ),
                            ),
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}
