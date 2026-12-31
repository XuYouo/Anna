import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:ui/theme/theme_context.dart';

import 'agent_tool_transcript.dart';

/// A context boundary in the transcript, or the transient status of a
/// workbench summary that has no tool call of its own.
class DesktopCompactionStatus extends StatelessWidget {
  const DesktopCompactionStatus({super.key, required this.status, this.onTap});

  final String status;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final english = Localizations.maybeLocaleOf(context)?.languageCode == 'en';
    final running = status == 'running';
    final label = switch (status) {
      'running' => 'compacting',
      'pending' => english ? 'Waiting to compact' : '等待压缩上下文',
      'success' => english ? 'Context compacted' : '上下文已压缩',
      'timeout' => english ? 'Compaction timed out' : '上下文压缩超时',
      'interrupted' => english ? 'Compaction interrupted' : '上下文压缩已中断',
      _ => english ? 'Compaction failed' : '上下文压缩失败',
    };
    final color = switch (status) {
      'running' => palette.accentPrimary,
      'pending' || 'success' => palette.textSecondary,
      _ => resolveAgentToolStatusColor(status),
    };
    final indicator = Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (running && !MediaQuery.disableAnimationsOf(context))
                _CompactingIcon(color: color)
              else
                Icon(
                  running
                      ? LucideIcons.foldVertical
                      : resolveAgentToolStatusIcon(status, 'compaction'),
                  size: 16,
                  color: color,
                ),
              const SizedBox(width: 7),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: palette.textSecondary,
                    fontSize: 13,
                    height: 1.4,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    final line = Expanded(
      child: Divider(height: 1, thickness: 1, color: palette.borderSubtle),
    );
    return Semantics(
      liveRegion: true,
      child: LayoutBuilder(
        builder: (_, constraints) => Row(
          children: [
            line,
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: constraints.maxWidth * .9),
              child: indicator,
            ),
            line,
          ],
        ),
      ),
    );
  }
}

class _CompactingIcon extends StatefulWidget {
  const _CompactingIcon({required this.color});

  final Color color;

  @override
  State<_CompactingIcon> createState() => _CompactingIconState();
}

class _CompactingIconState extends State<_CompactingIcon>
    with SingleTickerProviderStateMixin {
  late final _motion = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 850),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    key: const ValueKey('compacting-motion'),
    child: CustomPaint(
      size: const Size.square(16),
      painter: _CompactingPainter(widget.color, _motion),
    ),
  );
}

class _CompactingPainter extends CustomPainter {
  _CompactingPainter(this.color, this.motion) : super(repaint: motion);

  final Color color;
  final Animation<double> motion;

  @override
  void paint(Canvas canvas, Size size) {
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..strokeWidth = 1.5;
    final inset = 2.6 * Curves.easeInOutCubic.transform(motion.value);
    canvas.translate(size.width / 2, size.height / 2);
    final path = Path()
      ..moveTo(-6, 0)
      ..lineTo(6, 0);
    for (final side in [-1.0, 1.0]) {
      final y = side * (7.0 - inset);
      path
        ..moveTo(-3.4, y)
        ..lineTo(0, y - side * 2.6)
        ..lineTo(3.4, y);
    }
    canvas.drawPath(path, stroke);
  }

  @override
  bool shouldRepaint(_CompactingPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.motion != motion;
}
