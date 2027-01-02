import 'dart:async';
import 'dart:io' show File;
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:ui/desktop/desktop_models.dart';
import 'package:ui/desktop/conversations/thread_context.dart';
import 'package:ui/desktop/conversations/thread_controls.dart';
import 'package:ui/desktop/desktop_controller.dart';
import 'package:ui/desktop/providers/agent_catalog.dart';
import 'package:ui/desktop/shell/composer_markdown.dart';
import 'package:ui/desktop/shell/composer_paste.dart';
import 'package:ui/desktop/shell/desktop_notifications.dart';
import 'package:ui/desktop/shell/workbench_sheet.dart';
import 'package:ui/desktop/shell/desktop_dictation.dart';
import 'package:ui/services/home_greeting_settings_service.dart';
import 'package:ui/desktop/desktop_window_chrome.dart';
import 'package:ui/chat/composer/chat_composer_surface.dart';
import 'package:ui/theme/theme_context.dart';
import 'package:ui/widgets/agent_brand_icon.dart';
import 'package:ui/widgets/image_preview_overlay.dart';
import 'package:ui/widgets/model_brand_icon.dart';
import 'package:ui/widgets/model_identity_label.dart';
import 'package:ui/widgets/provider_vendor_icon.dart';
import 'package:ui/widgets/flclash/popup.dart';
import 'package:ui/widgets/glass_popup.dart';
import 'package:ui/widgets/omni_menu.dart';
import 'package:ui/desktop/workspace/workspace_fs.dart';

part 'composer_completions.dart';
part 'composer_controls.dart';
part 'model_picker.dart';

/// Pointer-proportioned desktop composer reusing the shared composer surface
/// (`ChatComposerSurface` + `LiquidGlass`) and glass popup menus (`OmniMenuSurface`)
/// without altering mobile/tablet composer code.
class DesktopComposer extends StatefulWidget {
  static const double maxContentWidth = 820;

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
  final VoidCallback? onSteer;
  final VoidCallback? onRecall;
  final VoidCallback? onTakeQueued;
  final VoidCallback? onRunQueued;
  final bool sendWithEnter;
  final bool renderMarkdown;
  final bool preferSteer;
  final VoidCallback? onStash;
  final VoidCallback? onBrowseStash;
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
  final PreferredSizeWidget? topBar;
  final Widget? topPanel;
  final bool questionMode;
  final bool questionCanSubmit;
  final String Function(bool compact)? customHintBuilder;
  final Widget? permissionControl;
  final VoidCallback? onProviders;
  final Widget? modelControl;
  final String? suggestion;
  final VoidCallback? onDismissSuggestion;
  final Widget? contextControl;
  final bool queueEnabled;
  final List<Map<String, dynamic>> commands;
  final List<HomeQuickPrompt> phrases;
  final FocusNode? externalFocusNode;
  final String cwd;
  final ValueChanged<String>? onMention;
  final List<DesktopModelMention> Function(String query)? modelMentions;
  final ValueChanged<List<DesktopAttachment>>? onPasteImages;
  final double maxWidth;
  final double fontSize;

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
    this.onSteer,
    this.onRecall,
    this.onTakeQueued,
    this.onRunQueued,
    required this.sendWithEnter,
    this.renderMarkdown = true,
    this.presets = const [],
    this.presetId,
    this.onPresetChanged,
    this.modelOptions = const <DesktopChoiceOption>[],
    this.selectedModelId,
    this.onModelChanged,
    this.onCustomModel,
    this.modeOptions = const <DesktopChoiceOption>[],
    this.selectedModeId,
    this.onModeChanged,
    this.topBar,
    this.topPanel,
    this.questionMode = false,
    this.questionCanSubmit = false,
    this.customHintBuilder,
    this.permissionControl,
    this.onProviders,
    this.onMention,
    this.modelMentions,
    this.onPasteImages,
    this.modelControl,
    this.suggestion,
    this.onDismissSuggestion,
    this.contextControl,
    this.queueEnabled = true,
    this.preferSteer = false,
    this.onStash,
    this.onBrowseStash,
    this.commands = const [],
    this.phrases = const [],
    this.externalFocusNode,
    required this.cwd,
    this.maxWidth = maxContentWidth,
    this.fontSize = 14,
  });

  @override
  State<DesktopComposer> createState() => DesktopComposerState();
}

class DesktopComposerState extends State<DesktopComposer>
    with WidgetsBindingObserver {
  Object? _dictation;
  String _preview = '';

  Future<void> _toggleDictation() async {
    final speech = desktopDictation;
    if (speech == null) return;
    if (_dictation != null) {
      await speech.stop();
      return;
    }
    if (!_controller.value.composing.isCollapsed) {
      requestComposerFocus();
      return;
    }
    final locale = Localizations.localeOf(context);
    final token = Object();
    requestComposerFocus();
    setState(() {
      _dictation = token;
      _preview = '';
    });
    try {
      final text = await speech.listen(
        locale.languageCode == 'zh' && locale.countryCode == null
            ? 'zh_CN'
            : locale.toString(),
        (partial) {
          if (mounted && _dictation == token) {
            setState(() => _preview = partial);
          }
        },
      );
      if (!mounted || _dictation != token || text == null || text.isEmpty) {
        return;
      }
      _insertText(text);
    } catch (error) {
      if (!mounted || _dictation != token) return;
      showDesktopNotification(
        context,
        error is StateError ? error.message : '听写不可用，请检查系统语音识别设置',
        tone: DesktopNotificationTone.error,
      );
    } finally {
      if (mounted && _dictation == token) setState(() => _dictation = null);
    }
  }

  void _cancelDictation() {
    if (_dictation == null) return;
    _dictation = null;
    unawaited(desktopDictation?.stop(cancel: true));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!TickerMode.of(context) || ModalRoute.isCurrentOf(context) == false) {
      _cancelDictation();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_dictation != null &&
        (state == AppLifecycleState.hidden ||
            state == AppLifecycleState.paused)) {
      setState(_cancelDictation);
    }
  }

  late final ComposerTextController _controller;
  late final FocusNode _focusNode;
  final Set<OverlayGlassPopupHandle<String>> _openMenuHandles =
      <OverlayGlassPopupHandle<String>>{};
  final _portal = OverlayPortalController();
  final _anchor = GlobalKey();
  final _link = LayerLink();
  final _choicesScroll = ScrollController();
  _Trigger? _activeTrigger;
  Timer? _searchDelay;
  List<_Choice> _choices = const [];
  static const _rowHeight = 38.0;
  int _highlighted = 0;
  int _choiceRevision = 0;
  void _refreshMenu() {
    if (mounted) setState(() {});
  }

  bool _hasContent = false;
  bool _focused = false;
  bool _hovered = false;

  static const String _customModelValue = '__custom_model__';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _controller = ComposerTextController(
      text: widget.initialDraft,
      renderMarkdown: widget.renderMarkdown,
    );
    _hasContent = _controller.text.trim().isNotEmpty;
    _focusNode = widget.externalFocusNode ?? FocusNode();
    _focused = _focusNode.hasFocus;
    _controller.addListener(_onTextChanged);
    _focusNode.addListener(_onFocusChanged);
  }

  void _onTextChanged() {
    _syncChoices();
    final nonEmpty = _controller.text.trim().isNotEmpty;
    widget.onDraftChanged(_controller.text);
    if ((nonEmpty != _hasContent ||
            widget.onSteer != null ||
            widget.suggestion != null) &&
        mounted) {
      setState(() => _hasContent = nonEmpty);
    }
  }

  void _onFocusChanged() {
    _syncChoices();
    final next = _focusNode.hasFocus;
    if (next != _focused && mounted) {
      setState(() => _focused = next);
    }
  }

  @override
  void didUpdateWidget(covariant DesktopComposer oldWidget) {
    super.didUpdateWidget(oldWidget);
    _controller.renderMarkdown = widget.renderMarkdown;
    if (oldWidget.conversationId != widget.conversationId) {
      _cancelDictation();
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
    if (oldWidget.conversationId != widget.conversationId ||
        oldWidget.cwd != widget.cwd ||
        !listEquals(oldWidget.phrases, widget.phrases) ||
        !listEquals(oldWidget.commands, widget.commands)) {
      _syncChoices(reset: true);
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
    WidgetsBinding.instance.removeObserver(this);
    _cancelDictation();
    for (final handle in _openMenuHandles) {
      unawaited(handle.dismiss());
    }
    _openMenuHandles.clear();
    _searchDelay?.cancel();
    _choicesScroll.dispose();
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

  void insertPhrase(String phrase) => _insertText(phrase, newLine: true);

  void _insertText(String phrase, {bool newLine = false}) {
    final value = _controller.value;
    final selection = value.selection.isValid
        ? value.selection
        : TextSelection.collapsed(offset: value.text.length);
    final prefix =
        newLine &&
            selection.start > 0 &&
            value.text[selection.start - 1].trim().isNotEmpty
        ? '\n'
        : '';
    final insert = '$prefix$phrase';
    _controller.value = TextEditingValue(
      text: value.text.replaceRange(selection.start, selection.end, insert),
      selection: TextSelection.collapsed(
        offset: selection.start + insert.length,
      ),
    );
    requestComposerFocus();
  }

  void requestComposerFocus() {
    _focusNode.requestFocus();
  }

  String get currentText => _controller.text;

  bool get _canSend =>
      _dictation == null &&
      widget.conversationId != null &&
      !widget.sending &&
      (widget.questionMode
          ? (widget.questionCanSubmit || _hasContent)
          : (_hasContent || widget.attachments.isNotEmpty));

  void _triggerSend() {
    if (!_canSend) return;
    widget.onSend();
  }

  bool get _canSteer =>
      !widget.questionMode &&
      widget.onSteer != null &&
      _canSend &&
      widget.busy &&
      widget.attachments.isEmpty &&
      !_controller.text.trimLeft().startsWith('/');

  String? get _suggestion =>
      !widget.questionMode &&
          widget.conversationId != null &&
          !widget.busy &&
          !widget.sending &&
          _controller.text.isEmpty &&
          _controller.value.composing.isCollapsed &&
          widget.attachments.isEmpty &&
          widget.suggestion?.trim().isNotEmpty == true
      ? widget.suggestion!.trim()
      : null;

  void _acceptSuggestion() {
    final text = _suggestion;
    if (text == null) return;
    setDraftText(text);
    widget.onDismissSuggestion?.call();
    requestComposerFocus();
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    final enter =
        event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter;
    if (!_controller.value.composing.isCollapsed) {
      // The input method owns confirmation, cancellation and candidate keys.
      return KeyEventResult.skipRemainingHandlers;
    }
    if (_dictation != null) {
      if (event.logicalKey == LogicalKeyboardKey.escape) {
        if (event is KeyDownEvent) setState(_cancelDictation);
        return KeyEventResult.handled;
      }
      if (enter) {
        if (event is KeyDownEvent) unawaited(_toggleDictation());
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (_completionKey(event)) return KeyEventResult.handled;
    final keys = HardwareKeyboard.instance;
    if (_suggestion != null &&
        !keys.isMetaPressed &&
        !keys.isShiftPressed &&
        !keys.isControlPressed &&
        !keys.isAltPressed) {
      if (event.logicalKey == LogicalKeyboardKey.tab) {
        if (event is KeyDownEvent) _acceptSuggestion();
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.escape) {
        if (event is KeyDownEvent) widget.onDismissSuggestion?.call();
        return KeyEventResult.handled;
      }
    }
    if (keys.isMetaPressed &&
        event.logicalKey == LogicalKeyboardKey.keyS &&
        !keys.isAltPressed &&
        !keys.isShiftPressed &&
        !keys.isControlPressed &&
        widget.onStash != null) {
      if (event is KeyDownEvent) widget.onStash!();
      return KeyEventResult.handled;
    }
    if (_controller.text.isEmpty && widget.attachments.isEmpty) {
      if (event.logicalKey == LogicalKeyboardKey.arrowUp &&
          !keys.isMetaPressed &&
          !keys.isControlPressed &&
          !keys.isShiftPressed) {
        final take = keys.isAltPressed ? widget.onTakeQueued : widget.onRecall;
        if (take != null) {
          if (event is KeyDownEvent) take();
          return KeyEventResult.handled;
        }
      }
      if (enter && keys.isControlPressed && widget.onRunQueued != null) {
        if (event is KeyDownEvent) widget.onRunQueued!();
        return KeyEventResult.handled;
      }
    }
    if (!enter || keys.isAltPressed) {
      return KeyEventResult.ignored;
    }
    final keyboard = HardwareKeyboard.instance;
    final metaOrCtrl = keyboard.isMetaPressed || keyboard.isControlPressed;
    if (metaOrCtrl || (!keyboard.isShiftPressed && widget.sendWithEnter)) {
      final opposite =
          keyboard.isMetaPressed &&
          (widget.sendWithEnter || keyboard.isShiftPressed);
      if (event is KeyDownEvent) {
        if (widget.questionMode) {
          _triggerSend();
        } else if (_canSteer && widget.preferSteer != opposite) {
          widget.onSteer!();
        } else {
          _triggerSend();
        }
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final isDark = context.isDarkTheme;
    final enabled = widget.conversationId != null;
    final topPanel = widget.topPanel;
    final bar = topPanel == null ? widget.topBar : null;
    final barHeight = bar?.preferredSize.height ?? 0;
    final showModelSelector =
        widget.onModelChanged != null || widget.onCustomModel != null;

    final borderColor = _focused
        ? (widget.questionMode
              ? palette.brandPrimary.withValues(alpha: isDark ? 0.72 : 0.65)
              : palette.borderStrong.withValues(alpha: isDark ? 0.98 : 0.86))
        : _hovered
        ? palette.borderStrong.withValues(alpha: isDark ? 0.65 : 0.85)
        : widget.questionMode
        ? palette.brandPrimary.withValues(alpha: isDark ? 0.42 : 0.36)
        : palette.borderSubtle;

    final composerSurface = ChatComposerSurface(
      key: const ValueKey('chat-minimal-composer'),
      expanded: true,
      expandedRadius: 19,
      borderColor: borderColor,
      duration: Duration.zero,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.attachments.isNotEmpty) _buildAttachmentsStrip(),
          if (_dictation != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 7, 8, 0),
              child: Row(
                children: [
                  Icon(
                    LucideIcons.audioLines,
                    size: 16,
                    color: palette.brandPrimary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _preview.isEmpty ? '本机听写 · 再按麦克风或回车完成' : _preview,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        color: palette.textSecondary,
                      ),
                    ),
                  ),
                  DesktopToolbarIconButton(
                    key: const ValueKey('desktop-dictation-cancel'),
                    icon: LucideIcons.x,
                    tooltip: '取消听写 (Esc)',
                    onPressed: () => setState(_cancelDictation),
                  ),
                ],
              ),
            ),
          LayoutBuilder(
            builder: (context, box) => ComposerPaste(
              conversationId: widget.conversationId,
              focus: _focusNode,
              controller: _controller,
              onImages: _dictation == null && !widget.questionMode
                  ? widget.onPasteImages
                  : null,
              child: _buildEditor(
                context,
                palette,
                enabled,
                compact: box.maxWidth < 328,
              ),
            ),
          ),
          _buildBottomToolbar(
            context,
            palette: palette,
            enabled: enabled,
            showModelSelector: showModelSelector,
          ),
        ],
      ),
    );

    final Widget body;
    if (topPanel != null) {
      body = _DockedComposerStack(
        overlap: 14,
        tray: DecoratedBox(
          decoration: BoxDecoration(
            color: palette.surfaceSecondary,
            border: Border.all(
              color: widget.questionMode
                  ? palette.brandPrimary.withValues(alpha: isDark ? 0.42 : 0.36)
                  : palette.borderSubtle,
            ),
            borderRadius: const BorderRadius.vertical(top: Radius.circular(15)),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(6, 4, 6, 18),
            child: topPanel,
          ),
        ),
        composer: composerSurface,
      );
    } else {
      body = Stack(
        children: [
          if (bar != null)
            Positioned(
              top: 0,
              left: 12,
              right: 12,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: palette.surfaceSecondary,
                  border: Border.all(color: palette.borderSubtle),
                  borderRadius: const BorderRadius.vertical(
                    top: Radius.circular(15),
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(6, 2, 6, 17),
                  child: SizedBox(height: barHeight, child: bar),
                ),
              ),
            ),
          Padding(
            padding: EdgeInsets.only(top: bar == null ? 0 : barHeight + 4),
            child: composerSurface,
          ),
        ],
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 14),
      child: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: widget.maxWidth),
          child: OverlayPortal(
            controller: _portal,
            overlayChildBuilder: _completionOverlay,
            child: CompositedTransformTarget(
              link: _link,
              key: _anchor,
              child: MouseRegion(
                onEnter: (_) => setState(() => _hovered = true),
                onExit: (_) => setState(() => _hovered = false),
                child: Focus(
                  canRequestFocus: false,
                  onKeyEvent: _handleKeyEvent,
                  child: TextFieldTapRegion(child: body),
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
            for (final (i, item) in widget.attachments.indexed) ...[
              if (i > 0) const SizedBox(width: 6),
              _AttachmentChip(
                attachment: item,
                onRemove: () => widget.onRemoveAttachment(item.path),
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
    bool enabled, {
    required bool compact,
  }) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      excludeFromSemantics: true,
      onTap: enabled ? _focusNode.requestFocus : null,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(15, 14, 15, 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: TextField(
                key: const ValueKey('desktop-composer-field'),
                controller: _controller,
                focusNode: _focusNode,
                enabled: enabled,
                readOnly: _dictation != null,
                minLines: 2,
                maxLines: 7,
                textAlignVertical: TextAlignVertical.top,
                keyboardType: TextInputType.multiline,
                textInputAction: TextInputAction.newline,
                style: TextStyle(
                  fontSize: widget.fontSize,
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
                  hintMaxLines: 1,
                  hintText:
                      widget.customHintBuilder?.call(compact) ??
                      _suggestion ??
                      (widget.busy && widget.queueEnabled
                          ? widget.preferSteer &&
                                    widget.onSteer != null &&
                                    widget.attachments.isEmpty
                                ? '补充到当前任务…'
                                : compact
                                ? '追加到队列…'
                                : '追加消息，当前任务结束后发送…'
                          : !enabled
                          ? '请先新建会话'
                          : compact
                          ? '输入消息…'
                          : widget.cwd.isEmpty
                          ? '想做些什么？'
                          : '输入消息，@ 引用文件，/ 选择命令…'),
                  hintStyle: TextStyle(
                    fontSize: widget.fontSize,
                    height: 1.45,
                    color: palette.textTertiary,
                  ),
                ),
              ),
            ),
            if (_suggestion != null)
              Padding(
                padding: const EdgeInsets.only(left: 8),
                child: Tooltip(
                  message: '${_suggestion!}\nTab 填入  ·  Esc 忽略',
                  child: InkWell(
                    key: const ValueKey('accept-prompt-suggestion'),
                    onTap: _acceptSuggestion,
                    borderRadius: BorderRadius.circular(5),
                    child: Container(
                      decoration: BoxDecoration(
                        border: Border.all(color: palette.borderSubtle),
                        borderRadius: BorderRadius.circular(5),
                      ),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 3,
                      ),
                      child: Text(
                        'Tab ↹',
                        style: TextStyle(
                          fontSize: 11,
                          height: 1.15,
                          color: palette.textSecondary,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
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
      if (!widget.questionMode)
        DesktopToolbarIconButton(
          key: const ValueKey('desktop-attach-button'),
          icon: LucideIcons.plus,
          tooltip: '添加文件引用',
          size: 28,
          iconSize: 18,
          onPressed: enabled ? widget.onAddAttachments : null,
        ),
      if (!widget.questionMode) ?widget.permissionControl,
      if (!widget.questionMode &&
          widget.onPresetChanged != null &&
          widget.presets.isNotEmpty)
        _buildSelectorChip(
          context: context,
          tooltip: '切换提供商',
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
                      leading: AgentBrandIcon(agentId: preset.id, size: 16),
                      subtitle: preset.id.startsWith('provider-')
                          ? preset.description
                          : preset.shortCommandLabel,
                      selected: preset.id == selected,
                    ),
                ],
                trailingEntries: [
                  if (widget.onProviders != null)
                    const _ChoiceMenuEntry(
                      value: '__providers__',
                      label: '管理模型提供商…',
                      dividerBefore: true,
                    ),
                ],
                onSelected: (id) {
                  if (id == '__providers__') {
                    widget.onProviders?.call();
                    return;
                  }
                  final match = widget.presets
                      .where((p) => p.id == id)
                      .firstOrNull;
                  if (match != null) widget.onPresetChanged?.call(match);
                },
              ),
            );
          },
        ),
      if (!widget.questionMode &&
          widget.modeOptions.isNotEmpty &&
          widget.onModeChanged != null)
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
      if (!widget.questionMode && widget.onBrowseStash != null)
        DesktopToolbarIconButton(
          key: const ValueKey('desktop-stash'),
          icon: LucideIcons.archiveRestore,
          tooltip: '暂存的草稿 (⌘S)',
          size: 28,
          iconSize: 15,
          onPressed: widget.onBrowseStash,
        ),
      if (widget.questionMode)
        Padding(
          padding: const EdgeInsets.only(left: 7),
          child: Text(
            '自定义回答',
            style: TextStyle(
              fontSize: 11.5,
              color: palette.textTertiary,
            ),
          ),
        ),
    ];

    final model = widget.questionMode
        ? null
        : widget.modelControl ??
              (showModelSelector ? _buildModelChip(context) : null);
    final actions = <Widget>[
      if (!widget.questionMode) ?widget.contextControl,
      if (widget.questionMode && widget.busy)
        DesktopToolbarIconButton(
          key: const ValueKey('desktop-question-stop-button'),
          icon: LucideIcons.square,
          tooltip: '停止当前任务',
          size: 28,
          iconSize: 12,
          onPressed: widget.onCancel,
        ),
    ];
    return Padding(
      padding: const EdgeInsets.fromLTRB(7, 2, 8, 8),
      child: LayoutBuilder(
        builder: (context, box) {
          final stacked =
              box.maxWidth <
              (leftItems.length > 2 ? 525 : 366) + actions.length * 30;
          final leading = Wrap(
            spacing: 2,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [...leftItems, if (stacked) ...actions],
          );
          final trailing = Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!stacked) ...actions,
              if (model != null) Flexible(child: model),
              if (desktopDictation != null)
                DesktopToolbarIconButton(
                  key: const ValueKey('desktop-dictation-button'),
                  icon: _dictation == null
                      ? LucideIcons.mic
                      : LucideIcons.audioLines,
                  tooltip: _dictation == null ? '本机听写' : '完成听写',
                  active: _dictation != null,
                  onPressed: enabled && !widget.sending
                      ? () => unawaited(_toggleDictation())
                      : null,
                ),
              const SizedBox(width: 5),
              _buildPrimaryButton(context),
            ],
          );
          if (stacked) {
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                leading,
                const SizedBox(height: 4),
                Align(alignment: Alignment.centerRight, child: trailing),
              ],
            );
          }
          return Row(
            children: [
              Expanded(child: leading),
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: box.maxWidth - (leftItems.length > 2 ? 260 : 120),
                ),
                child: trailing,
              ),
            ],
          );
        },
      ),
    );
  }

  String get _queueShortcut {
    if (!widget.preferSteer) return widget.sendWithEnter ? '↵' : '⌘↵';
    return widget.sendWithEnter ? '⌘↵' : '⇧⌘↵';
  }

  Widget _buildPrimaryButton(BuildContext context) {
    final palette = context.omniPalette;
    final isDark = context.isDarkTheme;
    if (widget.questionMode) {
      final canTap = _canSend;
      final bg = palette.brandPrimary.withValues(
        alpha: canTap ? 1 : (isDark ? .42 : .36),
      );
      final fg = isDark ? palette.surfacePrimary : Colors.white;
      return IconButton(
        key: const ValueKey('desktop-question-submit-button'),
        tooltip: '提交回答',
        onPressed: !canTap ? null : _triggerSend,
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
        icon: const Icon(LucideIcons.arrowUp, size: 15.5),
      );
    }
    final enqueue =
        widget.queueEnabled &&
        (widget.busy || widget.onTakeQueued != null) &&
        _canSend;
    final isStop = widget.busy && !enqueue;
    final (action, icon, tooltip) = isStop
        ? ('stop', LucideIcons.square, '停止 (Esc)')
        : enqueue
        ? (
            'enqueue',
            LucideIcons.listPlus,
            _canSteer ? '追加到队列（$_queueShortcut）' : '追加到队列',
          )
        : ('send', LucideIcons.arrowUp, '发送');
    final canTap = isStop || _canSend;
    final bg = isStop
        ? palette.textPrimary
        : palette.brandPrimary.withValues(
            alpha: canTap ? 1 : (isDark ? .42 : .36),
          );
    final fg = isStop || isDark ? palette.surfacePrimary : Colors.white;

    return IconButton(
      key: ValueKey('desktop-$action-button'),
      tooltip: tooltip,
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
          icon,
          key: ValueKey(action),
          size: isStop
              ? 11
              : enqueue
              ? 17
              : 15.5,
        ),
      ),
    );
  }

  Widget _buildModelChip(BuildContext context) {
    final label = _modelLabel();
    return _composerMenuSource(
      builder: (anchorContext) => _DesktopCompactChipButton(
        key: const ValueKey('desktop-model-selector'),
        tooltip: label == '模型' ? '切换模型' : '切换模型：$label',
        leading: ProviderVendorIcon.model(
          widget.selectedModelId ?? '',
          displayName: label,
          fallbackAgentId: widget.presetId,
          size: 14,
        ),
        label: label,
        maxWidth: 164,
        onTap: () {
          final entries = <_ChoiceMenuEntry>[
            for (final option in widget.modelOptions)
              _ChoiceMenuEntry(
                value: option.id,
                label: option.label,
                leading: ProviderVendorIcon.model(
                  option.id,
                  displayName: option.label,
                  fallbackAgentId: widget.presetId,
                ),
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
    return _composerMenuSource(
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
                  leading: entry.leading,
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
    this.detail,
    this.tooltip,
    this.showChevron = true,
    this.maxWidth = 160,
  });

  final Widget leading;
  final String label;
  final String? detail;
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
                if (widget.detail case final detail?) ...[
                  const SizedBox(width: 5),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 78),
                    child: Text(
                      detail,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: isDark
                            ? const Color(0xffc3a0ff)
                            : const Color(0xff8545d9),
                        fontSize: 12.5,
                        height: 1.15,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ],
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
  final Widget? leading;
  final bool selected;
  final bool dividerBefore;

  const _ChoiceMenuEntry({
    required this.value,
    required this.label,
    this.subtitle,
    this.leading,
    this.selected = false,
    this.dividerBefore = false,
  });
}

class _AttachmentChip extends StatelessWidget {
  final DesktopAttachment attachment;
  final VoidCallback onRemove;
  Key get removeKey => ValueKey('remove-attachment-${attachment.path}');

  const _AttachmentChip({required this.attachment, required this.onRemove});

  String get _sizeLabel {
    final value = attachment.size;
    if (value == null || value < 0) return '';
    if (value < 1024) return '$value B';
    if (value < 1024 * 1024) return '${(value / 1024).toStringAsFixed(1)} KB';
    return '${(value / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    if (attachment.kind == DesktopAttachmentKind.image) {
      return SizedBox.square(
        dimension: 50,
        child: Stack(
          children: [
            Positioned.fill(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(9),
                child: GestureDetector(
                  key: ValueKey('preview-attachment-${attachment.path}'),
                  onTap: () => ImagePreviewOverlay.show(
                    context,
                    source: FileImageSource(attachment.path),
                  ),
                  child: Image(
                    image: ResizeImage(
                      FileImage(File(attachment.path)),
                      width: 150,
                      height: 150,
                      policy: ResizeImagePolicy.fit,
                    ),
                    semanticLabel: attachment.name,
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) => ColoredBox(
                      color: palette.surfaceSecondary,
                      child: Icon(
                        LucideIcons.image,
                        color: palette.textSecondary,
                        size: 18,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              right: 2,
              top: 2,
              child: IconButton(
                key: removeKey,
                tooltip: '移除图片',
                onPressed: onRemove,
                style: IconButton.styleFrom(
                  fixedSize: const Size.square(18),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  padding: EdgeInsets.zero,
                  backgroundColor: Colors.black54,
                  foregroundColor: Colors.white,
                ),
                icon: const Icon(LucideIcons.x, size: 12),
              ),
            ),
          ],
        ),
      );
    }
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
          Icon(LucideIcons.fileText, size: 13, color: palette.textSecondary),
          const SizedBox(width: 5),
          Flexible(
            child: Text(
              attachment.name,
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
              child: Icon(LucideIcons.x, size: 12, color: palette.textTertiary),
            ),
          ),
        ],
      ),
    );
  }
}

class _DockedComposerStack extends MultiChildRenderObjectWidget {
  _DockedComposerStack({
    required this.overlap,
    required Widget tray,
    required Widget composer,
  }) : super(children: <Widget>[tray, composer]);

  final double overlap;

  @override
  _RenderDockedComposerStack createRenderObject(BuildContext context) =>
      _RenderDockedComposerStack(overlap);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderDockedComposerStack renderObject,
  ) {
    renderObject.overlap = overlap;
  }
}

class _DockedComposerParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderDockedComposerStack extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _DockedComposerParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _DockedComposerParentData> {
  _RenderDockedComposerStack(this._overlap);

  double _overlap;
  set overlap(double value) {
    if (_overlap == value) return;
    _overlap = value;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _DockedComposerParentData) {
      child.parentData = _DockedComposerParentData();
    }
  }

  @override
  void performLayout() {
    final tray = firstChild!;
    final composer = childAfter(tray)!;
    final maxW = constraints.maxWidth;
    final trayW = math.max(0.0, maxW - 24.0);
    tray.layout(
      BoxConstraints(minWidth: trayW, maxWidth: trayW),
      parentUsesSize: true,
    );
    composer.layout(
      BoxConstraints(minWidth: maxW, maxWidth: maxW),
      parentUsesSize: true,
    );
    final trayOffset = Offset((maxW - tray.size.width) / 2, 0);
    final composerTop = math.max(0.0, tray.size.height - _overlap);
    (tray.parentData! as _DockedComposerParentData).offset = trayOffset;
    (composer.parentData! as _DockedComposerParentData).offset = Offset(
      0,
      composerTop,
    );
    size = constraints.constrain(
      Size(maxW, composerTop + composer.size.height),
    );
  }

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
}
