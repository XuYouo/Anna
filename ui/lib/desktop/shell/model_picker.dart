part of 'desktop_composer.dart';

/// Model selection belongs to a conversation. The empty composer instead
/// edits the next chat's defaults without creating a workspace or session.
class DesktopModelPicker extends StatefulWidget {
  const DesktopModelPicker({
    super.key,
    required this.controller,
    required this.presetId,
    required this.conversationId,
    required this.onSelect,
    required this.onManage,
    required this.onFocus,
    required this.readOnly,
  });
  final DesktopWorkbenchController controller;
  final String presetId;
  final String? conversationId;
  final Future<bool> Function(AgentCliPreset, String?) onSelect;
  final Future<void> Function(String presetId) onManage;
  final VoidCallback onFocus;
  final bool readOnly;
  @override
  State<DesktopModelPicker> createState() => _DesktopModelPickerState();
}

enum _PickAction { select, manage, custom, mode }

class _Pick {
  const _Pick(
    this.preset, {
    this.action = _PickAction.select,
    this.model,
    this.option,
    this.value,
  });
  final AgentCliPreset preset;
  final _PickAction action;
  final DesktopAgentModel? model;
  final DesktopModelOption? option;
  final String? value;
}

String? _modelId(DesktopWorkbenchController c, String presetId, String? id) {
  final actual = id == null
      ? c.newChatModel(presetId)
      : c.currentModelIdFor(id);
  return actual ??
      c.providerFor(presetId)?.models.first ??
      c.catalogFor(presetId)?.defaultModel;
}

String? _modelValue(
  DesktopWorkbenchController c,
  String presetId,
  String? id,
  DesktopAgentModel m,
  DesktopModelOption option,
) {
  // The active connection is authoritative. New and offline chats have
  // pending options that are not applied until session/new or session/load.
  final record = c.recordById(id);
  if (record?.presetId == presetId &&
      id != null &&
      c.runtime.lookup(id)?.isReady == true &&
      c.currentModelIdFor(id) == m.id) {
    return option.initial;
  }
  final prefs = c.modelPreferences(presetId);
  final value = record?.presetId == presetId && record?.modelId == m.id
      ? record?.thread.config[option.id]
      : id == null && prefs.selected == m.id
      ? prefs.values[option.id]
      : null;
  return value is String && option.values.containsKey(value)
      ? value
      : option.initial;
}

class _DesktopModelPickerState extends State<DesktopModelPicker> {
  OverlayGlassPopupHandle<_Pick>? _popup;
  bool _applying = false;

  @override
  void didUpdateWidget(DesktopModelPicker oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.conversationId != oldWidget.conversationId ||
        widget.presetId != oldWidget.presetId ||
        widget.controller != oldWidget.controller ||
        !oldWidget.readOnly && widget.readOnly) {
      unawaited(_popup?.dismiss());
    }
  }

  @override
  void dispose() {
    unawaited(_popup?.dismiss());
    super.dispose();
  }

  Future<void> _open(BuildContext source) async {
    final rect = glassPopupAnchorFromContext(source);
    if (rect == null || _popup != null || _applying) return;
    final ctrl = widget.controller;
    final id = widget.conversationId;
    final presetId = widget.presetId;
    final owner = id == null ? null : ctrl.runtime.lookup(id);
    final handle = showOverlayGlassPopup<_Pick>(
      context: context,
      sourceContext: source,
      anchor: rect,
      preferBelow: false,
      overlapAnchor: false,
      dismissOnKeyboardHide: false,
      builder: (handle) => _ModelMenu(
        controller: ctrl,
        conversationId: id,
        presetId: presetId,
        readOnly: widget.readOnly,
        finish: (selection) => unawaited(handle.dismiss(selection)),
      ),
    );
    _popup = handle;
    final result = await handle.future;
    await handle.closed;
    if (identical(_popup, handle)) _popup = null;
    bool current() =>
        mounted && widget.controller == ctrl && id == widget.conversationId;
    if (result == null ||
        !mounted ||
        !current() ||
        presetId != widget.presetId) {
      return;
    }
    if (result.action == _PickAction.manage) {
      await widget.onManage(result.preset.id);
      return;
    }
    if (widget.readOnly || id != null && ctrl.runtime.lookup(id) != owner) {
      return;
    }
    final preset = result.preset;
    setState(() => _applying = true);
    try {
      if (result.action == _PickAction.mode && id != null) {
        if (await ctrl.setMode(id, result.value!) && current()) {
          widget.onFocus();
        }
        return;
      }
      var model = result.model;
      if (result.action == _PickAction.custom) {
        final value = await editWorkbenchText(
          context,
          title: '输入模型 ID',
          hint: '智能体支持的模型标识',
          action: '使用模型',
        );
        if (value == null || value.trim().isEmpty || !current()) return;
        final key = value.trim();
        final prefs = ctrl.modelPreferences(preset.id);
        ctrl.saveModelPreferences(
          preset.id,
          prefs.copyWith(
            hidden: {...prefs.hidden}..remove(key),
            custom: {
              ...prefs.custom,
              if (ctrl.catalogFor(preset.id)?.model(key) == null) key,
            },
          ),
        );
        model = DesktopAgentModel(key, key);
      }
      if (!current() ||
          widget.readOnly ||
          presetId != widget.presetId ||
          !ctrl.effectivePresets.any(
            (e) =>
                e.id == preset.id &&
                agentLaunchKey(e) == agentLaunchKey(preset),
          )) {
        return;
      }
      final liveId = id == null ? null : ctrl.currentModelIdFor(id);
      if (id == null ||
          preset.id != presetId ||
          model != null && model.id != liveId) {
        if (!await widget.onSelect(preset, model?.id) || !current()) return;
      }
      if (model != null && result.option != null && result.value != null) {
        final actual = ctrl
            .modelsFor(preset.id, conversationId: id)
            .where((m) => m.id == model!.id)
            .firstOrNull;
        final option = actual?.options
            .where((o) => o.id == result.option!.id)
            .firstOrNull;
        if (actual == null || option == null) throw StateError('该模型没有返回所选配置');
        await ctrl.setModelOption(
          preset,
          actual,
          option,
          result.value!,
          conversationId: id,
        );
      }
      if (model != null &&
          !model.inspected &&
          preset.homeVariable == 'CODEX_HOME' &&
          ctrl.catalogFor(preset.id)?.ready == true &&
          (id == null || ctrl.runtime.lookup(id)?.isReady != true)) {
        unawaited(ctrl.inspectAgent(preset, model: model.id));
      }
      if (current()) widget.onFocus();
    } catch (e) {
      if (mounted && current()) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(workbenchError(e))));
      }
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final id = widget.conversationId;
    final preset = c.effectivePresets
        .where((e) => e.id == widget.presetId)
        .firstOrNull;
    final modelId = _modelId(c, widget.presetId, id);
    final model = c.activeModelFor(widget.presetId, id, modelId);
    String? value(DesktopModelOption? o) =>
        o == null ? null : _modelValue(c, widget.presetId, id, model!, o);
    final speed = value(model?.speed);
    final fast = speed != null && speed != 'off' && speed != 'standard';
    final level = value(model?.effort);
    final effort = level == 'off' ? null : model?.effort?.values[level];
    final label = model?.name ?? modelId ?? preset?.name ?? '选择模型';
    final colors = context.omniPalette;
    return _composerMenuSource(
      builder: (anchor) => _DesktopCompactChipButton(
        key: const ValueKey('desktop-model-selector'),
        tooltip: [
          preset?.name ?? '模型提供商',
          ?modelId,
          ?effort,
          if (fast) model?.speed?.values[speed] ?? speed,
        ].join(' · '),
        onTap: () => unawaited(_open(anchor)),
        label: label,
        detail: effort,
        showChevron: false,
        maxWidth: 252,
        leading: _applying && (id == null || !c.isConnecting(id))
            ? const SizedBox.square(
                dimension: 13,
                child: CircularProgressIndicator(strokeWidth: 1.5),
              )
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (fast)
                    Icon(
                      Icons.bolt_rounded,
                      size: 14,
                      color: colors.accentPrimary,
                    ),
                  if (modelId == null)
                    AgentBrandIcon(agentId: widget.presetId, size: 15)
                  else
                    ProviderVendorIcon.model(
                      modelId,
                      displayName: model?.name,
                      fallbackAgentId: widget.presetId,
                      size: 15,
                    ),
                ],
              ),
      ),
    );
  }
}

typedef _ModelItem = ({AgentCliPreset p, DesktopAgentModel model});

class _ModelMenu extends StatefulWidget {
  const _ModelMenu({
    required this.controller,
    required this.conversationId,
    required this.presetId,
    required this.finish,
    required this.readOnly,
  });
  final DesktopWorkbenchController controller;
  final String? conversationId;
  final String presetId;
  final ValueChanged<_Pick?> finish;
  final bool readOnly;
  @override
  State<_ModelMenu> createState() => _ModelMenuState();
}

class _ModelMenuState extends State<_ModelMenu> {
  DesktopWorkbenchController get c => widget.controller;
  String? get id => widget.conversationId;
  final _search = TextEditingController();
  late final _focus = FocusNode(
    onKeyEvent: (_, event) {
      final items = _items(c.presetsOrderedByAvailability);
      final active = _highlight ?? items.indexWhere(_isActive);
      return _keys(
        event,
        items,
        items.isEmpty ? 0 : active.clamp(0, items.length - 1),
      );
    },
  );
  final _scroll = ScrollController();
  final _railScroll = ScrollController();
  static const _providerExtent = 42.0;
  late String _group = widget.presetId;
  int? _highlight;
  bool _choosingMode = false;
  static const _rowExtent = 46.0;
  static const _favorites = '*';
  bool get _locked =>
      widget.readOnly ||
      id != null && (c.isThreadOccupied(id!) || c.queuedFor(id!).isNotEmpty);
  bool _isActive(_ModelItem item) =>
      item.p.id == widget.presetId &&
      _modelId(c, widget.presetId, id) == item.model.id;
  bool _available(AgentCliPreset preset) =>
      c.isPresetInstalled(preset) ||
      (id != null &&
          widget.presetId == preset.id &&
          c.runtime.lookup(id!)?.isReady == true);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _revealSelection();
      unawaited(c.fillBundledCatalog(only: widget.presetId));
    });
  }

  @override
  void dispose() {
    _search.dispose();
    _focus.dispose();
    _railScroll.dispose();
    _scroll.dispose();
    super.dispose();
  }

  List<_ModelItem> _items(List<AgentCliPreset> presets) {
    final query = _search.text.trim().toLowerCase();
    final list = <_ModelItem>[];
    for (final p in presets) {
      if (_group != _favorites && p.id != _group && query.isEmpty) continue;
      final prefs = c.modelPreferences(p.id);
      for (final model in c.modelsFor(p.id, conversationId: id)) {
        if (_group == _favorites && !prefs.favorites.contains(model.id)) {
          continue;
        }
        if (query.isNotEmpty &&
            !'${p.name} ${model.name} ${model.id}'.toLowerCase().contains(
              query,
            )) {
          continue;
        }
        list.add((p: p, model: model));
      }
    }
    return list;
  }

  void _revealSelection() {
    final presets = c.presetsOrderedByAvailability;
    _reveal(
      _railScroll,
      presets.indexWhere((p) => p.id == _group),
      _providerExtent,
    );
    _reveal(_scroll, _items(presets).indexWhere(_isActive), _rowExtent);
  }

  void _reveal(ScrollController controller, int index, double extent) {
    if (index < 0 || !controller.hasClients) return;
    final position = controller.position;
    if (!position.hasContentDimensions) return;
    final top = index * extent;
    final bottom = top + extent - position.viewportDimension;
    if (top < position.pixels || bottom > position.pixels) {
      controller.jumpTo(
        (top < position.pixels ? top : bottom).clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        ),
      );
    }
  }

  void _reset() {
    _highlight = null;
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  void _switch(String group) {
    setState(() {
      _group = group;
      _search.clear();
      _reset();
    });
    _focus.requestFocus();
    if (group == _favorites) return;
    unawaited(c.fillBundledCatalog(only: group));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _group == group) _revealSelection();
    });
  }

  void _pick(_ModelItem item, [DesktopModelOption? option, String? value]) {
    if (_locked || !_available(item.p)) return;
    widget.finish(
      _Pick(item.p, model: item.model, option: option, value: value),
    );
  }

  KeyEventResult _keys(
    KeyEvent event,
    List<_ModelItem> items,
    int highlighted,
  ) {
    if (event is KeyUpEvent || !_search.value.composing.isCollapsed) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape) {
      widget.finish(null);
      return KeyEventResult.handled;
    }
    if (items.isEmpty) return KeyEventResult.ignored;
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      if (event is KeyDownEvent) _pick(items[highlighted]);
      return KeyEventResult.handled;
    }
    final keys = HardwareKeyboard.instance;
    if (keys.isMetaPressed && !keys.isShiftPressed && !keys.isAltPressed) {
      final index = (int.tryParse(key.keyLabel) ?? 0) - 1;
      if (index >= 0 && index < items.length && index < 9) {
        _pick(items[index]);
        return KeyEventResult.handled;
      }
    }
    if (key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.arrowDown) {
      final move = key == LogicalKeyboardKey.arrowUp ? -1 : 1;
      final next = (highlighted + move) % items.length;
      setState(() => _highlight = next);
      _reveal(_scroll, next, _rowExtent);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  // Use initials for names like “Codex Pro” and “Codex Max”. Disambiguate
  // similar account names even when the two display initials coincide.
  Map<String, String> _badges(List<AgentCliPreset> presets) {
    final families = <String, List<AgentCliPreset>>{};
    for (final p in presets) {
      final type =
          ModelBrandScope.agent(context, p.id)?.name ??
          (p.id.startsWith('provider-') ? 'api' : p.brandId);
      (families[type] ??= []).add(p);
    }
    final badges = <String, String>{};
    for (final group in families.entries) {
      if (group.key != 'api' && group.value.length == 1) continue;
      final used = <String>{};
      for (final p in group.value) {
        final words = p.name
            .split(RegExp(r'[\s_./\-]+'))
            .where((s) => s.isNotEmpty)
            .toList();
        final first = words.length > 1
            ? words.first.characters.first + words.last.characters.first
            : p.name.characters.take(2).toString();
        var badge = first.toUpperCase();
        var i = 2;
        while (!used.add(badge)) {
          badge = '${first.characters.take(1).toString().toUpperCase()}${i++}';
        }
        badges[p.id] = badge;
      }
    }
    return badges;
  }

  Widget _rail(List<AgentCliPreset> presets) {
    final colors = context.omniPalette;
    final badges = _badges(presets);
    Widget icon(
      String group,
      String label,
      Widget child, {
      bool enabled = true,
    }) {
      final selected = _group == group;
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Tooltip(
          message: label,
          child: Material(
            color: selected
                ? colors.textPrimary.withValues(alpha: .085)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(9),
            child: InkWell(
              key: ValueKey('picker-provider-$group'),
              borderRadius: BorderRadius.circular(9),
              onTap: () => _switch(group),
              child: SizedBox(
                height: _providerExtent - 4,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    Opacity(opacity: enabled ? 1 : .44, child: child),
                    if (selected)
                      Positioned(
                        right: 0,
                        child: Container(
                          width: 2.5,
                          height: 19,
                          decoration: BoxDecoration(
                            color: colors.accentPrimary,
                            borderRadius: BorderRadius.circular(3),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    return SizedBox(
      width: 53,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 6, 6, 0),
            child: icon(
              _favorites,
              '收藏',
              Icon(Icons.star_rounded, size: 22, color: colors.textPrimary),
            ),
          ),
          Divider(
            height: 10,
            color: colors.borderSubtle,
            indent: 6,
            endIndent: 6,
          ),
          Expanded(
            child: ListView(
              controller: _railScroll,
              primary: false,
              itemExtent: _providerExtent,
              padding: const EdgeInsets.symmetric(horizontal: 6),
              children: [
                for (final p in presets)
                  icon(
                    p.id,
                    p.name,
                    Stack(
                      clipBehavior: Clip.none,
                      children: [
                        AgentBrandIcon(
                          agentId: p.id,
                          size: 20,
                          fallbackColor: colors.textSecondary,
                        ),
                        if (badges[p.id] case final badge?)
                          Positioned(
                            bottom: -6,
                            right: -7,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: colors.surfaceSecondary,
                                borderRadius: BorderRadius.circular(3),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 2,
                                ),
                                child: Text(
                                  badge,
                                  style: TextStyle(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 9,
                                    color: colors.textPrimary,
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                    enabled: _available(p),
                  ),
              ],
            ),
          ),
          DesktopToolbarIconButton(
            key: const ValueKey('picker-manage'),
            icon: LucideIcons.plus,
            tooltip: '管理模型提供商',
            size: 35,
            iconSize: 18,
            onPressed: () => widget.finish(
              _Pick(
                c.presetById(_group == _favorites ? widget.presetId : _group),
                action: _PickAction.manage,
              ),
            ),
          ),
          const SizedBox(height: 5),
        ],
      ),
    );
  }

  Widget _row(_ModelItem item, int index, bool focus) {
    final model = item.model;
    final p = item.p;
    final prefs = c.modelPreferences(p.id);
    final favorite = prefs.favorites.contains(model.id);
    final active = _isActive(item);
    final available = _available(p);
    final palette = context.omniPalette;
    final color = active
        ? palette.accentPrimary
        : available
        ? palette.textPrimary
        : palette.textTertiary;
    final showId = model.id != model.name;
    return MouseRegion(
      onEnter: (_) {
        if (!focus) setState(() => _highlight = index);
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        child: Material(
          color: focus
              ? palette.textPrimary.withValues(alpha: .072)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          child: InkWell(
            key: ValueKey('picker-model-${p.id}-${model.id}'),
            onTap: _locked || !available ? null : () => _pick(item),
            borderRadius: BorderRadius.circular(8),
            child: Padding(
              padding: const EdgeInsets.only(left: 8, right: 6),
              child: Row(
                children: [
                  Expanded(
                    child: Tooltip(
                      message: '${p.name} · ${model.id}',
                      child: ModelIdentityLabel(
                        modelId: model.id,
                        displayName: model.name,
                        fallbackAgentId: p.id,
                        subtitle:
                            _group == _favorites || _search.text.isNotEmpty
                            ? '${p.name} · ${model.id}'
                            : showId
                            ? model.id
                            : null,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w500,
                          color: color,
                          height: 1.22,
                        ),
                      ),
                    ),
                  ),
                  if (active)
                    Icon(
                      LucideIcons.check,
                      size: 14,
                      color: palette.accentPrimary,
                    ),
                  DesktopToolbarIconButton(
                    key: ValueKey('favorite-${p.id}-${model.id}'),
                    tooltip: favorite ? '取消收藏' : '收藏模型',
                    icon: favorite
                        ? Icons.star_rounded
                        : Icons.star_border_rounded,
                    iconSize: 16,
                    size: 26,
                    foregroundColor: favorite
                        ? palette.accentPrimary
                        : palette.textTertiary,
                    onPressed: () {
                      final next = {...prefs.favorites};
                      if (!next.remove(model.id)) next.add(model.id);
                      c.saveModelPreferences(
                        p.id,
                        prefs.copyWith(favorites: next),
                      );
                    },
                  ),
                  if (index < 9)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: palette.textPrimary.withValues(alpha: .055),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        '⌘${index + 1}',
                        style: TextStyle(
                          fontSize: 11,
                          color: palette.textTertiary,
                          height: 1.1,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _modelList(
    AgentCliPreset current,
    List<_ModelItem> items,
    int highlighted,
  ) {
    final palette = context.omniPalette;
    final available = _available(current);
    final favorites = _group == _favorites;
    final filtered = _search.text.trim().isNotEmpty;
    final loading = c.inspectingAgent(current.id);
    final local = c.providerFor(current.id) == null;
    final failure = c.agentFailure(current.id);
    final hidden =
        items.isEmpty &&
        c.modelsFor(current.id, includeHidden: true).isNotEmpty;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 12, right: 6, top: 4),
          child: Row(
            children: [
              Icon(LucideIcons.search, size: 16, color: palette.textSecondary),
              const SizedBox(width: 7),
              Expanded(
                child: TextField(
                  key: const ValueKey('picker-search'),
                  controller: _search,
                  focusNode: _focus,
                  autofocus: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  onChanged: (_) => setState(_reset),
                  onSubmitted: (_) {
                    if (items.isNotEmpty) _pick(items[highlighted]);
                  },
                  style: TextStyle(fontSize: 14, color: palette.textPrimary),
                  decoration: InputDecoration(
                    isDense: true,
                    filled: false,
                    border: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    hintText: favorites ? '搜索收藏…' : '搜索模型或 ID…',
                    hintStyle: TextStyle(
                      color: palette.textTertiary,
                      fontSize: 13.5,
                    ),
                    contentPadding: const EdgeInsets.symmetric(vertical: 12),
                  ),
                ),
              ),
              if (filtered)
                DesktopToolbarIconButton(
                  tooltip: '清除搜索',
                  icon: LucideIcons.x,
                  size: 26,
                  onPressed: () => _switch(_group),
                )
              else if (local && !favorites)
                DesktopToolbarIconButton(
                  key: const ValueKey('picker-refresh'),
                  tooltip: '重新检测模型',
                  icon: LucideIcons.refreshCw,
                  size: 26,
                  iconSize: 14,
                  onPressed: loading ? null : () => c.inspectAgent(current),
                ),
            ],
          ),
        ),
        if (loading && !favorites)
          const LinearProgressIndicator(minHeight: 1.5)
        else
          Divider(height: 1, thickness: .7, color: palette.borderSubtle),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 10, 5),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  favorites
                      ? '收藏'
                      : filtered
                      ? '搜索结果'
                      : current.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: palette.textSecondary,
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              if (!favorites &&
                  !filtered &&
                  (failure != null ||
                      c.catalogFor(current.id)?.auth.state ==
                          'unauthenticated'))
                InkWell(
                  onTap: () =>
                      widget.finish(_Pick(current, action: _PickAction.manage)),
                  child: Text(
                    failure != null ? '检测失败' : '去登录',
                    style: TextStyle(
                      fontSize: 12,
                      color: palette.accentPrimary,
                    ),
                  ),
                ),
            ],
          ),
        ),
        Expanded(
          child: items.isEmpty
              ? Center(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          filtered
                              ? '没有匹配的模型'
                              : favorites
                              ? '点击模型旁的星标即可收藏'
                              : loading
                              ? '正在读取模型…'
                              : !available
                              ? '未找到启动程序'
                              : hidden
                              ? '模型已全部隐藏'
                              : failure ?? '尚未获取模型列表',
                          textAlign: TextAlign.center,
                          maxLines: 4,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13,
                            color: palette.textSecondary,
                          ),
                        ),
                        if (!filtered && !favorites && !loading) ...[
                          const SizedBox(height: 5),
                          if (available && !hidden)
                            TextButton(
                              onPressed: () => c.inspectAgent(current),
                              child: const Text('检测模型'),
                            ),
                          if (available && !_locked && !hidden)
                            TextButton(
                              key: const ValueKey('picker-default'),
                              onPressed: () => widget.finish(_Pick(current)),
                              child: const Text('使用智能体默认模型'),
                            ),
                          if (!available || hidden)
                            TextButton(
                              onPressed: () => widget.finish(
                                _Pick(current, action: _PickAction.manage),
                              ),
                              child: const Text('管理提供商'),
                            ),
                        ],
                      ],
                    ),
                  ),
                )
              : ListView.builder(
                  controller: _scroll,
                  primary: false,
                  padding: EdgeInsets.zero,
                  itemExtent: _rowExtent,
                  itemCount: items.length,
                  itemBuilder: (context, index) =>
                      _row(items[index], index, highlighted == index),
                ),
        ),
        if (local && !favorites && available && !filtered)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: const ValueKey('picker-custom'),
              onPressed: _locked
                  ? null
                  : () => widget.finish(
                      _Pick(current, action: _PickAction.custom),
                    ),
              icon: const Icon(LucideIcons.plus, size: 13),
              label: const Text('输入模型 ID', style: TextStyle(fontSize: 12)),
            ),
          ),
      ],
    );
  }

  Widget _levels(_ModelItem item, DesktopModelOption option) {
    final colors = context.omniPalette;
    final value = _modelValue(c, item.p.id, id, item.model, option);
    return SizedBox(
      width: 184,
      child: ListView(
        primary: false,
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 6),
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 9),
            child: Text(
              '思考强度',
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w500,
                color: colors.textSecondary,
              ),
            ),
          ),
          for (final level in option.values.entries)
            InkWell(
              key: ValueKey('effort-${level.key}'),
              borderRadius: BorderRadius.circular(7),
              onTap: _locked || !_available(item.p)
                  ? null
                  : () => _pick(item, option, level.key),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 9),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        level.value,
                        style: TextStyle(
                          fontSize: 13.5,
                          color: colors.textPrimary,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (option.recommended == level.key)
                      Text(
                        '默认',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: colors.textTertiary,
                        ),
                      ),
                    if (value == level.key) ...[
                      const SizedBox(width: 5),
                      Icon(
                        LucideIcons.check,
                        size: 15,
                        color: colors.accentPrimary,
                      ),
                    ],
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _modes(List<DesktopChoiceOption> options, DesktopChoiceOption active) {
    void back() {
      setState(() => _choosingMode = false);
      _focus.requestFocus();
    }

    return FocusScope(
      autofocus: true,
      onKeyEvent: (_, event) {
        if (event.logicalKey != LogicalKeyboardKey.escape) {
          return KeyEventResult.ignored;
        }
        if (event is KeyDownEvent) back();
        return KeyEventResult.handled;
      },
      child: OmniMenuSurface(
        width: 358,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                DesktopToolbarIconButton(
                  tooltip: '返回模型选择',
                  icon: LucideIcons.chevronLeft,
                  onPressed: back,
                ),
                const Text(
                  '会话模式',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
                ),
              ],
            ),
            const Divider(height: 9),
            Flexible(
              child: ListView(
                primary: false,
                shrinkWrap: true,
                children: [
                  for (final option in options)
                    OmniMenuItem(
                      key: ValueKey('picker-mode-${option.id}'),
                      label: option.label,
                      subtitle: option.description,
                      selected: option.id == active.id,
                      trailing: option.id == active.id
                          ? const Icon(LucideIcons.check, size: 15)
                          : null,
                      enabled: !_locked,
                      onTap: () {
                        if (!_locked) {
                          widget.finish(
                            _Pick(
                              c.presetById(widget.presetId),
                              action: _PickAction.mode,
                              value: option.id,
                            ),
                          );
                        }
                      },
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _speedOptions(_ModelItem item, DesktopModelOption option) {
    final colors = context.omniPalette;
    final value = _modelValue(c, item.p.id, id, item.model, option);
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      primary: false,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final speed in option.values.entries)
            Tooltip(
              message: speed.key == 'off' || speed.key == 'standard'
                  ? '标准速度'
                  : '更快响应，可能产生额外用量',
              child: Material(
                color: value == speed.key
                    ? colors.textPrimary.withValues(alpha: .075)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(7),
                child: InkWell(
                  key: ValueKey('speed-${speed.key}'),
                  borderRadius: BorderRadius.circular(7),
                  onTap: _locked || !_available(item.p)
                      ? null
                      : () => _pick(item, option, speed.key),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 7,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (speed.key != 'off' && speed.key != 'standard')
                          Icon(
                            Icons.bolt_rounded,
                            size: 14,
                            color: value == speed.key
                                ? colors.accentPrimary
                                : colors.textSecondary,
                          ),
                        Text(
                          speed.value,
                          style: TextStyle(
                            fontSize: 12.5,
                            height: 1.2,
                            fontWeight: FontWeight.w500,
                            color: value == speed.key
                                ? colors.textPrimary
                                : colors.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: c,
    builder: (context, _) {
      final presets = c.presetsOrderedByAvailability;
      final current =
          presets.where((p) => p.id == _group).firstOrNull ??
          c.presetById(widget.presetId);
      final list = _items(presets);
      final selected = list.indexWhere(_isActive);
      final highlight = list.isEmpty
          ? 0
          : (_highlight ?? selected).clamp(0, list.length - 1);
      final item = list.isEmpty ? null : list[highlight];
      final effort = item?.model.effort;
      final speed = item?.model.speed;
      final side =
          list.any((i) => i.model.effort != null) &&
          MediaQuery.sizeOf(context).width >= 550;
      final colors = context.omniPalette;
      final separator = VerticalDivider(
        width: 1,
        thickness: .65,
        color: colors.borderSubtle,
      );
      final modes = id == null
          ? const <DesktopChoiceOption>[]
          : c.modeOptionsFor(id!);
      final mode = modes
          .where((m) => m.id == c.currentModeIdFor(id!))
          .firstOrNull;
      if (_choosingMode && mode != null) return _modes(modes, mode);
      return FocusScope(
        onKeyEvent: (_, event) => _focus.hasFocus
            ? KeyEventResult.ignored
            : _keys(event, list, highlight),
        child: TextFieldTapRegion(
          child: OmniMenuSurface(
            key: const ValueKey('desktop-model-menu'),
            width: side ? 588 : 422,
            padding: EdgeInsets.zero,
            child: SizedBox(
              // Keep the provider rail in place when the reasoning panel changes.
              height: 417,
              child: Column(
                children: [
                  Expanded(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _rail(presets),
                        separator,
                        Expanded(child: _modelList(current, list, highlight)),
                        if (side) ...[
                          separator,
                          if (item != null && effort != null)
                            _levels(item, effort)
                          else
                            SizedBox(
                              width: 184,
                              child: Center(
                                child: Text(
                                  '使用模型默认设置',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    color: colors.textSecondary,
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ],
                    ),
                  ),
                  Divider(height: 1, color: colors.borderSubtle),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: item != null && speed != null
                              ? _speedOptions(item, speed)
                              : Text(
                                  _locked
                                      ? '当前会话忙碌，暂时无法切换'
                                      : '${list.length} 个模型',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: colors.textSecondary,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                        ),
                        if (mode != null && item?.p.id == widget.presetId)
                          TextButton(
                            key: const ValueKey('picker-current-mode'),
                            onPressed: _locked || modes.length < 2
                                ? null
                                : () => setState(() => _choosingMode = true),
                            style: TextButton.styleFrom(
                              foregroundColor: colors.textSecondary,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxWidth: 112,
                                  ),
                                  child: Text(
                                    mode.label,
                                    style: const TextStyle(fontSize: 12.5),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                if (modes.length > 1) ...[
                                  const SizedBox(width: 5),
                                  const Icon(LucideIcons.chevronUp, size: 13),
                                ],
                              ],
                            ),
                          ),
                        DesktopToolbarIconButton(
                          key: const ValueKey('picker-provider-settings'),
                          icon: LucideIcons.settings2,
                          tooltip: '模型提供商设置',
                          iconSize: 15,
                          onPressed: () => widget.finish(
                            _Pick(
                              item?.p ?? current,
                              action: _PickAction.manage,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}
