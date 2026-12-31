import 'dart:async';

import 'package:flutter/material.dart';
import 'package:ui/services/omnibot_resource_service.dart';
import 'package:ui/theme/theme_context.dart';
import 'package:ui/utils/ui.dart';
import 'package:ui/widgets/image_preview_overlay.dart';
import 'package:ui/widgets/omnibot_markdown_body.dart';
import 'package:ui/widgets/omnibot_resource_widgets.dart';

class WorkspaceInlineFilePreview extends StatefulWidget {
  const WorkspaceInlineFilePreview({
    super.key,
    required this.metadata,
    required this.readText,
    required this.writeText,
    this.onDirtyChanged,
    this.onFeedback,
  });

  final OmnibotResourceMetadata metadata;
  final Future<String> Function() readText;
  final Future<void> Function(String) writeText;
  final ValueChanged<bool>? onDirtyChanged;
  final ValueChanged<String>? onFeedback;

  @override
  State<WorkspaceInlineFilePreview> createState() =>
      WorkspaceInlineFilePreviewState();
}

class WorkspaceInlineFilePreviewState
    extends State<WorkspaceInlineFilePreview> {
  final TextEditingController _editorController = TextEditingController();
  String? _textContent;
  String? _error;
  bool _loadingText = false;
  bool _isEditing = false;
  bool _isSaving = false;
  bool _dirty = false;
  bool get _isDirty => _dirty;
  set _isDirty(bool value) {
    if (_dirty == value) return;
    _dirty = value;
    widget.onDirtyChanged?.call(value);
  }

  int _revision = 0;

  bool get _isTextLike =>
      widget.metadata.previewKind == 'text' ||
      widget.metadata.previewKind == 'code';

  bool get _canEdit =>
      widget.metadata.exists && _isTextLike && _textContent != null;

  bool get _preferMonospace =>
      widget.metadata.previewKind == 'code' ||
      widget.metadata.mimeType == 'application/json' ||
      widget.metadata.mimeType == 'application/xml' ||
      widget.metadata.mimeType == 'application/yaml';

  @override
  void initState() {
    super.initState();
    _editorController.addListener(_handleEditorChanged);
    _loadIfNeeded();
  }

  @override
  void didUpdateWidget(covariant WorkspaceInlineFilePreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.metadata.path != widget.metadata.path ||
        oldWidget.metadata.previewKind != widget.metadata.previewKind) {
      _revision++;
      _textContent = null;
      _loadingText = false;
      _error = null;
      _isEditing = false;
      _isSaving = false;
      _isDirty = false;
      _editorController.clear();
      _loadIfNeeded();
    }
  }

  @override
  void dispose() {
    _editorController
      ..removeListener(_handleEditorChanged)
      ..dispose();
    super.dispose();
  }

  void _handleEditorChanged() {
    if (!_isEditing) return;
    final nextDirty = _editorController.text != (_textContent ?? '');
    if (nextDirty == _isDirty || !mounted) return;
    setState(() {
      _isDirty = nextDirty;
    });
  }

  Future<void> _loadIfNeeded() async {
    if (!_isTextLike || !widget.metadata.exists) return;
    if (mounted) {
      setState(() {
        _loadingText = true;
      });
    }
    final revision = _revision;
    try {
      final text = await widget.readText();
      if (!mounted || revision != _revision) return;
      setState(() {
        _textContent = text;
        _error = null;
        _loadingText = false;
      });
    } catch (error) {
      if (!mounted || revision != _revision) return;
      setState(() {
        _error = '读取失败：$error';
        _loadingText = false;
      });
    }
  }

  Future<bool> confirmDiscardIfNeeded() async {
    if (_isSaving) return false;
    if (!_isEditing || !_isDirty) {
      return true;
    }
    final confirmed = await AppDialog.confirm(
      context,
      title: '放弃修改',
      content: '当前有未保存修改，确认离开吗？',
      cancelText: '继续编辑',
      confirmText: '放弃',
    );
    return confirmed == true;
  }

  void _handleEditPressed() {
    if (!_canEdit) return;
    setState(() {
      _isEditing = true;
      _isDirty = false;
      _editorController.value = TextEditingValue(
        text: _textContent ?? '',
        selection: TextSelection.collapsed(offset: (_textContent ?? '').length),
      );
    });
  }

  Future<void> _handleCancelEditing() async {
    final confirmed = await confirmDiscardIfNeeded();
    if (!confirmed || !mounted) return;
    setState(() {
      _isEditing = false;
      _isDirty = false;
      _editorController.value = TextEditingValue(
        text: _textContent ?? '',
        selection: TextSelection.collapsed(offset: (_textContent ?? '').length),
      );
    });
  }

  Future<void> _handleSaveText() async {
    if (!_canEdit || _isSaving) return;
    setState(() {
      _isSaving = true;
    });
    final revision = _revision;
    try {
      final savedText = _editorController.text;
      await widget.writeText(savedText);
      if (!mounted || revision != _revision) return;
      setState(() {
        _textContent = savedText;
        _isDirty = false;
        _error = null;
        _isEditing = false;
      });
      _report('文件已保存', ToastType.success);
    } catch (error) {
      if (!mounted || revision != _revision) return;
      _report('保存失败：$error', ToastType.error);
    } finally {
      if (mounted && revision == _revision) {
        setState(() {
          _isSaving = false;
        });
      }
    }
  }

  void _report(String message, ToastType type) {
    final feedback = widget.onFeedback;
    if (feedback != null) {
      feedback(message);
    } else {
      showToast(message, type: type);
    }
  }

  Widget _buildInlineResourcePreview(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final preview = OmnibotInlineResourceEmbed(
          metadata: widget.metadata,
          maxWidth: (constraints.maxWidth - 24).clamp(
            0.0,
            constraints.maxWidth,
          ),
          preferredHeight: switch (widget.metadata.previewKind) {
            'pdf' => (constraints.maxHeight - 24).clamp(240.0, 1200.0),
            'html' => (constraints.maxHeight - 24).clamp(280.0, 1200.0),
            _ => null,
          },
        );
        if (widget.metadata.previewKind == 'pdf' ||
            widget.metadata.previewKind == 'html') {
          return Padding(
            padding: const EdgeInsets.all(12),
            child: Center(child: preview),
          );
        }
        return SingleChildScrollView(
          padding: const EdgeInsets.all(12),
          child: Center(child: preview),
        );
      },
    );
  }

  Widget _buildEditor() {
    final english = Localizations.localeOf(context).languageCode == 'en';
    final statusText = _isDirty
        ? (english ? 'Editing with unsaved changes' : '编辑中，存在未保存修改')
        : (english
              ? 'Editing. Save will write back to workspace immediately'
              : '编辑中，保存后会立即写回 workspace');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Builder(
          builder: (context) {
            final palette = context.omniPalette;
            return Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              color: palette.surfaceSecondary,
              child: Text(
                statusText,
                style: TextStyle(fontSize: 12, color: palette.textSecondary),
              ),
            );
          },
        ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 88),
            child: TextField(
              controller: _editorController,
              readOnly: _isSaving,
              expands: true,
              minLines: null,
              maxLines: null,
              keyboardType: TextInputType.multiline,
              textAlignVertical: TextAlignVertical.top,
              style: TextStyle(
                fontFamily: _preferMonospace ? 'monospace' : null,
                fontSize: 14,
                height: 1.5,
              ),
              decoration: InputDecoration(
                filled: true,
                fillColor: context.omniPalette.surfacePrimary,
                hintText: Localizations.localeOf(context).languageCode == 'en'
                    ? 'Enter file content'
                    : '输入文件内容',
                alignLabelWithHint: true,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(
                    color: context.omniPalette.accentPrimary,
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildActionButtons() {
    if (!_canEdit) {
      return const SizedBox.shrink();
    }
    return SafeArea(
      minimum: const EdgeInsets.fromLTRB(16, 16, 16, 16),
      child: Align(
        alignment: Alignment.bottomRight,
        child: Wrap(
          alignment: WrapAlignment.end,
          spacing: 10,
          children: [
            if (_isEditing)
              FilledButton.tonalIcon(
                key: const ValueKey('workspace-inline-preview-cancel'),
                onPressed: _isSaving ? null : _handleCancelEditing,
                icon: const Icon(Icons.close_rounded),
                label: Text(
                  Localizations.localeOf(context).languageCode == 'en'
                      ? 'Cancel'
                      : '取消',
                ),
              ),
            FilledButton.icon(
              key: ValueKey(
                _isEditing
                    ? 'workspace-inline-preview-save'
                    : 'workspace-inline-preview-edit',
              ),
              onPressed: _isEditing
                  ? (_isSaving ? null : _handleSaveText)
                  : _handleEditPressed,
              icon: _isEditing
                  ? (_isSaving
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.save_outlined))
                  : const Icon(Icons.edit_outlined),
              label: Text(
                _isEditing
                    ? (Localizations.localeOf(context).languageCode == 'en'
                          ? 'Save'
                          : '保存')
                    : (Localizations.localeOf(context).languageCode == 'en'
                          ? 'Edit'
                          : '编辑'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    if (!widget.metadata.exists) {
      return Center(
        child: Text(
          Localizations.localeOf(context).languageCode == 'en'
              ? 'File does not exist'
              : '文件不存在',
        ),
      );
    }
    if (_error != null) {
      return Center(child: Text(_error!));
    }
    if (_isEditing) {
      return _buildEditor();
    }
    switch (widget.metadata.previewKind) {
      case 'image':
        return OmnibotInteractiveImageView(
          key: const ValueKey('workspace-inline-image-view'),
          source: FileImageSource(widget.metadata.path),
          enableFileShareOnLongPress: true,
          viewportFraction: 1.0,
        );
      case 'audio':
      case 'video':
      case 'pdf':
      case 'html':
      case 'office_word':
      case 'office_sheet':
      case 'office_slide':
        return _buildInlineResourcePreview(context);
      case 'text':
      case 'code':
        if (_loadingText && _textContent == null) {
          return const Center(child: CircularProgressIndicator.adaptive());
        }
        if (_textContent == null) {
          return Center(
            child: Text(
              Localizations.localeOf(context).languageCode == 'en'
                  ? 'No content'
                  : '暂无内容',
            ),
          );
        }
        if (widget.metadata.mimeType == 'text/markdown') {
          return SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 88),
            child: OmnibotMarkdownBody(
              data: _textContent!,
              baseStyle: const TextStyle(fontSize: 14, height: 1.5),
              selectable: true,
            ),
          );
        }
        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 88),
          child: SelectableText(
            _textContent!,
            style: TextStyle(
              fontFamily: _preferMonospace ? 'monospace' : null,
              fontSize: 14,
              height: 1.5,
              color: context.omniPalette.textPrimary,
            ),
          ),
        );
      default:
        return Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.insert_drive_file_outlined, size: 56),
                const SizedBox(height: 12),
                Text(widget.metadata.title, textAlign: TextAlign.center),
                const SizedBox(height: 8),
                Text(
                  widget.metadata.mimeType,
                  style: TextStyle(color: context.omniPalette.textSecondary),
                ),
              ],
            ),
          ),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    return Stack(
      children: [
        Positioned.fill(
          child: Material(
            color: Colors.transparent,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: palette.surfacePrimary.withValues(alpha: 0.76),
              ),
              child: _buildBody(context),
            ),
          ),
        ),
        Positioned.fill(child: _buildActionButtons()),
      ],
    );
  }
}
