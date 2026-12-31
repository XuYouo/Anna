import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ui/desktop/desktop_host_channel.dart';
import 'package:ui/desktop/desktop_models.dart';
import 'package:ui/desktop/shell/desktop_notifications.dart';

/// Both the Edit menu and the keyboard use the focused field's paste action.
class ComposerPaste extends StatelessWidget {
  const ComposerPaste({
    super.key,
    required this.conversationId,
    required this.focus,
    required this.controller,
    required this.onImages,
    required this.child,
  });

  final String? conversationId;
  final FocusNode focus;
  final TextEditingController controller;
  final ValueChanged<List<DesktopAttachment>>? onImages;
  final Widget child;

  bool get _canPaste =>
      conversationId != null &&
      onImages != null &&
      focus.hasPrimaryFocus &&
      controller.value.composing.isCollapsed;

  static bool pasteFromMenu() {
    final context = FocusManager.instance.primaryFocus?.context;
    if (context == null ||
        context.findAncestorWidgetOfExactType<ComposerPaste>()?._canPaste !=
            true) {
      return false;
    }
    Actions.invoke(
      context,
      const PasteTextIntent(SelectionChangedCause.toolbar),
    );
    return true;
  }

  @override
  Widget build(BuildContext context) =>
      Actions(actions: {PasteTextIntent: _PasteImages(context)}, child: child);
}

class _PasteImages extends Action<PasteTextIntent> {
  _PasteImages(this.context);
  final BuildContext context;

  @override
  Future<void> invoke(PasteTextIntent intent) async {
    // callingAction is scoped to the synchronous part of invoke.
    final pasteText = callingAction;
    final target = context.widget as ComposerPaste;
    if (!target._canPaste) {
      pasteText?.invoke(intent);
      return;
    }
    List<String>? paths;
    try {
      paths = await desktopHostChannel.invokeListMethod<String>(
        'readClipboardImages',
      );
    } on MissingPluginException {
      // The host may only support standard text editing.
    } on PlatformException {
      if (context.mounted) {
        showDesktopNotification(
          context,
          '无法读取剪贴板图片，请重新复制或选择文件',
          tone: DesktopNotificationTone.error,
        );
      }
      return;
    }
    if (!context.mounted) return;
    final current = context.widget as ComposerPaste;
    if (!current._canPaste ||
        target.conversationId != current.conversationId ||
        ModalRoute.isCurrentOf(context) == false) {
      return;
    }
    final images = (paths ?? const <String>[])
        .where((path) => path.startsWith('/'))
        .toSet()
        .map(DesktopAttachment.fromPath)
        .where((item) => item.kind == DesktopAttachmentKind.image)
        .toList();
    if (images.isEmpty) {
      pasteText?.invoke(intent);
    } else {
      current.onImages!(images);
    }
  }
}
