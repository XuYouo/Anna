import 'dart:async';
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:ui/theme/omni_theme_palette.dart';
import 'package:ui/theme/theme_context.dart';

/// Visual tone for a desktop global notification toast.
enum DesktopNotificationTone {
  info,
  success,
  warning,
  error;

  /// Best-effort semantic tone inference for plain string notices.
  static DesktopNotificationTone infer(String message) {
    final trimmed = message.trim();
    final lower = trimmed.toLowerCase();
    const errorHints = <String>[
      '失败',
      '错误',
      '无法',
      '不支持',
      '不可用',
      '异常',
      '失效',
      '中止',
      '找不到',
      '不存在',
      '未找到',
      'cannot',
      'failed',
      'error',
    ];
    for (final hint in errorHints) {
      if (lower.contains(hint)) return DesktopNotificationTone.error;
    }
    const warningHints = <String>[
      '未发出',
      '请先',
      '已被外部',
      '已丢弃',
      '警告',
      '请在远端',
      '已暂停',
      '需要',
    ];
    for (final hint in warningHints) {
      if (lower.contains(hint)) return DesktopNotificationTone.warning;
    }
    const successHints = <String>[
      '已复制',
      '已保存',
      '已覆盖',
      '已添加',
      '已创建',
      '已选择',
      '已暂存',
      '已恢复',
      '已撤销',
      '已重做',
      '已切换',
      '已重新加载',
      '已完成',
      'copied',
      'saved',
    ];
    for (final hint in successHints) {
      if (lower.contains(hint)) return DesktopNotificationTone.success;
    }
    return DesktopNotificationTone.info;
  }
}

/// Optional inline action button displayed on a desktop notification card.
@immutable
class DesktopNotificationAction {
  const DesktopNotificationAction({
    required this.label,
    required this.onPressed,
  });

  final String label;
  final VoidCallback onPressed;
}

@immutable
class DesktopNotificationItem {
  const DesktopNotificationItem({
    required this.id,
    required this.message,
    required this.tone,
    required this.duration,
    required this.revision,
    this.title,
    this.dedupeKey,
    this.action,
  });

  final int id;
  final String message;
  final String? title;
  final String? dedupeKey;
  final DesktopNotificationTone tone;
  final Duration duration;
  final int revision;
  final DesktopNotificationAction? action;

  DesktopNotificationItem copyWith({
    String? message,
    String? title,
    DesktopNotificationTone? tone,
    Duration? duration,
    int? revision,
    DesktopNotificationAction? action,
  }) {
    return DesktopNotificationItem(
      id: id,
      message: message ?? this.message,
      title: title ?? this.title,
      dedupeKey: dedupeKey,
      tone: tone ?? this.tone,
      duration: duration ?? this.duration,
      revision: revision ?? this.revision,
      action: action ?? this.action,
    );
  }
}

/// Manages the active stack of desktop global notifications.
///
/// Timers are owned by the mounted notification cards themselves so disposing
/// the widget tree cleanly cancels all pending timers.
class DesktopNotificationController extends ChangeNotifier {
  static const int maxVisible = 3;

  final List<DesktopNotificationItem> _items = <DesktopNotificationItem>[];
  int _nextId = 1;
  bool _disposed = false;

  List<DesktopNotificationItem> get items => List.unmodifiable(_items);

  int show({
    required String message,
    String? title,
    DesktopNotificationTone? tone,
    Duration? duration,
    String? dedupeKey,
    DesktopNotificationAction? action,
    bool replaceExisting = false,
  }) {
    if (_disposed) return -1;
    final trimmed = message.trim();
    if (trimmed.isEmpty) return -1;
    final resolvedTone = tone ?? DesktopNotificationTone.infer(trimmed);
    final resolvedDuration =
        duration ??
        switch (resolvedTone) {
          DesktopNotificationTone.error => const Duration(seconds: 4),
          DesktopNotificationTone.warning => const Duration(seconds: 4),
          DesktopNotificationTone.success => const Duration(milliseconds: 2400),
          DesktopNotificationTone.info => const Duration(seconds: 3),
        };

    if (replaceExisting) {
      _items.clear();
    } else {
      final existingIndex = _items.indexWhere(
        (item) =>
            (dedupeKey != null && item.dedupeKey == dedupeKey) ||
            (dedupeKey == null &&
                item.message == trimmed &&
                item.title == title),
      );
      if (existingIndex >= 0) {
        final existing = _items.removeAt(existingIndex);
        final updated = existing.copyWith(
          message: trimmed,
          title: title,
          tone: resolvedTone,
          duration: resolvedDuration,
          revision: existing.revision + 1,
          action: action,
        );
        _items.insert(0, updated);
        notifyListeners();
        return updated.id;
      }
    }

    final item = DesktopNotificationItem(
      id: _nextId++,
      message: trimmed,
      title: title,
      dedupeKey: dedupeKey,
      tone: resolvedTone,
      duration: resolvedDuration,
      revision: 0,
      action: action,
    );
    _items.insert(0, item);
    while (_items.length > maxVisible) {
      _items.removeLast();
    }
    notifyListeners();
    return item.id;
  }

  void dismiss(int id) {
    if (_disposed) return;
    final before = _items.length;
    _items.removeWhere((item) => item.id == id);
    if (_items.length != before) notifyListeners();
  }

  void dismissAll() {
    if (_disposed || _items.isEmpty) return;
    _items.clear();
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _items.clear();
    super.dispose();
  }
}

class _FallbackOverlayBinding {
  _FallbackOverlayBinding(this.controller, this.entry);

  final DesktopNotificationController controller;
  final OverlayEntry entry;
}

final Expando<_FallbackOverlayBinding> _overlayFallbackBindings =
    Expando<_FallbackOverlayBinding>('desktop_notification_overlay');

DesktopNotificationController? _resolveNotificationController(
  BuildContext context, {
  required bool createFallback,
}) {
  final scoped = _DesktopNotificationScope.maybeOf(context);
  if (scoped != null) return scoped;

  final overlay = Overlay.maybeOf(context, rootOverlay: true);
  if (overlay == null) return null;
  final existing = _overlayFallbackBindings[overlay];
  if (existing != null) return existing.controller;
  if (!createFallback) return null;

  final controller = DesktopNotificationController();
  late final OverlayEntry entry;
  entry = OverlayEntry(
    builder: (overlayContext) => _DesktopNotificationStackOverlay(
      controller: controller,
      onDispose: () {
        controller.dispose();
      },
    ),
  );
  _overlayFallbackBindings[overlay] = _FallbackOverlayBinding(
    controller,
    entry,
  );
  overlay.insert(entry);
  return controller;
}

/// Shows a floating top-right global desktop notification toast.
///
/// Uses the surrounding [DesktopNotificationHost] when mounted (the standard
/// desktop app shell), and automatically falls back to the root [Overlay] in
/// standalone screens or widget tests.
void showDesktopNotification(
  BuildContext context,
  String message, {
  String? title,
  DesktopNotificationTone? tone,
  Duration? duration,
  String? dedupeKey,
  DesktopNotificationAction? action,
  bool replaceExisting = false,
}) {
  if (!context.mounted) return;
  final controller = _resolveNotificationController(
    context,
    createFallback: true,
  );
  if (controller == null) return;
  controller.show(
    message: message,
    title: title,
    tone: tone,
    duration: duration,
    dedupeKey: dedupeKey,
    action: action,
    replaceExisting: replaceExisting,
  );
}

/// Dismisses all currently visible desktop notifications for [context].
void dismissDesktopNotifications(BuildContext context) {
  final controller = _resolveNotificationController(
    context,
    createFallback: false,
  );
  controller?.dismissAll();
}

/// Scoped host mounted at the top level of the desktop app shell to render
/// global floating notifications above all routes, sheets, and dialogs.
class DesktopNotificationHost extends StatefulWidget {
  const DesktopNotificationHost({
    super.key,
    required this.child,
    this.controller,
  });

  final Widget child;
  final DesktopNotificationController? controller;

  @override
  State<DesktopNotificationHost> createState() =>
      _DesktopNotificationHostState();
}

class _DesktopNotificationHostState extends State<DesktopNotificationHost> {
  late DesktopNotificationController _controller;
  late bool _ownsController;

  @override
  void initState() {
    super.initState();
    _ownsController = widget.controller == null;
    _controller = widget.controller ?? DesktopNotificationController();
  }

  @override
  void didUpdateWidget(covariant DesktopNotificationHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.controller != oldWidget.controller) {
      if (_ownsController) _controller.dispose();
      _ownsController = widget.controller == null;
      _controller = widget.controller ?? DesktopNotificationController();
    }
  }

  @override
  void dispose() {
    if (_ownsController) _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return _DesktopNotificationScope(
      controller: _controller,
      child: Stack(
        fit: StackFit.expand,
        children: [
          widget.child,
          _DesktopNotificationStackOverlay(controller: _controller),
        ],
      ),
    );
  }
}

class _DesktopNotificationScope extends InheritedWidget {
  const _DesktopNotificationScope({
    required this.controller,
    required super.child,
  });

  final DesktopNotificationController controller;

  static DesktopNotificationController? maybeOf(BuildContext context) {
    return context
        .getInheritedWidgetOfExactType<_DesktopNotificationScope>()
        ?.controller;
  }

  @override
  bool updateShouldNotify(covariant _DesktopNotificationScope oldWidget) =>
      !identical(controller, oldWidget.controller);
}

class _DesktopNotificationStackOverlay extends StatefulWidget {
  const _DesktopNotificationStackOverlay({
    required this.controller,
    this.onDispose,
  });

  final DesktopNotificationController controller;
  final VoidCallback? onDispose;

  @override
  State<_DesktopNotificationStackOverlay> createState() =>
      _DesktopNotificationStackOverlayState();
}

class _DesktopNotificationStackOverlayState
    extends State<_DesktopNotificationStackOverlay> {
  @override
  void dispose() {
    widget.onDispose?.call();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final items = widget.controller.items;
        if (items.isEmpty) return const SizedBox.shrink();
        final maxWidth = (MediaQuery.sizeOf(context).width - 48)
            .clamp(220.0, 400.0)
            .toDouble();
        return Positioned(
          top: 10,
          left: 0,
          right: 0,
          child: SafeArea(
            bottom: false,
            child: Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                key: const ValueKey('desktop-notification-stack'),
                constraints: BoxConstraints(maxWidth: maxWidth),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    for (var i = 0; i < items.length; i++)
                      Padding(
                        padding: EdgeInsets.only(
                          bottom: i == items.length - 1 ? 0 : 8,
                        ),
                        child: _DesktopNotificationCard(
                          key: ValueKey('desktop-notification-${items[i].id}'),
                          item: items[i],
                          onDismissed: () =>
                              widget.controller.dismiss(items[i].id),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _DesktopNotificationCard extends StatefulWidget {
  const _DesktopNotificationCard({
    super.key,
    required this.item,
    required this.onDismissed,
  });

  final DesktopNotificationItem item;
  final VoidCallback onDismissed;

  @override
  State<_DesktopNotificationCard> createState() =>
      _DesktopNotificationCardState();
}

class _DesktopNotificationCardState extends State<_DesktopNotificationCard>
    with SingleTickerProviderStateMixin {
  late final AnimationController _anim;
  late final Animation<double> _opacity;
  late final Animation<Offset> _slide;
  late final Animation<double> _scale;
  Timer? _dismissTimer;
  bool _hovered = false;
  bool _dismissing = false;

  @override
  void initState() {
    super.initState();
    _anim = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 220),
      reverseDuration: const Duration(milliseconds: 150),
    );
    final curve = CurvedAnimation(
      parent: _anim,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
    _opacity = curve;
    _slide = Tween<Offset>(
      begin: const Offset(0, -0.18),
      end: Offset.zero,
    ).animate(curve);
    _scale = Tween<double>(begin: 0.96, end: 1.0).animate(curve);
    _anim.forward();
    _armTimer(widget.item.duration);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _anim.duration = Duration.zero;
      _anim.reverseDuration = Duration.zero;
    } else {
      _anim.duration = const Duration(milliseconds: 220);
      _anim.reverseDuration = const Duration(milliseconds: 150);
    }
  }

  @override
  void didUpdateWidget(covariant _DesktopNotificationCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.item.revision != oldWidget.item.revision ||
        widget.item.duration != oldWidget.item.duration) {
      _dismissing = false;
      if (!_hovered) _armTimer(widget.item.duration);
    }
  }

  @override
  void dispose() {
    _dismissTimer?.cancel();
    _anim.dispose();
    super.dispose();
  }

  void _armTimer(Duration delay) {
    _dismissTimer?.cancel();
    _dismissTimer = Timer(delay, _triggerDismiss);
  }

  void _pauseTimer() {
    _dismissTimer?.cancel();
    _dismissTimer = null;
  }

  Future<void> _triggerDismiss() async {
    if (_dismissing || !mounted) return;
    _dismissing = true;
    _dismissTimer?.cancel();
    _dismissTimer = null;
    try {
      await _anim.reverse();
    } catch (_) {}
    if (mounted) widget.onDismissed();
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final isDark = context.isDarkTheme;
    final style = _ToneVisuals.of(widget.item.tone, palette, isDark);
    final surfaceBg = isDark
        ? const Color(0xFF232427).withValues(alpha: 0.92)
        : Colors.white.withValues(alpha: 0.94);
    final borderColor = isDark
        ? Colors.white.withValues(alpha: 0.12)
        : palette.borderSubtle;

    return MouseRegion(
      onEnter: (_) {
        if (!_hovered) {
          setState(() => _hovered = true);
          _pauseTimer();
        }
      },
      onExit: (_) {
        if (_hovered) {
          setState(() => _hovered = false);
          if (!_dismissing) {
            _armTimer(const Duration(milliseconds: 1400));
          }
        }
      },
      child: SlideTransition(
        position: _slide,
        child: FadeTransition(
          opacity: _opacity,
          child: ScaleTransition(
            scale: _scale,
            alignment: Alignment.topCenter,
            child: Semantics(
              liveRegion: true,
              label: widget.item.title == null
                  ? widget.item.message
                  : '${widget.item.title}，${widget.item.message}',
              child: Material(
                type: MaterialType.transparency,
                child: Container(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(
                          alpha: isDark ? 0.38 : 0.09,
                        ),
                        blurRadius: 24,
                        spreadRadius: -2,
                        offset: const Offset(0, 8),
                      ),
                      BoxShadow(
                        color: Colors.black.withValues(
                          alpha: isDark ? 0.20 : 0.04,
                        ),
                        blurRadius: 6,
                        offset: const Offset(0, 2),
                      ),
                    ],
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: BackdropFilter(
                      filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
                      child: Container(
                        constraints: const BoxConstraints(minHeight: 36),
                        padding: const EdgeInsets.fromLTRB(10, 7, 7, 7),
                        decoration: BoxDecoration(
                          color: surfaceBg,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: borderColor, width: 0.9),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            Container(
                              width: 22,
                              height: 22,
                              decoration: BoxDecoration(
                                color: style.accent.withValues(
                                  alpha: isDark ? 0.18 : 0.12,
                                ),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              alignment: Alignment.center,
                              child: Icon(
                                style.icon,
                                size: 13,
                                color: style.accent,
                              ),
                            ),
                            const SizedBox(width: 9),
                            Flexible(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  if (widget.item.title != null &&
                                      widget.item.title!.trim().isNotEmpty) ...[
                                    Text(
                                      widget.item.title!.trim(),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w600,
                                        height: 1.3,
                                        color: palette.textPrimary,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                  ],
                                  Text(
                                    widget.item.message,
                                    maxLines: 3,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: widget.item.title == null
                                          ? FontWeight.w500
                                          : FontWeight.w400,
                                      height: 1.38,
                                      color: widget.item.title == null
                                          ? palette.textPrimary
                                          : palette.textSecondary,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (widget.item.action != null) ...[
                              const SizedBox(width: 8),
                              _NotificationActionButton(
                                label: widget.item.action!.label,
                                color: palette.brandPrimary,
                                onTap: () {
                                  widget.item.action!.onPressed();
                                  unawaited(_triggerDismiss());
                                },
                              ),
                            ],
                            const SizedBox(width: 4),
                            _NotificationCloseButton(
                              key: ValueKey(
                                'desktop-notification-close-${widget.item.id}',
                              ),
                              visible: _hovered,
                              onTap: () => unawaited(_triggerDismiss()),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _NotificationActionButton extends StatefulWidget {
  const _NotificationActionButton({
    required this.label,
    required this.color,
    required this.onTap,
  });

  final String label;
  final Color color;
  final VoidCallback onTap;

  @override
  State<_NotificationActionButton> createState() =>
      _NotificationActionButtonState();
}

class _NotificationActionButtonState extends State<_NotificationActionButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 110),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            color: widget.color.withValues(alpha: _hovered ? 0.16 : 0.10),
            borderRadius: BorderRadius.circular(7),
          ),
          child: Text(
            widget.label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: widget.color,
            ),
          ),
        ),
      ),
    );
  }
}

class _NotificationCloseButton extends StatefulWidget {
  const _NotificationCloseButton({
    super.key,
    required this.visible,
    required this.onTap,
  });

  final bool visible;
  final VoidCallback onTap;

  @override
  State<_NotificationCloseButton> createState() =>
      _NotificationCloseButtonState();
}

class _NotificationCloseButtonState extends State<_NotificationCloseButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final isDark = context.isDarkTheme;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Tooltip(
        message: '关闭通知',
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 110),
            width: 22,
            height: 22,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: _hovered
                  ? palette.textPrimary.withValues(alpha: isDark ? 0.12 : 0.08)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Icon(
              LucideIcons.x,
              size: 13,
              color: _hovered
                  ? palette.textPrimary
                  : palette.textTertiary.withValues(
                      alpha: widget.visible ? 0.9 : 0.55,
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ToneVisuals {
  const _ToneVisuals(this.icon, this.accent);

  final IconData icon;
  final Color accent;

  static _ToneVisuals of(
    DesktopNotificationTone tone,
    OmniThemePalette palette,
    bool isDark,
  ) {
    return switch (tone) {
      DesktopNotificationTone.success => _ToneVisuals(
        LucideIcons.check,
        isDark ? const Color(0xFF34D399) : const Color(0xFF16A34A),
      ),
      DesktopNotificationTone.warning => _ToneVisuals(
        LucideIcons.triangleAlert,
        isDark ? const Color(0xFFFBBF24) : const Color(0xFFD97706),
      ),
      DesktopNotificationTone.error => _ToneVisuals(
        LucideIcons.circleAlert,
        isDark ? const Color(0xFFFF6464) : const Color(0xFFDC2626),
      ),
      DesktopNotificationTone.info => _ToneVisuals(
        LucideIcons.info,
        palette.brandPrimary,
      ),
    };
  }
}
