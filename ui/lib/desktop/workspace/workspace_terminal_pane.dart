import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:ui/theme/theme_context.dart';

import 'workspace_terminal.dart';
import 'workspace_theme.dart';

/// 终端面板:实时输出 + 单行输入 + 历史回退 + 中止。
class WorkspaceTerminalPane extends StatefulWidget {
  const WorkspaceTerminalPane({super.key, required this.controller});

  final WorkspaceTerminal controller;

  @override
  State<WorkspaceTerminalPane> createState() => _WorkspaceTerminalPaneState();
}

class _WorkspaceTerminalPaneState extends State<WorkspaceTerminalPane> {
  final ScrollController _scrollController = ScrollController();
  final TextEditingController _inputController = TextEditingController();
  bool _followOutput = true;
  int? _historyIndex;
  String? _draft;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onControllerChanged);
    _scrollController.addListener(_onScroll);
    _inputController.addListener(_onInputChanged);
  }

  @override
  void didUpdateWidget(WorkspaceTerminalPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onControllerChanged);
      widget.controller.addListener(_onControllerChanged);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    _scrollController.dispose();
    _inputController.dispose();
    super.dispose();
  }

  void _onScroll() {
    final direction = _scrollController.position.userScrollDirection;
    if (direction == ScrollDirection.reverse) {
      _followOutput = false;
    } else if (direction == ScrollDirection.forward) {
      _followOutput = true;
    }
  }

  void _onControllerChanged() {
    if (_followOutput && _scrollController.hasClients) {
      _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
    }
    if (mounted) {
      setState(() {});
    }
  }

  void _onInputChanged() {
    if (_historyIndex == null && _draft != _inputController.text) {
      _draft = _inputController.text;
    }
  }

  Future<void> _run() async {
    final command = _inputController.text;
    if (command.trim().isEmpty) {
      return;
    }
    _historyIndex = null;
    _draft = null;
    setState(() {});
    await widget.controller.run(command);
  }

  void _historyBack() {
    final history = widget.controller.history;
    if (history.isEmpty) {
      return;
    }
    if (_historyIndex == null) {
      _draft = _inputController.text;
      _historyIndex = history.length - 1;
    } else if (_historyIndex! > 0) {
      _historyIndex = _historyIndex! - 1;
    }
    _inputController.text = history[_historyIndex!];
    _inputController.selection = TextSelection.collapsed(
      offset: _inputController.text.length,
    );
  }

  void _historyForward() {
    final history = widget.controller.history;
    if (_historyIndex == null) {
      return;
    }
    if (_historyIndex! < history.length - 1) {
      _historyIndex = _historyIndex! + 1;
      _inputController.text = history[_historyIndex!];
    } else {
      _historyIndex = null;
      _inputController.text = _draft ?? '';
    }
    _inputController.selection = TextSelection.collapsed(
      offset: _inputController.text.length,
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final controller = widget.controller;
    return ColoredBox(
      color: palette.pageBackground,
      child: Column(
        children: [
          Expanded(
            child: controller.output.isEmpty
                ? Center(
                    child: Text(
                      '在下方输入命令,回车在当前目录执行',
                      style: Theme.of(context).textTheme.bodySmall
                          ?.copyWith(color: palette.textSecondary),
                    ),
                  )
                : SelectionArea(
                    child: SingleChildScrollView(
                      controller: _scrollController,
                      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                      child: Align(
                        alignment: AlignmentDirectional.topStart,
                        child: Text(
                          controller.output,
                          style: WorkspaceStyle.mono(
                            fontSize: 12,
                            color: palette.textPrimary,
                            height: 1.4,
                          ),
                        ),
                      ),
                    ),
                  ),
          ),
          _buildStatusBar(context, controller),
          Divider(height: 1, color: palette.borderSubtle),
          _buildInputRow(context, controller),
        ],
      ),
    );
  }

  Widget _buildStatusBar(BuildContext context, WorkspaceTerminal controller) {
    final palette = context.omniPalette;
    final scheme = Theme.of(context).colorScheme;
    String text;
    Color color;
    switch (controller.state) {
      case WorkspaceCommandState.idle:
        text = '就绪';
        color = palette.textSecondary;
        break;
      case WorkspaceCommandState.running:
        text = '运行中: ${controller.activeCommand ?? ''}';
        color = palette.brandPrimary;
        break;
      case WorkspaceCommandState.finished:
        final code = controller.lastExitCode ?? -1;
        text = '退出码 $code';
        color = code == 0 ? palette.textSecondary : scheme.error;
        break;
      case WorkspaceCommandState.aborted:
        text = '已中止';
        color = scheme.error;
        break;
      case WorkspaceCommandState.failedToStart:
        text = controller.startError ?? '无法启动命令';
        color = scheme.error;
        break;
    }
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
      decoration: BoxDecoration(
        color: palette.surfaceSecondary,
        border: Border(top: BorderSide(color: palette.borderSubtle, width: 1)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelSmall
                  ?.copyWith(color: color),
            ),
          ),
          if (controller.output.isNotEmpty)
            IconButton(
              tooltip: '清空输出',
              visualDensity: VisualDensity.compact,
              iconSize: 14,
              icon: Icon(
                Icons.backspace_outlined,
                size: 14,
                color: palette.textSecondary,
              ),
              onPressed: controller.clearOutput,
            ),
        ],
      ),
    );
  }

  Widget _buildInputRow(BuildContext context, WorkspaceTerminal controller) {
    final palette = context.omniPalette;
    final scheme = Theme.of(context).colorScheme;
    final running = controller.isRunning;
    return Container(
      color: palette.pageBackground,
      padding: const EdgeInsets.fromLTRB(6, 6, 8, 8),
      child: Row(
        children: [
          IconButton(
            tooltip: '上一条命令',
            visualDensity: VisualDensity.compact,
            iconSize: 16,
            icon: Icon(
              Icons.arrow_upward,
              size: 15,
              color: palette.textSecondary,
            ),
            onPressed: controller.history.isEmpty ? null : _historyBack,
          ),
          IconButton(
            tooltip: '下一条命令',
            visualDensity: VisualDensity.compact,
            iconSize: 16,
            icon: Icon(
              Icons.arrow_downward,
              size: 15,
              color: palette.textSecondary,
            ),
            onPressed: controller.history.isEmpty ? null : _historyForward,
          ),
          Expanded(
            child: TextField(
              controller: _inputController,
              onSubmitted: (_) => _run(),
              style: WorkspaceStyle.mono(
                fontSize: 12.5,
                color: palette.textPrimary,
                height: 1.2,
              ),
              decoration: InputDecoration(
                isDense: true,
                filled: true,
                fillColor: palette.surfaceSecondary,
                hintText: '输入命令,回车执行',
                hintStyle: Theme.of(context).textTheme.bodySmall
                    ?.copyWith(color: palette.textTertiary),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(color: palette.borderSubtle),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(color: palette.borderSubtle),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(color: palette.brandPrimary),
                ),
                prefixIcon: Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: Icon(
                    Icons.chevron_right,
                    size: 16,
                    color: palette.brandPrimary,
                  ),
                ),
                prefixIconConstraints: const BoxConstraints(
                  minWidth: 24,
                  minHeight: 0,
                ),
              ),
            ),
          ),
          const SizedBox(width: 6),
          IconButton.filledTonal(
            tooltip: running ? '中止' : '运行',
            visualDensity: VisualDensity.compact,
            iconSize: 18,
            icon: running
                ? Icon(Icons.stop, color: scheme.error)
                : Icon(Icons.play_arrow, color: palette.brandPrimary),
            onPressed: running ? controller.stop : _run,
          ),
        ],
      ),
    );
  }
}
