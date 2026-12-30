import 'package:flutter/widgets.dart';
import 'package:ui/theme/omni_theme_palette.dart';
import 'package:ui/theme/theme_context.dart';

/// All spans together contain exactly the editable source, including delimiters.
/// This keeps IME, selections, completions, undo and clipboard offsets identical.
class ComposerTextController extends TextEditingController {
  ComposerTextController({required super.text, required this.renderMarkdown});

  bool renderMarkdown;

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    if (!renderMarkdown || text.isEmpty || text.length > 65536) {
      return super.buildTextSpan(
        context: context,
        style: style,
        withComposing: withComposing,
      );
    }
    final composition = withComposing && value.isComposingRangeValid
        ? value.composing
        : TextRange.empty;
    return _MarkdownSpans(
      context.omniPalette,
      text,
      selection,
      composition,
    ).build(style);
  }
}

class _MarkdownSpans {
  _MarkdownSpans(this.palette, this.source, this.selection, this.composing);

  final OmniThemePalette palette;
  final String source;
  final TextSelection selection;
  final TextRange composing;
  final spans = <TextSpan>[];
  late final muted = TextStyle(color: palette.textTertiary);
  late final code = TextStyle(
    fontFamily: 'Menlo',
    fontSize: 13,
    backgroundColor: palette.surfaceSecondary,
  );
  static final _prefix = RegExp(r'^ {0,3}(#{1,6}|>|[-+*]|\d{1,9}[.)])([ \t]+)');
  static final _fence = RegExp(r'^ {0,3}(`{3,}|~{3,})(.*)$');
  // Match runs in one pass. Unpaired delimiters and escaped characters keep
  // their literal appearance, even while the user is still typing a pair.
  static final _tokens = RegExp(
    r'\\.|`+|\*+|_+|~{2,}|\[([^\[\]]+)\]\(([^()\s]+)\)',
  );
  static final _word = RegExp(r'[\p{L}\p{N}./\\]', unicode: true);

  TextSpan build(TextStyle? style) {
    String? fence;
    var start = 0;
    for (final line in source.split('\n')) {
      final end = start + line.length;
      final delimiter = _fence.firstMatch(line);
      if (fence != null) {
        if (delimiter != null &&
            delimiter[1]!.startsWith(fence) &&
            delimiter[2]!.trim().isEmpty) {
          fence = null;
          _add(start, end, muted);
        } else {
          _add(start, end, code);
        }
      } else if (delimiter != null) {
        fence = delimiter[1];
        _add(start, end, muted);
      } else {
        _line(line, start);
      }
      if (end < source.length) _add(end, end + 1, null);
      start = end + 1;
    }
    return TextSpan(style: style, children: spans);
  }

  void _line(String line, int start) {
    final prefix = _prefix.firstMatch(line);
    var offset = 0;
    TextStyle? style;
    if (prefix != null) {
      final marker = prefix[1]!;
      offset = prefix.end;
      if (marker.startsWith('#')) {
        style = TextStyle(
          fontWeight: FontWeight.w700,
          fontSize: switch (marker.length) {
            1 => 19,
            2 => 17,
            _ => 15,
          },
        );
        _add(start, start + offset, _marker(start, start + line.length));
      } else {
        _add(
          start,
          start + offset,
          TextStyle(color: palette.brandPrimary, fontWeight: FontWeight.w600),
        );
        if (marker == '>') style = TextStyle(color: palette.textSecondary);
      }
    }
    final body = line.substring(offset);
    start += offset;
    final tokens = _tokens.allMatches(body).toList();
    final open = <String, int>{};
    final pairs = <int, int>{};
    // Find matching backticks first. Delimiters inside a code span cannot
    // close an emphasis run that started outside it.
    final nextTick = <int, int>{};
    for (var i = tokens.length - 1; i >= 0; i--) {
      final token = tokens[i];
      if (body[token.start] != '`') continue;
      final width = token.end - token.start;
      final close = nextTick[width];
      if (close != null) pairs[i] = close;
      nextTick[width] = i;
    }
    for (var i = 0; i < tokens.length; i++) {
      final token = tokens[i];
      final mark = token[0]!;
      if (mark.startsWith(r'\') || token[1] != null) continue;
      if (mark.startsWith('`')) {
        i = pairs[i] ?? i;
        continue;
      }
      if (mark.length > 3 || mark == '~~~') continue;
      final before = token.start == 0 ? '' : body[token.start - 1];
      final after = token.end == body.length ? '' : body[token.end];
      final underscore = mark.startsWith('_');
      final left = open[mark];
      if (left != null &&
          before.trim().isNotEmpty &&
          (!underscore || !_word.hasMatch(after))) {
        pairs[left] = i;
        open.remove(mark);
      } else if (after.trim().isNotEmpty &&
          (!underscore || !_word.hasMatch(before))) {
        open[mark] = i;
      }
    }
    void inline(int from, int to, int first, int last, TextStyle? base) {
      var cursor = from;
      for (var i = first; i < last; i++) {
        final token = tokens[i];
        final left = start + token.start;
        if (token[1] != null) {
          _add(cursor, left, base);
          final labelEnd = left + 1 + token[1]!.length;
          final end = start + token.end;
          final marker = _marker(left, end);
          _add(left, left + 1, marker);
          _add(
            left + 1,
            labelEnd,
            TextStyle(
              color: palette.brandPrimary,
              decoration: TextDecoration.underline,
            ),
          );
          _add(labelEnd, end, marker);
          cursor = end;
          continue;
        }
        final close = pairs[i];
        if (close == null || close >= last) continue;
        final mark = token[0]!;
        final right = start + tokens[close].start;
        final end = start + tokens[close].end;
        final marker = _marker(left, end);
        _add(cursor, left, base);
        _add(left, start + token.end, marker);
        if (mark.startsWith('`')) {
          _add(start + token.end, right, code);
        } else {
          final emphasis = mark == '~~'
              ? const TextStyle(decoration: TextDecoration.lineThrough)
              : TextStyle(
                  fontStyle: mark.length.isOdd ? FontStyle.italic : null,
                  fontWeight: mark.length >= 2 ? FontWeight.w700 : null,
                );
          inline(
            start + token.end,
            right,
            i + 1,
            close,
            base?.merge(emphasis) ?? emphasis,
          );
        }
        _add(right, end, marker);
        cursor = end;
        i = close;
      }
      _add(cursor, to, base);
    }

    inline(start, start + body.length, 0, tokens.length, style);
  }

  TextStyle _marker(int start, int end) {
    if ((selection.start < end && selection.end > start) ||
        (composing.start < end && composing.end > start)) {
      return muted;
    }
    // Retain offsets even when the caret leaves formatted text. Moving back
    // into it restores the editable syntax at the normal font size.
    return const TextStyle(fontSize: 0.01, color: Color(0x00000000));
  }

  void _add(int start, int end, TextStyle? style) {
    if (end <= start) return;
    void append(int a, int b, TextStyle? s) {
      if (a < b) spans.add(TextSpan(text: source.substring(a, b), style: s));
    }

    if (composing.isCollapsed ||
        composing.end <= start ||
        composing.start >= end) {
      append(start, end, style);
      return;
    }
    final a = composing.start.clamp(start, end);
    final b = composing.end.clamp(start, end);
    append(start, a, style);
    append(a, b, const TextStyle(decoration: TextDecoration.underline));
    append(b, end, style);
  }
}
