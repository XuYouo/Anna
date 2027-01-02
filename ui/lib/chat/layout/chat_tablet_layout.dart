import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:ui/l10n/legacy_text_localizer.dart';
import 'package:ui/services/storage_service.dart';
import 'package:ui/theme/theme_context.dart';
import 'package:ui/widgets/app_background_widgets.dart';
import 'package:ui/widgets/desktop_content_frame.dart';

import 'chat_pane_layout.dart';
import 'chat_pane_resize_handle.dart';

const double chatTabletHorizontalPadding = 4;
const String kChatHdPadLeftPaneWidthStorageKey = 'chat_hd_pad_left_pane_width';

/// Shared notifier keeping the main workbench (`ChatTabletLayout`) and
/// secondary full-window desktop routes (such as `DesktopSettingsPage`) in sync
/// on the user's preferred left sidebar width.
class ChatLeftPaneWidthSync {
  ChatLeftPaneWidthSync._();

  static final ValueNotifier<double?> preferredWidth = ValueNotifier<double?>(
    null,
  );

  static double? loadFromStorage() {
    final stored = StorageService.getDouble(kChatHdPadLeftPaneWidthStorageKey);
    if (preferredWidth.value != stored) {
      preferredWidth.value = stored;
    }
    return stored;
  }

  static void update(double? width, {bool persist = false}) {
    if (preferredWidth.value != width) {
      preferredWidth.value = width;
    }
    if (persist && width != null) {
      unawaited(
        StorageService.setDouble(kChatHdPadLeftPaneWidthStorageKey, width),
      );
    }
  }
}

/// The same persistent panes, focus isolation and divider gestures on Android
/// and the LAN client. Each host supplies its own conversation and file access.
mixin ChatTabletLayout<T extends StatefulWidget> on State<T> {
  void dismissPaneFocus();
  static const String _hdPadRightPaneWidthStorageKey =
      'chat_hd_pad_right_pane_width';
  final HdPadPaneLayoutResolver _hdPadPaneLayoutResolver =
      const HdPadPaneLayoutResolver();
  double? _hdPadLeftPaneWidth;
  double? _hdPadRightPaneWidth;
  bool _hdPadLeftPaneCollapsed = false;
  bool _hdPadRightPaneCollapsed = false;
  bool isHdPadPaneDragging = false;
  double? _hdPadLastLayoutWidth;
  double? _hdPadPaneDragStartWidth;
  double _hdPadPaneDragDelta = 0;
  bool _hdPadDesktopChrome = false;
  bool _listeningLeftWidthSync = false;
  static const double _kHdPadDesktopDividerWidth = 1;
  static const double _kHdPadDesktopDividerHitWidth = 9;
  static const double _kHdPadPaneCollapseWidthRatio = 0.12;
  static const double _kHdPadPaneCollapseMinWidthFactor = 0.72;

  void _handleSyncedLeftWidthChanged() {
    final synced = ChatLeftPaneWidthSync.preferredWidth.value;
    if (_hdPadLeftPaneWidth == synced || !mounted) return;
    setState(() {
      _hdPadLeftPaneWidth = synced;
    });
  }

  void loadHdPadPanePreferences({double? defaultRightWidth}) {
    _hdPadLeftPaneWidth = ChatLeftPaneWidthSync.loadFromStorage();
    _hdPadRightPaneWidth =
        StorageService.getDouble(_hdPadRightPaneWidthStorageKey) ??
        defaultRightWidth;
    if (!_listeningLeftWidthSync) {
      ChatLeftPaneWidthSync.preferredWidth.addListener(
        _handleSyncedLeftWidthChanged,
      );
      _listeningLeftWidthSync = true;
    }
  }

  @override
  void dispose() {
    if (_listeningLeftWidthSync) {
      ChatLeftPaneWidthSync.preferredWidth.removeListener(
        _handleSyncedLeftWidthChanged,
      );
      _listeningLeftWidthSync = false;
    }
    super.dispose();
  }

  void persistHdPadPanePreferences() {
    final leftWidth = _hdPadLeftPaneWidth;
    final rightWidth = _hdPadRightPaneWidth;
    if (leftWidth != null) {
      ChatLeftPaneWidthSync.update(leftWidth, persist: true);
    }
    if (rightWidth != null) {
      unawaited(
        StorageService.setDouble(_hdPadRightPaneWidthStorageKey, rightWidth),
      );
    }
  }

  void resetHdPadPaneDragState() {
    isHdPadPaneDragging = false;
    _hdPadPaneDragStartWidth = null;
    _hdPadPaneDragDelta = 0;
  }

  HdPadPaneLayout currentPadLayout({double? availableWidth}) {
    final horizontalPad = _hdPadDesktopChrome
        ? 0.0
        : chatTabletHorizontalPadding * 2;
    return _hdPadPaneLayoutResolver.resolve(
      availableWidth ??
          _hdPadLastLayoutWidth ??
          MediaQuery.sizeOf(context).width -
              MediaQuery.viewPaddingOf(context).horizontal -
              horizontalPad,
      preferredLeftWidth: _hdPadLeftPaneWidth,
      preferredRightWidth: _hdPadRightPaneWidth,
      collapseLeftPane: _hdPadLeftPaneCollapsed,
      collapseRightPane: _hdPadRightPaneCollapsed,
      dividerWidth: _hdPadDesktopChrome
          ? _kHdPadDesktopDividerWidth
          : HdPadPaneLayoutResolver.dividerHitWidth,
    );
  }

  void toggleHdPadLeftPaneCollapsed() {
    dismissPaneFocus();
    final layout = currentPadLayout();
    setState(() {
      resetHdPadPaneDragState();
      _hdPadLeftPaneCollapsed = layout.leftWidth > 0;
      if ((_hdPadLastLayoutWidth ?? 0) <
          HdPadPaneLayoutResolver.threePaneMinWidth) {
        _hdPadRightPaneCollapsed = true;
      }
    });
  }

  void toggleHdPadRightPaneCollapsed() {
    dismissPaneFocus();
    final layout = currentPadLayout();
    setState(() {
      resetHdPadPaneDragState();
      _hdPadRightPaneCollapsed = layout.rightWidth > 0;
      if ((_hdPadLastLayoutWidth ?? 0) <
          HdPadPaneLayoutResolver.threePaneMinWidth) {
        _hdPadLeftPaneCollapsed = true;
      }
    });
  }

  double _resolveHdPadPaneCollapseThreshold({
    required double availableWidth,
    required double minPaneWidth,
  }) {
    final ratioThreshold = availableWidth * _kHdPadPaneCollapseWidthRatio;
    final minWidthThreshold = minPaneWidth * _kHdPadPaneCollapseMinWidthFactor;
    return math
        .min(minPaneWidth - 1, math.max(ratioThreshold, minWidthThreshold))
        .toDouble();
  }

  Widget buildTabletWorkspace({
    required Widget Function(bool hidden) conversations,
    required Widget Function(
      BuildContext context,
      BoxConstraints constraints,
      bool leftHidden,
      bool rightHidden,
    )
    chat,
    required Widget Function() workspace,
    bool backgroundActive = false,
    bool desktopChrome = false,
    bool translucentSidebar = false,
    Color? sidebarBackdropColor,
    ValueChanged<double>? onLeftPaneWidthChanged,
  }) {
    _hdPadDesktopChrome = desktopChrome;
    final shellPadding = desktopChrome
        ? EdgeInsets.zero
        : const EdgeInsets.symmetric(horizontal: chatTabletHorizontalPadding);
    final effectiveDividerWidth = desktopChrome
        ? _kHdPadDesktopDividerWidth
        : HdPadPaneLayoutResolver.dividerHitWidth;
    return LayoutBuilder(
      builder: (context, constraints) {
        final availableWidth = math
            .max(0, constraints.maxWidth - shellPadding.horizontal)
            .toDouble();
        final expandedLeft = _hdPadPaneLayoutResolver.resolve(
          availableWidth,
          preferredLeftWidth: _hdPadLeftPaneWidth,
          collapseRightPane: true,
          dividerWidth: effectiveDividerWidth,
        );
        final expandedRight = _hdPadPaneLayoutResolver.resolve(
          availableWidth,
          preferredRightWidth: _hdPadRightPaneWidth,
          collapseLeftPane: true,
          dividerWidth: effectiveDividerWidth,
        );
        final layout = _hdPadPaneLayoutResolver.resolve(
          availableWidth,
          preferredLeftWidth: _hdPadLeftPaneWidth,
          preferredRightWidth: _hdPadRightPaneWidth,
          collapseLeftPane: _hdPadLeftPaneCollapsed,
          collapseRightPane: _hdPadRightPaneCollapsed,
          dividerWidth: effectiveDividerWidth,
        );
        final leftHidden = layout.leftWidth == 0;
        final rightHidden = layout.rightWidth == 0;
        onLeftPaneWidthChanged?.call(layout.leftWidth);
        final leftContentWidth = leftHidden
            ? expandedLeft.leftWidth
            : layout.leftWidth;
        final rightContentWidth = rightHidden
            ? expandedRight.rightWidth
            : layout.rightWidth;
        final resized = _hdPadLastLayoutWidth != availableWidth;
        _hdPadLastLayoutWidth = availableWidth;
        if (resized && isHdPadPaneDragging) {
          // A rotation or split-window resize may remove the drag recognizer
          // before it receives a pointer-up. The pane owner closes that UI
          // transaction here and saves the last accepted widths.
          resetHdPadPaneDragState();
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) persistHdPadPanePreferences();
          });
        }
        final leftCollapseThreshold = _resolveHdPadPaneCollapseThreshold(
          availableWidth: availableWidth,
          minPaneWidth: HdPadPaneLayoutResolver.minLeftWidth,
        );
        final rightCollapseThreshold = _resolveHdPadPaneCollapseThreshold(
          availableWidth: availableWidth,
          minPaneWidth: HdPadPaneLayoutResolver.minRightWidth,
        );
        final paneDuration =
            isHdPadPaneDragging ||
                resized ||
                MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 280);
        const paneCurve = Curves.easeInOutCubic;
        ChatPaneResizeHandle buildLeftHandle() => ChatPaneResizeHandle(
          key: const ValueKey('chat-conversation-resize-handle'),
          label: LegacyTextLocalizer.isEnglish
              ? 'Conversation sidebar width'
              : '会话侧栏宽度',
          hint: LegacyTextLocalizer.isEnglish
              ? 'Drag or use arrow keys to resize. Double-tap or press Enter to collapse.'
              : '拖动或按左右方向键调整，双击或按回车收起',
          width: desktopChrome
              ? _kHdPadDesktopDividerHitWidth
              : HdPadPaneLayoutResolver.dividerHitWidth,
          paneWidth: layout.leftWidth,
          viewportWidth: availableWidth,
          desktopStyle: desktopChrome,
          paintIdleLine: !desktopChrome,
          activeVerticalInset: desktopChrome ? kDesktopContentCornerRadius : 0,
          onCollapse: toggleHdPadLeftPaneCollapsed,
          onDragStart: () {
            setState(() {
              isHdPadPaneDragging = true;
              _hdPadPaneDragStartWidth = layout.leftWidth;
              _hdPadPaneDragDelta = 0;
            });
          },
          onDragUpdate: (delta) {
            _hdPadPaneDragDelta += delta;
            final nextWidth =
                (_hdPadPaneDragStartWidth ?? layout.leftWidth) +
                _hdPadPaneDragDelta;
            final shouldCollapse = nextWidth <= leftCollapseThreshold;
            setState(() {
              if (shouldCollapse) {
                _hdPadLeftPaneCollapsed = true;
                resetHdPadPaneDragState();
              } else {
                _hdPadLeftPaneCollapsed = false;
                _hdPadLeftPaneWidth = nextWidth;
              }
            });
            if (!shouldCollapse) {
              ChatLeftPaneWidthSync.update(nextWidth);
            }
            if (shouldCollapse) {
              persistHdPadPanePreferences();
            }
          },
          onDragEnd: () {
            setState(resetHdPadPaneDragState);
            persistHdPadPanePreferences();
          },
        );

        ChatPaneResizeHandle buildRightHandle() => ChatPaneResizeHandle(
          key: const ValueKey('chat-workspace-resize-handle'),
          label: LegacyTextLocalizer.isEnglish ? 'Workspace width' : '工作区宽度',
          hint: LegacyTextLocalizer.isEnglish
              ? 'Drag or use arrow keys to resize. Double-tap or press Enter to collapse.'
              : '拖动或按左右方向键调整，双击或按回车收起',
          width: desktopChrome
              ? _kHdPadDesktopDividerHitWidth
              : HdPadPaneLayoutResolver.dividerHitWidth,
          paneWidth: layout.rightWidth,
          viewportWidth: availableWidth,
          leadingPane: false,
          desktopStyle: desktopChrome,
          onCollapse: toggleHdPadRightPaneCollapsed,
          onDragStart: () {
            setState(() {
              isHdPadPaneDragging = true;
              _hdPadPaneDragStartWidth = layout.rightWidth;
              _hdPadPaneDragDelta = 0;
            });
          },
          onDragUpdate: (delta) {
            _hdPadPaneDragDelta += delta;
            final nextWidth =
                (_hdPadPaneDragStartWidth ?? layout.rightWidth) -
                _hdPadPaneDragDelta;
            final shouldCollapse = nextWidth <= rightCollapseThreshold;
            setState(() {
              if (shouldCollapse) {
                _hdPadRightPaneCollapsed = true;
                resetHdPadPaneDragState();
              } else {
                _hdPadRightPaneCollapsed = false;
                _hdPadRightPaneWidth = nextWidth;
              }
            });
            if (shouldCollapse) {
              persistHdPadPanePreferences();
            }
          },
          onDragEnd: () {
            setState(resetHdPadPaneDragState);
            persistHdPadPanePreferences();
          },
        );

        final leftPaneWidget = AnimatedContainer(
          duration: paneDuration,
          curve: paneCurve,
          width: layout.leftWidth,
          child: ClipRect(
            child: OverflowBox(
              alignment: Alignment.centerLeft,
              minWidth: leftContentWidth,
              maxWidth: leftContentWidth,
              child: SizedBox(
                width: leftContentWidth,
                child: _ChatPaneVisibility(
                  hidden: leftHidden,
                  child: AnimatedSlide(
                    duration: paneDuration,
                    curve: Curves.easeInOutCubic,
                    offset: leftHidden
                        ? const Offset(-0.08, 0)
                        : Offset.zero,
                    child: ClipRect(child: conversations(leftHidden)),
                  ),
                ),
              ),
            ),
          ),
        );

        final rightPaneWidget = AnimatedContainer(
          duration: paneDuration,
          curve: paneCurve,
          width: layout.rightWidth,
          child: ClipRect(
            child: OverflowBox(
              alignment: Alignment.centerRight,
              minWidth: rightContentWidth,
              maxWidth: rightContentWidth,
              child: SizedBox(
                width: rightContentWidth,
                child: _ChatPaneVisibility(
                  hidden: rightHidden,
                  child: AnimatedSlide(
                    duration: paneDuration,
                    curve: Curves.easeInOutCubic,
                    offset: rightHidden
                        ? const Offset(0.08, 0)
                        : Offset.zero,
                    child: ClipRect(child: workspace()),
                  ),
                ),
              ),
            ),
          ),
        );

        final panesRow = desktopChrome
            ? Row(
                children: [
                  leftPaneWidget,
                  Expanded(
                    child: DesktopContentFrame(
                      key: const ValueKey('desktop-workbench-content-frame'),
                      roundLeftCorners: !leftHidden,
                      cornerBackdropColor: sidebarBackdropColor,
                      child: Row(
                        children: [
                          Expanded(
                            child: ClipRect(
                              child: LayoutBuilder(
                                builder: (context, paneConstraints) {
                                  return chat(
                                    context,
                                    paneConstraints,
                                    leftHidden,
                                    rightHidden,
                                  );
                                },
                              ),
                            ),
                          ),
                          AnimatedContainer(
                            duration: paneDuration,
                            curve: paneCurve,
                            width: rightHidden ? 0 : effectiveDividerWidth,
                            child: const SizedBox.shrink(),
                          ),
                          rightPaneWidget,
                        ],
                      ),
                    ),
                  ),
                ],
              )
            : Row(
                children: [
                  leftPaneWidget,
                  AnimatedContainer(
                    duration: paneDuration,
                    curve: paneCurve,
                    width: leftHidden ? 0 : effectiveDividerWidth,
                    child: leftHidden
                        ? const SizedBox.shrink()
                        : buildLeftHandle(),
                  ),
                  AnimatedContainer(
                    duration: paneDuration,
                    curve: paneCurve,
                    width: layout.centerWidth,
                    child: ClipRect(
                      child: LayoutBuilder(
                        builder: (context, paneConstraints) {
                          return chat(
                            context,
                            paneConstraints,
                            leftHidden,
                            rightHidden,
                          );
                        },
                      ),
                    ),
                  ),
                  AnimatedContainer(
                    duration: paneDuration,
                    curve: paneCurve,
                    width: rightHidden ? 0 : effectiveDividerWidth,
                    child: rightHidden
                        ? const SizedBox.shrink()
                        : buildRightHandle(),
                  ),
                  rightPaneWidget,
                ],
              );

        final Color canvasColor;
        if (desktopChrome && (translucentSidebar || backgroundActive)) {
          canvasColor = Colors.transparent;
        } else if (backgroundActive) {
          canvasColor = backgroundSurfaceColor(
            translucent: true,
            baseColor: context.omniPalette.surfacePrimary,
            opacity: 0.72,
          );
        } else {
          canvasColor = context.omniPalette.pageBackground;
        }

        return ColoredBox(
          // The panes share one canvas, including a single tint over wallpaper.
          // Their content stays clipped while resizing, without separate cards.
          color: canvasColor,
          child: Padding(
            padding: shellPadding,
            child: desktopChrome
                ? Stack(
                    fit: StackFit.expand,
                    children: [
                      panesRow,
                      if (!leftHidden)
                        AnimatedPositioned(
                          duration: paneDuration,
                          curve: paneCurve,
                          left: math.max(
                            0.0,
                            layout.leftWidth -
                                _kHdPadDesktopDividerHitWidth / 2,
                          ),
                          top: 0,
                          bottom: 0,
                          width: _kHdPadDesktopDividerHitWidth,
                          child: buildLeftHandle(),
                        ),
                      if (!rightHidden)
                        AnimatedPositioned(
                          duration: paneDuration,
                          curve: paneCurve,
                          right: math.max(
                            0.0,
                            layout.rightWidth -
                                (_kHdPadDesktopDividerHitWidth -
                                        _kHdPadDesktopDividerWidth) /
                                    2,
                          ),
                          top: 0,
                          bottom: 0,
                          width: _kHdPadDesktopDividerHitWidth,
                          child: buildRightHandle(),
                        ),
                    ],
                  )
                : panesRow,
          ),
        );
      },
    );
  }
}

/// Hidden side panes keep their scroll/file state without accepting input.
class _ChatPaneVisibility extends StatelessWidget {
  const _ChatPaneVisibility({required this.hidden, required this.child});
  final bool hidden;
  final Widget child;

  @override
  Widget build(BuildContext context) => ExcludeFocus(
    excluding: hidden,
    child: ExcludeSemantics(
      excluding: hidden,
      child: IgnorePointer(
        ignoring: hidden,
        child: TickerMode(enabled: !hidden, child: child),
      ),
    ),
  );
}
