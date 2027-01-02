import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:ui/theme/theme_context.dart';

/// Outward convex corner radius where the desktop right content area meets the
/// left sidebar and the top/bottom window edges.
const double kDesktopContentCornerRadius = 12.0;

/// Clips the desktop content surface with rounded left corners (top-left and
/// bottom-left) where it meets the left sidebar, fills the tiny outer corner
/// wedges with [cornerBackdropColor] (or leaves them transparent for native
/// macOS sidebar vibrancy), and draws a continuous curved hairline along the
/// left seam.
class DesktopContentFrame extends StatelessWidget {
  const DesktopContentFrame({
    super.key,
    required this.child,
    required this.roundLeftCorners,
    this.cornerBackdropColor,
    this.borderColor,
    this.radius = kDesktopContentCornerRadius,
  });

  final Widget child;
  final bool roundLeftCorners;

  /// Paint used for the tiny outer top-left and bottom-left wedges outside the
  /// rounded corners. Pass `Colors.transparent` when macOS sidebar vibrancy
  /// shows through behind the sidebar.
  final Color? cornerBackdropColor;

  final Color? borderColor;
  final double radius;

  @override
  Widget build(BuildContext context) {
    if (!roundLeftCorners || radius <= 0) {
      return child;
    }
    final palette = context.omniPalette;
    final resolvedBorder =
        borderColor ?? palette.borderSubtle.withValues(alpha: 0.85);
    final resolvedBackdrop = cornerBackdropColor;
    final paintBackdrop =
        resolvedBackdrop != null && resolvedBackdrop.a > 0;
    return CustomPaint(
      painter: paintBackdrop
          ? _DesktopContentCornerBackdropPainter(
              radius: radius,
              color: resolvedBackdrop,
            )
          : null,
      foregroundPainter: _DesktopContentLeftSeamPainter(
        radius: radius,
        color: resolvedBorder,
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.horizontal(
          left: Radius.circular(radius),
        ),
        child: child,
      ),
    );
  }
}

class _DesktopContentCornerBackdropPainter extends CustomPainter {
  const _DesktopContentCornerBackdropPainter({
    required this.radius,
    required this.color,
  });

  final double radius;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final r = math.min(radius, math.min(size.width, size.height / 2));
    if (r <= 0) return;
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;
    final topWedge = Path()
      ..moveTo(0, 0)
      ..lineTo(r, 0)
      ..arcTo(
        Rect.fromLTWH(0, 0, r * 2, r * 2),
        -math.pi / 2,
        -math.pi / 2,
        false,
      )
      ..close();
    final bottomWedge = Path()
      ..moveTo(0, size.height)
      ..lineTo(0, size.height - r)
      ..arcTo(
        Rect.fromLTWH(0, size.height - r * 2, r * 2, r * 2),
        math.pi,
        -math.pi / 2,
        false,
      )
      ..close();
    canvas
      ..drawPath(topWedge, paint)
      ..drawPath(bottomWedge, paint);
  }

  @override
  bool shouldRepaint(_DesktopContentCornerBackdropPainter oldDelegate) =>
      oldDelegate.radius != radius || oldDelegate.color != color;
}

class _DesktopContentLeftSeamPainter extends CustomPainter {
  const _DesktopContentLeftSeamPainter({
    required this.radius,
    required this.color,
  });

  final double radius;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final r = math.min(radius, math.min(size.width, size.height / 2));
    if (r <= 0) return;
    const strokeWidth = 1.0;
    final half = strokeWidth / 2;
    final innerDiameter = math.max(0.0, r * 2 - strokeWidth);
    final path = Path()
      ..moveTo(r, half)
      ..arcTo(
        Rect.fromLTWH(half, half, innerDiameter, innerDiameter),
        -math.pi / 2,
        -math.pi / 2,
        false,
      )
      ..lineTo(half, size.height - r)
      ..arcTo(
        Rect.fromLTWH(
          half,
          size.height - r * 2 + half,
          innerDiameter,
          innerDiameter,
        ),
        math.pi,
        -math.pi / 2,
        false,
      );
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round
      ..isAntiAlias = true;
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(_DesktopContentLeftSeamPainter oldDelegate) =>
      oldDelegate.radius != radius || oldDelegate.color != color;
}
