part of 'desktop_composer.dart';

const desktopCommands = <String, String>{
  'side': '用当前上下文开始侧聊',
  'btw': '在侧聊追问，不打断主会话',
  'stash': '查看暂存的草稿',
  'agent': '派发给子智能体',
  'fork': '从当前内容新建会话分支',
  'models': '管理或切换模型提供商',
  'compact': '使用 Agent 原生压缩，可附加保留重点',
  'context': '查看上下文、用量和审批',
  'schedule': '创建或管理定时任务',
  'git': '查看文件改动与工作树',
  'terminal': '打开项目终端',
  'new': '新建会话，沿用已选择的项目',
  'import': '导入已有 Agent 会话',
  'reference': '引用其他会话到草稿',
  'move': '切换会话目录',
  'scratch': '新建独立会话，无需选择目录',
};

typedef _Choice = ({String token, String detail, String? path, String? phrase});
typedef _Trigger = ({String input, int start, int end});

extension _CompletionActions on DesktopComposerState {
  _Trigger? _trigger() {
    final value = _controller.value;
    final selection = value.selection;
    if (!_focusNode.hasFocus ||
        !selection.isValid ||
        !selection.isCollapsed ||
        !value.composing.isCollapsed) {
      return null;
    }
    final end = selection.end;
    if (end < value.text.length && !RegExp(r'\s').hasMatch(value.text[end])) {
      return null;
    }
    final prefix = value.text.substring(0, end);
    // A double slash works within a draft too, including before any session exists.
    final phrase = RegExp(r'(?:^|\s)(//[^/\n]*)$').firstMatch(prefix);
    if (phrase != null) {
      return (input: phrase[1]!, start: end - phrase[1]!.length, end: end);
    }
    final match = RegExp(
      DesktopModelMention.prefix +
          r'(@[^\s@]*$)|(?:^|\s)(\$[\w.:-]*$)|^(/[\w.:-]*$)',
    ).firstMatch(prefix);
    if (match == null) return null;
    final input = match[1] ?? match[2] ?? match[3]!;
    if (input.startsWith('@') &&
        widget.modelMentions == null &&
        (widget.onMention == null || widget.cwd.isEmpty)) {
      return null;
    }
    return (input: input, start: end - input.length, end: end);
  }

  void _syncChoices({bool reset = false}) {
    final next = _trigger();
    if (!reset && next == _activeTrigger) return;
    _activeTrigger = next;
    _searchDelay?.cancel();
    _choiceRevision++;
    _setChoices(const []);
    if (next == null) return;
    if (next.input.startsWith('//')) {
      final query = next.input.substring(2).toLowerCase().trim();
      _setChoices([
        for (final phrase in widget.phrases)
          if (phrase.resolveTitle(context).toLowerCase().contains(query) ||
              phrase.resolvePrompt(context).toLowerCase().contains(query))
            (
              token: phrase.resolveTitle(context),
              detail: phrase.resolvePrompt(context),
              path: null,
              phrase: phrase.resolvePrompt(context),
            ),
      ]);
      return;
    }
    final query = next.input.substring(1).toLowerCase();
    final skill = next.input.startsWith(r'$');
    if (skill || next.input.startsWith('/')) {
      final options = <String, String>{if (!skill) ...desktopCommands};
      for (final command in widget.commands) {
        final token =
            command['name']?.toString().trim().replaceFirst(
              RegExp(r'^/'),
              '',
            ) ??
            '';
        if (skill != token.startsWith(r'$')) continue;
        final name = skill ? token.substring(1) : token;
        if (name.isNotEmpty && !name.contains(RegExp(r'\s'))) {
          options.putIfAbsent(
            name,
            () => (command['description'] ?? '').toString(),
          );
        }
      }
      final matches = options.entries.where(
        (e) => e.key.toLowerCase().startsWith(query),
      );
      // Keep the local menu stable when opened with just a slash. Once
      // typing, exact matches and the connected agent's commands come first.
      int rank(String name) => query.isEmpty || name.toLowerCase() == query
          ? 0
          : !skill && desktopCommands.containsKey(name)
          ? 2
          : 1;
      _setChoices([
        for (var n = 0; n < 3; n++)
          for (final option in matches)
            if (rank(option.key) == n)
              (
                token: '${next.input[0]}${option.key}',
                detail: option.value,
                path: null,
                phrase: null,
              ),
      ]);
      return;
    }
    final revision = _choiceRevision;
    final models = [
      for (final model
          in widget.modelMentions?.call(query) ?? const <DesktopModelMention>[])
        (
          token: model.token,
          detail: '${model.providerName} · ${model.name}',
          path: null,
          phrase: null,
        ),
    ];
    _setChoices(models);
    if (widget.cwd.isEmpty || widget.onMention == null) return;
    _searchDelay = Timer(const Duration(milliseconds: 100), () async {
      bool cancelled() => !mounted || revision != _choiceRevision;
      try {
        final fs = await WorkspaceFs.load(widget.cwd);
        if (cancelled()) return;
        final paths = query.isEmpty
            ? (await fs.listDirectory('.'))
                  .where((e) => !e.isDirectory && !e.isSymbolicLink)
                  .map((e) => e.relativePath)
                  .take(24)
            : await fs.searchFileNames(
                query,
                maxResults: 24,
                cancelled: cancelled,
              );
        if (cancelled()) return;
        _setChoices([
          ...models,
          for (final path in paths)
            if (!path.split('/').any((part) => part.startsWith('.')))
              (
                token: path.split('/').last,
                detail: path,
                path: fs.absoluteOf(path),
                phrase: null,
              ),
        ]);
      } on Exception {
        if (!cancelled()) _setChoices(models);
      }
    });
  }

  void _setChoices(List<_Choice> values) {
    if (_choices.isEmpty && values.isEmpty) return;
    _choices = values;
    _highlighted = 0;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_choices.isEmpty) {
        if (_portal.isShowing) _portal.hide();
      } else {
        _refreshMenu();
        if (!_portal.isShowing) _portal.show();
        if (_choicesScroll.hasClients) _choicesScroll.jumpTo(0);
      }
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  void _accept(_Choice item) {
    final match = _activeTrigger;
    if (match == null || match != _trigger() || !_choices.contains(item)) {
      return;
    }
    final text = _controller.text;
    final value = item.phrase ?? (item.path == null ? '${item.token} ' : '');
    final updated = text.replaceRange(match.start, match.end, value);
    _setChoices(const []);
    _controller.value = TextEditingValue(
      text: updated,
      selection: TextSelection.collapsed(offset: match.start + value.length),
    );
    if (item.path != null) widget.onMention?.call(item.path!);
    requestComposerFocus();
  }

  bool _completionKey(KeyEvent event) {
    if (_choices.isEmpty || !_controller.value.composing.isCollapsed) {
      return false;
    }
    final key = event.logicalKey;
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isMetaPressed ||
        keyboard.isControlPressed ||
        keyboard.isAltPressed ||
        keyboard.isShiftPressed) {
      return false;
    }
    if (key == LogicalKeyboardKey.escape) {
      _setChoices(const []);
      return true;
    }
    if (key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.arrowDown) {
      if (event is! KeyUpEvent) {
        _highlighted =
            (_highlighted + (key == LogicalKeyboardKey.arrowDown ? 1 : -1)) %
            _choices.length;
        _refreshMenu();
        if (_choicesScroll.hasClients) {
          final top = _highlighted * DesktopComposerState._rowHeight;
          final position = _choicesScroll.position;
          if (top < position.pixels) {
            _choicesScroll.jumpTo(top);
          } else if (top + DesktopComposerState._rowHeight >
              position.pixels + position.viewportDimension) {
            _choicesScroll.jumpTo(
              top +
                  DesktopComposerState._rowHeight -
                  position.viewportDimension,
            );
          }
        }
      }
      return true;
    }
    final enter =
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter;
    if (enter || key == LogicalKeyboardKey.tab) {
      final choice = _choices[_highlighted];
      if (enter &&
          choice.path == null &&
          choice.token == _activeTrigger?.input) {
        return false;
      }
      if (event is KeyDownEvent) _accept(choice);
      return true;
    }
    return false;
  }

  Widget _completionOverlay(BuildContext context) {
    final palette = context.omniPalette;
    final target = _anchor.currentContext?.findRenderObject() as RenderBox?;
    if (target == null || !target.hasSize || _choices.isEmpty) {
      return const SizedBox.shrink();
    }
    final available = target.localToGlobal(Offset.zero).dy;
    final height = (_choices.length * DesktopComposerState._rowHeight).clamp(
      0.0,
      (available - 24).clamp(0.0, 5 * DesktopComposerState._rowHeight),
    );
    return Align(
      alignment: Alignment.topLeft,
      child: CompositedTransformFollower(
        link: _link,
        showWhenUnlinked: false,
        targetAnchor: Alignment.topLeft,
        followerAnchor: Alignment.bottomLeft,
        offset: const Offset(0, -6),
        child: TextFieldTapRegion(
          child: Material(
            elevation: 6,
            shadowColor: Colors.black26,
            color: palette.pageBackground,
            borderRadius: BorderRadius.circular(14),
            clipBehavior: Clip.antiAlias,
            child: SizedBox(
              width: target.size.width,
              height: height,
              child: ListView.builder(
                key: const ValueKey('composer-suggestions'),
                controller: _choicesScroll,
                padding: EdgeInsets.zero,
                itemExtent: DesktopComposerState._rowHeight,
                itemCount: _choices.length,
                itemBuilder: (context, i) {
                  final item = _choices[i];
                  final IconData? leadingIcon = item.phrase != null
                      ? LucideIcons.textQuote
                      : item.path != null
                      ? LucideIcons.file
                      : item.token.startsWith('@')
                      ? LucideIcons.network
                      : item.token.startsWith(r'$')
                      ? LucideIcons.sparkles
                      : null;
                  return InkWell(
                    key: ValueKey('suggest-${item.path ?? item.token}'),
                    onTap: () => _accept(item),
                    child: ColoredBox(
                      color: i == _highlighted
                          ? palette.accentPrimary.withValues(alpha: 0.11)
                          : Colors.transparent,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        child: Row(
                          children: [
                            if (leadingIcon != null) ...[
                              Icon(
                                leadingIcon,
                                size: 14,
                                color: palette.textSecondary,
                              ),
                              const SizedBox(width: 9),
                            ],
                            ConstrainedBox(
                              constraints: BoxConstraints(
                                maxWidth: target.size.width * 0.42,
                              ),
                              child: Text(
                                item.token,
                                overflow: TextOverflow.ellipsis,
                                maxLines: 1,
                                style: TextStyle(
                                  fontWeight: FontWeight.w500,
                                  color: palette.textPrimary,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                item.detail,
                                overflow: TextOverflow.ellipsis,
                                maxLines: 1,
                                style: TextStyle(
                                  color: palette.textSecondary,
                                  fontSize: 12,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}
