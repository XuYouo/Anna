import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:ui/chat/cards/tool_activity_utils.dart';
import 'package:ui/chat/cards/tool_card_detail_gesture_gate.dart';
import 'package:ui/theme/app_colors.dart';
import 'package:ui/theme/theme_context.dart';
import 'package:ui/widgets/omni_segmented_slider.dart';
import 'package:ui/widgets/settings_ui.dart';

const kCommandListKey = ValueKey('chat-command-list');
const kChatCommandToggleKeyPrefix = 'chat-command-toggle';
const kChatCommandEffortSliderKeyPrefix = 'chat-command-effort-slider';

const double _rowHeight = 32;
const double _horizontalInset = 20;
const double _trailingWidth = 24;
const double _kCommandToggleWidth = 40;
const double _kCommandEffortSliderWidth = 156;
const _borderRadius = BorderRadius.vertical(top: Radius.circular(18));

class ChatCommandActivityStrip extends StatefulWidget {
  const ChatCommandActivityStrip({
    super.key,
    required this.commands,
    required this.onSelectCommand,
    this.anchorRect,
    this.onOccupiedHeightChanged,
    this.suppressSurfaceShadow = false,
  });

  final List<Map<String, dynamic>> commands;
  final ValueChanged<Map<String, dynamic>> onSelectCommand;
  final Rect? anchorRect;
  final ValueChanged<double>? onOccupiedHeightChanged;
  final bool suppressSurfaceShadow;

  @override
  State<ChatCommandActivityStrip> createState() =>
      _ChatCommandActivityStripState();
}

class _ChatCommandActivityStripState extends State<ChatCommandActivityStrip> {
  double? _lastReportedOccupiedHeight;
  final Set<int> _heldPointerIds = <int>{};

  @override
  Widget build(BuildContext context) {
    final commands = widget.commands;
    if (commands.isEmpty) {
      _reportOccupiedHeight(0);
      return const SizedBox.shrink();
    }

    final activeCard = commands.first;
    final historyCards = commands.length > 1
        ? commands.sublist(1)
        : const <Map<String, dynamic>>[];
    final showHistory = historyCards.isNotEmpty;
    final historyHeight = showHistory
        ? _resolveHistoryHeight(historyCards)
        : 0.0;
    final dividerHeight = showHistory ? 1.0 : 0.0;
    final surfaceHeight = _rowHeight + historyHeight + dividerHeight;
    _reportOccupiedHeight(surfaceHeight);

    return AnimatedSize(
      duration: const Duration(milliseconds: 280),
      curve: Curves.easeOutQuart,
      alignment: Alignment.bottomLeft,
      child: SizedBox(
        width: widget.anchorRect?.width ?? double.infinity,
        height: surfaceHeight,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Positioned(
              left: _horizontalInset,
              right: _horizontalInset,
              bottom: 0,
              child: _CommandDrawerSurface(
                activeCard: activeCard,
                historyCards: historyCards,
                historyHeight: historyHeight,
                expanded: showHistory,
                suppressShadow: widget.suppressSurfaceShadow,
                onSelectCommand: widget.onSelectCommand,
                onHistoryPointerDown: _handleHistoryPointerDown,
                onHistoryPointerEnd: _handleHistoryPointerEnd,
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  void didUpdateWidget(covariant ChatCommandActivityStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.commands.isEmpty && _lastReportedOccupiedHeight != 0) {
      _reportOccupiedHeight(0);
    }
  }

  @override
  void dispose() {
    _releaseHeldPointers();
    super.dispose();
  }

  double _resolveHistoryHeight(List<Map<String, dynamic>> cards) {
    final visibleCount = cards.length.clamp(1, 5);
    return visibleCount * _rowHeight;
  }

  void _handleHistoryPointerDown(int pointer) {
    if (_heldPointerIds.add(pointer)) {
      ToolCardDetailGestureGate.holdPointer(pointer);
    }
  }

  void _handleHistoryPointerEnd(int pointer) {
    if (_heldPointerIds.remove(pointer)) {
      ToolCardDetailGestureGate.releasePointer(pointer);
    }
  }

  void _releaseHeldPointers() {
    if (_heldPointerIds.isEmpty) {
      return;
    }
    for (final pointer in _heldPointerIds.toList(growable: false)) {
      ToolCardDetailGestureGate.releasePointer(pointer);
    }
    _heldPointerIds.clear();
  }

  void _reportOccupiedHeight(double height) {
    if (widget.onOccupiedHeightChanged == null) {
      return;
    }
    final normalized = height.isFinite ? height : 0.0;
    if (_lastReportedOccupiedHeight != null &&
        (_lastReportedOccupiedHeight! - normalized).abs() < 0.5) {
      return;
    }
    _lastReportedOccupiedHeight = normalized;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      widget.onOccupiedHeightChanged?.call(normalized);
    });
  }
}

class _CommandDrawerSurface extends StatelessWidget {
  const _CommandDrawerSurface({
    required this.activeCard,
    required this.historyCards,
    required this.historyHeight,
    required this.expanded,
    required this.suppressShadow,
    required this.onSelectCommand,
    required this.onHistoryPointerDown,
    required this.onHistoryPointerEnd,
  });

  final Map<String, dynamic> activeCard;
  final List<Map<String, dynamic>> historyCards;
  final double historyHeight;
  final bool expanded;
  final bool suppressShadow;
  final ValueChanged<Map<String, dynamic>> onSelectCommand;
  final ValueChanged<int> onHistoryPointerDown;
  final ValueChanged<int> onHistoryPointerEnd;

  @override
  Widget build(BuildContext context) {
    final dividerColor = context.isDarkTheme
        ? context.omniPalette.borderSubtle.withValues(alpha: 0.52)
        : const Color(0x140F2034);
    return _CommandSurface(
      key: const ValueKey('chat-command-activity-bar'),
      expanded: expanded,
      suppressShadow: suppressShadow,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          AnimatedCrossFade(
            duration: const Duration(milliseconds: 240),
            firstCurve: Curves.easeInCubic,
            secondCurve: Curves.easeOutCubic,
            sizeCurve: Curves.easeOutQuart,
            alignment: Alignment.bottomCenter,
            crossFadeState: expanded
                ? CrossFadeState.showSecond
                : CrossFadeState.showFirst,
            firstChild: const SizedBox.shrink(
              key: ValueKey('collapsed-command-panel'),
            ),
            secondChild: SizedBox(
              height: historyHeight,
              child: _CommandList(
                cards: historyCards,
                onOpenCard: onSelectCommand,
                onPointerDown: onHistoryPointerDown,
                onPointerEnd: onHistoryPointerEnd,
              ),
            ),
          ),
          AnimatedContainer(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            height: expanded ? 1 : 0,
            margin: const EdgeInsets.only(left: 18, right: 10),
            color: dividerColor,
          ),
          _CommandRow(
            card: activeCard,
            onTap: () => onSelectCommand(activeCard),
            onSelectCommand: onSelectCommand,
          ),
        ],
      ),
    );
  }
}

class _CommandSurface extends StatelessWidget {
  const _CommandSurface({
    super.key,
    required this.expanded,
    required this.suppressShadow,
    required this.child,
  });

  final bool expanded;
  final bool suppressShadow;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final bottomReveal = suppressShadow ? 1.5 : 0.0;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: _borderRadius,
        boxShadow: suppressShadow
            ? const <BoxShadow>[]
            : <BoxShadow>[
                BoxShadow(
                  color: palette.shadowColor,
                  blurRadius: expanded ? 20 : 16,
                  offset: const Offset(0, 6),
                ),
              ],
      ),
      child: ClipPath(
        clipper: _CommandClipper(bottomReveal: bottomReveal),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: palette.surfacePrimary,
            border: Border(
              top: BorderSide(color: palette.borderSubtle, width: 0.5),
              left: BorderSide(color: palette.borderSubtle, width: 0.5),
              right: BorderSide(color: palette.borderSubtle, width: 0.5),
            ),
            borderRadius: _borderRadius,
          ),
          child: child,
        ),
      ),
    );
  }
}

class _CommandList extends StatelessWidget {
  const _CommandList({
    required this.cards,
    required this.onOpenCard,
    required this.onPointerDown,
    required this.onPointerEnd,
  });

  final List<Map<String, dynamic>> cards;
  final ValueChanged<Map<String, dynamic>> onOpenCard;
  final ValueChanged<int> onPointerDown;
  final ValueChanged<int> onPointerEnd;

  @override
  Widget build(BuildContext context) {
    final dividerColor = context.isDarkTheme
        ? context.omniPalette.borderSubtle.withValues(alpha: 0.52)
        : const Color(0x140F2034);
    final scrollable = cards.length > 4;
    return Container(
      key: kCommandListKey,
      padding: EdgeInsets.zero,
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (event) => onPointerDown(event.pointer),
        onPointerUp: (event) => onPointerEnd(event.pointer),
        onPointerCancel: (event) => onPointerEnd(event.pointer),
        child: ListView.builder(
          reverse: true,
          padding: EdgeInsets.zero,
          itemExtent: _rowHeight,
          physics: scrollable
              ? const BouncingScrollPhysics(parent: ClampingScrollPhysics())
              : const NeverScrollableScrollPhysics(),
          itemBuilder: (context, index) {
            final card = cards[index];
            final isBottomMost = index == 0;
            return DecoratedBox(
              decoration: BoxDecoration(
                border: isBottomMost
                    ? null
                    : Border(bottom: BorderSide(color: dividerColor, width: 1)),
              ),
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  onTap: () => onOpenCard(card),
                  child: _CommandRow(card: card, onSelectCommand: onOpenCard),
                ),
              ),
            );
          },
          itemCount: cards.length,
        ),
      ),
    );
  }
}

class _CommandRow extends StatelessWidget {
  const _CommandRow({
    required this.card,
    required this.onSelectCommand,
    this.onTap,
  });

  final Map<String, dynamic> card;
  final ValueChanged<Map<String, dynamic>> onSelectCommand;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final title = resolveAgentToolTitle(card)
        .trim()
        .replaceFirst(RegExp(r'^/+'), '')
        .trim();
    final description = _resolveCommandActivityDescription(card);
    final secondary = context.isDarkTheme
        ? palette.textSecondary
        : const Color(0xFF7C8DA5);
    return SizedBox(
      height: _rowHeight,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 0, 8, 0),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final trailingWidth = math.min(
              _resolveActivityTrailingSlotWidth(card),
              math.max(_trailingWidth, constraints.maxWidth * 0.52),
            );
            return Row(
              children: [
                Expanded(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: onTap,
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: context.isDarkTheme
                                  ? palette.textPrimary
                                  : AppColors.text,
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              letterSpacing: 0,
                              height: 1.05,
                            ),
                          ),
                        ),
                        if (description.isNotEmpty) ...[
                          const SizedBox(width: 8),
                          SizedBox(
                            width: math.min(constraints.maxWidth * 0.42, 180.0),
                            child: Text(
                              description,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.right,
                              style: TextStyle(
                                color: secondary.withValues(alpha: 0.76),
                                fontSize: 9,
                                fontWeight: FontWeight.w400,
                                letterSpacing: 0,
                                height: 1.05,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                SizedBox(
                  width: trailingWidth,
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: _buildCommandTrailingControl(
                      card,
                      onTap: () => onSelectCommand(card),
                      onSelectCommand: onSelectCommand,
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

bool _isCommandToggleCard(Map<String, dynamic> cardData) {
  return cardData['isToggle'] == true;
}

bool _isCommandEffortSliderCard(Map<String, dynamic> cardData) {
  return (cardData['controlType'] ?? '').toString() == 'effortSlider';
}

double _resolveActivityTrailingSlotWidth(Map<String, dynamic> cardData) {
  if (_isCommandToggleCard(cardData)) {
    return _kCommandToggleWidth;
  }
  if (_isCommandEffortSliderCard(cardData)) {
    return _kCommandEffortSliderWidth;
  }
  return _trailingWidth;
}

List<String> _resolveCommandEffortOptions(Map<String, dynamic> cardData) {
  final rawOptions = cardData['effortOptions'];
  final options = rawOptions is List
      ? rawOptions
            .map((item) => item.toString().trim())
            .where((item) => item.isNotEmpty)
            .toList(growable: false)
      : const <String>[];
  return options.isEmpty
      ? const <String>['no', 'low', 'high', 'xhigh', 'max']
      : options;
}

String? _resolveSelectedCommandEffort(Map<String, dynamic> cardData) {
  final selected = (cardData['selectedEffort'] ?? cardData['statusLabel'])
      .toString()
      .trim();
  if (selected.isEmpty) {
    return null;
  }
  final options = _resolveCommandEffortOptions(cardData);
  return options.contains(selected) ? selected : null;
}

Widget? _buildCommandTrailingControl(
  Map<String, dynamic> cardData, {
  VoidCallback? onTap,
  ValueChanged<Map<String, dynamic>>? onSelectCommand,
}) {
  final cardId = (cardData['cardId'] ?? cardData['toolTitle'] ?? '')
      .toString()
      .trim();
  if (_isCommandToggleCard(cardData)) {
    return _CommandToggleSwitch(
      value: cardData['toggleValue'] == true,
      semanticLabel: resolveAgentToolTitle(cardData),
      onTap: onTap,
      key: ValueKey<String>('$kChatCommandToggleKeyPrefix-$cardId'),
    );
  }
  if (_isCommandEffortSliderCard(cardData)) {
    return _CommandEffortSlider(
      key: ValueKey<String>('$kChatCommandEffortSliderKeyPrefix-$cardId'),
      options: _resolveCommandEffortOptions(cardData),
      selectedValue: _resolveSelectedCommandEffort(cardData),
      semanticLabel: resolveAgentToolTitle(cardData),
      onChanged: onSelectCommand == null
          ? null
          : (effort) {
              onSelectCommand(<String, dynamic>{
                ...cardData,
                'toolName': effort,
                'toolTitle': effort,
                'displayName': effort,
                'selectedEffort': effort,
              });
            },
    );
  }
  return null;
}

String _resolveCommandActivityDescription(Map<String, dynamic> cardData) {
  if (_isCommandEffortSliderCard(cardData)) {
    return '';
  }
  final title = resolveAgentToolTitle(cardData).trim();
  final summary = (cardData['summary'] ?? '').toString().trim();
  if (summary.isNotEmpty && summary != title) {
    return summary;
  }
  final progress = (cardData['progress'] ?? '').toString().trim();
  if (progress.isNotEmpty && progress != title) {
    return progress;
  }
  final preview = resolveAgentToolPreview(cardData).trim();
  if (preview.isNotEmpty && preview != title) {
    return preview;
  }
  return '';
}

class _CommandEffortSlider extends StatelessWidget {
  const _CommandEffortSlider({
    super.key,
    required this.options,
    required this.selectedValue,
    required this.semanticLabel,
    this.onChanged,
  });

  final List<String> options;
  final String? selectedValue;
  final String semanticLabel;
  final ValueChanged<String>? onChanged;

  @override
  Widget build(BuildContext context) => Semantics(
    label: semanticLabel,
    value: selectedValue ?? '',
    child: OmniSegmentedSlider<String>(
      keyPrefix: 'command-effort',
      value: selectedValue,
      height: 22,
      fontSize: 8.2,
      options: [
        for (final option in options)
          OmniSegmentedOption(value: option, label: option),
      ],
      onChanged: onChanged,
    ),
  );
}

class _CommandToggleSwitch extends StatelessWidget {
  const _CommandToggleSwitch({
    super.key,
    required this.value,
    required this.semanticLabel,
    this.onTap,
  });

  final bool value;
  final String semanticLabel;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: semanticLabel,
      child: SizedBox(
        width: _kCommandToggleWidth,
        height: _rowHeight,
        child: FittedBox(
          child: OmniSettingsSwitch(
            value: value,
            enabled: onTap != null,
            onToggle: (_) => onTap?.call(),
          ),
        ),
      ),
    );
  }
}

class _CommandClipper extends CustomClipper<Path> {
  const _CommandClipper({required this.bottomReveal});

  final double bottomReveal;

  @override
  Path getClip(Size size) {
    final height = math.max(0.0, size.height - bottomReveal);
    return Path()..addRRect(
      _borderRadius.toRRect(Rect.fromLTWH(0, 0, size.width, height)),
    );
  }

  @override
  bool shouldReclip(_CommandClipper oldClipper) =>
      oldClipper.bottomReveal != bottomReveal;
}
