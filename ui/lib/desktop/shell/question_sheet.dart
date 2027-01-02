import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:ui/desktop/runtime/desktop_runtime.dart';
import 'package:ui/desktop/shell/workbench_sheet.dart';
import 'package:ui/theme/theme_context.dart';
import 'package:ui/widgets/settings_ui.dart';

/// Holds per-request interactive state for an active ACP `elicitation/create`
/// question docked above the desktop composer. Values stay isolated from the
/// conversation's normal chat draft.
class DesktopQuestionDraftState {
  DesktopQuestionDraftState(this.question) {
    for (final field in question.fields) {
      if (field.type == 'array') {
        final initial = field.initial;
        values[field.name] = initial is List
            ? initial.whereType<String>().toList()
            : <String>[];
      } else if (field.type == 'boolean') {
        if (field.initial is bool) {
          values[field.name] = field.initial;
        }
      } else if (field.choices.isNotEmpty) {
        if (field.choices.containsKey(field.initial)) {
          values[field.name] = field.initial;
        }
      } else if (field.initial != null) {
        texts[field.name] = field.initial.toString();
      }
    }
  }

  final DesktopQuestion question;
  final Map<String, dynamic> values = <String, dynamic>{};
  final Map<String, String> texts = <String, String>{};
  int stepIndex = 0;
  String? error;
  bool submitting = false;

  bool get isMultiField => question.fields.length > 1;
  bool get isLastStep =>
      question.fields.isEmpty || stepIndex >= question.fields.length - 1;

  DesktopQuestionField? get activeField => question.fields.isEmpty
      ? null
      : question.fields[stepIndex.clamp(0, question.fields.length - 1)];

  String get activeComposerText {
    final field = activeField;
    if (field == null) return '';
    return texts[field.name] ?? '';
  }

  void setStep(int index) {
    if (question.fields.isEmpty) return;
    stepIndex = index.clamp(0, question.fields.length - 1);
    error = null;
  }

  void setActiveComposerText(String text) {
    final field = activeField;
    if (field == null) return;
    texts[field.name] = text;
    error = null;
    if (text.trim().isNotEmpty) {
      if (field.type == 'string' && field.choices.isNotEmpty) {
        values.remove(field.name);
      } else if (field.type == 'boolean') {
        values.remove(field.name);
      }
    }
  }

  void clearActiveComposerText() {
    final field = activeField;
    if (field == null) return;
    texts.remove(field.name);
    error = null;
  }

  void selectSingleChoice(DesktopQuestionField field, String choiceKey) {
    values[field.name] = choiceKey;
    texts.remove(field.name);
    error = null;
  }

  void selectBoolean(DesktopQuestionField field, bool value) {
    values[field.name] = value;
    texts.remove(field.name);
    error = null;
  }

  void toggleMultiChoice(DesktopQuestionField field, String choiceKey) {
    final current = List<String>.from(
      (values[field.name] as List?) ?? const <String>[],
    );
    if (current.contains(choiceKey)) {
      current.remove(choiceKey);
    } else {
      current.add(choiceKey);
    }
    values[field.name] = current;
    error = null;
  }

  bool isFieldFilled(DesktopQuestionField field) {
    final customText = texts[field.name]?.trim() ?? '';
    switch (field.type) {
      case 'boolean':
        return values[field.name] is bool || customText.isNotEmpty;
      case 'array':
        final selected = values[field.name] as List?;
        return (selected != null && selected.isNotEmpty) ||
            customText.isNotEmpty;
      case 'string':
        if (field.choices.isNotEmpty) {
          return values[field.name] is String || customText.isNotEmpty;
        }
        return customText.isNotEmpty;
      default:
        return customText.isNotEmpty;
    }
  }

  bool get hasAnyInput =>
      question.fields.isEmpty || question.fields.any(isFieldFilled);

  bool get allRequiredFilled =>
      question.fields.every((field) => !field.required || isFieldFilled(field));

  bool get canSubmitFromComposer {
    if (submitting) return false;
    final field = activeField;
    if (field == null) return true;
    if (activeComposerText.trim().isNotEmpty) return true;
    if (isMultiField && !isLastStep) {
      return isFieldFilled(field) || !field.required || allRequiredFilled;
    }
    return hasAnyInput || allRequiredFilled;
  }

  int? nextUnfilledStepIndex({int after = -1}) {
    final total = question.fields.length;
    if (total <= 1) return null;
    for (var offset = 1; offset <= total; offset++) {
      final index = (after + offset) % total;
      if (index == after) continue;
      if (question.fields[index].required &&
          !isFieldFilled(question.fields[index])) {
        return index;
      }
    }
    for (var i = after + 1; i < total; i++) {
      if (!isFieldFilled(question.fields[i])) return i;
    }
    return null;
  }

  String composerHint({required bool sendWithEnter, required bool compact}) {
    final keyHint = sendWithEnter ? 'Enter' : '⌘Enter';
    final actionVerb = isMultiField && !isLastStep ? '继续' : '提交';
    final field = activeField;
    if (field == null) {
      return compact ? '按 $keyHint 确认…' : '按 $keyHint 确认，或点击上方跳过…';
    }
    if (field.type == 'boolean') {
      return compact
          ? '输入 是 / 否…'
          : '点击上方「是 / 否」，或输入 是 / 否 按 $keyHint $actionVerb…';
    }
    if (field.type == 'array') {
      return compact
          ? '补充自定义回答…'
          : '可多选上方选项，或输入自定义回答按 $keyHint $actionVerb…';
    }
    if (field.type == 'string' && field.choices.isNotEmpty) {
      return compact
          ? '输入自定义回答…'
          : '点击上方选项，或输入自定义回答按 $keyHint $actionVerb…';
    }
    if (field.type == 'integer' || field.type == 'number') {
      final range = _rangeHint(field);
      return compact
          ? '输入数字$range…'
          : '输入「${field.title}」$range，按 $keyHint $actionVerb…';
    }
    final label = field.title.trim();
    if (label.isEmpty || label == field.name) {
      return compact
          ? '输入自定义回答…'
          : '输入你的回答，按 $keyHint $actionVerb…';
    }
    return compact
        ? '输入「$label」…'
        : '输入「$label」的回答，按 $keyHint $actionVerb…';
  }

  static String _rangeHint(DesktopQuestionField field) {
    final min = field.schema['minimum'];
    final max = field.schema['maximum'];
    if (min is num && max is num) return ' ($min–$max)';
    if (min is num) return ' (≥$min)';
    if (max is num) return ' (≤$max)';
    return '';
  }

  static bool? parseBooleanText(String raw) {
    final normalized = raw.trim().toLowerCase();
    if (normalized.isEmpty) return null;
    const yes = {
      '是',
      '好',
      '好的',
      '确认',
      '继续',
      '同意',
      '要',
      '可以',
      'yes',
      'y',
      'true',
      '1',
      'ok',
    };
    const no = {
      '否',
      '不',
      '不要',
      '不用',
      '取消',
      '拒绝',
      '算了',
      'no',
      'n',
      'false',
      '0',
    };
    if (yes.contains(normalized)) return true;
    if (no.contains(normalized)) return false;
    return null;
  }

  /// Builds the ACP `content` payload and validates all fields. On validation
  /// failure, moves [stepIndex] to the offending field, sets [error], and
  /// returns `null`.
  Map<String, dynamic>? buildValidatedContent() {
    final raw = <String, dynamic>{};
    for (var i = 0; i < question.fields.length; i++) {
      final field = question.fields[i];
      final text = texts[field.name] ?? '';
      final trimmed = text.trim();
      try {
        switch (field.type) {
          case 'boolean':
            if (values[field.name] is bool) {
              raw[field.name] = values[field.name];
            } else if (trimmed.isNotEmpty) {
              final parsed = parseBooleanText(trimmed);
              if (parsed == null) {
                throw FormatException('「${field.title}」请选择或输入「是」/「否」');
              }
              raw[field.name] = parsed;
            }
          case 'array':
            final selected = List<String>.from(
              (values[field.name] as List?) ?? const <String>[],
            );
            if (trimmed.isNotEmpty) {
              final matched = _matchChoiceKey(field, trimmed) ?? trimmed;
              if (!selected.contains(matched)) selected.add(matched);
            }
            raw[field.name] = selected;
          case 'string':
            if (field.choices.isNotEmpty) {
              if (trimmed.isNotEmpty) {
                raw[field.name] = _matchChoiceKey(field, trimmed) ?? trimmed;
              } else if (values[field.name] is String) {
                raw[field.name] = values[field.name];
              }
            } else {
              raw[field.name] = text;
            }
          case 'integer':
          case 'number':
            raw[field.name] = trimmed;
        }
        field.read(raw[field.name], allowCustomChoices: true);
      } on FormatException catch (e) {
        stepIndex = i;
        error = e.message;
        return null;
      }
    }
    try {
      final validated = question.validate(raw, allowCustomChoices: true);
      error = null;
      return validated;
    } on FormatException catch (e) {
      error = e.message;
      return null;
    }
  }

  static String? _matchChoiceKey(DesktopQuestionField field, String trimmed) {
    if (field.choices.containsKey(trimmed)) return trimmed;
    for (final entry in field.choices.entries) {
      if (entry.value.trim() == trimmed) return entry.key;
    }
    return null;
  }
}

/// Docked top panel shown directly above `DesktopComposer` whenever the running
/// Agent (or one of its subagents) asks the user a structured question.
class DesktopQuestionComposerPanel extends StatelessWidget {
  const DesktopQuestionComposerPanel({
    super.key,
    required this.question,
    required this.state,
    required this.onSelectSingleChoice,
    required this.onSelectBoolean,
    required this.onToggleMultiChoice,
    required this.onSelectStep,
    required this.onClearCustomText,
    required this.onSubmit,
    required this.onDecline,
    this.sourceTitle,
    this.onOpenSource,
    this.questionIndex = 0,
    this.totalQuestions = 1,
    this.onPreviousQuestion,
    this.onNextQuestion,
    this.queuedCount = 0,
  });

  final DesktopQuestion question;
  final DesktopQuestionDraftState state;
  final void Function(DesktopQuestionField field, String choiceKey)
  onSelectSingleChoice;
  final void Function(DesktopQuestionField field, bool value) onSelectBoolean;
  final void Function(DesktopQuestionField field, String choiceKey)
  onToggleMultiChoice;
  final ValueChanged<int> onSelectStep;
  final VoidCallback onClearCustomText;
  final VoidCallback onSubmit;
  final VoidCallback onDecline;
  final String? sourceTitle;
  final VoidCallback? onOpenSource;
  final int questionIndex;
  final int totalQuestions;
  final VoidCallback? onPreviousQuestion;
  final VoidCallback? onNextQuestion;
  final int queuedCount;

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final isDark = context.isDarkTheme;
    final field = state.activeField;
    final showFooter =
        state.isMultiField ||
        field == null ||
        field.type == 'array' ||
        (field.type != 'boolean' && field.choices.isEmpty);

    return Padding(
      key: const ValueKey('desktop-question-panel'),
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 2),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildHeader(context),
          const SizedBox(height: 6),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 84),
            child: SingleChildScrollView(
              primary: false,
              child: SelectableText(
                question.message,
                key: const ValueKey('question-panel-message'),
                style: TextStyle(
                  fontSize: 13.5,
                  height: 1.4,
                  fontWeight: FontWeight.w500,
                  color: palette.textPrimary,
                ),
              ),
            ),
          ),
          if (state.isMultiField) ...[
            const SizedBox(height: 8),
            _buildStepper(context),
          ],
          if (field != null) ...[
            const SizedBox(height: 8),
            _buildFieldBody(context, field, isDark: isDark),
          ],
          if (state.error != null) ...[
            const SizedBox(height: 6),
            Row(
              children: [
                Icon(
                  LucideIcons.circleAlert,
                  size: 13.5,
                  color: Theme.of(context).colorScheme.error,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    state.error!,
                    key: const ValueKey('question-panel-error'),
                    style: TextStyle(
                      fontSize: 12,
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              ],
            ),
          ],
          if (showFooter) ...[
            const SizedBox(height: 8),
            _buildFooter(context),
          ],
        ],
      ),
    );
  }

  Widget _buildHeader(BuildContext context) {
    final palette = context.omniPalette;
    final isDark = context.isDarkTheme;
    return Row(
      children: [
        Icon(
          LucideIcons.messageCircleQuestionMark,
          size: 14.5,
          color: palette.brandPrimary,
        ),
        const SizedBox(width: 6),
        Flexible(
          child: sourceTitle != null
              ? InkWell(
                  key: const ValueKey('question-source-link'),
                  borderRadius: BorderRadius.circular(5),
                  onTap: onOpenSource,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 2,
                      vertical: 1,
                    ),
                    child: Text(
                      '来自「$sourceTitle」',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: palette.brandPrimary,
                      ),
                    ),
                  ),
                )
              : Text(
                  '等待回答',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: palette.brandPrimary,
                  ),
                ),
        ),
        if (queuedCount > 0) ...[
          const SizedBox(width: 8),
          Container(
            key: const ValueKey('question-queued-badge'),
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
            decoration: BoxDecoration(
              color: palette.textPrimary.withValues(
                alpha: isDark ? 0.08 : 0.06,
              ),
              borderRadius: BorderRadius.circular(999),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  LucideIcons.listEnd,
                  size: 11,
                  color: palette.textSecondary,
                ),
                const SizedBox(width: 4),
                Text(
                  '排队 $queuedCount',
                  style: TextStyle(
                    fontSize: 11,
                    height: 1.1,
                    color: palette.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ],
        const Spacer(),
        if (totalQuestions > 1) ...[
          _CompactQuestionHeaderAction(
            key: const ValueKey('question-prev-button'),
            tooltip: '上一个问题',
            onTap: onPreviousQuestion,
            child: Icon(
              LucideIcons.chevronLeft,
              size: 13.5,
              color: palette.textSecondary,
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text(
              '${questionIndex + 1}/$totalQuestions',
              key: const ValueKey('question-pager-label'),
              style: TextStyle(
                fontSize: 11.5,
                fontFeatures: const [FontFeature.tabularFigures()],
                color: palette.textSecondary,
              ),
            ),
          ),
          _CompactQuestionHeaderAction(
            key: const ValueKey('question-next-button'),
            tooltip: '下一个问题',
            onTap: onNextQuestion,
            child: Icon(
              LucideIcons.chevronRight,
              size: 13.5,
              color: palette.textSecondary,
            ),
          ),
          const SizedBox(width: 4),
        ],
        _CompactQuestionHeaderAction(
          key: const ValueKey('question-decline-button'),
          tooltip: '跳过此提问',
          onTap: state.submitting ? null : onDecline,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '跳过',
                style: TextStyle(
                  fontSize: 11.5,
                  color: palette.textSecondary,
                ),
              ),
              const SizedBox(width: 2),
              Icon(LucideIcons.x, size: 12.5, color: palette.textTertiary),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildStepper(BuildContext context) {
    final palette = context.omniPalette;
    final isDark = context.isDarkTheme;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      primary: false,
      child: Row(
        children: [
          for (var i = 0; i < question.fields.length; i++) ...[
            if (i > 0) const SizedBox(width: 6),
            Builder(
              builder: (context) {
                final field = question.fields[i];
                final current = i == state.stepIndex;
                final filled = state.isFieldFilled(field);
                return InkWell(
                  key: ValueKey('question-step-${field.name}'),
                  borderRadius: BorderRadius.circular(8),
                  onTap: () => onSelectStep(i),
                  child: AnimatedContainer(
                    duration: MediaQuery.disableAnimationsOf(context)
                        ? Duration.zero
                        : const Duration(milliseconds: 120),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: current
                          ? palette.brandPrimary.withValues(
                              alpha: isDark ? 0.18 : 0.11,
                            )
                          : palette.surfacePrimary.withValues(
                              alpha: isDark ? 0.65 : 0.78,
                            ),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: current
                            ? palette.brandPrimary.withValues(alpha: 0.6)
                            : palette.borderSubtle.withValues(alpha: 0.8),
                        width: 0.8,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (filled)
                          Icon(
                            LucideIcons.check,
                            size: 12,
                            color: palette.brandPrimary,
                          )
                        else
                          Text(
                            '${i + 1}',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: current
                                  ? palette.brandPrimary
                                  : palette.textTertiary,
                            ),
                          ),
                        const SizedBox(width: 5),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 130),
                          child: Text(
                            '${field.title}${field.required ? ' *' : ''}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: current
                                  ? FontWeight.w600
                                  : FontWeight.w400,
                              color: current
                                  ? palette.textPrimary
                                  : palette.textSecondary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildFieldBody(
    BuildContext context,
    DesktopQuestionField field, {
    required bool isDark,
  }) {
    final palette = context.omniPalette;
    final showFieldTitle =
        state.isMultiField ||
        (field.title.trim().isNotEmpty &&
            field.title.trim() != field.name &&
            field.title.trim() != question.message.trim());
    final description = field.description?.trim() ?? '';
    final customText = state.activeComposerText.trim();

    Widget? fieldHeader;
    if (showFieldTitle || description.isNotEmpty) {
      fieldHeader = Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            if (showFieldTitle)
              Flexible(
                child: Text(
                  '${field.title}${field.required ? ' *' : ''}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: palette.textSecondary,
                  ),
                ),
              ),
            if (showFieldTitle && description.isNotEmpty)
              const SizedBox(width: 8),
            if (description.isNotEmpty)
              Expanded(
                child: Text(
                  description,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: palette.textTertiary,
                  ),
                ),
              ),
          ],
        ),
      );
    }

    if (field.type == 'boolean') {
      final selected = state.values[field.name] as bool?;
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ?fieldHeader,
          Row(
            children: [
              Expanded(
                child: _QuestionOptionRow(
                  key: ValueKey('question-option-${field.name}-true'),
                  indexLabel: '1',
                  label: '是',
                  selected: selected == true,
                  multiSelect: false,
                  instantSubmit: !state.isMultiField,
                  onTap: () => onSelectBoolean(field, true),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _QuestionOptionRow(
                  key: ValueKey('question-option-${field.name}-false'),
                  indexLabel: '2',
                  label: '否',
                  selected: selected == false,
                  multiSelect: false,
                  instantSubmit: !state.isMultiField,
                  onTap: () => onSelectBoolean(field, false),
                ),
              ),
            ],
          ),
        ],
      );
    }

    if (field.choices.isNotEmpty) {
      final multi = field.type == 'array';
      final selectedKeys = multi
          ? List<String>.from(
              (state.values[field.name] as List?) ?? const <String>[],
            )
          : <String>[
              if (state.values[field.name] is String)
                state.values[field.name] as String,
            ];
      final entries = field.choices.entries.toList(growable: false);
      final maxOptionsHeight = math.min(184.0, entries.length * 42.0 + 4);
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ?fieldHeader,
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxOptionsHeight),
            child: SingleChildScrollView(
              primary: false,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < entries.length; i++) ...[
                    if (i > 0) const SizedBox(height: 4),
                    _QuestionOptionRow(
                      key: ValueKey(
                        'question-option-${field.name}-${entries[i].key}',
                      ),
                      indexLabel: '${i + 1}',
                      label: entries[i].value,
                      selected: selectedKeys.contains(entries[i].key),
                      multiSelect: multi,
                      instantSubmit: !multi && !state.isMultiField,
                      onTap: () => multi
                          ? onToggleMultiChoice(field, entries[i].key)
                          : onSelectSingleChoice(field, entries[i].key),
                    ),
                  ],
                ],
              ),
            ),
          ),
          if (customText.isNotEmpty) ...[
            const SizedBox(height: 6),
            Container(
              key: const ValueKey('question-custom-answer-preview'),
              padding: const EdgeInsets.fromLTRB(9, 5, 5, 5),
              decoration: BoxDecoration(
                color: palette.brandPrimary.withValues(
                  alpha: isDark ? 0.14 : 0.08,
                ),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: palette.brandPrimary.withValues(alpha: 0.45),
                  width: 0.8,
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    LucideIcons.penLine,
                    size: 12.5,
                    color: palette.brandPrimary,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      multi ? '附带自定义：$customText' : '自定义回答：$customText',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        color: palette.textPrimary,
                      ),
                    ),
                  ),
                  InkWell(
                    borderRadius: BorderRadius.circular(6),
                    onTap: onClearCustomText,
                    child: Padding(
                      padding: const EdgeInsets.all(2),
                      child: Icon(
                        LucideIcons.x,
                        size: 12.5,
                        color: palette.textTertiary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      );
    }

    // Free-text or numeric field edited directly in the composer below.
    final hintParts = <String>[
      if (field.type == 'integer')
        '整数'
      else if (field.type == 'number')
        '数字'
      else
        '文本回答',
      if (field.schema['minimum'] is num || field.schema['maximum'] is num)
        DesktopQuestionDraftState._rangeHint(field).trim(),
      '请在下方输入框作答',
    ];
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ?fieldHeader,
        Row(
          children: [
            Icon(
              LucideIcons.cornerDownRight,
              size: 13,
              color: palette.textTertiary,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                hintParts.where((s) => s.isNotEmpty).join(' · '),
                style: TextStyle(
                  fontSize: 12,
                  color: palette.textSecondary,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildFooter(BuildContext context) {
    final palette = context.omniPalette;
    return Row(
      children: [
        if (state.isMultiField && state.stepIndex > 0)
          TextButton.icon(
            key: const ValueKey('question-step-prev'),
            onPressed: () => onSelectStep(state.stepIndex - 1),
            style: TextButton.styleFrom(
              minimumSize: const Size(0, 28),
              padding: const EdgeInsets.symmetric(horizontal: 8),
              foregroundColor: palette.textSecondary,
              textStyle: const TextStyle(fontSize: 12),
            ),
            icon: const Icon(LucideIcons.arrowLeft, size: 13),
            label: const Text('上一项'),
          ),
        const Spacer(),
        if (state.isMultiField && !state.isLastStep) ...[
          TextButton(
            key: const ValueKey('question-step-next'),
            onPressed: () => onSelectStep(state.stepIndex + 1),
            style: TextButton.styleFrom(
              minimumSize: const Size(0, 28),
              padding: const EdgeInsets.symmetric(horizontal: 10),
              foregroundColor: palette.textSecondary,
              textStyle: const TextStyle(fontSize: 12),
            ),
            child: const Text('下一项'),
          ),
          const SizedBox(width: 6),
        ],
        FilledButton(
          key: const ValueKey('submit-agent-answer'),
          onPressed: state.submitting ? null : onSubmit,
          style: FilledButton.styleFrom(
            backgroundColor: palette.brandPrimary,
            foregroundColor: context.isDarkTheme
                ? palette.surfacePrimary
                : Colors.white,
            minimumSize: const Size(0, 28),
            padding: const EdgeInsets.symmetric(horizontal: 12),
            textStyle: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w500,
            ),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
            ),
          ),
          child: Text(state.submitting ? '提交中…' : '提交回答'),
        ),
      ],
    );
  }
}

class _CompactQuestionHeaderAction extends StatefulWidget {
  const _CompactQuestionHeaderAction({
    super.key,
    required this.tooltip,
    required this.child,
    this.onTap,
  });

  final String tooltip;
  final Widget child;
  final VoidCallback? onTap;

  @override
  State<_CompactQuestionHeaderAction> createState() =>
      _CompactQuestionHeaderActionState();
}

class _CompactQuestionHeaderActionState
    extends State<_CompactQuestionHeaderAction> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final isDark = context.isDarkTheme;
    final enabled = widget.onTap != null;
    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 110),
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
            decoration: BoxDecoration(
              color: enabled && _hovered
                  ? palette.textPrimary.withValues(alpha: isDark ? 0.1 : 0.06)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(6),
            ),
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

class _QuestionOptionRow extends StatefulWidget {
  const _QuestionOptionRow({
    super.key,
    required this.indexLabel,
    required this.label,
    required this.selected,
    required this.multiSelect,
    required this.instantSubmit,
    required this.onTap,
  });

  final String indexLabel;
  final String label;
  final bool selected;
  final bool multiSelect;
  final bool instantSubmit;
  final VoidCallback onTap;

  @override
  State<_QuestionOptionRow> createState() => _QuestionOptionRowState();
}

class _QuestionOptionRowState extends State<_QuestionOptionRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final isDark = context.isDarkTheme;
    final selected = widget.selected;
    final bg = selected
        ? palette.brandPrimary.withValues(alpha: isDark ? 0.16 : 0.10)
        : _hovered
        ? palette.surfacePrimary.withValues(alpha: isDark ? 0.92 : 0.96)
        : palette.surfacePrimary.withValues(alpha: isDark ? 0.56 : 0.72);
    final border = selected
        ? palette.brandPrimary.withValues(alpha: 0.6)
        : _hovered
        ? palette.borderStrong.withValues(alpha: isDark ? 0.75 : 0.85)
        : palette.borderSubtle.withValues(alpha: isDark ? 0.55 : 0.75);

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 110),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(9),
            border: Border.all(color: border, width: selected ? 1.0 : 0.75),
          ),
          child: Row(
            children: [
              if (widget.multiSelect)
                Icon(
                  selected ? LucideIcons.squareCheck : LucideIcons.square,
                  size: 14.5,
                  color: selected ? palette.brandPrimary : palette.textTertiary,
                )
              else
                Container(
                  width: 18,
                  height: 18,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: selected
                        ? palette.brandPrimary
                        : palette.textPrimary.withValues(
                            alpha: isDark ? 0.08 : 0.06,
                          ),
                    borderRadius: BorderRadius.circular(5),
                  ),
                  child: Text(
                    widget.indexLabel,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: selected
                          ? (isDark ? palette.surfacePrimary : Colors.white)
                          : palette.textSecondary,
                    ),
                  ),
                ),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  widget.label,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.3,
                    fontWeight: selected ? FontWeight.w500 : FontWeight.w400,
                    color: palette.textPrimary,
                  ),
                ),
              ),
              if (selected && !widget.multiSelect)
                Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: Icon(
                    LucideIcons.check,
                    size: 14,
                    color: palette.brandPrimary,
                  ),
                )
              else if (_hovered && widget.instantSubmit)
                Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: Icon(
                    LucideIcons.cornerDownLeft,
                    size: 13,
                    color: palette.textTertiary,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Compact fallback launcher used only in read-only subagent views where no
/// interactive composer is mounted.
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
