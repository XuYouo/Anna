import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:ui/desktop/shell/desktop_notifications.dart';
import 'package:ui/theme/theme_context.dart';

import 'workspace_git.dart';
import 'workspace_theme.dart';

/// A single rail segment drawn inside one commit graph row.
class WorkspaceGraphSegment {
  const WorkspaceGraphSegment({
    required this.fromLane,
    required this.toLane,
    required this.colorIndex,
    required this.isTopHalf,
  });

  final int fromLane;
  final int toLane;
  final int colorIndex;

  /// True for segments from y=0 to y=centerY; false for y=centerY to y=height.
  final bool isTopHalf;
}

/// Computed graph geometry for a single commit row.
class WorkspaceGraphRowLayout {
  const WorkspaceGraphRowLayout({
    required this.commit,
    required this.lane,
    required this.colorIndex,
    required this.segments,
  });

  final WorkspaceGraphCommit commit;
  final int lane;
  final int colorIndex;
  final List<WorkspaceGraphSegment> segments;
}

class _LaneSlot {
  _LaneSlot(this.expectedCommitId, this.colorIndex);
  final String expectedCommitId;
  final int colorIndex;
}

/// Computes deterministic lane indices and rail/curve segments for a Git commit
/// DAG ordered topologically (newest first, as produced by `git log --topo-order`).
class WorkspaceCommitGraphLayout {
  const WorkspaceCommitGraphLayout({
    required this.rows,
    required this.maxLanes,
  });

  final List<WorkspaceGraphRowLayout> rows;
  final int maxLanes;

  factory WorkspaceCommitGraphLayout.compute(
    List<WorkspaceGraphCommit> commits,
  ) {
    final slots = <_LaneSlot?>[];
    final rows = <WorkspaceGraphRowLayout>[];
    var nextColor = 0;
    var maxLanes = 1;

    int allocateSlot(String commitId, int colorIndex) {
      for (var i = 0; i < slots.length; i++) {
        if (slots[i] == null) {
          slots[i] = _LaneSlot(commitId, colorIndex);
          return i;
        }
      }
      slots.add(_LaneSlot(commitId, colorIndex));
      return slots.length - 1;
    }

    void trimTrailingNulls() {
      while (slots.isNotEmpty && slots.last == null) {
        slots.removeLast();
      }
    }

    for (final commit in commits) {
      final segments = <WorkspaceGraphSegment>[];

      // 1. Find all incoming lanes expecting this commit.
      final matching = <int>[];
      for (var i = 0; i < slots.length; i++) {
        if (slots[i]?.expectedCommitId == commit.id) {
          matching.add(i);
        }
      }

      final int commitLane;
      final int commitColor;
      if (matching.isNotEmpty) {
        commitLane = matching.first;
        commitColor = slots[commitLane]!.colorIndex;
        // Draw incoming edges into commitLane.
        for (final lane in matching) {
          final slotColor = slots[lane]!.colorIndex;
          segments.add(
            WorkspaceGraphSegment(
              fromLane: lane,
              toLane: commitLane,
              colorIndex: slotColor,
              isTopHalf: true,
            ),
          );
          if (lane != commitLane) {
            slots[lane] = null;
          }
        }
      } else {
        commitColor = nextColor++;
        commitLane = allocateSlot(commit.id, commitColor);
      }

      // 2. Top half pass-through for all other active lanes.
      final passThroughLanes = <int, int>{};
      for (var i = 0; i < slots.length; i++) {
        if (i == commitLane) continue;
        final slot = slots[i];
        if (slot == null) continue;
        passThroughLanes[i] = slot.colorIndex;
        segments.add(
          WorkspaceGraphSegment(
            fromLane: i,
            toLane: i,
            colorIndex: slot.colorIndex,
            isTopHalf: true,
          ),
        );
      }

      // Free commitLane before wiring parents.
      slots[commitLane] = null;

      // Track lanes that get redirected to commitLane in the bottom half so we
      // don't draw duplicate straight bottom pass-throughs for them.
      final redirectedLanes = <int>{};

      // 3. Wire parents for the bottom half.
      if (commit.parents.isNotEmpty) {
        final primaryParent = commit.parents.first;
        final existingPrimary = slots.indexWhere(
          (slot) => slot?.expectedCommitId == primaryParent,
        );

        if (existingPrimary >= 0) {
          if (commitLane < existingPrimary) {
            // Keep primary trunk on the leftmost lane (e.g. main stays lane 0)
            // and smoothly converge the existing right-hand lane into commitLane.
            final rightColor = slots[existingPrimary]!.colorIndex;
            slots[existingPrimary] = null;
            slots[commitLane] = _LaneSlot(primaryParent, commitColor);
            redirectedLanes.add(existingPrimary);
            segments.add(
              WorkspaceGraphSegment(
                fromLane: commitLane,
                toLane: commitLane,
                colorIndex: commitColor,
                isTopHalf: false,
              ),
            );
            segments.add(
              WorkspaceGraphSegment(
                fromLane: existingPrimary,
                toLane: commitLane,
                colorIndex: rightColor,
                isTopHalf: false,
              ),
            );
          } else {
            // Converge this branch back into the existing lane on the left.
            segments.add(
              WorkspaceGraphSegment(
                fromLane: commitLane,
                toLane: existingPrimary,
                colorIndex: commitColor,
                isTopHalf: false,
              ),
            );
          }
        } else {
          slots[commitLane] = _LaneSlot(primaryParent, commitColor);
          segments.add(
            WorkspaceGraphSegment(
              fromLane: commitLane,
              toLane: commitLane,
              colorIndex: commitColor,
              isTopHalf: false,
            ),
          );
        }

        // Additional parents (merge commits).
        for (final parentId in commit.parents.skip(1)) {
          final existing = slots.indexWhere(
            (slot) => slot?.expectedCommitId == parentId,
          );
          if (existing >= 0) {
            segments.add(
              WorkspaceGraphSegment(
                fromLane: commitLane,
                toLane: existing,
                colorIndex: slots[existing]!.colorIndex,
                isTopHalf: false,
              ),
            );
          } else {
            final branchColor = nextColor++;
            final targetLane = allocateSlot(parentId, branchColor);
            segments.add(
              WorkspaceGraphSegment(
                fromLane: commitLane,
                toLane: targetLane,
                colorIndex: branchColor,
                isTopHalf: false,
              ),
            );
          }
        }
      }

      // 4. Bottom half pass-through for untouched active lanes.
      for (final entry in passThroughLanes.entries) {
        if (redirectedLanes.contains(entry.key)) continue;
        segments.add(
          WorkspaceGraphSegment(
            fromLane: entry.key,
            toLane: entry.key,
            colorIndex: entry.value,
            isTopHalf: false,
          ),
        );
      }

      var rowMaxLane = commitLane + 1;
      for (final seg in segments) {
        rowMaxLane = math.max(rowMaxLane, math.max(seg.fromLane, seg.toLane) + 1);
      }
      maxLanes = math.max(maxLanes, rowMaxLane);
      trimTrailingNulls();

      rows.add(
        WorkspaceGraphRowLayout(
          commit: commit,
          lane: commitLane,
          colorIndex: commitColor,
          segments: List<WorkspaceGraphSegment>.unmodifiable(segments),
        ),
      );
    }

    return WorkspaceCommitGraphLayout(
      rows: List<WorkspaceGraphRowLayout>.unmodifiable(rows),
      maxLanes: maxLanes,
    );
  }
}

/// Formats a commit timestamp concisely in Chinese relative time (or ISO date).
String formatRelativeCommitTime(DateTime? timestamp, {DateTime? now}) {
  if (timestamp == null) return '';
  final ref = now ?? DateTime.now();
  final diff = ref.difference(timestamp);
  if (diff.isNegative) {
    return '${timestamp.year}-${timestamp.month.toString().padLeft(2, '0')}-${timestamp.day.toString().padLeft(2, '0')}';
  }
  if (diff.inSeconds < 60) return '刚刚';
  if (diff.inMinutes < 60) return '${diff.inMinutes}分钟前';
  if (diff.inHours < 24) return '${diff.inHours}小时前';
  if (diff.inDays < 14) return '${diff.inDays}天前';
  if (timestamp.year == ref.year) {
    return '${timestamp.month}月${timestamp.day}日';
  }
  return '${timestamp.year}-${timestamp.month.toString().padLeft(2, '0')}-${timestamp.day.toString().padLeft(2, '0')}';
}

const List<Color> _lightLanePalette = <Color>[
  Color(0xFF2C7FEB),
  Color(0xFF1A7F37),
  Color(0xFF8250DF),
  Color(0xFFBF5700),
  Color(0xFF0E7C86),
  Color(0xFFCF222E),
  Color(0xFF9A6700),
  Color(0xFFAD3B7B),
];

const List<Color> _darkLanePalette = <Color>[
  Color(0xFF6EA6FF),
  Color(0xFF7EE2A8),
  Color(0xFFD2A8FF),
  Color(0xFFFFA657),
  Color(0xFF56D4DD),
  Color(0xFFFF8A8A),
  Color(0xFFE3B341),
  Color(0xFFF778BA),
];

Color _laneColor(int index, Brightness brightness) {
  final colors = brightness == Brightness.dark
      ? _darkLanePalette
      : _lightLanePalette;
  return colors[index % colors.length];
}

/// Interactive VSCode-style commit graph widget with expandable commit details.
class WorkspaceCommitGraphView extends StatefulWidget {
  const WorkspaceCommitGraphView({
    super.key,
    required this.git,
    required this.commits,
    this.uncommittedCount = 0,
    this.hasMore = false,
    this.loadingMore = false,
    this.onLoadMore,
    this.onInspectCommit,
    this.onOpenCommitFile,
    this.onCreateBranchFromCommit,
    this.onJumpToChanges,
  });

  final WorkspaceGit git;
  final List<WorkspaceGraphCommit> commits;
  final int uncommittedCount;
  final bool hasMore;
  final bool loadingMore;
  final VoidCallback? onLoadMore;
  final ValueChanged<WorkspaceGraphCommit>? onInspectCommit;
  final void Function(WorkspaceComparison comparison, String path)?
  onOpenCommitFile;
  final ValueChanged<WorkspaceGraphCommit>? onCreateBranchFromCommit;
  final VoidCallback? onJumpToChanges;

  @override
  State<WorkspaceCommitGraphView> createState() =>
      _WorkspaceCommitGraphViewState();
}

class _WorkspaceCommitGraphViewState extends State<WorkspaceCommitGraphView> {
  String? _expandedCommitId;
  final Map<String, WorkspaceComparison> _detailsCache = {};
  final Set<String> _loadingDetails = {};
  final Map<String, String> _detailErrors = {};

  @override
  void didUpdateWidget(covariant WorkspaceCommitGraphView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.git.cwd != widget.git.cwd) {
      _expandedCommitId = null;
      _detailsCache.clear();
      _loadingDetails.clear();
      _detailErrors.clear();
    }
  }

  Future<void> _toggleCommit(WorkspaceGraphCommit commit) async {
    if (_expandedCommitId == commit.id) {
      setState(() => _expandedCommitId = null);
      return;
    }
    setState(() => _expandedCommitId = commit.id);
    if (_detailsCache.containsKey(commit.id) ||
        _loadingDetails.contains(commit.id)) {
      return;
    }
    setState(() {
      _loadingDetails.add(commit.id);
      _detailErrors.remove(commit.id);
    });
    try {
      final comparison = await widget.git.compareCommit(commit.toRevision());
      if (!mounted) return;
      setState(() {
        _detailsCache[commit.id] = comparison;
        _loadingDetails.remove(commit.id);
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _detailErrors[commit.id] = error.toString();
        _loadingDetails.remove(commit.id);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final brightness = Theme.of(context).brightness;
    final layout = WorkspaceCommitGraphLayout.compute(widget.commits);
    final visibleLanes = layout.maxLanes.clamp(1, 7);
    const laneStep = 14.0;
    const horizontalPadding = 10.0;
    final graphWidth = visibleLanes * laneStep + horizontalPadding;
    final headRow = layout.rows
        .where((row) => row.commit.isHead)
        .firstOrNull;

    if (layout.rows.isEmpty && widget.uncommittedCount == 0) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
        child: Text(
          '暂无提交历史',
          style: TextStyle(fontSize: 12, color: palette.textSecondary),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.uncommittedCount > 0)
          _UncommittedGraphRow(
            count: widget.uncommittedCount,
            targetLane: headRow?.lane ?? 0,
            colorIndex: headRow?.colorIndex ?? 0,
            graphWidth: graphWidth,
            laneStep: laneStep,
            brightness: brightness,
            onTap: widget.onJumpToChanges,
          ),
        for (final row in layout.rows) ...[
          _CommitGraphRowTile(
            key: ValueKey('git-graph-commit-${row.commit.shortId}'),
            row: row,
            graphWidth: graphWidth,
            laneStep: laneStep,
            expanded: _expandedCommitId == row.commit.id,
            brightness: brightness,
            hasPendingAbove:
                widget.uncommittedCount > 0 && row.commit.isHead,
            onTap: () => _toggleCommit(row.commit),
            onInspect: widget.onInspectCommit == null
                ? null
                : () => widget.onInspectCommit!(row.commit),
          ),
          if (_expandedCommitId == row.commit.id)
            _ExpandedCommitDetails(
              commit: row.commit,
              comparison: _detailsCache[row.commit.id],
              loading: _loadingDetails.contains(row.commit.id),
              error: _detailErrors[row.commit.id],
              onInspectCommit: widget.onInspectCommit == null
                  ? null
                  : () => widget.onInspectCommit!(row.commit),
              onCreateBranch: widget.onCreateBranchFromCommit == null
                  ? null
                  : () => widget.onCreateBranchFromCommit!(row.commit),
              onOpenFile: widget.onOpenCommitFile,
            ),
        ],
        if (widget.hasMore && widget.onLoadMore != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
            child: Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                key: const ValueKey('git-graph-load-more'),
                onPressed: widget.loadingMore ? null : widget.onLoadMore,
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                ),
                icon: widget.loadingMore
                    ? const SizedBox(
                        width: 12,
                        height: 12,
                        child: CircularProgressIndicator(strokeWidth: 1.8),
                      )
                    : const Icon(LucideIcons.chevronsDown, size: 14),
                label: Text(
                  widget.loadingMore ? '正在加载…' : '加载更多提交',
                  style: const TextStyle(fontSize: 12),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _UncommittedGraphRow extends StatelessWidget {
  const _UncommittedGraphRow({
    required this.count,
    required this.targetLane,
    required this.colorIndex,
    required this.graphWidth,
    required this.laneStep,
    required this.brightness,
    this.onTap,
  });

  final int count;
  final int targetLane;
  final int colorIndex;
  final double graphWidth;
  final double laneStep;
  final Brightness brightness;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final color = _laneColor(colorIndex, brightness);
    return InkWell(
      onTap: onTap,
      child: SizedBox(
        height: 36,
        child: Row(
          children: [
            SizedBox(
              width: graphWidth,
              height: 36,
              child: CustomPaint(
                painter: _PendingNodePainter(
                  lane: targetLane,
                  laneStep: laneStep,
                  color: color,
                  background: palette.pageBackground,
                ),
              ),
            ),
            Expanded(
              child: Row(
                children: [
                  Flexible(
                    child: Text(
                      '未提交的更改',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontStyle: FontStyle.italic,
                        fontWeight: FontWeight.w500,
                        color: palette.textSecondary,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 1,
                    ),
                    decoration: BoxDecoration(
                      color: palette.surfaceSecondary,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: palette.borderSubtle, width: 0.7),
                    ),
                    child: Text(
                      '$count',
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w600,
                        color: palette.textSecondary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
          ],
        ),
      ),
    );
  }
}

class _PendingNodePainter extends CustomPainter {
  const _PendingNodePainter({
    required this.lane,
    required this.laneStep,
    required this.color,
    required this.background,
  });

  final int lane;
  final double laneStep;
  final Color color;
  final Color background;

  @override
  void paint(Canvas canvas, Size size) {
    final x = 10.0 + lane * laneStep;
    final cy = size.height / 2;
    final dashedPaint = Paint()
      ..color = color.withValues(alpha: 0.65)
      ..strokeWidth = 1.8
      ..style = PaintingStyle.stroke;

    // Short dashed stem going down toward HEAD.
    var y = cy + 5;
    while (y < size.height) {
      final end = math.min(y + 3.0, size.height);
      canvas.drawLine(Offset(x, y), Offset(x, end), dashedPaint);
      y += 5.5;
    }

    canvas.drawCircle(
      Offset(x, cy),
      4.0,
      Paint()..color = background,
    );
    canvas.drawCircle(
      Offset(x, cy),
      4.0,
      Paint()
        ..color = color
        ..strokeWidth = 1.8
        ..style = PaintingStyle.stroke,
    );
  }

  @override
  bool shouldRepaint(covariant _PendingNodePainter oldDelegate) =>
      lane != oldDelegate.lane ||
      color != oldDelegate.color ||
      background != oldDelegate.background;
}

class _CommitGraphRowTile extends StatefulWidget {
  const _CommitGraphRowTile({
    super.key,
    required this.row,
    required this.graphWidth,
    required this.laneStep,
    required this.expanded,
    required this.brightness,
    required this.hasPendingAbove,
    required this.onTap,
    this.onInspect,
  });

  final WorkspaceGraphRowLayout row;
  final double graphWidth;
  final double laneStep;
  final bool expanded;
  final Brightness brightness;
  final bool hasPendingAbove;
  final VoidCallback onTap;
  final VoidCallback? onInspect;

  @override
  State<_CommitGraphRowTile> createState() => _CommitGraphRowTileState();
}

class _CommitGraphRowTileState extends State<_CommitGraphRowTile> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final commit = widget.row.commit;
    final isDark = widget.brightness == Brightness.dark;
    final bg = widget.expanded
        ? palette.surfaceSecondary
        : _hovered
        ? palette.textPrimary.withValues(alpha: isDark ? 0.05 : 0.035)
        : Colors.transparent;
    final timeLabel = formatRelativeCommitTime(commit.committedAt);

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: InkWell(
        onTap: widget.onTap,
        child: Container(
          color: bg,
          padding: const EdgeInsets.only(right: 8),
          child: IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  width: widget.graphWidth,
                  child: CustomPaint(
                    painter: _CommitGraphRowPainter(
                      row: widget.row,
                      laneStep: widget.laneStep,
                      brightness: widget.brightness,
                      background: widget.expanded
                          ? palette.surfaceSecondary
                          : palette.pageBackground,
                      hasPendingAbove: widget.hasPendingAbove,
                    ),
                  ),
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        if (commit.refs.isNotEmpty) ...[
                          Wrap(
                            spacing: 4,
                            runSpacing: 3,
                            children: [
                              for (final ref in commit.refs)
                                _CommitRefChip(
                                  ref: ref,
                                  laneColor: _laneColor(
                                    widget.row.colorIndex,
                                    widget.brightness,
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 3),
                        ],
                        Text(
                          commit.subject.isEmpty ? '(无提交说明)' : commit.subject,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            height: 1.25,
                            fontWeight: commit.isHead
                                ? FontWeight.w600
                                : FontWeight.w400,
                            color: palette.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Row(
                          children: [
                            Text(
                              commit.shortId,
                              style: WorkspaceStyle.mono(
                                fontSize: 11,
                                height: 1.2,
                                color: palette.textTertiary,
                              ),
                            ),
                            if (commit.author.isNotEmpty) ...[
                              Text(
                                ' · ',
                                style: TextStyle(
                                  fontSize: 11,
                                  color: palette.textTertiary,
                                ),
                              ),
                              Flexible(
                                child: Text(
                                  commit.author,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: palette.textSecondary,
                                  ),
                                ),
                              ),
                            ],
                            if (timeLabel.isNotEmpty) ...[
                              Text(
                                ' · $timeLabel',
                                style: TextStyle(
                                  fontSize: 11,
                                  color: palette.textTertiary,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
                if ((_hovered || widget.expanded) && widget.onInspect != null)
                  Center(
                    child: IconButton(
                      tooltip: '查看完整提交差异',
                      visualDensity: VisualDensity.compact,
                      iconSize: 14,
                      onPressed: widget.onInspect,
                      icon: Icon(
                        LucideIcons.fileDiff,
                        size: 14,
                        color: palette.textSecondary,
                      ),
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

class _CommitRefChip extends StatelessWidget {
  const _CommitRefChip({required this.ref, required this.laneColor});

  final WorkspaceCommitRef ref;
  final Color laneColor;

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final isDark = context.isDarkTheme;
    final Color accent;
    final IconData icon;
    switch (ref.kind) {
      case WorkspaceCommitRefKind.head:
        accent = palette.brandPrimary;
        icon = LucideIcons.circleDot;
        break;
      case WorkspaceCommitRefKind.localBranch:
        accent = ref.isCurrent ? palette.brandPrimary : laneColor;
        icon = LucideIcons.gitBranch;
        break;
      case WorkspaceCommitRefKind.remoteBranch:
        accent = palette.textSecondary;
        icon = LucideIcons.cloud;
        break;
      case WorkspaceCommitRefKind.tag:
        accent = isDark ? const Color(0xFFE3B341) : const Color(0xFF9A6700);
        icon = LucideIcons.tag;
        break;
    }

    final filled = ref.isCurrent;
    final bgColor = filled
        ? accent.withValues(alpha: isDark ? 0.24 : 0.14)
        : accent.withValues(alpha: isDark ? 0.12 : 0.08);
    final borderColor = accent.withValues(alpha: filled ? 0.65 : 0.35);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(5),
        border: Border.all(color: borderColor, width: 0.7),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 10, color: accent),
          const SizedBox(width: 3),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 130),
            child: Text(
              ref.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 10.5,
                height: 1.15,
                fontWeight: ref.isCurrent ? FontWeight.w600 : FontWeight.w500,
                color: filled ? accent : palette.textPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CommitGraphRowPainter extends CustomPainter {
  const _CommitGraphRowPainter({
    required this.row,
    required this.laneStep,
    required this.brightness,
    required this.background,
    required this.hasPendingAbove,
  });

  final WorkspaceGraphRowLayout row;
  final double laneStep;
  final Brightness brightness;
  final Color background;
  final bool hasPendingAbove;

  double _laneX(int lane) => 10.0 + lane * laneStep;

  @override
  void paint(Canvas canvas, Size size) {
    final cy = size.height / 2;
    final strokePaint = Paint()
      ..strokeWidth = 1.8
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;

    if (hasPendingAbove) {
      final x = _laneX(row.lane);
      final color = _laneColor(row.colorIndex, brightness);
      final dashed = Paint()
        ..color = color.withValues(alpha: 0.65)
        ..strokeWidth = 1.8
        ..style = PaintingStyle.stroke;
      var y = 0.0;
      while (y < cy - 5) {
        final end = math.min(y + 3.0, cy - 5);
        canvas.drawLine(Offset(x, y), Offset(x, end), dashed);
        y += 5.5;
      }
    }

    for (final seg in row.segments) {
      strokePaint.color = _laneColor(seg.colorIndex, brightness);
      final x1 = _laneX(seg.fromLane);
      final x2 = _laneX(seg.toLane);
      final y1 = seg.isTopHalf ? 0.0 : cy;
      final y2 = seg.isTopHalf ? cy : size.height;

      if (seg.fromLane == seg.toLane) {
        canvas.drawLine(Offset(x1, y1), Offset(x2, y2), strokePaint);
      } else {
        final path = Path()
          ..moveTo(x1, y1)
          ..cubicTo(
            x1,
            (y1 + y2) / 2,
            x2,
            (y1 + y2) / 2,
            x2,
            y2,
          );
        canvas.drawPath(path, strokePaint);
      }
    }

    // Draw commit node dot on top of rails.
    final cx = _laneX(row.lane);
    final nodeColor = _laneColor(row.colorIndex, brightness);
    final isHead = row.commit.isHead;
    final isMerge = row.commit.isMerge;

    // Subtle cutout ring so intersecting lines don't visually collide with dot.
    canvas.drawCircle(
      Offset(cx, cy),
      isHead ? 5.8 : 4.6,
      Paint()..color = background,
    );

    if (isHead) {
      canvas.drawCircle(
        Offset(cx, cy),
        4.6,
        Paint()
          ..color = nodeColor
          ..strokeWidth = 1.8
          ..style = PaintingStyle.stroke,
      );
      canvas.drawCircle(
        Offset(cx, cy),
        2.4,
        Paint()..color = nodeColor,
      );
    } else if (isMerge) {
      canvas.drawCircle(
        Offset(cx, cy),
        3.8,
        Paint()
          ..color = nodeColor
          ..strokeWidth = 1.8
          ..style = PaintingStyle.stroke,
      );
    } else {
      canvas.drawCircle(
        Offset(cx, cy),
        3.5,
        Paint()..color = nodeColor,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _CommitGraphRowPainter oldDelegate) =>
      row != oldDelegate.row ||
      brightness != oldDelegate.brightness ||
      background != oldDelegate.background ||
      hasPendingAbove != oldDelegate.hasPendingAbove;
}

class _ExpandedCommitDetails extends StatelessWidget {
  const _ExpandedCommitDetails({
    required this.commit,
    required this.comparison,
    required this.loading,
    required this.error,
    this.onInspectCommit,
    this.onCreateBranch,
    this.onOpenFile,
  });

  final WorkspaceGraphCommit commit;
  final WorkspaceComparison? comparison;
  final bool loading;
  final String? error;
  final VoidCallback? onInspectCommit;
  final VoidCallback? onCreateBranch;
  final void Function(WorkspaceComparison comparison, String path)? onOpenFile;

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final scheme = Theme.of(context).colorScheme;
    final files = comparison?.files ?? const <WorkspaceChangedFile>[];

    return Container(
      key: ValueKey('git-graph-details-${commit.shortId}'),
      margin: const EdgeInsets.fromLTRB(12, 0, 10, 6),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      decoration: BoxDecoration(
        color: palette.surfaceSecondary,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: palette.borderSubtle, width: 0.8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: SelectableText(
                  '${commit.shortId} · ${commit.author}${commit.shortDate.isEmpty ? '' : ' · ${commit.shortDate}'}',
                  style: WorkspaceStyle.mono(
                    fontSize: 11,
                    height: 1.3,
                    color: palette.textSecondary,
                  ),
                ),
              ),
              IconButton(
                tooltip: '复制完整提交哈希',
                visualDensity: VisualDensity.compact,
                iconSize: 13,
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: commit.id));
                  showDesktopNotification(
                    context,
                    '已复制提交哈希',
                    tone: DesktopNotificationTone.success,
                    duration: const Duration(milliseconds: 1600),
                  );
                },
                icon: Icon(
                  LucideIcons.copy,
                  size: 13,
                  color: palette.textSecondary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              if (onInspectCommit != null)
                _CompactActionChip(
                  icon: LucideIcons.fileDiff,
                  label: '完整审阅',
                  onTap: onInspectCommit!,
                ),
              if (onCreateBranch != null)
                _CompactActionChip(
                  icon: LucideIcons.gitBranchPlus,
                  label: '从此新建分支',
                  onTap: onCreateBranch!,
                ),
            ],
          ),
          const SizedBox(height: 6),
          Divider(height: 1, color: palette.borderSubtle),
          const SizedBox(height: 6),
          if (loading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 6),
              child: Center(
                child: SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 1.8),
                ),
              ),
            )
          else if (error != null)
            Text(
              error!,
              style: TextStyle(fontSize: 11.5, color: scheme.error),
            )
          else if (files.isEmpty)
            Text(
              '此提交在当前目录范围内没有文件变更',
              style: TextStyle(fontSize: 11.5, color: palette.textSecondary),
            )
          else ...[
            Text(
              '变更的文件 (${files.length})',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: palette.textSecondary,
              ),
            ),
            const SizedBox(height: 4),
            for (final file in files.take(25))
              _CommitFileRow(
                file: file,
                onTap: onOpenFile != null && comparison != null
                    ? () => onOpenFile!(comparison!, file.path)
                    : null,
              ),
            if (files.length > 25 && onInspectCommit != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: InkWell(
                  onTap: onInspectCommit,
                  child: Text(
                    '还有 ${files.length - 25} 个文件，点击查看完整审阅…',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: palette.brandPrimary,
                    ),
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }
}

class _CompactActionChip extends StatelessWidget {
  const _CompactActionChip({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(6),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3.5),
        decoration: BoxDecoration(
          color: palette.pageBackground,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: palette.borderSubtle, width: 0.8),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 12, color: palette.textSecondary),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(fontSize: 11.5, color: palette.textPrimary),
            ),
          ],
        ),
      ),
    );
  }
}

class _CommitFileRow extends StatelessWidget {
  const _CommitFileRow({required this.file, this.onTap});

  final WorkspaceChangedFile file;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final brightness = Theme.of(context).brightness;
    final slash = file.path.lastIndexOf('/');
    final name = slash < 0 ? file.path : file.path.substring(slash + 1);
    final dir = slash < 0 ? '' : file.path.substring(0, slash);

    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(5),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3.5),
        child: Row(
          children: [
            Icon(LucideIcons.fileText, size: 12.5, color: palette.textTertiary),
            const SizedBox(width: 6),
            Expanded(
              child: Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: name,
                      style: TextStyle(
                        fontSize: 12,
                        color: palette.textPrimary,
                      ),
                    ),
                    if (dir.isNotEmpty)
                      TextSpan(
                        text: '  $dir',
                        style: TextStyle(
                          fontSize: 11,
                          color: palette.textTertiary,
                        ),
                      ),
                  ],
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: 6),
            if (file.binary)
              Text(
                '二进制',
                style: TextStyle(fontSize: 10.5, color: palette.textTertiary),
              )
            else ...[
              if ((file.added ?? 0) > 0)
                Text(
                  '+${file.added}',
                  style: WorkspaceStyle.mono(
                    fontSize: 10.5,
                    height: 1.2,
                    color: WorkspaceStyle.diffAddedText(brightness),
                  ),
                ),
              if ((file.added ?? 0) > 0 && (file.removed ?? 0) > 0)
                const SizedBox(width: 4),
              if ((file.removed ?? 0) > 0)
                Text(
                  '-${file.removed}',
                  style: WorkspaceStyle.mono(
                    fontSize: 10.5,
                    height: 1.2,
                    color: WorkspaceStyle.diffRemovedText(brightness),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
