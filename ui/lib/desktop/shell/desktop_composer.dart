import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:ui/desktop/desktop_models.dart';
import 'package:ui/desktop/desktop_window_chrome.dart';
import 'package:ui/features/home/pages/command_overlay/widgets/chat_composer_surface.dart';
import 'package:ui/theme/theme_context.dart';
import 'package:ui/widgets/agent_brand_icon.dart';
import 'package:ui/widgets/flclash/popup.dart';
import 'package:ui/widgets/glass_popup.dart';
import 'package:ui/widgets/omni_menu.dart';

/// Pointer-proportioned desktop composer reusing the shared composer surface
/// (`ChatComposerSurface` + `LiquidGlass`) and glass popup menus (`OmniMenuSurface`)
/// without altering mobile/tablet composer code.
class DesktopComposer extends StatefulWidget {
  final String? conversationId;
  final String initialDraft;
  final ValueChanged<String> onDraftChanged;
  final List<DesktopAttachment> attachments;
  final VoidCallback onAddAttachments;
  final void Function(String path) onRemoveAttachment;
  final bool busy;
  final bool sending;
  final VoidCallback onSend;
  final VoidCallback onCancel;
  final bool sendWithEnter;
  final List<AgentCliPreset> presets;
  final String? presetId;
  final ValueChanged<AgentCliPreset>? onPresetChanged;
  final List<DesktopChoiceOption> modelOptions;
  final String? selectedModelId;
  final ValueChanged<String>? onModelChanged;
  final VoidCallback? onCustomModel;
  final List<DesktopChoiceOption> modeOptions;
  final String? selectedModeId;
  final ValueChanged<String>? onModeChanged;
  final VoidCallback onOpenWorkspace;
  final bool workspaceOpen;
  final bool showWorkspaceButton;
  final VoidCallback? onPickDirectory;
  final bool pickDirectoryEnabled;
  final VoidCallback? onDispatch;
  final FocusNode? externalFocusNode;
  final String cwd;

  const DesktopComposer({
    super.key,
    required this.conversationId,
    required this.initialDraft,
    required this.onDraftChanged,
    required this.attachments,
    required this.onAddAttachments,
    required this.onRemoveAttachment,
    required this.busy,
    required this.sending,
    required this.onSend,
    required this.onCancel,
    required this.sendWithEnter,
    required this.presets,
    required this.presetId,
    this.onPresetChanged,
    this.modelOptions = const <DesktopChoiceOption>[],
    this.selectedModelId,
    this.onModelChanged,
    this.onCustomModel,
    this.modeOptions = const <DesktopChoiceOption>[],
    this.selectedModeId,
    this.onModeChanged,
    required this.onOpenWorkspace,
    required this.workspaceOpen,
    this.showWorkspaceButton = true,
    this.onPickDirectory,
    this.pickDirectoryEnabled = true,
    this.onDispatch,
    this.externalFocusNode,
    required this.cwd,
  });

  @override
  State<DesktopComposer> createState() => DesktopComposerState();
}

class DesktopComposerState extends State<DesktopComposer> {
  late final TextEditingController _controller;
  late final FocusNode _focusNode;
  final Set<OverlayGlassPopupHandle<String>> _openMenuHandles =
      <OverlayGlassPopupHandle<String>>{};
  bool _hasContent = false;
  bool _focused = false;
  bool _hovered = false;

  static const String _customModelValue = '__custom_model__';

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialDraft);
    _hasContent = _controller.text.trim().isNotEmpty;
    _focusNode = widget.externalFocusNode ?? FocusNode();
    _focused = _focusNode.hasFocus;
    _controller.addListener(_onTextChanged);
    _focusNode.addListener(_onFocusChanged);
  }

  void _onTextChanged() {
    final nonEmpty = _controller.text.trim().isNotEmpty;
    widget.onDraftChanged(_controller.text);
    if (nonEmpty != _hasContent && mounted) {
      setState(() => _hasContent = nonEmpty);
    }
  }

  void _onFocusChanged() {
    final next = _focusNode.hasFocus;
    if (next != _focused && mounted) {
      setState(() => _focused = next);
    }
  }

  @override
  void didUpdateWidget(covariant DesktopComposer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.conversationId != widget.conversationId) {
      for (final handle in _openMenuHandles.toList()) {
        unawaited(handle.dismiss());
      }
    }
    if (oldWidget.conversationId != widget.conversationId ||
        (widget.initialDraft != oldWidget.initialDraft &&
            widget.initialDraft != _controller.text)) {
      _setControllerText(widget.initialDraft);
    } else if (widget.initialDraft != _controller.text &&
        !_focusNode.hasFocus) {
      final current = _controller.text;
      if (widget.initialDraft.isEmpty || current.isEmpty) {
        _setControllerText(widget.initialDraft);
      }
    }
  }

  void _setControllerText(String text) {
    _controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    _hasContent = text.trim().isNotEmpty;
  }

  @override
  void dispose() {
    for (final handle in _openMenuHandles) {
      unawaited(handle.dismiss());
    }
    _openMenuHandles.clear();
    _controller.removeListener(_onTextChanged);
    _focusNode.removeListener(_onFocusChanged);
    _controller.dispose();
    if (widget.externalFocusNode == null) _focusNode.dispose();
    super.dispose();
  }

  void setDraftText(String text) {
    _setControllerText(text);
    if (mounted) {
      setState(() {});
    }
  }

  void requestComposerFocus() {
    _focusNode.requestFocus();
  }

  String get currentText => _controller.text;

  bool get _canSend =>
      widget.conversationId != null &&
      !widget.sending &&
      (_hasContent || widget.attachments.isNotEmpty);

  void _triggerSend() {
    if (!_canSend) return;
    widget.onSend();
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event.logicalKey != LogicalKeyboardKey.enter ||
        !_controller.value.composing.isCollapsed) {
      return KeyEventResult.ignored;
    }
    final keyboard = HardwareKeyboard.instance;
    final metaOrCtrl = keyboard.isMetaPressed || keyboard.isControlPressed;
    if (metaOrCtrl) {
      if (event is KeyDownEvent) _triggerSend();
      return KeyEventResult.handled;
    }
    if (!keyboard.isShiftPressed && widget.sendWithEnter) {
      if (event is KeyDownEvent) _triggerSend();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final isDark = context.isDarkTheme;
    final enabled = widget.conversationId != null;
    final showModelSelector =
        widget.onModelChanged != null || widget.onCustomModel != null;

    final borderColor = _focused
        ? palette.accentPrimary.withValues(alpha: isDark ? 0.55 : 0.48)
        : _hovered
        ? palette.borderStrong.withValues(alpha: isDark ? 0.65 : 0.85)
        : palette.borderSubtle;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 820),
          child: MouseRegion(
            onEnter: (_) => setState(() => _hovered = true),
            onExit: (_) => setState(() => _hovered = false),
            child: Focus(
              canRequestFocus: false,
              onKeyEvent: _handleKeyEvent,
              child: TextFieldTapRegion(
                child: ChatComposerSurface(
                  key: const ValueKey('chat-minimal-composer'),
                  expanded: true,
                  expandedRadius: 16,
                  borderColor: borderColor,
                  duration: Duration.zero,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (widget.attachments.isNotEmpty)
                        _buildAttachmentsStrip(),
                      _buildEditor(context, palette, enabled),
                      _buildBottomToolbar(
                        context,
                        palette: palette,
                        enabled: enabled,
                        showModelSelector: showModelSelector,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildAttachmentsStrip() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 9, 10, 0),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < widget.attachments.length; i++) ...[
              if (i > 0) const SizedBox(width: 6),
              _AttachmentChip(
                name: widget.attachments[i].name,
                size: widget.attachments[i].size,
                onRemove: () =>
                    widget.onRemoveAttachment(widget.attachments[i].path),
                removeKey: ValueKey(
                  'remove-attachment-${widget.attachments[i].path}',
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildEditor(
    BuildContext context,
    dynamic palette,
    bool enabled,
  ) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      excludeFromSemantics: true,
      onTap: enabled ? _focusNode.requestFocus : null,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 4),
        child: TextField(
          key: const ValueKey('desktop-composer-field'),
          controller: _controller,
          focusNode: _focusNode,
          enabled: enabled,
          minLines: 1,
          maxLines: 7,
          keyboardType: TextInputType.multiline,
          textInputAction: TextInputAction.newline,
          style: TextStyle(
            fontSize: 14,
            height: 1.45,
            color: palette.textPrimary,
          ),
          cursorWidth: 1.5,
          cursorColor: palette.accentPrimary,
          decoration: InputDecoration(
            filled: false,
            fillColor: Colors.transparent,
            isDense: true,
            isCollapsed: true,
            border: InputBorder.none,
            enabledBorder: InputBorder.none,
            focusedBorder: InputBorder.none,
            disabledBorder: InputBorder.none,
            contentPadding: const EdgeInsets.symmetric(vertical: 2),
            hintText: enabled
                ? '输入消息，或粘贴文件路径给 Agent…'
                : '请先选择项目目录或新建会话',
            hintStyle: TextStyle(
              fontSize: 14,
              height: 1.45,
              color: palette.textTertiary,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBottomToolbar(
    BuildContext context, {
    required dynamic palette,
    required bool enabled,
    required bool showModelSelector,
  }) {
    final activePreset = widget.presets
        .where((p) => p.id == widget.presetId)
        .firstOrNull;
    final leftItems = <Widget>[
      DesktopToolbarIconButton(
        key: const ValueKey('desktop-attach-button'),
        icon: LucideIcons.paperclip,
        tooltip: '添加文件引用',
        size: 28,
        iconSize: 15.5,
        onPressed: enabled ? widget.onAddAttachments : null,
      ),
      if (widget.onPresetChanged != null && widget.presets.isNotEmpty)
        _buildSelectorChip(
          context: context,
          tooltip: '选择 Agent CLI 预设',
          leading: AgentBrandIcon(
            agentId: widget.presetId ?? activePreset?.id ?? 'xiaowan-acp',
            size: 13.5,
            fallbackColor: palette.textSecondary,
          ),
          label: activePreset?.name ?? 'Agent',
          maxWidth: 148,
          onOpen: (anchorContext) {
            final selected = widget.presetId;
            unawaited(
              _openChoiceMenu(
                anchorContext: anchorContext,
                width: 264,
                entries: [
                  for (final preset in widget.presets)
                    _ChoiceMenuEntry(
                      value: preset.id,
                      label: preset.name,
                      subtitle: preset.shortCommandLabel,
                      selected: preset.id == selected,
                    ),
                ],
                onSelected: (id) {
                  final match = widget.presets
                      .where((p) => p.id == id)
                      .firstOrNull;
                  if (match != null) widget.onPresetChanged?.call(match);
                },
              ),
            );
          },
        ),
      if (widget.onPickDirectory != null)
        TextButton.icon(
          key: const ValueKey('welcome-open-directory-button'),
          onPressed: widget.pickDirectoryEnabled
              ? widget.onPickDirectory
              : null,
          icon: Icon(
            LucideIcons.folderOpen,
            size: 13.5,
            color: palette.textSecondary,
          ),
          label: const Text('选择项目目录'),
          style: TextButton.styleFrom(
            foregroundColor: palette.textPrimary,
            minimumSize: const Size(0, 28),
            maximumSize: const Size(double.infinity, 28),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 0),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            visualDensity: VisualDensity.compact,
            textStyle: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w500,
              height: 1.1,
            ),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
            ),
          ),
        ),
      if (showModelSelector) _buildModelChip(context),
      if (widget.modeOptions.isNotEmpty && widget.onModeChanged != null)
        _buildSelectorChip(
          context: context,
          tooltip: '切换模式',
          leading: Icon(
            LucideIcons.slidersHorizontal,
            size: 13,
            color: palette.textSecondary,
          ),
          label: _modeLabel(),
          maxWidth: 140,
          onOpen: (anchorContext) {
            unawaited(
              _openChoiceMenu(
                anchorContext: anchorContext,
                width: 256,
                entries: [
                  for (final option in widget.modeOptions)
                    _ChoiceMenuEntry(
                      value: option.id,
                      label: option.label,
                      subtitle: option.description,
                      selected: option.id == widget.selectedModeId,
                    ),
                ],
                onSelected: (id) => widget.onModeChanged?.call(id),
              ),
            );
          },
        ),
      if (widget.showWorkspaceButton)
        DesktopToolbarIconButton(
          icon: LucideIcons.folderOpen,
          tooltip: widget.workspaceOpen ? '收起工作区面板' : '打开工作区面板',
          size: 28,
          iconSize: 15,
          active: widget.workspaceOpen,
          onPressed: widget.onOpenWorkspace,
        ),
      if (widget.onDispatch != null && enabled)
        _DesktopCompactChipButton(
          key: const ValueKey('desktop-dispatch-button'),
          tooltip: '多智能体并行派发',
          leading: Icon(
            LucideIcons.layers2,
            size: 13,
            color: palette.textSecondary,
          ),
          label: '并行派发',
          showChevron: false,
          onTap: widget.onDispatch!,
        ),
    ];

    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 2, 8, 7),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: Wrap(
              spacing: 4,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: leftItems,
            ),
          ),
          const SizedBox(width: 6),
          _buildSendOrStopButton(context),
        ],
      ),
    );
  }

  Widget _buildSendOrStopButton(BuildContext context) {
    final palette = context.omniPalette;
    final isDark = context.isDarkTheme;
    final isStop = widget.busy;
    final canTap = isStop || _canSend;
    final bg = canTap
        ? palette.textPrimary
        : palette.textPrimary.withValues(alpha: isDark ? 0.14 : 0.12);
    final fg = canTap
        ? palette.surfacePrimary
        : palette.textPrimary.withValues(alpha: 0.36);

    return IconButton(
      key: isStop
          ? const ValueKey('desktop-stop-button')
          : const ValueKey('desktop-send-button'),
      tooltip: isStop ? '停止 (Esc)' : '发送',
      onPressed: !canTap ? null : (isStop ? widget.onCancel : _triggerSend),
      style: IconButton.styleFrom(
        backgroundColor: bg,
        disabledBackgroundColor: bg,
        foregroundColor: fg,
        disabledForegroundColor: fg,
        fixedSize: const Size.square(30),
        minimumSize: const Size.square(30),
        maximumSize: const Size.square(30),
        padding: EdgeInsets.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        shape: const CircleBorder(),
      ),
      icon: AnimatedSwitcher(
        duration: const Duration(milliseconds: 180),
        transitionBuilder: (child, animation) => FadeTransition(
          opacity: animation,
          child: ScaleTransition(scale: animation, child: child),
        ),
        child: Icon(
          isStop ? LucideIcons.square : LucideIcons.arrowUp,
          key: ValueKey<bool>(isStop),
          size: isStop ? 11 : 15.5,
        ),
      ),
    );
  }

  Widget _buildModelChip(BuildContext context) {
    final palette = context.omniPalette;
    final label = _modelLabel();
    return FlClashPopupSource(
      glass: false,
      color: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      builder: (anchorContext) => _DesktopCompactChipButton(
        key: const ValueKey('desktop-model-selector'),
        tooltip: label == '模型' ? '切换模型' : '切换模型：$label',
        leading: Icon(
          LucideIcons.sparkles,
          size: 13,
          color: palette.accentPrimary,
        ),
        label: label,
        maxWidth: 164,
        onTap: () {
          final entries = <_ChoiceMenuEntry>[
            for (final option in widget.modelOptions)
              _ChoiceMenuEntry(
                value: option.id,
                label: option.label,
                subtitle: option.description,
                selected: option.id == widget.selectedModelId,
              ),
          ];
          final hasCustom = widget.onCustomModel != null;
          unawaited(
            _openChoiceMenu(
              anchorContext: anchorContext,
              width: 280,
              entries: entries,
              trailingEntries: [
                if (hasCustom)
                  const _ChoiceMenuEntry(
                    value: _customModelValue,
                    label: '自定义模型…',
                    dividerBefore: true,
                  ),
              ],
              onSelected: (id) {
                if (id == _customModelValue) {
                  widget.onCustomModel?.call();
                } else {
                  widget.onModelChanged?.call(id);
                }
              },
            ),
          );
        },
      ),
    );
  }

  Widget _buildSelectorChip({
    required BuildContext context,
    required String tooltip,
    required Widget leading,
    required String label,
    required ValueChanged<BuildContext> onOpen,
    double maxWidth = 156,
  }) {
    return FlClashPopupSource(
      glass: false,
      color: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      builder: (anchorContext) => _DesktopCompactChipButton(
        tooltip: tooltip,
        leading: leading,
        label: label,
        maxWidth: maxWidth,
        onTap: () => onOpen(anchorContext),
      ),
    );
  }

  Future<void> _openChoiceMenu({
    required BuildContext anchorContext,
    required double width,
    required List<_ChoiceMenuEntry> entries,
    List<_ChoiceMenuEntry> trailingEntries = const <_ChoiceMenuEntry>[],
    required ValueChanged<String> onSelected,
  }) async {
    final anchor = glassPopupAnchorFromContext(anchorContext);
    if (anchor == null || !mounted) return;
    final accent = context.omniPalette.accentPrimary;
    final allEntries = [...entries, ...trailingEntries];
    final handle = showOverlayGlassPopup<String>(
      context: anchorContext,
      sourceContext: anchorContext,
      anchor: anchor,
      preferBelow: false,
      builder: (handle) => TextFieldTapRegion(
        child: OmniMenuSurface(
          width: width,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final entry in allEntries) ...[
                if (entry.dividerBefore) const Divider(height: 9),
                OmniMenuItem(
                  onTap: () => unawaited(handle.dismiss(entry.value)),
                  label: entry.label,
                  subtitle: entry.subtitle,
                  selected: entry.selected,
                  trailing: entry.selected
                      ? Icon(Icons.check_rounded, color: accent)
                      : null,
                ),
              ],
            ],
          ),
        ),
      ),
    );
    _openMenuHandles.add(handle);
    try {
      final selected = await handle.future;
      await handle.closed;
      if (!mounted || selected == null) return;
      onSelected(selected);
    } finally {
      _openMenuHandles.remove(handle);
    }
  }

  String _modelLabel() {
    final selected = widget.modelOptions
        .where((o) => o.id == widget.selectedModelId)
        .firstOrNull;
    if (selected != null) return selected.label;
    final id = widget.selectedModelId?.trim() ?? '';
    return id.isEmpty ? '模型' : id;
  }

  String _modeLabel() {
    final selected = widget.modeOptions
        .where((o) => o.id == widget.selectedModeId)
        .firstOrNull;
    if (selected != null) return selected.label;
    final id = widget.selectedModeId?.trim() ?? '';
    return id.isEmpty ? '模式' : id;
  }
}

class _DesktopCompactChipButton extends StatefulWidget {
  const _DesktopCompactChipButton({
    super.key,
    required this.leading,
    required this.label,
    required this.onTap,
    this.tooltip,
    this.showChevron = true,
    this.maxWidth = 160,
  });

  final Widget leading;
  final String label;
  final VoidCallback onTap;
  final String? tooltip;
  final bool showChevron;
  final double maxWidth;

  @override
  State<_DesktopCompactChipButton> createState() =>
      _DesktopCompactChipButtonState();
}

class _DesktopCompactChipButtonState extends State<_DesktopCompactChipButton> {
  bool _hovered = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final isDark = context.isDarkTheme;
    final bg = _pressed
        ? palette.textPrimary.withValues(alpha: isDark ? 0.12 : 0.085)
        : _hovered
        ? palette.textPrimary.withValues(alpha: isDark ? 0.08 : 0.055)
        : Colors.transparent;

    Widget chip = ConstrainedBox(
      constraints: BoxConstraints(maxWidth: widget.maxWidth, minHeight: 28),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() {
          _hovered = false;
          _pressed = false;
        }),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (_) => setState(() => _pressed = true),
          onTapUp: (_) => setState(() => _pressed = false),
          onTapCancel: () => setState(() => _pressed = false),
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            curve: Curves.easeOutCubic,
            height: 28,
            padding: const EdgeInsets.symmetric(horizontal: 7),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                widget.leading,
                const SizedBox(width: 5),
                Flexible(
                  child: Text(
                    widget.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.15,
                      fontWeight: FontWeight.w500,
                      color: palette.textPrimary,
                    ),
                  ),
                ),
                if (widget.showChevron) ...[
                  const SizedBox(width: 2),
                  Icon(
                    LucideIcons.chevronDown,
                    size: 11,
                    color: palette.textTertiary,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );

    if (widget.tooltip != null) {
      chip = Tooltip(message: widget.tooltip!, child: chip);
    }
    return chip;
  }
}

class _ChoiceMenuEntry {
  final String value;
  final String label;
  final String? subtitle;
  final bool selected;
  final bool dividerBefore;

  const _ChoiceMenuEntry({
    required this.value,
    required this.label,
    this.subtitle,
    this.selected = false,
    this.dividerBefore = false,
  });
}

class _AttachmentChip extends StatelessWidget {
  final String name;
  final int? size;
  final VoidCallback onRemove;
  final Key? removeKey;

  const _AttachmentChip({
    required this.name,
    required this.size,
    required this.onRemove,
    this.removeKey,
  });

  String get _sizeLabel {
    final value = size;
    if (value == null || value < 0) return '';
    if (value < 1024) return '$value B';
    if (value < 1024 * 1024) return '${(value / 1024).toStringAsFixed(1)} KB';
    return '${(value / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final sizeLabel = _sizeLabel;
    return Container(
      constraints: const BoxConstraints(maxWidth: 220, minHeight: 28),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: palette.surfaceSecondary,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: palette.borderSubtle),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            LucideIcons.fileText,
            size: 13,
            color: palette.textSecondary,
          ),
          const SizedBox(width: 5),
          Flexible(
            child: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: palette.textPrimary),
            ),
          ),
          if (sizeLabel.isNotEmpty) ...[
            const SizedBox(width: 5),
            Text(
              sizeLabel,
              style: TextStyle(fontSize: 11, color: palette.textTertiary),
            ),
          ],
          const SizedBox(width: 4),
          SizedBox(
            width: 18,
            height: 18,
            child: InkWell(
              key: removeKey,
              onTap: onRemove,
              borderRadius: BorderRadius.circular(999),
              child: Icon(
                LucideIcons.x,
                size: 12,
                color: palette.textTertiary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
