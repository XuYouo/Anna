import 'package:flutter/material.dart';
import 'package:ui/widgets/navigation/page_route.dart';

import 'package:ui/widgets/omni_segmented_slider.dart';
import 'package:ui/desktop/shell/workbench_sheet.dart';

import 'workspace_repository_page.dart';

import 'workspace_git.dart';
import 'workspace_theme.dart';

/// Git 面板:分支概览、暂存/未暂存文件列表、彩色 diff、安全提交。
class WorkspaceGitPane extends StatefulWidget {
  const WorkspaceGitPane({
    super.key,
    required this.git,
    this.onAskAgent,
    this.onOpenWorktree,
    this.guard,
    this.onChanged,
  });
  final ValueChanged<String>? onAskAgent;
  final ValueChanged<WorkspaceWorktree>? onOpenWorktree;
  final WorkspaceMutationGuard? guard;
  final VoidCallback? onChanged;

  final WorkspaceGit git;

  @override
  State<WorkspaceGitPane> createState() => _WorkspaceGitPaneState();
}

class _WorkspaceGitPaneState extends State<WorkspaceGitPane> {
  bool _loading = true;
  String? _error;
  bool _isRepo = false;
  WorkspaceGitStatus? _status;

  bool _showStaged = false;
  bool _diffStaged = false;

  String? _diffPath;
  String? _diffOriginPath;
  bool _diffUntracked = false;
  List<WorkspaceDiffLine> _diffLines = const [];
  List<WorkspaceReviewLine> _numbered = const [];
  bool _diffLoading = false;
  String? _diffError;
  bool _diffTruncated = false;
  String _preview = '';
  int _diffLoad = 0;
  bool _acting = false;

  final TextEditingController _commitMessageController =
      TextEditingController();
  bool _committing = false;

  static const int _maxDiffLines = 4000;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  @override
  void dispose() {
    _commitMessageController.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    if (!mounted) {
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final isRepo = await widget.git.isInsideWorkTree();
      WorkspaceGitStatus? status;
      if (isRepo) {
        status = await widget.git.status();
      }
      if (!mounted) {
        return;
      }
      setState(() {
        _isRepo = isRepo;
        _status = status;
        if (status == null) _clearDiff();
        // 保留仍存在的 diff 选中,其余清空。
        if (status != null && _diffPath != null) {
          final stillThere = status.entries.any(
            (entry) => entry.path == _diffPath,
          );
          if (!stillThere) {
            _clearDiff();
          }
        }
      });
      final selected = status?.entries
          .where((e) => e.path == _diffPath)
          .firstOrNull;
      if (selected != null) {
        if ((_diffStaged && selected.hasStagedChange) ||
            (!_diffStaged && selected.hasUnstagedChange)) {
          await _openDiff(selected, staged: _diffStaged);
        } else {
          _clearDiff();
        }
      }
    } on WorkspaceGitException catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _error = error.message;
        _status = null;
      });
    } finally {
      if (mounted) {
        setState(() {
          _loading = false;
        });
      }
    }
  }

  void _clearDiff() {
    _diffLoad++;
    _preview = '';
    _diffPath = null;
    _diffOriginPath = null;
    _diffUntracked = false;
    _diffLines = const [];
    _diffError = null;
    _diffTruncated = false;
  }

  Future<void> _openDiff(
    WorkspaceGitFileEntry entry, {
    required bool staged,
  }) async {
    if (!mounted) {
      return;
    }
    setState(() {
      _preview = '';
      _showStaged = staged;
      _diffStaged = staged;
      _diffPath = entry.path;
      _diffOriginPath = entry.originPath;
      _diffUntracked = !staged && entry.isUntracked;
      _diffLoading = true;
      _diffError = null;
      _diffTruncated = false;
    });
    final load = ++_diffLoad;
    try {
      final untracked = _diffUntracked;
      final preview = untracked
          ? ''
          : await widget.git.diff(relativePath: entry.path, staged: staged);
      final lines = untracked
          ? await widget.git.untrackedDiffLines(entry.path)
          : WorkspaceGit.parseDiffLines(preview);
      if (!mounted || load != _diffLoad) {
        return;
      }
      setState(() {
        _preview = preview;
        _diffLines = lines;
        _diffTruncated = lines.length > _maxDiffLines;
        if (_diffTruncated) {
          _diffLines = lines.sublist(0, _maxDiffLines);
        }
        _numbered = WorkspaceReviewLine.number(_diffLines);
        _diffLoading = false;
      });
    } catch (error) {
      if (!mounted || load != _diffLoad) {
        return;
      }
      setState(() {
        _diffError = workbenchError(error);
        _diffLoading = false;
      });
    }
  }

  Future<void> _runAction(
    Future<void> Function() action, {
    String? successToast,
  }) async {
    if (!mounted || _acting || _committing) return;
    setState(() {
      _acting = true;
    });
    try {
      await action();
      if (!mounted) {
        return;
      }
      if (successToast != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(successToast),
            duration: const Duration(seconds: 1),
          ),
        );
      }
    } on WorkspaceGitException catch (error) {
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Git 操作失败: ${error.message}'),
          duration: const Duration(seconds: 3),
        ),
      );
    } finally {
      if (mounted) {
        setState(() {
          _acting = false;
        });
      }
    }
    await _reload();
  }

  Future<void> _openOperations({bool trees = false}) async {
    final tree = await Navigator.of(context).push(
      OmniPageRoute<WorkspaceWorktree>(
        settings: const RouteSettings(name: '/desktop/repository'),
        builder: (_) => WorkspaceRepositoryPage(
          git: widget.git,
          guard: widget.guard,
          canOpen: widget.onOpenWorktree != null,
          onComment: widget.onAskAgent,
          onChanged: widget.onChanged,
          showWorktrees: trees,
        ),
      ),
    );
    if (!mounted) return;
    if (tree != null) widget.onOpenWorktree?.call(tree);
    await _reload();
  }

  Future<void> _init() async {
    if (!await confirmWorkbenchAction(
      context,
      title: '初始化 Git 仓库？',
      message: widget.git.cwd,
      action: '初始化',
    )) {
      return;
    }
    await _runAction(() => widget.git.initRepository());
  }

  Future<void> _clone() async {
    final source = await editWorkbenchText(
      context,
      title: '克隆到当前空目录',
      hint: '仓库地址或本地路径',
      action: '克隆',
    );
    if (source == null || source.isEmpty) return;
    await _runAction(() async {
      await widget.guard?.call(widget.git.cwd, removing: false);
      await widget.git.cloneIntoEmptyDirectory(source);
      widget.onChanged?.call();
    });
  }

  Future<void> _restore() async {
    final path = _diffPath;
    final preview = _preview;
    if (path == null || preview.isEmpty) return;
    if (!await confirmWorkbenchAction(
      context,
      title: '丢弃未暂存的改动？',
      message: '$path\n\n文件将恢复到暂存区的版本，未暂存内容将丢失。',
      action: '丢弃',
      destructive: true,
    )) {
      return;
    }
    await _runAction(() async {
      await widget.guard?.call(widget.git.cwd, removing: false);
      await widget.git.restoreUnstaged(path, preview);
      widget.onChanged?.call();
    });
  }

  Future<void> _commit() async {
    final message = _commitMessageController.text.trim();
    if (message.isEmpty || _acting || _committing) {
      return;
    }
    setState(() {
      _committing = true;
    });
    try {
      final output = await widget.git.commit(message);
      if (!mounted) {
        return;
      }
      _commitMessageController.clear();
      final firstLine = output.trim().split('\n').firstOrNull ?? '提交完成';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(firstLine),
          duration: const Duration(seconds: 2),
        ),
      );
    } on WorkspaceGitException catch (error) {
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('提交失败: ${error.message}'),
          duration: const Duration(seconds: 4),
        ),
      );
    } finally {
      if (mounted) {
        setState(() {
          _committing = false;
        });
      }
      await _reload();
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (_loading || _acting) {
      return const Center(
        child: SizedBox(
          width: 20,
          height: 20,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    }
    if (_error != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.error_outline, color: scheme.error, size: 28),
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Text(
                _error!,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
            TextButton(onPressed: _reload, child: const Text('重试')),
          ],
        ),
      );
    }
    if (!_isRepo) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.account_tree_outlined,
              size: 30,
              color: scheme.onSurfaceVariant,
            ),
            const SizedBox(height: 8),
            const Text('当前目录不在 Git 仓库中'),
            const SizedBox(height: 4),
            Text(
              '在此处开始版本管理，或克隆到空目录',
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              children: [
                TextButton(onPressed: _clone, child: const Text('克隆仓库')),
                FilledButton.tonal(
                  onPressed: _init,
                  child: const Text('初始化 Git'),
                ),
              ],
            ),
          ],
        ),
      );
    }
    final status = _status;
    if (status == null) {
      return const SizedBox.shrink();
    }
    return Column(
      children: [
        _buildSummary(context, status),
        const Divider(height: 1),
        if (_diffPath != null)
          Expanded(child: _buildDiffView(context))
        else ...[
          _buildSectionSwitch(context, status),
          Expanded(child: _buildFileList(context, status)),
        ],
        if (_committing) const LinearProgressIndicator(minHeight: 2),
        _buildCommitBar(context, status),
      ],
    );
  }

  Widget _buildSummary(BuildContext context, WorkspaceGitStatus status) {
    final scheme = Theme.of(context).colorScheme;
    final branchLabel = status.detached ? '游离 HEAD' : status.branch ?? '未知分支';
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
      child: Row(
        children: [
          IconButton(
            key: const ValueKey('git-branches'),
            tooltip: '分支、同步与历史',
            icon: Icon(
              Icons.account_tree_outlined,
              size: 16,
              color: scheme.primary,
            ),
            visualDensity: VisualDensity.compact,
            onPressed: () => _openOperations(),
          ),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              branchLabel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(fontWeight: FontWeight.w600),
            ),
          ),
          if (status.noCommitsYet)
            Padding(
              padding: const EdgeInsets.only(left: 6),
              child: Text(
                '尚未有提交',
                style: Theme.of(context).textTheme.labelSmall
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
          if (status.upstream != null) ...[
            const SizedBox(width: 6),
            if (status.ahead > 0)
              _CountChip(icon: Icons.north, count: status.ahead),
            if (status.behind > 0)
              Padding(
                padding: const EdgeInsets.only(left: 4),
                child: _CountChip(icon: Icons.south, count: status.behind),
              ),
          ],
          const Spacer(),
          IconButton(
            key: const ValueKey('git-worktrees'),
            tooltip: '管理工作树',
            icon: const Icon(Icons.fork_right, size: 17),
            visualDensity: VisualDensity.compact,
            onPressed: () => _openOperations(trees: true),
          ),
          IconButton(
            tooltip: '刷新状态',
            visualDensity: VisualDensity.compact,
            iconSize: 16,
            icon: Icon(Icons.refresh, color: scheme.onSurfaceVariant),
            onPressed: _reload,
          ),
        ],
      ),
    );
  }

  Widget _buildSectionSwitch(BuildContext context, WorkspaceGitStatus status) {
    final scheme = Theme.of(context).colorScheme;
    final stagedCount = status.stagedEntries.length;
    final unstagedCount = status.unstagedEntries.length;
    // 与手机工作区一致的分段选择器;窄宽度(224~360)下纵向堆叠,
    // 不与右侧动作按钮挤一行。
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
      child: Column(
        children: [
          OmniSegmentedSlider<bool>(
            value: _showStaged,
            height: 30,
            options: [
              OmniSegmentedOption(value: false, label: '未暂存 $unstagedCount'),
              OmniSegmentedOption(value: true, label: '已暂存 $stagedCount'),
            ],
            onChanged: (value) {
              setState(() {
                _showStaged = value;
              });
            },
          ),
          Row(
            children: [
              Expanded(
                child: Text(
                  _showStaged ? '暂存区中的改动' : '工作区中未暂存的改动',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelSmall
                      ?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ),
              if (widget.onAskAgent != null &&
                  (_showStaged ? stagedCount : unstagedCount) > 0)
                IconButton(
                  tooltip: '让智能体审阅改动',
                  icon: const Icon(Icons.rate_review_outlined, size: 16),
                  visualDensity: VisualDensity.compact,
                  onPressed: () => widget.onAskAgent!(
                    '请审阅当前工作区${_showStaged ? '已暂存' : '未暂存'}的改动，按影响程度报告问题、位置和修复建议。',
                  ),
                ),
              TextButton(
                onPressed: _showStaged && stagedCount > 0
                    ? () => _runAction(
                        widget.git.unstageAll,
                        successToast: '已全部取消暂存',
                      )
                    : (!_showStaged && unstagedCount > 0
                          ? () => _runAction(
                              widget.git.stageAll,
                              successToast: '已全部暂存',
                            )
                          : null),
                child: Text(_showStaged ? '全部取消' : '全部暂存'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildFileList(BuildContext context, WorkspaceGitStatus status) {
    final entries = _showStaged ? status.stagedEntries : status.unstagedEntries;
    if (entries.isEmpty) {
      return Center(
        child: Text(
          _showStaged ? '暂存区为空' : '没有未暂存的改动',
          style: Theme.of(context).textTheme.bodySmall
              ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
        ),
      );
    }
    return ListView.builder(
      itemCount: entries.length,
      itemBuilder: (context, index) {
        final entry = entries[index];
        return _GitFileRow(
          entry: entry,
          staged: _showStaged,
          onTap: () => _openDiff(entry, staged: _showStaged),
          onAction: () => _runAction(
            _showStaged
                ? () => widget.git.unstage(entry.path)
                : () => widget.git.stage(entry.path),
          ),
        );
      },
    );
  }

  Future<void> _commentLine(String path, int index) async {
    final lines = _numbered;
    final source = _diffStaged ? '已暂存' : '未暂存';
    final add = widget.onAskAgent;
    final note = await editWorkbenchText(
      context,
      title: '添加行评论',
      hint: '将这行改动和审阅意见加入草稿',
      action: '加入草稿',
      lines: 3,
    );
    if (!mounted ||
        note == null ||
        note.isEmpty ||
        !identical(_numbered, lines)) {
      return;
    }
    try {
      add?.call(
        WorkspaceReviewLine.comment(
          path: path,
          source: source,
          instruction: note,
          lines: lines,
          start: index,
          end: index,
        ),
      );
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('已加入当前会话草稿')));
    } on WorkspaceGitException catch (e) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  Widget _buildDiffView(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final path = _diffPath ?? '';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 4, 8, 4),
          child: Row(
            children: [
              IconButton(
                tooltip: '返回文件列表',
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.arrow_back, size: 18),
                onPressed: () {
                  setState(_clearDiff);
                },
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      path,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall
                          ?.copyWith(fontWeight: FontWeight.w600),
                    ),
                    Text(
                      _diffUntracked
                          ? '未跟踪文件(新增内容)'
                          : _diffOriginPath != null
                          ? '重命名自 $_diffOriginPath'
                          : (_diffStaged ? '已暂存的改动' : '未暂存的改动'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
                      ),
                    ),
                  ],
                ),
              ),
              if (widget.onAskAgent != null)
                IconButton(
                  tooltip: '让智能体审阅此文件',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => widget.onAskAgent!(
                    '请检查项目中 $path 的${_diffStaged ? '已暂存' : '未暂存'}改动，指出具体问题和建议。',
                  ),
                  icon: const Icon(Icons.chat_bubble_outline, size: 16),
                ),
              if (!_diffStaged && _preview.isNotEmpty)
                IconButton(
                  tooltip: '丢弃未暂存改动',
                  visualDensity: VisualDensity.compact,
                  onPressed: _restore,
                  icon: const Icon(Icons.restore, size: 16),
                ),
              if (!_diffUntracked)
                TextButton(
                  onPressed: () {
                    final entry = _status?.entries
                        .where((e) => e.path == path)
                        .firstOrNull;
                    if (entry != null) {
                      _openDiff(entry, staged: !_diffStaged);
                    }
                  },
                  child: Text(_diffStaged ? '看未暂存' : '看已暂存'),
                ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: _diffLoading
              ? const Center(
                  child: SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                )
              : _diffError != null
              ? Center(
                  child: Text(
                    _diffError!,
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodySmall
                        ?.copyWith(color: scheme.error),
                  ),
                )
              : _diffLines.isEmpty
              ? Center(
                  child: Text(
                    _diffStaged ? '该文件没有已暂存的改动' : '该文件没有未暂存的改动',
                    style: Theme.of(context).textTheme.bodySmall
                        ?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  itemCount: _diffLines.length + (_diffTruncated ? 1 : 0),
                  itemBuilder: (context, index) {
                    if (index >= _diffLines.length) {
                      return Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 4,
                        ),
                        child: Text(
                          '…diff 过长,已截断(可在终端查看完整 diff)',
                          style: Theme.of(context).textTheme.labelSmall
                              ?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                      );
                    }
                    final line = _diffLines[index];
                    final background = WorkspaceStyle.diffLineBackground(
                      line.kind,
                      scheme,
                    );
                    if (line.kind == WorkspaceDiffLineKind.hunk &&
                        _preview.isNotEmpty &&
                        !_preview.contains('\nnew file ') &&
                        !_preview.contains('\ndeleted file ') &&
                        _diffOriginPath == null) {
                      final staged = _diffStaged;
                      final preview = _preview;
                      return Container(
                        color: background,
                        padding: const EdgeInsets.only(left: 8),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                line.text,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: WorkspaceStyle.mono(
                                  fontSize: 11.5,
                                  color: WorkspaceStyle.diffLineText(
                                    line.kind,
                                    scheme,
                                  ),
                                ),
                              ),
                            ),
                            TextButton(
                              onPressed: () => _runAction(
                                () => widget.git.stageHunk(
                                  path: path,
                                  staged: staged,
                                  preview: preview,
                                  line: index,
                                ),
                              ),
                              child: Text(staged ? '取消此块' : '暂存此块'),
                            ),
                          ],
                        ),
                      );
                    }
                    final numbered = _numbered[index];
                    return Container(
                      color: background,
                      padding: const EdgeInsets.only(right: 8),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (widget.onAskAgent != null)
                            SizedBox(
                              width: 38,
                              child: numbered.canComment
                                  ? Tooltip(
                                      message: '点击行号添加评论',
                                      child: InkWell(
                                        onTap: () => _commentLine(path, index),
                                        child: Padding(
                                          padding: const EdgeInsets.fromLTRB(
                                            3,
                                            2,
                                            6,
                                            2,
                                          ),
                                          child: Text(
                                            '${numbered.after ?? numbered.before}',
                                            textAlign: TextAlign.right,
                                            style: WorkspaceStyle.mono(
                                              fontSize: 10.5,
                                              color: scheme.onSurfaceVariant,
                                            ),
                                          ),
                                        ),
                                      ),
                                    )
                                  : null,
                            )
                          else
                            const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              line.text,
                              style: WorkspaceStyle.mono(
                                fontSize: 11.5,
                                color: WorkspaceStyle.diffLineText(
                                  line.kind,
                                  scheme,
                                ),
                              ),
                              maxLines: 5,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _buildCommitBar(BuildContext context, WorkspaceGitStatus status) {
    final scheme = Theme.of(context).colorScheme;
    final stagedCount = status.stagedEntries.length;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.4),
        border: Border(top: BorderSide(color: scheme.outlineVariant)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _commitMessageController,
                  minLines: 1,
                  maxLines: 3,
                  style: Theme.of(context).textTheme.bodySmall,
                  decoration: const InputDecoration(
                    isDense: true,
                    hintText: '提交说明(仅提交暂存区内容)',
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (_) => setState(() {}),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton.icon(
                onPressed:
                    stagedCount > 0 &&
                        _commitMessageController.text.trim().isNotEmpty &&
                        !_committing
                    ? _commit
                    : null,
                icon: _committing
                    ? const SizedBox(
                        width: 12,
                        height: 12,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.check, size: 16),
                label: const Text('提交'),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            stagedCount == 0
                ? '暂存区为空,请先在上方暂存要提交的文件'
                : '将提交暂存区的 $stagedCount 个文件(不含工作区未暂存改动)',
            style: Theme.of(context).textTheme.labelSmall
                ?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

class _GitFileRow extends StatelessWidget {
  const _GitFileRow({
    required this.entry,
    required this.staged,
    required this.onTap,
    required this.onAction,
  });

  final WorkspaceGitFileEntry entry;
  final bool staged;
  final VoidCallback onTap;
  final VoidCallback onAction;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final state = entry.displayState;
    final color = WorkspaceStyle.stateColor(state, scheme);
    final label = switch (state) {
      WorkspaceGitFileState.modified => 'M',
      WorkspaceGitFileState.added => 'A',
      WorkspaceGitFileState.deleted => 'D',
      WorkspaceGitFileState.renamed => 'R',
      WorkspaceGitFileState.copied => 'C',
      WorkspaceGitFileState.typeChanged => 'T',
      WorkspaceGitFileState.untracked => '?',
      WorkspaceGitFileState.conflicted => '!',
      WorkspaceGitFileState.unmodified => ' ',
    };
    return InkWell(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 0, 4, 0),
        height: 32,
        child: Row(
          children: [
            SizedBox(
              width: 16,
              child: Text(
                label,
                textAlign: TextAlign.center,
                style: WorkspaceStyle.mono(
                  fontSize: 12,
                  height: 1.2,
                  color: color,
                ).copyWith(fontWeight: FontWeight.w700),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                entry.originPath != null
                    ? '${entry.originPath} → ${entry.path}'
                    : entry.path,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall
                    ?.copyWith(color: scheme.onSurface),
              ),
            ),
            IconButton(
              tooltip: staged ? '取消暂存' : '暂存',
              visualDensity: VisualDensity.compact,
              iconSize: 16,
              icon: Icon(
                staged ? Icons.remove : Icons.add,
                color: scheme.onSurfaceVariant,
              ),
              onPressed: onAction,
            ),
          ],
        ),
      ),
    );
  }
}

class _CountChip extends StatelessWidget {
  const _CountChip({required this.icon, required this.count});

  final IconData icon;
  final int count;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 10, color: scheme.onSurfaceVariant),
          const SizedBox(width: 2),
          Text(
            '$count',
            style: Theme.of(context).textTheme.labelSmall
                ?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}
