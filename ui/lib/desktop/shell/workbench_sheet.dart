import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:ui/theme/theme_context.dart';
import 'package:ui/widgets/omni_glass.dart';
import 'package:ui/widgets/settings_detail_sheet.dart';

/// Desktop sheets use the same glass route, heading and actions as settings.
Future<T?> showWorkbenchSheet<T>(
  BuildContext context,
  WidgetBuilder builder, {
  double width = 640,
}) => showOmniGlassBottomSheet<T>(
  context: context,
  backgroundColor: Colors.transparent,
  elevation: 0,
  isScrollControlled: true,
  useSafeArea: true,
  showDragHandle: false,
  constraints: BoxConstraints(maxWidth: width),
  builder: builder,
);

class WorkbenchSheet extends StatelessWidget {
  const WorkbenchSheet({
    super.key,
    required this.title,
    required this.child,
    this.subtitle,
    this.height = 460,
    this.actions = const [],
    this.error,
    this.busy = false,
  });
  final String title;
  final String? subtitle;
  final String? error;
  final double height;
  final List<Widget> actions;
  final Widget child;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final available = MediaQuery.sizeOf(context).height;
    return SettingsDetailSheet(
      title: title,
      subtitle: subtitle,
      avoidKeyboard: true,
      headerAction: IconButton(
        tooltip: '关闭',
        onPressed: busy ? null : () => Navigator.of(context).pop(),
        icon: const Icon(LucideIcons.x, size: 18),
      ),
      body: SizedBox(
        height: (available - 210).clamp(100.0, height),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(child: child),
            if (busy) const LinearProgressIndicator(minHeight: 2),
            if (error != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: SelectableText(
                  error!,
                  maxLines: 3,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.error,
                    fontSize: 12.5,
                  ),
                ),
              ),
          ],
        ),
      ),
      actions: actions,
    );
  }
}

class WorkbenchField extends StatelessWidget {
  const WorkbenchField(
    this.controller,
    this.label, {
    super.key,
    this.hint,
    this.lines = 1,
    this.obscure = false,
    this.autofocus = false,
    this.onChanged,
    this.suffix,
    this.enabled = true,
  });
  final TextEditingController controller;
  final String label;
  final String? hint;
  final int lines;
  final bool obscure;
  final bool autofocus;
  final bool enabled;
  final ValueChanged<String>? onChanged;
  final Widget? suffix;

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    return Padding(
      padding: const EdgeInsets.only(top: 10, bottom: 6),
      child: TextField(
        controller: controller,
        autofocus: autofocus,
        maxLines: lines,
        minLines: lines == 1 ? 1 : 2,
        enabled: enabled,
        onChanged: onChanged,
        obscureText: obscure,
        enableSuggestions: false,
        autocorrect: false,
        smartQuotesType: SmartQuotesType.disabled,
        smartDashesType: SmartDashesType.disabled,
        style: TextStyle(
          fontSize: 13.5,
          color: palette.textPrimary,
          height: 1.42,
        ),
        decoration: InputDecoration(
          labelText: label,
          hintText: hint,
          suffixIcon: suffix,
          labelStyle: TextStyle(fontSize: 13, color: palette.textSecondary),
          hintStyle: TextStyle(fontSize: 13, color: palette.textTertiary),
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 12,
            vertical: 13,
          ),
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide(color: palette.borderSubtle),
          ),
          isDense: true,
          filled: false,
        ),
      ),
    );
  }
}

String workbenchError(Object error) => error
    .toString()
    .replaceFirst(
      RegExp(r'^(?:Bad state|Exception|FormatException|StateError):\s*'),
      '',
    )
    .trim();

Future<bool> confirmWorkbenchAction(
  BuildContext context, {
  required String title,
  required String message,
  required String action,
  bool destructive = false,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          title,
          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
        ),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 490, maxHeight: 280),
          child: SingleChildScrollView(
            child: SelectableText(
              message,
              style: const TextStyle(fontSize: 13.5, height: 1.5),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            style: destructive
                ? TextButton.styleFrom(
                    foregroundColor: Theme.of(context).colorScheme.error,
                  )
                : null,
            child: Text(action),
          ),
        ],
      ),
    ) ??
    false;

Future<String?> editWorkbenchText(
  BuildContext context, {
  required String title,
  String initial = '',
  String? hint,
  String action = '保存',
  int lines = 1,
}) async {
  return showDialog<String>(
    context: context,
    builder: (_) => _EditTextDialog(
      title: title,
      initial: initial,
      hint: hint,
      lines: lines,
      action: action,
    ),
  );
}

class _EditTextDialog extends StatefulWidget {
  const _EditTextDialog({
    required this.title,
    required this.initial,
    this.hint,
    required this.lines,
    required this.action,
  });
  final String title;
  final String initial;
  final String? hint;
  final int lines;
  final String action;
  @override
  State<_EditTextDialog> createState() => _EditTextDialogState();
}

class _EditTextDialogState extends State<_EditTextDialog> {
  late final value = TextEditingController(text: widget.initial);
  @override
  void dispose() {
    value.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(
      widget.title,
      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
    ),
    content: SizedBox(
      width: 440,
      child: WorkbenchField(
        value,
        widget.hint ?? widget.title,
        lines: widget.lines,
        autofocus: true,
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      TextButton(
        onPressed: () => Navigator.pop(context, value.text.trim()),
        child: Text(widget.action),
      ),
    ],
  );
}
