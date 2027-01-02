part of 'desktop_settings_page.dart';

class _QuickPhrases extends StatefulWidget {
  const _QuickPhrases({super.key});

  @override
  State<_QuickPhrases> createState() => _QuickPhrasesState();
}

class _QuickPhrasesState extends State<_QuickPhrases> {
  final _title = TextEditingController();
  final _prompt = TextEditingController();
  HomeQuickPrompt? _original;
  bool editing = false;
  bool busy = false;
  String? _error;

  bool get hasChanges =>
      editing &&
      (_title.text != (_original?.resolveTitle(context) ?? '') ||
          _prompt.text != (_original?.resolvePrompt(context) ?? ''));

  @override
  void initState() {
    super.initState();
    HomeGreetingSettingsService.load();
  }

  @override
  void dispose() {
    _title.dispose();
    _prompt.dispose();
    super.dispose();
  }

  void _edit([HomeQuickPrompt? item]) {
    _original = item;
    _title.text = item?.resolveTitle(context) ?? '';
    _prompt.text = item?.resolvePrompt(context) ?? '';
    setState(() {
      editing = true;
      _error = null;
    });
  }

  void closeEditor() => setState(() {
    editing = false;
    _original = null;
    _error = null;
  });

  Future<void> _change(Future<bool> Function() action) async {
    if (busy) return;
    setState(() {
      busy = true;
      _error = null;
    });
    try {
      if (!await action()) throw StateError('未能保存快捷短语，请重试');
      if (mounted && editing) closeEditor();
    } catch (e) {
      if (mounted) setState(() => _error = workbenchError(e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void _save() {
    final title = _title.text.trim(), body = _prompt.text.trim();
    if (title.isEmpty || body.isEmpty) {
      setState(() => _error = '请填写短语名称和内容');
      return;
    }
    final original = _original;
    if (original == null) {
      _change(
        () => HomeGreetingSettingsService.addQuickPrompt(
          title: title,
          prompt: body,
        ),
      );
    } else {
      _change(
        () => HomeGreetingSettingsService.updateQuickPrompt(
          HomeQuickPrompt(
            id: original.id,
            title: title,
            prompt: body,
            iconKey: original.iconKey,
            builtIn: original.builtIn,
          ),
        ),
      );
    }
  }

  Future<void> _remove([HomeQuickPrompt? item]) async {
    final confirmed = await confirmWorkbenchAction(
      context,
      title: item == null ? '恢复默认快捷短语？' : '删除快捷短语？',
      message: item == null ? '自定义短语和固定项将被默认列表替换。' : item.resolveTitle(context),
      action: item == null ? '恢复默认' : '删除',
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    await _change(
      item == null
          ? HomeGreetingSettingsService.resetQuickPrompts
          : () => HomeGreetingSettingsService.deleteQuickPrompt(item.id),
    );
  }

  Widget _row(HomeGreetingSettings settings, int index) {
    final item = settings.quickPrompts[index];
    final pinned = settings.pinnedQuickPromptIds.contains(item.id);
    return OmniSettingsTile(
      tileKey: ValueKey('phrase-${item.id}'),
      leading: Icon(
        homeQuickPromptIcon(item.iconKey),
        size: 18,
        color: context.omniPalette.textSecondary,
      ),
      title: item.resolveTitle(context),
      subtitle: item.resolvePrompt(context).replaceAll(RegExp(r'\s+'), ' '),
      translateText: false,
      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 1),
      onTap: () => _edit(item),
      showChevron: false,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          DesktopToolbarIconButton(
            key: ValueKey('phrase-pin-${item.id}'),
            icon: pinned ? LucideIcons.pinOff : LucideIcons.pin,
            active: pinned,
            tooltip: pinned ? '取消固定' : '固定到首页',
            onPressed: () {
              if (!pinned && settings.pinnedQuickPromptIds.length >= 2) {
                setState(() => _error = '首页最多固定两条短语，请先取消一个固定项');
                return;
              }
              _change(
                () => HomeGreetingSettingsService.togglePinnedQuickPrompt(
                  item.id,
                ),
              );
            },
          ),
          for (final step in [-1, 1])
            DesktopToolbarIconButton(
              icon: step < 0 ? LucideIcons.chevronUp : LucideIcons.chevronDown,
              tooltip: step < 0 ? '上移' : '下移',
              onPressed:
                  index + step < 0 ||
                      index + step >= settings.quickPrompts.length
                  ? null
                  : () => _change(
                      () => HomeGreetingSettingsService.moveQuickPrompt(
                        item.id,
                        step,
                      ),
                    ),
            ),
          DesktopToolbarIconButton(
            icon: LucideIcons.pencil,
            tooltip: '编辑短语',
            onPressed: () => _edit(item),
          ),
          DesktopToolbarIconButton(
            icon: LucideIcons.trash2,
            tooltip: '删除短语',
            onPressed: () => _remove(item),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (editing) {
      return DesktopDetailPane(
        title: _original == null ? '新建快捷短语' : '编辑快捷短语',
        subtitle: '点击短语会把内容插入输入框，发送前仍可修改。',
        error: _error,
        busy: busy,
        actions: [
          TextButton(
            onPressed: busy ? null : closeEditor,
            child: const Text('取消'),
          ),
          FilledButton(
            key: const ValueKey('phrase-save'),
            onPressed: busy ? null : _save,
            child: const Text('保存'),
          ),
        ],
        bodyBuilder: (context, contentPadding) => ListView(
          padding: contentPadding,
          children: [
            WorkbenchField(
              _title,
              '名称',
              key: const ValueKey('phrase-title'),
              autofocus: true,
            ),
            WorkbenchField(
              _prompt,
              '内容',
              key: const ValueKey('phrase-text'),
              lines: 9,
            ),
          ],
        ),
      );
    }
    return ValueListenableBuilder(
      valueListenable: HomeGreetingSettingsService.notifier,
      builder: (context, settings, _) => DesktopDetailPane(
        title: '快捷短语',
        subtitle: '在输入框键入 // 可搜索全部短语。首页可固定两条，未固定时随机展示。',
        error: _error,
        busy: busy,
        actions: [
          TextButton(
            onPressed: busy ? null : _remove,
            child: const Text('恢复默认'),
          ),
          FilledButton.icon(
            key: const ValueKey('phrase-add'),
            onPressed: busy ? null : _edit,
            icon: const Icon(LucideIcons.plus, size: 15),
            label: const Text('新建短语'),
          ),
        ],
        bodyBuilder: (context, contentPadding) => AbsorbPointer(
          absorbing: busy,
          child: ListView(
            key: const PageStorageKey('settings-quick-phrases'),
            padding: contentPadding,
            children: [
              OmniSettingsTile(
                title: '显示首页问候语和快捷短语',
                translateText: false,
                padding: const EdgeInsets.fromLTRB(1, 0, 1, 24),
                trailing: OmniSettingsSwitch(
                  compact: true,
                  value: settings.greetingEnabled,
                  onToggle: (v) => _change(
                    () => HomeGreetingSettingsService.setGreetingEnabled(v),
                  ),
                ),
              ),
              DesktopDetailSection(
                title: '全部短语',
                children: [
                  if (settings.quickPrompts.isEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 20),
                      child: Text('还没有快捷短语'),
                    ),
                  for (var i = 0; i < settings.quickPrompts.length; i++)
                    _row(settings, i),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
