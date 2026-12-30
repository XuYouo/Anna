import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:ui/theme/theme_context.dart';

/// Use Flutter's current hit path so a hidden tab, a scrolled-off thread or
/// the conversation behind settings can never receive another pane's files.
class DesktopFileDropTarget extends StatefulWidget {
  const DesktopFileDropTarget({
    super.key,
    required this.onDrop,
    required this.child,
    this.compact = false,
  });

  final ValueChanged<List<String>>? onDrop;
  final Widget child;
  final bool compact;

  static _DesktopFileDropTargetState? _hovered;

  static bool dispatch(Offset? point, {List<String>? paths}) {
    _DesktopFileDropTargetState? target;
    final binding = WidgetsBinding.instance;
    final view = binding.platformDispatcher.views.firstOrNull;
    if (point != null && point.isFinite && view != null) {
      final hit = HitTestResult();
      binding.hitTestInView(hit, point, view.viewId);
      for (final entry in hit.path) {
        final render = entry.target;
        if (render is! RenderMetaData) continue;
        final state = render.metaData;
        if (state is _DesktopFileDropTargetState &&
            state.mounted &&
            state.widget.onDrop != null &&
            ModalRoute.isCurrentOf(state.context) != false) {
          target = state;
          break;
        }
      }
    }
    final next = paths == null ? target : null;
    if (_hovered != next) {
      _hovered?.highlight(false);
      _hovered = next;
      next?.highlight(true);
    }
    if (paths != null && paths.isNotEmpty) target?.widget.onDrop?.call(paths);
    return target != null;
  }

  @override
  State<DesktopFileDropTarget> createState() => _DesktopFileDropTargetState();
}

class _DesktopFileDropTargetState extends State<DesktopFileDropTarget> {
  bool _active = false;

  void highlight(bool value) {
    if (mounted) setState(() => _active = value);
  }

  @override
  void dispose() {
    if (DesktopFileDropTarget._hovered == this) {
      DesktopFileDropTarget._hovered = null;
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = context.omniPalette.accentPrimary;
    return MetaData(
      metaData: this,
      behavior: HitTestBehavior.opaque,
      child: Stack(
        fit: StackFit.passthrough,
        children: [
          widget.child,
          if (_active && widget.onDrop != null)
            Positioned.fill(
              child: IgnorePointer(
                key: const ValueKey('desktop-file-drop-highlight'),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(
                      widget.compact ? 8 : 16,
                    ),
                    color: color.withValues(alpha: .08),
                    border: Border.all(color: color, width: 1.5),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
