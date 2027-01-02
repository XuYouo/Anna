import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:ui/desktop/desktop_host_channel.dart';
import 'package:ui/desktop/shell/composer_paste.dart';
import 'package:ui/desktop/shell/desktop_file_drop.dart';
import 'package:ui/theme/theme_context.dart';
import 'package:ui/widgets/desktop_content_frame.dart';

/// Shared desktop integrated titlebar / toolbar height across left sidebar,
/// main chat header, and right workspace header.
const double kDesktopTopBarHeight = 44.0;

/// Horizontal space reserved at the top-left of the macOS window for the
/// native close / minimize / zoom traffic light buttons (`16, 36, 56` + 12pt
/// diameter + 12pt breathing room).
const double kDesktopTrafficLightInset = 80.0;

/// Bridges the Flutter desktop shell with the native macOS window chrome
/// (`MainFlutterWindow.swift`): integrated traffic-light fullscreen state,
/// empty-header window dragging, double-click zoom, and NSWindow appearance
/// synchronization.
class DesktopWindowChrome extends ChangeNotifier {
  DesktopWindowChrome._() {
    desktopHostChannel.setMethodCallHandler(_handleNativeCall);
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.macOS) {
      unawaited(_syncInitialFullScreenState());
    }
  }

  static final DesktopWindowChrome instance = DesktopWindowChrome._();

  bool _isFullScreen = false;
  Brightness? _lastSyncedBrightness;
  bool _sidebarTranslucent = false;
  final Map<Object, double> _sidebarWidthOwners = <Object, double>{};
  bool? _lastSyncedSidebarEnabled;
  double? _lastSyncedSidebarWidth;
  bool _notifyScheduled = false;

  /// Optional test hook to simulate integrated macOS traffic lights on any host
  /// platform in widget tests.
  bool? _debugHasTrafficLightsOverride;

  bool get isFullScreen => _isFullScreen;

  bool get sidebarTranslucent => _sidebarTranslucent;

  /// Active left sidebar width (in logical pixels) currently backed by the
  /// native macOS vibrancy effect view. Returns `0` when disabled or collapsed.
  double get activeSidebarWidth {
    if (!_sidebarTranslucent || _sidebarWidthOwners.isEmpty) return 0.0;
    final width = _sidebarWidthOwners.values.last;
    return width > 0.5 ? width : 0.0;
  }

  /// Whether the native macOS traffic lights currently occupy the top-left
  /// corner of the integrated window titlebar.
  bool get hasIntegratedTrafficLights {
    final override = _debugHasTrafficLightsOverride;
    if (override != null) return override && !_isFullScreen;
    return !kIsWeb &&
        defaultTargetPlatform == TargetPlatform.macOS &&
        !_isFullScreen;
  }

  void _notifySafely() {
    final phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.persistentCallbacks ||
        phase == SchedulerPhase.midFrameMicrotasks) {
      if (_notifyScheduled) return;
      _notifyScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _notifyScheduled = false;
        notifyListeners();
      });
      return;
    }
    notifyListeners();
  }

  @visibleForTesting
  void setDebugOverrides({bool? hasTrafficLights, bool? isFullScreen}) {
    var changed = false;
    if (_debugHasTrafficLightsOverride != hasTrafficLights) {
      _debugHasTrafficLightsOverride = hasTrafficLights;
      changed = true;
    }
    if (isFullScreen != null && _isFullScreen != isFullScreen) {
      _isFullScreen = isFullScreen;
      changed = true;
    }
    if (changed) notifyListeners();
  }

  @visibleForTesting
  void resetDebugOverrides() {
    final changed =
        _debugHasTrafficLightsOverride != null ||
        _isFullScreen ||
        _sidebarTranslucent ||
        _sidebarWidthOwners.isNotEmpty;
    _debugHasTrafficLightsOverride = null;
    _isFullScreen = false;
    _sidebarTranslucent = false;
    _sidebarWidthOwners.clear();
    _lastSyncedSidebarEnabled = null;
    _lastSyncedSidebarWidth = null;
    if (changed) notifyListeners();
  }

  Future<void> setBackgroundSchedules(bool enabled) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.macOS) return;
    try {
      await desktopHostChannel.invokeMethod<void>(
        'backgroundSchedules',
        enabled,
      );
    } on MissingPluginException {
      // Non-macOS or widget-test hosts do not register the native channel.
    }
  }

  Future<void> _syncInitialFullScreenState() async {
    try {
      final value = await desktopHostChannel.invokeMethod<bool>('isFullScreen');
      if (value != null && value != _isFullScreen) {
        _isFullScreen = value;
        notifyListeners();
      }
    } on MissingPluginException {
      // Non-macOS or widget-test hosts do not register the native channel.
    } catch (_) {}
  }

  Future<dynamic> _handleNativeCall(MethodCall call) async {
    if (call.method == 'pasteFromMenu') {
      return ComposerPaste.pasteFromMenu();
    }
    if (call.method == 'fileDrag' || call.method == 'fileDrop') {
      final input = call.arguments;
      if (input is! Map || input['x'] is! num || input['y'] is! num) {
        return DesktopFileDropTarget.dispatch(null);
      }
      final point = Offset(
        (input['x'] as num).toDouble(),
        (input['y'] as num).toDouble(),
      );
      if (call.method == 'fileDrag') {
        return DesktopFileDropTarget.dispatch(point);
      }
      final raw = input['paths'];
      final paths = raw is List
          ? raw
                .whereType<String>()
                .where((path) => path.startsWith('/'))
                .toSet()
                .toList()
          : <String>[];
      return DesktopFileDropTarget.dispatch(point, paths: paths);
    }
    if (call.method == 'onFullScreenChanged') {
      final next = call.arguments == true;
      if (next != _isFullScreen) {
        _isFullScreen = next;
        notifyListeners();
      }
    }
    return null;
  }

  Future<void> startDragging() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.macOS) return;
    try {
      await desktopHostChannel.invokeMethod<void>('startDragging');
    } on MissingPluginException {
      // Ignore in widget tests / non-native hosts.
    } catch (_) {}
  }

  Future<void> toggleZoom() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.macOS) return;
    try {
      await desktopHostChannel.invokeMethod<void>('toggleZoom');
    } on MissingPluginException {
      // Ignore in widget tests / non-native hosts.
    } catch (_) {}
  }

  Future<void> syncBrightness(Brightness brightness) async {
    if (_lastSyncedBrightness == brightness) return;
    _lastSyncedBrightness = brightness;
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.macOS) return;
    try {
      await desktopHostChannel.invokeMethod<void>(
        'setBrightness',
        brightness == Brightness.dark ? 'dark' : 'light',
      );
    } on MissingPluginException {
      // Ignore in widget tests / non-native hosts.
    } catch (_) {}
  }

  /// Synchronizes the native macOS sidebar vibrancy strip (`NSVisualEffectView`)
  /// with the active desktop route's sidebar width and user preference.
  Future<void> syncSidebarEffect({
    bool? enabled,
    Object? owner,
    double? width,
  }) async {
    final previousEnabled = _sidebarTranslucent;
    final previousWidth = activeSidebarWidth;

    if (enabled != null) {
      _sidebarTranslucent = enabled;
    }
    if (owner != null && width != null) {
      _sidebarWidthOwners[owner] = width.clamp(0.0, 600.0).toDouble();
    }

    final nextEnabled = _sidebarTranslucent;
    final nextWidth = activeSidebarWidth;

    if (nextEnabled != previousEnabled ||
        (nextWidth - previousWidth).abs() >= 0.5) {
      _notifySafely();
    }

    await _pushSidebarEffectToNative(nextEnabled, nextWidth);
  }

  Future<void> clearSidebarEffectOwner(Object owner) async {
    if (!_sidebarWidthOwners.containsKey(owner)) return;
    final previousWidth = activeSidebarWidth;
    _sidebarWidthOwners.remove(owner);
    final nextWidth = activeSidebarWidth;
    if ((nextWidth - previousWidth).abs() >= 0.5) {
      _notifySafely();
    }
    await _pushSidebarEffectToNative(_sidebarTranslucent, nextWidth);
  }

  Future<void> _pushSidebarEffectToNative(bool enabled, double width) async {
    // Extend the native macOS vibrancy strip underneath the rounded left
    // corners of the opaque content surface so both top-left and bottom-left
    // outer corner wedges blend seamlessly with the translucent sidebar.
    final nativeWidth = enabled && width > 0.5
        ? width + kDesktopContentCornerRadius
        : 0.0;
    if (_lastSyncedSidebarEnabled == enabled &&
        _lastSyncedSidebarWidth != null &&
        (_lastSyncedSidebarWidth! - nativeWidth).abs() < 0.5) {
      return;
    }
    _lastSyncedSidebarEnabled = enabled;
    _lastSyncedSidebarWidth = nativeWidth;
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.macOS) return;
    try {
      await desktopHostChannel.invokeMethod<void>(
        'setSidebarEffect',
        <String, Object>{'enabled': enabled, 'width': nativeWidth},
      );
    } on MissingPluginException {
      // Ignore in widget tests / non-native hosts.
    } catch (_) {}
  }
}

/// Gives empty space inside an integrated desktop header window-dragging and
/// double-click zoom behavior while keeping interactive controls in [child]
/// fully responsive above it.
class DesktopWindowDragArea extends StatelessWidget {
  const DesktopWindowDragArea({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.macOS) {
      return child;
    }
    return Stack(
      fit: StackFit.passthrough,
      children: [
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            excludeFromSemantics: true,
            onPanStart: (_) =>
                unawaited(DesktopWindowChrome.instance.startDragging()),
            onDoubleTap: () =>
                unawaited(DesktopWindowChrome.instance.toggleZoom()),
            child: const SizedBox.expand(),
          ),
        ),
        child,
      ],
    );
  }
}

/// Compact desktop pointer-proportioned icon button (rounded-rectangle hover
/// highlight, subtle active tint, zero touch-sized floating shadow circles).
class DesktopToolbarIconButton extends StatefulWidget {
  const DesktopToolbarIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.size = 30,
    this.iconSize = 16,
    this.borderRadius = 8,
    this.active = false,
    this.foregroundColor,
    this.activeForegroundColor,
    this.semanticToggled,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final double size;
  final double iconSize;
  final double borderRadius;
  final bool active;
  final Color? foregroundColor;
  final Color? activeForegroundColor;
  final bool? semanticToggled;

  @override
  State<DesktopToolbarIconButton> createState() =>
      _DesktopToolbarIconButtonState();
}

class _DesktopToolbarIconButtonState extends State<DesktopToolbarIconButton> {
  bool _hovered = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final enabled = widget.onPressed != null;
    final isDark = context.isDarkTheme;
    final activeFg = widget.activeForegroundColor ?? palette.accentPrimary;
    final baseFg = widget.foregroundColor ?? palette.textSecondary;
    final resolvedFg = !enabled
        ? palette.textTertiary.withValues(alpha: 0.45)
        : widget.active
        ? activeFg
        : (_hovered || _pressed)
        ? palette.textPrimary
        : baseFg;

    final Color bg;
    if (!enabled) {
      bg = Colors.transparent;
    } else if (widget.active) {
      bg = activeFg.withValues(
        alpha: _pressed ? 0.2 : (_hovered ? 0.16 : 0.11),
      );
    } else if (_pressed) {
      bg = palette.textPrimary.withValues(alpha: isDark ? 0.12 : 0.08);
    } else if (_hovered) {
      bg = palette.textPrimary.withValues(alpha: isDark ? 0.08 : 0.055);
    } else {
      bg = Colors.transparent;
    }

    Widget button = MouseRegion(
      cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() {
        _hovered = false;
        _pressed = false;
      }),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: enabled ? (_) => setState(() => _pressed = true) : null,
        onTapUp: enabled ? (_) => setState(() => _pressed = false) : null,
        onTapCancel: enabled ? () => setState(() => _pressed = false) : null,
        onTap: widget.onPressed,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          curve: Curves.easeOutCubic,
          width: widget.size,
          height: widget.size,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(widget.borderRadius),
          ),
          child: Icon(widget.icon, size: widget.iconSize, color: resolvedFg),
        ),
      ),
    );

    if (widget.semanticToggled != null) {
      button = MergeSemantics(
        child: Semantics(
          button: true,
          enabled: enabled,
          toggled: widget.semanticToggled,
          label: widget.tooltip,
          child: button,
        ),
      );
    } else {
      button = Semantics(
        button: true,
        enabled: enabled,
        label: widget.tooltip,
        child: button,
      );
    }

    return Tooltip(message: widget.tooltip, child: button);
  }
}
