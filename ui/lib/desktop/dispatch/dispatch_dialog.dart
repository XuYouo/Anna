import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:ui/desktop/desktop_models.dart';
import 'package:ui/desktop/dispatch/worktree_service.dart';
import 'package:ui/widgets/agent_brand_icon.dart';
import 'package:ui/theme/omni_theme_palette.dart';
import 'package:ui/theme/theme_context.dart';
import 'package:ui/widgets/omni_segmented_slider.dart';
import 'package:ui/widgets/settings_detail_sheet.dart';

export 'worktree_service.dart';

/// One confirmed agent dispatch destination.
///
/// [agentIndex] refers to the index in the `agents` list passed to
/// [showDispatchDialog]. [branch] is non-null only for an isolated worktree;
/// it is null when the agent shares [cwd].
class DispatchTarget {
  const DispatchTarget({
    required this.agentIndex,
    required this.cwd,
    required this.prompt,
    this.branch,
  });

  final int agentIndex;
  final String cwd;
  final String prompt;
  final String? branch;

  DispatchTarget copyWith({
    int? agentIndex,
    String? cwd,
    String? prompt,
    String? branch,
  }) {
    return DispatchTarget(
      agentIndex: agentIndex ?? this.agentIndex,
      cwd: cwd ?? this.cwd,
      prompt: prompt ?? this.prompt,
      branch: branch ?? this.branch,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is DispatchTarget &&
        other.agentIndex == agentIndex &&
        other.cwd == cwd &&
        other.prompt == prompt &&
        other.branch == branch;
  }

  @override
  int get hashCode => Object.hash(agentIndex, cwd, prompt, branch);

  @override
  String toString() =>
      'DispatchTarget(agentIndex: $agentIndex, cwd: $cwd, branch: $branch)';
}

enum DispatchWorkspaceMode { isolatedWorktree, sharedDirectory }

/// Shows the multi-agent parallel dispatch sheet on the shared glass route.
///
/// Reuses the mobile/tablet settings detail surface ([SettingsDetailSheet]) and
/// glass bottom-sheet route (`showSettingsDetailSheet` -> `showOmniGlassBottomSheet`)
/// so desktop workbench shares the same spring/elastic sheet motion and surfaces.
/// While worktrees are being created, `PopScope` vetoes back, barrier and drag
/// dismissal through the shared route's `maybePop`/`popDisposition` paths.
///
/// Returns `null` on cancel, or the ordered list of [DispatchTarget] for each
/// selected agent. In isolated mode, worktrees are created from HEAD before the
/// sheet closes; partial failures keep the sheet open and are shown explicitly.
///
/// Does not start any Agent/ACP session itself: the desktop workbench consumes
/// the returned targets with its existing ACP runtime.
Future<List<DispatchTarget>?> showDispatchDialog(
  BuildContext context, {
  required String cwd,
  required List<AgentCliPreset> agents,
  required String initialPrompt,
  DispatchWorktreeService? worktreeService,
}) {
  return showSettingsDetailSheet<List<DispatchTarget>>(
    context: context,
    isScrollControlled: true,
    isDismissible: true,
    enableDrag: true,
    builder: (context) => DispatchDialog(
      cwd: cwd,
      agents: agents,
      initialPrompt: initialPrompt,
      worktreeService: worktreeService,
    ),
  );
}

class DispatchDialog extends StatefulWidget {
  const DispatchDialog({
    super.key,
    required this.cwd,
    required this.agents,
    required this.initialPrompt,
    this.worktreeService,
  });

  final String cwd;
  final List<AgentCliPreset> agents;
  final String initialPrompt;
  final DispatchWorktreeService? worktreeService;

  @override
  State<DispatchDialog> createState() => _DispatchDialogState();
}

class _DispatchDialogState extends State<DispatchDialog> {
  late final DispatchWorktreeService _worktreeService =
      widget.worktreeService ?? const DispatchWorktreeService();
  late final String _batchToken = _makeBatchToken();

  late final TextEditingController _commonPromptController;
  late final List<TextEditingController> _promptControllers;
  final Set<int> _customPromptIndices = <int>{};
  late final Set<int> _selectedIndices;

  GitWorktreeRepoInfo? _repoInfo;
  bool _inspectingRepo = true;
  DispatchWorkspaceMode _mode = DispatchWorkspaceMode.isolatedWorktree;

  bool _submitting = false;
  String? _errorMessage;
  DispatchWorktreeBatchResult? _lastBatchResult;
  final Map<int, DispatchWorktreePlan> _createdPlans =
      <int, DispatchWorktreePlan>{};

  static String _makeBatchToken() {
    final timestamp = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
    final random = math.Random().nextInt(0xffff).toRadixString(36);
    return '$timestamp$random';
  }

  @override
  void initState() {
    super.initState();
    _commonPromptController = TextEditingController(text: widget.initialPrompt);
    _promptControllers = [
      for (var i = 0; i < widget.agents.length; i++)
        TextEditingController(text: widget.initialPrompt),
    ];
    _selectedIndices = <int>{for (var i = 0; i < widget.agents.length; i++) i};
    _loadRepoInfo();
  }

  @override
  void dispose() {
    _commonPromptController.dispose();
    for (final controller in _promptControllers) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _loadRepoInfo() async {
    GitWorktreeRepoInfo info;
    try {
      info = await _worktreeService.inspect(widget.cwd);
    } catch (error) {
      info = GitWorktreeRepoInfo(
        isGit: false,
        directoryExists: true,
        message: '检查目录失败：$error',
      );
    }
    if (!mounted) return;
    setState(() {
      _repoInfo = info;
      _inspectingRepo = false;
      if (!info.canUseWorktree) {
        _mode = DispatchWorkspaceMode.sharedDirectory;
      }
    });
  }

  List<String> get _agentNames => [
    for (final agent in widget.agents) agent.name,
  ];

  String _agentLabel(int index) {
    final raw = widget.agents[index].name.trim();
    return raw.isEmpty ? '智能体 ${index + 1}' : raw;
  }

  void _onCommonPromptChanged(String value) {
    for (var i = 0; i < _promptControllers.length; i++) {
      if (!_customPromptIndices.contains(i)) {
        _promptControllers[i].value = TextEditingValue(
          text: value,
          selection: TextSelection.collapsed(offset: value.length),
        );
      }
    }
    setState(() {});
  }

  void _syncCommonPromptToSelected() {
    if (_submitting) return;
    setState(() {
      final text = _commonPromptController.text;
      for (final index in _selectedIndices) {
        _promptControllers[index].value = TextEditingValue(
          text: text,
          selection: TextSelection.collapsed(offset: text.length),
        );
        _customPromptIndices.remove(index);
      }
    });
  }

  bool get _canSubmit =>
      !_submitting && !_inspectingRepo && _selectedIndices.isNotEmpty;

  Future<void> _submit() async {
    // Guard duplicate taps synchronously before any await.
    if (!_canSubmit) return;

    if (_repoInfo != null && !_repoInfo!.directoryExists) {
      setState(() {
        _errorMessage = '工作目录不存在：${widget.cwd}';
      });
      return;
    }

    final indices = _selectedIndices.toList()..sort();
    for (final index in indices) {
      if (_promptControllers[index].text.trim().isEmpty) {
        setState(() {
          _errorMessage = '智能体「${_agentLabel(index)}」的任务描述不能为空。';
        });
        return;
      }
    }

    final info = _repoInfo;
    final isIsolated =
        _mode == DispatchWorkspaceMode.isolatedWorktree &&
        info != null &&
        info.canUseWorktree;

    if (!isIsolated) {
      final result = <DispatchTarget>[
        for (final index in indices)
          DispatchTarget(
            agentIndex: index,
            cwd: widget.cwd,
            prompt: _promptControllers[index].text.trim(),
          ),
      ];
      Navigator.of(context).pop(result);
      return;
    }

    setState(() {
      _submitting = true;
      _errorMessage = null;
      _lastBatchResult = null;
    });

    try {
      final pendingIndices = <int>[
        for (final index in indices)
          if (!_createdPlans.containsKey(index)) index,
      ];

      final batch = pendingIndices.isEmpty
          ? const DispatchWorktreeBatchResult(created: [], failures: [])
          : await _worktreeService.createWorktrees(
              _worktreeService.buildPlans(
                repoInfo: info,
                agentIndices: pendingIndices,
                agents: _agentNames,
                batchToken: _batchToken,
              ),
            );

      if (!mounted) return;

      setState(() {
        for (final plan in batch.created) {
          _createdPlans[plan.agentIndex] = plan;
        }
        _lastBatchResult = batch;
      });

      final allSelectedReady = indices.every(_createdPlans.containsKey);
      if (allSelectedReady) {
        final result = <DispatchTarget>[
          for (final index in indices)
            DispatchTarget(
              agentIndex: index,
              cwd: _createdPlans[index]!.worktreePath,
              prompt: _promptControllers[index].text.trim(),
              branch: _createdPlans[index]!.branch,
            ),
        ];
        Navigator.of(context).pop(result);
        return;
      }

      setState(() {
        _submitting = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _errorMessage = '准备工作树时发生异常：$error';
      });
    }
  }

  void _cancel() {
    if (_submitting) return;
    Navigator.of(context).pop(null);
  }

  Map<int, DispatchWorktreePlan> _buildPreviewPlans() {
    final info = _repoInfo;
    if (_mode != DispatchWorkspaceMode.isolatedWorktree ||
        info == null ||
        !info.canUseWorktree) {
      return const {};
    }
    try {
      final indices = _selectedIndices.toList()..sort();
      final plans = _worktreeService.buildPlans(
        repoInfo: info,
        agentIndices: indices,
        agents: _agentNames,
        batchToken: _batchToken,
      );
      return {for (final plan in plans) plan.agentIndex: plan};
    } catch (_) {
      return const {};
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final theme = Theme.of(context);
    final canUseWorktree = _repoInfo?.canUseWorktree ?? false;
    final previewPlans = _buildPreviewPlans();

    return PopScope(
      canPop: !_submitting,
      child: SettingsDetailSheet(
        key: const ValueKey('dispatch-dialog'),
        title: '并行派发智能体',
        subtitle: '同一请求交由多个智能体同时处理，可分别微调各自任务与工作目录。',
        avoidKeyboard: true,
        headerAction: IconButton(
          key: const ValueKey('dispatch-close-button'),
          onPressed: _submitting ? null : _cancel,
          tooltip: '关闭',
          icon: Icon(Icons.close, size: 20, color: palette.textSecondary),
        ),
        body: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildRepoBanner(palette, canUseWorktree),
            const SizedBox(height: 20),
            _buildCommonPromptSection(palette),
            const SizedBox(height: 20),
            if (canUseWorktree) ...[
              _buildSectionLabel(
                '目录隔离方式',
                palette,
                trailing: Text(
                  '当前分支：${_repoInfo?.currentBranch ?? 'HEAD'}',
                  style: TextStyle(fontSize: 12, color: palette.textSecondary),
                ),
              ),
              const SizedBox(height: 10),
              OmniSegmentedSlider<DispatchWorkspaceMode>(
                value: _mode,
                keyPrefix: 'dispatch-mode-option',
                options: const [
                  OmniSegmentedOption(
                    value: DispatchWorkspaceMode.isolatedWorktree,
                    label: '独立工作树',
                    icon: Icons.account_tree_outlined,
                    id: 'isolated',
                  ),
                  OmniSegmentedOption(
                    value: DispatchWorkspaceMode.sharedDirectory,
                    label: '共享当前目录',
                    icon: Icons.folder_shared_outlined,
                    id: 'shared',
                  ),
                ],
                onChanged: _submitting
                    ? null
                    : (mode) {
                        setState(() {
                          _mode = mode;
                          _errorMessage = null;
                        });
                      },
              ),
              const SizedBox(height: 10),
              _buildModeNotice(palette),
              const SizedBox(height: 20),
            ] else ...[
              _buildSharedModeNotice(palette),
              const SizedBox(height: 20),
            ],
            _buildSectionLabel(
              '选择智能体',
              palette,
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '已选 ${_selectedIndices.length}/${widget.agents.length}',
                    style: TextStyle(
                      fontSize: 12,
                      color: palette.textSecondary,
                    ),
                  ),
                  const SizedBox(width: 8),
                  TextButton(
                    onPressed: _submitting || widget.agents.isEmpty
                        ? null
                        : () {
                            setState(() {
                              if (_selectedIndices.length ==
                                  widget.agents.length) {
                                _selectedIndices.clear();
                              } else {
                                _selectedIndices
                                  ..clear()
                                  ..addAll(
                                    List<int>.generate(
                                      widget.agents.length,
                                      (i) => i,
                                    ),
                                  );
                              }
                            });
                          },
                    child: Text(
                      _selectedIndices.length == widget.agents.length
                          ? '清空'
                          : '全选',
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 10),
            if (widget.agents.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: Text(
                  '没有可派发的智能体。',
                  style: TextStyle(color: palette.textSecondary),
                ),
              )
            else
              for (var i = 0; i < widget.agents.length; i++) ...[
                if (i > 0) const SizedBox(height: 10),
                _buildAgentCard(i, palette, previewPlan: previewPlans[i]),
              ],
            if (_errorMessage != null || _lastBatchResult != null) ...[
              const SizedBox(height: 16),
              _buildErrorPanel(palette, theme.colorScheme.error),
            ],
          ],
        ),
        footer: _buildFooter(palette),
      ),
    );
  }

  Widget _buildRepoBanner(OmniThemePalette palette, bool canUseWorktree) {
    final info = _repoInfo;
    final hasUncommitted = info?.hasUncommittedChanges ?? false;
    final String text;
    final IconData icon;
    if (_inspectingRepo) {
      text = '正在检查工作目录…';
      icon = Icons.sync;
    } else if (info == null || !info.directoryExists) {
      text = info?.message ?? '目录不可用：${widget.cwd}';
      icon = Icons.folder_off_outlined;
    } else if (canUseWorktree) {
      final shortHead = info.headCommit!.substring(
        0,
        math.min(7, info.headCommit!.length),
      );
      text = hasUncommitted
          ? 'Git 仓库 · 基线 HEAD $shortHead · 检测到本地未提交改动（不会带入新工作树）'
          : 'Git 仓库 · 基线 HEAD $shortHead · 工作区干净';
      icon = Icons.account_tree_outlined;
    } else {
      text = info.isGit
          ? (info.message ?? 'Git 仓库当前不支持工作树隔离，将使用共享目录。')
          : '非 Git 目录，智能体将在共享目录中运行：${widget.cwd}';
      icon = info.isGit ? Icons.info_outline : Icons.folder_outlined;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: palette.surfaceSecondary,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: palette.borderSubtle),
      ),
      child: Row(
        children: [
          Icon(icon, size: 17, color: palette.textSecondary),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: TextStyle(fontSize: 12, color: palette.textSecondary),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCommonPromptSection(OmniThemePalette palette) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildSectionLabel(
          '共同任务描述',
          palette,
          trailing: TextButton.icon(
            key: const ValueKey('dispatch-sync-common-prompt'),
            onPressed: _submitting || _selectedIndices.isEmpty
                ? null
                : _syncCommonPromptToSelected,
            icon: const Icon(Icons.sync_alt, size: 15),
            label: const Text('同步到已选目标'),
            style: TextButton.styleFrom(
              textStyle: const TextStyle(fontSize: 12),
            ),
          ),
        ),
        const SizedBox(height: 10),
        TextField(
          key: const ValueKey('dispatch-common-prompt-field'),
          controller: _commonPromptController,
          enabled: !_submitting,
          minLines: 2,
          maxLines: 4,
          onChanged: _onCommonPromptChanged,
          decoration: _inputDecoration(palette, hintText: '输入所有智能体默认执行的任务描述'),
        ),
      ],
    );
  }

  Widget _buildModeNotice(OmniThemePalette palette) {
    if (_mode == DispatchWorkspaceMode.isolatedWorktree) {
      return Text(
        '每个已选智能体将拥有独立工作树与唯一新分支（均从当前 HEAD 检出，不含未提交改动）。'
        '确认后会先创建工作树再返回，目录与分支保留在磁盘上供后续集成，不会自动删除。',
        style: TextStyle(
          fontSize: 12,
          height: 1.5,
          color: palette.textSecondary,
        ),
      );
    }
    return Text(
      '所有已选智能体将共享当前目录（${widget.cwd}），不会创建工作树或新分支；'
      '并行修改同一批文件时可能互相覆盖，请谨慎使用。',
      style: TextStyle(fontSize: 12, height: 1.5, color: palette.textSecondary),
    );
  }

  Widget _buildSharedModeNotice(OmniThemePalette palette) {
    return Text(
      '所有已选智能体将共享目录 ${widget.cwd}，返回结果中的 branch 为 null。'
      '如需互相隔离，请在 Git 仓库有提交的前提下使用独立工作树。',
      style: TextStyle(fontSize: 12, height: 1.5, color: palette.textSecondary),
    );
  }

  Widget _buildSectionLabel(
    String title,
    OmniThemePalette palette, {
    Widget? trailing,
  }) {
    return Row(
      children: [
        Expanded(
          child: Text(
            title,
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w600,
              color: palette.textPrimary,
            ),
          ),
        ),
        ?trailing,
      ],
    );
  }

  Widget _buildAgentCard(
    int index,
    OmniThemePalette palette, {
    required DispatchWorktreePlan? previewPlan,
  }) {
    final selected = _selectedIndices.contains(index);
    final cwdText = previewPlan?.worktreePath ?? widget.cwd;
    final branchText = previewPlan?.branch;

    return Material(
      key: ValueKey('dispatch-agent-card-$index'),
      color: selected
          ? palette.surfaceSecondary.withValues(alpha: 0.55)
          : palette.surfacePrimary,
      borderRadius: BorderRadius.circular(14),
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: selected ? palette.borderStrong : palette.borderSubtle,
          ),
        ),
        padding: const EdgeInsets.fromLTRB(12, 8, 14, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Checkbox(
                  key: ValueKey('dispatch-agent-checkbox-$index'),
                  value: selected,
                  onChanged: _submitting
                      ? null
                      : (value) {
                          setState(() {
                            if (value == true) {
                              _selectedIndices.add(index);
                            } else {
                              _selectedIndices.remove(index);
                            }
                          });
                        },
                ),
                AgentBrandIcon(agentId: widget.agents[index].id, size: 17),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _agentLabel(index),
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: palette.textPrimary,
                    ),
                  ),
                ),
                Text(
                  '目标 #${index + 1}',
                  style: TextStyle(fontSize: 11.5, color: palette.textTertiary),
                ),
              ],
            ),
            if (selected) ...[
              const SizedBox(height: 4),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: TextField(
                  key: ValueKey('dispatch-agent-prompt-$index'),
                  controller: _promptControllers[index],
                  enabled: !_submitting,
                  minLines: 1,
                  maxLines: 3,
                  onChanged: (value) {
                    _customPromptIndices.add(index);
                  },
                  decoration: _inputDecoration(
                    palette,
                    labelText: '该智能体的任务',
                    hintText: '输入派发给该智能体的任务描述',
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SelectableText(
                      '位置：$cwdText',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: palette.textSecondary,
                      ),
                    ),
                    if (branchText != null) ...[
                      const SizedBox(height: 3),
                      SelectableText(
                        '分支：$branchText',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: palette.brandPrimary,
                        ),
                      ),
                    ],
                    if (_createdPlans.containsKey(index)) ...[
                      const SizedBox(height: 4),
                      Text(
                        '该目标工作树已就绪，重试时不会重复创建。',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: palette.brandPrimary,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  InputDecoration _inputDecoration(
    OmniThemePalette palette, {
    String? labelText,
    String? hintText,
  }) {
    return InputDecoration(
      labelText: labelText,
      hintText: hintText,
      isDense: true,
      filled: true,
      fillColor: palette.surfacePrimary,
      labelStyle: TextStyle(fontSize: 12, color: palette.textSecondary),
      hintStyle: TextStyle(fontSize: 12.5, color: palette.textTertiary),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: palette.borderSubtle),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: palette.borderSubtle),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: palette.brandPrimary, width: 1.4),
      ),
    );
  }

  Widget _buildErrorPanel(OmniThemePalette palette, Color errorColor) {
    final batch = _lastBatchResult;
    final hasBatchFailures = batch != null && batch.failures.isNotEmpty;
    final title = hasBatchFailures
        ? (batch.created.isNotEmpty
              ? '部分工作树创建失败（本次成功 ${batch.created.length} 个，失败 ${batch.failures.length} 个）'
              : '工作树创建失败（${batch.failures.length} 个）')
        : '无法完成派发';

    return Container(
      key: const ValueKey('dispatch-error-banner'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: errorColor.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: errorColor.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.error_outline, size: 18, color: errorColor),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: errorColor,
                  ),
                ),
              ),
            ],
          ),
          if (_errorMessage != null) ...[
            const SizedBox(height: 8),
            Text(
              _errorMessage!,
              style: TextStyle(fontSize: 12.5, color: palette.textPrimary),
            ),
          ],
          if (batch != null && batch.failures.isNotEmpty) ...[
            const SizedBox(height: 10),
            for (final failure in batch.failures) ...[
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text(
                  '• ${_agentLabel(failure.agentIndex)}：${failure.message}\n'
                  '  目标路径：${failure.plan.worktreePath}',
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.45,
                    color: palette.textPrimary,
                  ),
                ),
              ),
            ],
          ],
          if (_createdPlans.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              '以下已创建工作树保留在磁盘上供后续集成（不会自动删除）：',
              style: TextStyle(fontSize: 12, color: palette.textSecondary),
            ),
            const SizedBox(height: 4),
            for (final entry in _createdPlans.entries)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: SelectableText(
                  '${_agentLabel(entry.key)} → ${entry.value.branch}\n${entry.value.worktreePath}',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: palette.textSecondary,
                  ),
                ),
              ),
            const SizedBox(height: 8),
            Text(
              '可直接重试补齐未成功项（已成功的不会重复创建），或取消勾选失败项后仅派发已就绪目标。',
              style: TextStyle(fontSize: 12, color: palette.textSecondary),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildFooter(OmniThemePalette palette) {
    final selectedCount = _selectedIndices.length;
    final String summary;
    if (_submitting) {
      summary = '正在准备工作树，请勿关闭窗口…';
    } else if (_mode == DispatchWorkspaceMode.isolatedWorktree &&
        (_repoInfo?.canUseWorktree ?? false)) {
      summary = '将为 $selectedCount 个智能体准备独立工作树与分支';
    } else {
      summary = '$selectedCount 个智能体将共享当前目录';
    }

    return Row(
      children: [
        Expanded(
          child: Text(
            summary,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12, color: palette.textSecondary),
          ),
        ),
        const SizedBox(width: 12),
        TextButton(
          key: const ValueKey('dispatch-cancel-button'),
          style: settingsDetailSheetActionStyle(context),
          onPressed: _submitting ? null : _cancel,
          child: const Text('取消'),
        ),
        const SizedBox(width: 8),
        FilledButton.icon(
          key: const ValueKey('dispatch-confirm-button'),
          onPressed: _canSubmit ? _submit : null,
          icon: _submitting
              ? const SizedBox(
                  width: 15,
                  height: 15,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.send_outlined, size: 16),
          label: Text(_submitting ? '正在准备…' : '确认派发'),
        ),
      ],
    );
  }
}
