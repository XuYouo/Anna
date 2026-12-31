import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:ui/desktop/desktop_window_chrome.dart';
import 'package:ui/desktop/shell/desktop_notifications.dart';
import 'package:ui/theme/theme_context.dart';
import 'package:ui/widgets/omni_segmented_slider.dart';

import 'interactive_terminal.dart';
import 'workspace_editor.dart';
import 'workspace_file_tree.dart';
import 'workspace_fs.dart';
import 'workspace_git.dart';
import 'workspace_git_pane.dart';
import 'workspace_search.dart';
import 'workspace_repository_page.dart';
import 'workspace_terminal.dart';
import 'workspace_terminal_pane.dart';
import 'workspace_theme.dart';

export 'workspace_editor.dart'
    show WorkspaceEditorController, WorkspaceEditorLoadState;
export 'workspace_file_tree.dart'
    show FileTreeController, WorkspaceFileTreePane;
export 'workspace_fs.dart'
    show WorkspaceFs, WorkspacePathException, WorkspaceEntry;
export 'workspace_git.dart'
    show
        WorkspaceGit,
        WorkspaceGitStatus,
        WorkspaceBranch,
        WorkspaceRevision,
        WorkspaceCommitRef,
        WorkspaceCommitRefKind,
        WorkspaceGraphCommit,
        WorkspaceWorktree,
        WorkspaceGitException,
        WorkspaceGitFileEntry,
        WorkspaceGitFileState,
        WorkspaceDiffLine,
        WorkspaceDiffLineKind;
export 'workspace_git_graph.dart'
    show
        WorkspaceCommitGraphLayout,
        WorkspaceGraphRowLayout,
        WorkspaceGraphSegment,
        WorkspaceCommitGraphView,
        formatRelativeCommitTime;
export 'workspace_search.dart'
    show WorkspaceSearchController, WorkspaceSearchPane, WorkspaceSearchResult;
export 'workspace_terminal.dart'
    show WorkspaceTerminal, WorkspaceCommandState, WorkspaceCommandResult;

/// 右侧工作区工具面板(文件树 / 编辑 / Git / 终端四合一)。
///
/// 直接可嵌入的 macOS 桌面端面板:文件树、文本编辑(防外部覆盖)、
/// 文件名搜索 + 路径引用、Git 状态/彩色 diff/安全提交、目录内命令执行。
///
/// 典型嵌入方式(宿主负责右侧全高布局):
/// ```dart
/// Row(
///   children: [
///     const Expanded(child: ChatView()),
///     WorkspacePanel(
///       cwd: projectDir,
///       onAttach: (path) => composer.insertPath(path),
///       onClose: () => setState(() => panelVisible = false),
///     ),
///   ],
/// )
/// ```
///
/// 宽度契约分两种模式:
/// - `embedded: false`(默认,独立桌面面板):面板自身宽度在
///   [WorkspaceStyle.panelMinWidth] ~ [WorkspaceStyle.panelMaxWidth]
///   (370~520)之间,左缘可拖动调节,初始宽度由 [initialWidth]
///   (会被钳制到该区间)给定,高度由宿主约束为全高;
/// - `embedded: true`(嵌入平板/手机工作区):尺寸完全交给外层
///   `ChatTabletLayout` 等宿主的宽度与拖拽控制,面板只吃父级约束,
///   不渲染自身拖拽条,需兼容 224~360px 的窄宽度布局。
///
/// 行为契约:
/// - [cwd] 变化时整体重建内部状态(树/编辑器/Git/终端历史互不串目录);
/// - 所有文件访问经 [WorkspaceFs] 符号链接校验,不越出 [cwd];
/// - [onAttach] 收到的是文件的绝对路径。
class WorkspacePanel extends StatefulWidget {
  const WorkspacePanel({
    super.key,
    required this.cwd,
    required this.onAttach,
    required this.onClose,
    this.initialWidth = 420,
    this.terminals,
    this.activeTab,
    this.openFileRequest,
    this.onOpenWorktree,
    this.guard,
    this.onAskAgent,
    this.embedded = false,
    this.showChrome = true,
    this.transparentBackground = false,
  });

  /// 面板的工作目录(绝对路径)。
  final String cwd;

  /// 把文件路径(绝对路径)引用到聊天输入。
  final ValueChanged<String> onAttach;

  /// 关闭面板。
  final VoidCallback onClose;

  /// 初始面板宽度(仅 [embedded] 为 false 时生效),会被钳制到 370~520。
  final double initialWidth;
  final DesktopTerminalPool? terminals;
  final ValueNotifier<int>? activeTab;
  final ValueNotifier<String?>? openFileRequest;
  final ValueChanged<WorkspaceWorktree>? onOpenWorktree;
  final ValueChanged<String>? onAskAgent;
  final WorkspaceMutationGuard? guard;

  /// 嵌入模式:尺寸完全由外层约束(宿主布局/拖拽控制宽度),
  /// 面板不渲染自身拖拽条;独立模式(false)则按 370~520 自持宽度。
  final bool embedded;

  /// 是否渲染内部标题栏和分段切换器。由外层统一标签栏承载时设为 false。
  final bool showChrome;

  /// 当嵌入在半透明背景容器中时跳过不透明底色，避免遮挡自定义背景。
  final bool transparentBackground;

  @override
  State<WorkspacePanel> createState() => _WorkspacePanelState();
}

/// 一个 cwd 对应的全部面板控制器集合。
class _WorkspaceBootstrap {
  _WorkspaceBootstrap({
    required this.fs,
    required this.git,
    required this.tree,
    required this.search,
    required this.editor,
    required this.terminal,
  });

  final WorkspaceFs fs;
  final WorkspaceGit? git;
  final FileTreeController tree;
  final WorkspaceSearchController search;
  final WorkspaceEditorController editor;
  final WorkspaceTerminal terminal;
  final TextEditingController searchFieldController = TextEditingController();

  static Future<_WorkspaceBootstrap> load(String dir) async {
    final fs = await WorkspaceFs.load(dir);
    final git = await WorkspaceGit.tryLoad(cwd: dir, fs: fs);
    final bootstrap = _WorkspaceBootstrap(
      fs: fs,
      git: git,
      tree: FileTreeController(fs: fs),
      search: WorkspaceSearchController(fs: fs),
      editor: WorkspaceEditorController(fs: fs),
      terminal: WorkspaceTerminal(cwd: fs.root),
    );
    // 根目录扫描完成后再进入 ready,首帧即为可用文件树。
    await bootstrap.tree.loadRoot();
    return bootstrap;
  }

  Future<void> disposeAll() async {
    // 正在跑的命令必须先结束,避免切换目录后仍在旧目录执行。
    if (terminal.isRunning) {
      await terminal.stop().timeout(
        const Duration(seconds: 5),
        onTimeout: () {},
      );
    }
    terminal.dispose();
    editor.dispose();
    search.dispose();
    tree.dispose();
    searchFieldController.dispose();
  }
}

class _WorkspacePanelState extends State<WorkspacePanel>
    with TickerProviderStateMixin {
  late TabController _tabController;
  late double _width;
  _WorkspaceBootstrap? _bootstrap;
  bool _booting = true;
  String? _bootError;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(
      length: 3,
      vsync: this,
      initialIndex: widget.activeTab?.value ?? 0,
    );
    widget.activeTab?.addListener(_selectTab);
    widget.openFileRequest?.addListener(_consumeOpenFileRequest);
    _tabController.addListener(_notifyTab);
    _width = widget.initialWidth.clamp(
      WorkspaceStyle.panelMinWidth,
      WorkspaceStyle.panelMaxWidth,
    );
    _boot(widget.cwd);
  }

  void _selectTab() {
    final index = widget.activeTab?.value;
    if (index != null && _tabController.index != index) {
      if (widget.showChrome) {
        _tabController.animateTo(index);
      } else {
        _tabController.index = index;
      }
    }
  }

  void _notifyTab() {
    final state = widget.activeTab;
    if (state != null && state.value != _tabController.index) {
      state.value = _tabController.index;
    }
  }

  void _consumeOpenFileRequest() {
    final path = widget.openFileRequest?.value;
    final bootstrap = _bootstrap;
    if (path == null || path.isEmpty || bootstrap == null) return;
    widget.openFileRequest!.value = null;
    if (_tabController.index != 0) _tabController.index = 0;
    _openFile(bootstrap, path);
  }

  @override
  void didUpdateWidget(WorkspacePanel oldWidget) {
    if (widget.activeTab != oldWidget.activeTab) {
      oldWidget.activeTab?.removeListener(_selectTab);
      widget.activeTab?.addListener(_selectTab);
      _selectTab();
    }
    if (widget.openFileRequest != oldWidget.openFileRequest) {
      oldWidget.openFileRequest?.removeListener(_consumeOpenFileRequest);
      widget.openFileRequest?.addListener(_consumeOpenFileRequest);
      _consumeOpenFileRequest();
    }
    super.didUpdateWidget(oldWidget);
    if (widget.cwd != oldWidget.cwd) {
      // 切换目录:整套控制器重建,绝不复用旧目录状态。
      _boot(widget.cwd);
    }
  }

  @override
  void dispose() {
    widget.activeTab?.removeListener(_selectTab);
    widget.openFileRequest?.removeListener(_consumeOpenFileRequest);
    _tabController.dispose();
    final bootstrap = _bootstrap;
    _bootstrap = null;
    if (bootstrap != null) {
      bootstrap.disposeAll();
    }
    super.dispose();
  }

  Future<void> _boot(String dir) async {
    setState(() {
      _booting = true;
      _bootError = null;
    });
    final previous = _bootstrap;
    _bootstrap = null;
    await previous?.disposeAll();
    _WorkspaceBootstrap? next;
    try {
      next = await _WorkspaceBootstrap.load(dir);
    } on WorkspacePathException catch (error) {
      if (!mounted || dir != widget.cwd) {
        next?.disposeAll();
        return;
      }
      setState(() {
        _booting = false;
        _bootError = error.message;
      });
      return;
    }
    if (!mounted || dir != widget.cwd) {
      await next.disposeAll();
      return;
    }
    setState(() {
      _bootstrap = next;
      _booting = false;
    });
    _consumeOpenFileRequest();
  }

  void _setWidth(double value) {
    final clamped = value.clamp(
      WorkspaceStyle.panelMinWidth,
      WorkspaceStyle.panelMaxWidth,
    );
    if (clamped != _width) {
      setState(() {
        _width = clamped;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final backgroundColor = widget.showChrome
        ? Theme.of(context).colorScheme.surface
        : context.omniPalette.pageBackground;
    final content = _buildContent(context);
    if (widget.embedded) {
      // 嵌入模式:尺寸完全交给外层约束(平板布局负责宽度与拖拽)。
      if (widget.transparentBackground) {
        return Material(type: MaterialType.transparency, child: content);
      }
      return Material(color: backgroundColor, child: content);
    }
    return SizedBox(
      width: _width,
      child: Material(
        color: backgroundColor,
        child: Stack(
          children: [
            content,
            // 左缘拖动条:面板在右侧,向左拖加宽、向右拖收窄。
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              width: 8,
              child: Tooltip(
                message: '拖动调整面板宽度',
                child: MouseRegion(
                  cursor: SystemMouseCursors.resizeLeftRight,
                  child: GestureDetector(
                    behavior: HitTestBehavior.translucent,
                    onHorizontalDragUpdate: (details) =>
                        _setWidth(_width - details.delta.dx),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildContent(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final body = _booting
        ? const Center(child: CircularProgressIndicator())
        : _bootError != null
        ? _buildBootError(context)
        : _buildBody(context, _bootstrap!);
    if (!widget.showChrome) {
      return body;
    }
    return Column(
      children: [
        _buildHeader(context),
        // 与手机工作区一致的分段选择器(窄宽度下也放得下)。
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
          child: AnimatedBuilder(
            animation: _tabController,
            builder: (context, _) {
              return OmniSegmentedSlider<int>(
                value: _tabController.index,
                height: 30,
                options: const [
                  OmniSegmentedOption(value: 0, label: '文件'),
                  OmniSegmentedOption(value: 1, label: 'Git'),
                  OmniSegmentedOption(value: 2, label: '终端'),
                ],
                onChanged: (index) {
                  if (index != _tabController.index) {
                    _tabController.animateTo(index);
                  }
                },
              );
            },
          ),
        ),
        Divider(height: 1, color: scheme.outlineVariant),
        Expanded(child: body),
      ],
    );
  }

  Widget _buildHeader(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final name = widget.cwd == '/'
        ? '/'
        : widget.cwd.split('/').where((part) => part.isNotEmpty).last;
    return DesktopWindowDragArea(
      child: SizedBox(
        height: kDesktopTopBarHeight,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 8, 0),
          child: Row(
            children: [
              Icon(LucideIcons.folderOpen, size: 15, color: scheme.primary),
              const SizedBox(width: 6),
              Expanded(
                child: Tooltip(
                  message: widget.cwd,
                  child: Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleSmall
                        ?.copyWith(fontSize: 13.5, fontWeight: FontWeight.w600),
                  ),
                ),
              ),
              const SizedBox(width: 4),
              DesktopToolbarIconButton(
                tooltip: '关闭面板',
                icon: LucideIcons.x,
                size: 28,
                iconSize: 15,
                foregroundColor: scheme.onSurfaceVariant,
                onPressed: widget.onClose,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBootError(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.folder_off_outlined, size: 32, color: scheme.error),
          const SizedBox(height: 8),
          Text('无法打开工作目录', style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 4),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              _bootError ?? '',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
          const SizedBox(height: 8),
          OutlinedButton(
            onPressed: () => _boot(widget.cwd),
            child: const Text('重试'),
          ),
        ],
      ),
    );
  }

  Widget _buildBody(BuildContext context, _WorkspaceBootstrap bootstrap) {
    final children = [
      _buildFilesTab(context, bootstrap),
      bootstrap.git == null
          ? Center(
              child: Text(
                '未找到 git 命令,无法显示仓库状态',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            )
          : WorkspaceGitPane(
              key: ValueKey(widget.cwd),
              git: bootstrap.git!,
              onOpenWorktree: widget.onOpenWorktree,
              onAskAgent: widget.onAskAgent,
              guard: (path, {required removing}) async {
                if (!mounted || _bootstrap != bootstrap) {
                  throw const WorkspaceGitException('项目已切换');
                }
                if (!removing &&
                    (bootstrap.editor.isDirty || bootstrap.editor.saving)) {
                  throw const WorkspaceGitException('请先保存编辑器中的改动');
                }
                await widget.guard?.call(path, removing: removing);
              },
              onChanged: () {
                if (!mounted || _bootstrap != bootstrap) return;
                if (!bootstrap.editor.isDirty) bootstrap.editor.close();
                bootstrap.tree.refresh();
              },
            ),
      if (!widget.showChrome &&
          widget.terminals != null &&
          launchDesktopPty != null)
        const SizedBox.shrink()
      else if (widget.terminals != null && launchDesktopPty != null)
        DesktopTerminalPane(
          key: ValueKey('pty-${widget.cwd}'),
          cwd: widget.cwd,
          pool: widget.terminals!,
        )
      else
        WorkspaceTerminalPane(
          key: ValueKey('command-${widget.cwd}'),
          controller: bootstrap.terminal,
        ),
    ];
    if (!widget.showChrome) {
      return AnimatedBuilder(
        animation: _tabController,
        builder: (context, _) =>
            IndexedStack(index: _tabController.index, children: children),
      );
    }
    return TabBarView(
      controller: _tabController,
      children: children,
    );
  }

  Widget _buildFilesTab(BuildContext context, _WorkspaceBootstrap bootstrap) {
    return AnimatedBuilder(
      animation: Listenable.merge([bootstrap.editor, bootstrap.search]),
      builder: (context, _) {
        final editor = bootstrap.editor;
        final editorOpen = editor.hasOpenFile;
        return Column(
          children: [
            if (!editorOpen)
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 8, 10, 6),
                child: TextField(
                  controller: bootstrap.searchFieldController,
                  onChanged: bootstrap.search.setQuery,
                  style: Theme.of(context).textTheme.bodySmall,
                  decoration: InputDecoration(
                    isDense: true,
                    prefixIcon: const Icon(Icons.search, size: 16),
                    suffixIcon: ValueListenableBuilder<TextEditingValue>(
                      valueListenable: bootstrap.searchFieldController,
                      builder: (context, value, _) {
                        if (value.text.isEmpty) {
                          return const SizedBox.shrink();
                        }
                        return IconButton(
                          visualDensity: VisualDensity.compact,
                          iconSize: 14,
                          icon: Icon(
                            Icons.clear,
                            size: 14,
                            color: Theme.of(context)
                                .colorScheme
                                .onSurfaceVariant,
                          ),
                          onPressed: () {
                            bootstrap.searchFieldController.clear();
                            bootstrap.search.setQuery('');
                          },
                        );
                      },
                    ),
                    hintText: '搜索文件名…',
                    hintStyle: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                    border: const OutlineInputBorder(),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                  ),
                ),
              ),
            Expanded(
              child: editorOpen
                  ? WorkspaceEditorPane(
                      controller: editor,
                      onAttach: widget.onAttach,
                      onRequestClose: () => _confirmCloseEditor(bootstrap),
                      onSaveRequested: () =>
                          _saveWithConflictHandling(bootstrap),
                    )
                  : bootstrap.search.hasQuery
                  ? WorkspaceSearchPane(
                      controller: bootstrap.search,
                      onOpenFile: (relativePath) =>
                          _openFile(bootstrap, relativePath),
                      onAttach: widget.onAttach,
                    )
                  : WorkspaceFileTreePane(
                      controller: bootstrap.tree,
                      onOpenFile: (relativePath) =>
                          _openFile(bootstrap, relativePath),
                      onAttach: widget.onAttach,
                    ),
            ),
          ],
        );
      },
    );
  }

  Future<bool> _confirmDiscardIfDirty(_WorkspaceBootstrap bootstrap) async {
    final editor = bootstrap.editor;
    if (!editor.isDirty) {
      return true;
    }
    final action = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('有未保存的修改'),
        content: Text('${editor.openedRelativePath ?? ''} 尚未保存,是否丢弃本地修改?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop('cancel'),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop('discard'),
            child: const Text('丢弃修改'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop('save'),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (!mounted || action == null || action == 'cancel') {
      return false;
    }
    if (action == 'save') {
      final saved = await _saveWithConflictHandling(bootstrap);
      if (!saved) {
        return false;
      }
    }
    return true;
  }

  Future<void> _openFile(
    _WorkspaceBootstrap bootstrap,
    String relativePath,
  ) async {
    final editor = bootstrap.editor;
    if (editor.hasOpenFile &&
        editor.openedRelativePath == relativePath &&
        editor.state == WorkspaceEditorLoadState.ready) {
      return;
    }
    if (editor.hasOpenFile) {
      final confirmed = await _confirmDiscardIfDirty(bootstrap);
      if (!confirmed || !mounted) {
        return;
      }
      editor.close();
    }
    await editor.open(relativePath);
  }

  Future<void> _confirmCloseEditor(_WorkspaceBootstrap bootstrap) async {
    final confirmed = await _confirmDiscardIfDirty(bootstrap);
    if (!confirmed || !mounted) {
      return;
    }
    bootstrap.editor.close();
  }

  /// 保存 + 冲突处理:冲突时弹窗选择"重新加载 / 显式覆盖 / 取消"。
  Future<bool> _saveWithConflictHandling(_WorkspaceBootstrap bootstrap) async {
    final editor = bootstrap.editor;
    if (!editor.hasOpenFile) {
      return false;
    }
    final result = await editor.save();
    if (!mounted) {
      return false;
    }
    switch (result.status) {
      case WorkspaceWriteStatus.written:
        showDesktopNotification(
          context,
          '已保存',
          tone: DesktopNotificationTone.success,
          duration: const Duration(milliseconds: 1600),
        );
        return true;
      case WorkspaceWriteStatus.conflict:
        return _showConflictDialog(bootstrap);
      case WorkspaceWriteStatus.binaryConflict:
        showDesktopNotification(
          context,
          '文件已被外部改成二进制内容,无法继续保存',
          tone: DesktopNotificationTone.error,
          duration: const Duration(seconds: 3),
        );
        return false;
      case WorkspaceWriteStatus.missing:
        showDesktopNotification(
          context,
          '文件已被外部删除,保存中止',
          tone: DesktopNotificationTone.error,
          duration: const Duration(seconds: 3),
        );
        return false;
      case WorkspaceWriteStatus.notAccessible:
        showDesktopNotification(
          context,
          '保存失败: ${result.detail ?? '不可访问'}',
          tone: DesktopNotificationTone.error,
          duration: const Duration(seconds: 3),
        );
        return false;
    }
  }

  Future<bool> _showConflictDialog(_WorkspaceBootstrap bootstrap) async {
    final editor = bootstrap.editor;
    final path = editor.openedRelativePath ?? '';
    final action = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('文件已被外部修改'),
        content: Text('$path 在面板外被修改过。为避免覆盖外部改动,请选择处理方式:'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop('cancel'),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop('overwrite'),
            child: const Text('仍要覆盖(丢失外部修改)'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop('reload'),
            child: const Text('重新加载磁盘内容'),
          ),
        ],
      ),
    );
    if (!mounted || action == null || action == 'cancel') {
      return false;
    }
    if (action == 'reload') {
      await editor.reloadFromDisk();
      if (!mounted) {
        return false;
      }
      showDesktopNotification(
        context,
        '已重新加载外部修改(本地编辑已丢弃)',
        tone: DesktopNotificationTone.info,
        duration: const Duration(seconds: 2),
      );
      return false;
    }
    final result = await editor.overwriteAnyway();
    if (!mounted) {
      return false;
    }
    if (result.status == WorkspaceWriteStatus.written) {
      showDesktopNotification(
        context,
        '已覆盖保存',
        tone: DesktopNotificationTone.success,
        duration: const Duration(milliseconds: 1600),
      );
      return true;
    }
    showDesktopNotification(
      context,
      '保存失败: ${result.detail ?? result.status.name}',
      tone: DesktopNotificationTone.error,
      duration: const Duration(seconds: 3),
    );
    return false;
  }
}
