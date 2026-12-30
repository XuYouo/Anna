import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:ui/desktop/runtime/desktop_runtime.dart';
import 'package:ui/desktop/shell/workbench_sheet.dart';
import 'package:ui/theme/theme_context.dart';
import 'package:ui/widgets/settings_ui.dart';

class DesktopQuestionBar extends StatelessWidget {
  const DesktopQuestionBar({
    super.key,
    required this.runtime,
    required this.conversationId,
    required this.request,
  });
  final DesktopRuntime runtime;
  final String conversationId;
  final DesktopPermissionRequest request;

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 4, 18, 6),
      child: Material(
        color: palette.surfaceSecondary,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          key: const ValueKey('answer-agent'),
          borderRadius: BorderRadius.circular(14),
          onTap: () => showWorkbenchSheet<void>(
            context,
            (_) => _QuestionSheet(
              request: request,
              runtime: runtime,
              conversationId: conversationId,
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Icon(
                  LucideIcons.messageCircleQuestionMark,
                  color: palette.accentPrimary,
                  size: 17,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    request.question!.message,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13, color: palette.textPrimary),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '回答',
                  style: TextStyle(fontSize: 13, color: palette.accentPrimary),
                ),
                Icon(
                  LucideIcons.chevronRight,
                  size: 14,
                  color: palette.accentPrimary,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _QuestionSheet extends StatefulWidget {
  const _QuestionSheet({
    required this.request,
    required this.runtime,
    required this.conversationId,
  });
  final DesktopPermissionRequest request;
  final DesktopRuntime runtime;
  final String conversationId;
  @override
  State<_QuestionSheet> createState() => _QuestionSheetState();
}

class _QuestionSheetState extends State<_QuestionSheet> {
  final values = <String, dynamic>{};
  final text = <String, TextEditingController>{};
  String? error;
  bool submitted = false;
  DesktopQuestion get question => widget.request.question!;
  bool get current =>
      widget.runtime
          .lookup(widget.conversationId)
          ?.pendingPermissions
          .contains(widget.request) ==
      true;

  @override
  void initState() {
    super.initState();
    for (final field in question.fields) {
      if (field.type == 'array') {
        final initial = field.initial;
        values[field.name] = initial is List
            ? initial.whereType<String>().toList()
            : <String>[];
      } else if (field.type == 'boolean') {
        values[field.name] = field.initial == true;
      } else if (field.choices.isNotEmpty) {
        if (field.choices.containsKey(field.initial)) {
          values[field.name] = field.initial;
        }
      } else {
        text[field.name] = TextEditingController(
          text: field.initial?.toString(),
        );
      }
    }
    widget.runtime.addListener(_observe);
  }

  void _observe() {
    if (!submitted && mounted && !current) {
      setState(() => error = '问题已结束');
      if (ModalRoute.of(context)?.isCurrent == true) Navigator.pop(context);
    }
  }

  @override
  void dispose() {
    widget.runtime.removeListener(_observe);
    for (final input in text.values) {
      input.dispose();
    }
    super.dispose();
  }

  void _submit(bool accept) {
    if (!current || submitted) return;
    submitted = true;
    try {
      widget.runtime.answerQuestion(
        widget.conversationId,
        widget.request,
        declined: !accept,
        content: accept
            ? {...values, for (final e in text.entries) e.key: e.value.text}
            : null,
      );
      Navigator.pop(context);
    } catch (e) {
      submitted = false;
      setState(() => error = workbenchError(e));
    }
  }

  Widget _field(DesktopQuestionField field) {
    final id = field.name;
    final title = '${field.title}${field.required ? ' *' : ''}';
    final value = values[id];
    if (field.type == 'boolean') {
      void toggle(bool next) => setState(() => values[id] = next);
      return OmniSettingsTile(
        title: title,
        subtitle: field.description,
        translateText: false,
        trailing: OmniSettingsSwitch(
          compact: true,
          value: value == true,
          onToggle: toggle,
        ),
        onTap: () => toggle(value != true),
      );
    }
    if (field.choices.isEmpty) {
      return WorkbenchField(
        text[id]!,
        title,
        key: ValueKey('agent-answer-$id'),
        hint: field.description,
        lines: field.type == 'string' ? 3 : 1,
      );
    }
    final multi = field.type == 'array';
    final selected = multi
        ? (value as List<String>)
        : [if (value is String) value];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          title,
          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
        ),
        if (field.description?.isNotEmpty == true)
          Text(
            field.description!,
            style: TextStyle(
              fontSize: 12,
              color: context.omniPalette.textSecondary,
            ),
          ),
        const SizedBox(height: 5),
        Wrap(
          spacing: 6,
          runSpacing: 3,
          children: [
            for (final choice in field.choices.entries)
              ChoiceChip(
                key: ValueKey('answer-$id-${choice.key}'),
                label: Text(choice.value),
                selected: selected.contains(choice.key),
                onSelected: (active) => setState(() {
                  if (multi) {
                    values[id] = active
                        ? [...selected, choice.key]
                        : selected.where((v) => v != choice.key).toList();
                  } else {
                    values[id] = active ? choice.key : null;
                  }
                }),
              ),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => WorkbenchSheet(
    title: '回答智能体',
    height: 415,
    subtitle: '回答将发给当前智能体，请勿填写密码、密钥或验证码。',
    error: error,
    actions: [
      FilledButton(
        key: const ValueKey('submit-agent-answer'),
        onPressed: current ? () => _submit(true) : null,
        child: const Text('提交回答'),
      ),
      TextButton(
        onPressed: current ? () => _submit(false) : null,
        child: const Text('拒绝回答'),
      ),
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('稍后处理'),
      ),
    ],
    child: ListView(
      children: [
        SelectableText(
          question.message,
          style: TextStyle(
            fontSize: 15,
            height: 1.45,
            color: context.omniPalette.textPrimary,
          ),
        ),
        for (final field in question.fields)
          Padding(
            padding: const EdgeInsets.only(top: 16),
            child: _field(field),
          ),
      ],
    ),
  );
}
