import 'dart:math' as math;
import 'dart:ui';

class HdPadPaneLayout {
  const HdPadPaneLayout({
    required this.leftWidth,
    required this.centerWidth,
    required this.rightWidth,
  });

  final double leftWidth;
  final double centerWidth;
  final double rightWidth;
}

const double kChatWorkspaceMinWidth = 720;

bool isChatWorkspaceViewport(Size size) {
  // Choose columns from available width; short windows and the IME do not
  // change the layout merely by reducing height.
  return size.width.isFinite && size.width >= kChatWorkspaceMinWidth;
}

class HdPadPaneLayoutResolver {
  const HdPadPaneLayoutResolver();

  static const double dividerHitWidth = 24;
  static const double defaultLeftWidth = 260;
  static const double minLeftWidth = 220;
  static const double maxLeftWidth = 360;
  static const double defaultRightWidth = 300;
  static const double minRightWidth = 240;
  static const double maxRightWidth = 420;
  static const double minCenterWidth = 420;
  static const double threePaneMinWidth = 1120;

  HdPadPaneLayout resolve(
    double totalWidth, {
    double? preferredLeftWidth,
    double? preferredRightWidth,
    bool collapseLeftPane = false,
    bool collapseRightPane = false,
    double dividerWidth = dividerHitWidth,
  }) {
    final width = totalWidth.isFinite ? math.max(0.0, totalWidth) : 0.0;
    final resolvedDividerWidth = dividerWidth.isFinite
        ? math.max(0.0, dividerWidth)
        : dividerHitWidth;
    // Narrow windows keep the transcript usable. The workspace can replace
    // the conversation sidebar explicitly, without changing either owner.
    final showLeftPane =
        !collapseLeftPane &&
        width >= minLeftWidth + minCenterWidth + resolvedDividerWidth;
    final showRightPane =
        !collapseRightPane &&
        width >= minRightWidth + minCenterWidth + resolvedDividerWidth &&
        (!showLeftPane || width >= threePaneMinWidth);
    final dividerCount = (showLeftPane ? 1 : 0) + (showRightPane ? 1 : 0);
    final availableWidth = math.max(
      0,
      width - resolvedDividerWidth * dividerCount,
    );

    var leftWidth = showLeftPane
        ? (preferredLeftWidth ?? defaultLeftWidth)
              .clamp(minLeftWidth, maxLeftWidth)
              .toDouble()
        : 0.0;
    var rightWidth = showRightPane
        ? (preferredRightWidth ?? defaultRightWidth)
              .clamp(minRightWidth, maxRightWidth)
              .toDouble()
        : 0.0;

    if (showLeftPane) {
      final maxLeftBySpace = math.max(
        minLeftWidth,
        availableWidth - rightWidth - minCenterWidth,
      );
      leftWidth = leftWidth.clamp(minLeftWidth, maxLeftBySpace).toDouble();
    }

    if (showRightPane) {
      final maxRightBySpace = math.max(
        minRightWidth,
        availableWidth - leftWidth - minCenterWidth,
      );
      rightWidth = rightWidth.clamp(minRightWidth, maxRightBySpace).toDouble();
    }

    var centerWidth = availableWidth - leftWidth - rightWidth;
    if (showRightPane && centerWidth < minCenterWidth) {
      final rightFlexible = rightWidth - minRightWidth;
      if (rightFlexible > 0) {
        final delta = math.min(minCenterWidth - centerWidth, rightFlexible);
        rightWidth -= delta;
        centerWidth += delta;
      }
    }
    if (showLeftPane && centerWidth < minCenterWidth) {
      final leftFlexible = leftWidth - minLeftWidth;
      if (leftFlexible > 0) {
        final delta = math.min(minCenterWidth - centerWidth, leftFlexible);
        leftWidth -= delta;
        centerWidth += delta;
      }
    }

    return HdPadPaneLayout(
      leftWidth: leftWidth,
      centerWidth: math.max(0, centerWidth),
      rightWidth: centerWidth.isNegative ? 0 : rightWidth,
    );
  }
}

class ChatPaneOverlayAnchorGeometry {
  const ChatPaneOverlayAnchorGeometry({
    required this.rect,
    required this.bottom,
  });

  final Rect rect;
  final double bottom;
}

ChatPaneOverlayAnchorGeometry resolveChatPaneOverlayAnchorGeometry({
  required Size viewportSize,
  double horizontalInset = 24,
  required double bottomSpacing,
  required double anchorHeight,
}) {
  final resolvedWidth = math.max(0.0, viewportSize.width - horizontalInset * 2);
  final resolvedBottom = bottomSpacing
      .clamp(0.0, viewportSize.height)
      .toDouble();
  final resolvedHeight = anchorHeight.isFinite
      ? math.max(0.0, anchorHeight)
      : 0.0;
  final top = (viewportSize.height - resolvedBottom)
      .clamp(0.0, viewportSize.height)
      .toDouble();
  return ChatPaneOverlayAnchorGeometry(
    rect: Rect.fromLTWH(horizontalInset, top, resolvedWidth, resolvedHeight),
    bottom: resolvedBottom,
  );
}
