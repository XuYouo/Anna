part of 'desktop_settings_page.dart';

class _LocalCommands extends StatefulWidget {
  const _LocalCommands({super.key, required this.controller});
  final DesktopWorkbenchController controller;
  @override
  State<_LocalCommands> createState() => _LocalCommandsState();
}

class _LocalCommandsState extends State<_LocalCommands> {
  late String _defaultPresetId = widget.controller.defaultPresetId;

  late final List<AgentCliPreset> _customPresets = List<AgentCliPreset>.of(
    widget.controller.customPresets,
  );
  late final Map<String, Map<String, dynamic>> _overrides = {
    for (final entry in widget.controller.presetOverrides.entries)
      entry.key: Map<String, dynamic>.from(entry.value),
  };

  List<AgentCliPreset> _allPresets = const <AgentCliPreset>[];
  String? _selectedId;

  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _executableController = TextEditingController();
  final TextEditingController _argsController = TextEditingController();

  String? _formError;
  List<String> _parsedPreview = const <String>[];
  String? _loadedFormId;

  bool saving = false;
  bool saved = false;
  bool get hasChanges {
    final current = _allPresets.where((e) => e.id == _selectedId).firstOrNull;
    return jsonEncode(_customPresets) !=
            jsonEncode(widget.controller.customPresets) ||
        jsonEncode(_overrides) !=
            jsonEncode(widget.controller.presetOverrides) ||
        current != null &&
            (current.executable != _executableController.text.trim() ||
                current.name != _nameController.text.trim() ||
                formatCliArguments(current.args) !=
                    _argsController.text.trim());
  }

  @override
  void initState() {
    super.initState();
    _rebuildPresets();
    _selectedId = _allPresets.isNotEmpty ? _allPresets.first.id : null;
    _ensureValidDefaultPreset();
    _syncForm(force: true);
  }

  @override
  void dispose() {
    _nameController.dispose();
    _executableController.dispose();
    _argsController.dispose();
    super.dispose();
  }

  void _rebuildPresets() {
    final list = <AgentCliPreset>[];
    for (final base in kDefaultAgentCliPresets) {
      final override = _overrides[base.id];
      var preset = base;
      if (override != null) {
        final executable = (override['executable'] ?? '').toString().trim();
        final rawArgs = override['args'];
        final args = rawArgs is List
            ? rawArgs.map((e) => e.toString()).toList(growable: false)
            : base.args;
        preset = base.copyWith(
          executable: executable.isEmpty ? base.executable : executable,
          args: args,
        );
      }
      list.add(preset);
    }
    list.addAll(_customPresets);
    _allPresets = List<AgentCliPreset>.unmodifiable(list);
  }

  List<AgentCliPreset> get _availableDefaults => [
    ..._allPresets,
    ...widget.controller.effectivePresets.where(
      (p) => p.id.startsWith('provider-'),
    ),
  ];
  void _ensureValidDefaultPreset() {
    if (_availableDefaults.any((p) => p.id == _defaultPresetId)) return;
    _defaultPresetId = _allPresets.isEmpty ? '' : _allPresets.first.id;
  }

  void _syncForm({bool force = false}) {
    final id = _selectedId;
    saved = false;
    if (!force && _loadedFormId == id) return;
    final preset = _allPresets.where((p) => p.id == id).firstOrNull;
    if (preset == null) {
      _nameController.text = '';
      _executableController.text = '';
      _argsController.text = '';
      _parsedPreview = const <String>[];
      _loadedFormId = null;
      _formError = null;
      return;
    }
    _loadedFormId = preset.id;
    _nameController.text = preset.name;
    _executableController.text = preset.executable;
    _argsController.text = formatCliArguments(preset.args);
    _parsedPreview = preset.args;
    _formError = null;
  }

  bool _commitFormToPending() {
    final id = _selectedId;
    if (id == null) return true;
    final executable = _executableController.text.trim();
    if (executable.isEmpty) {
      setState(() => _formError = '请填写可执行文件命令或路径');
      return false;
    }
    List<String> args;
    try {
      args = parseCliArguments(_argsController.text);
    } on FormatException catch (error) {
      setState(() => _formError = error.message);
      return false;
    }

    final customIndex = _customPresets.indexWhere((p) => p.id == id);
    if (customIndex >= 0) {
      final name = _nameController.text.trim();
      if (name.isEmpty) {
        setState(() => _formError = '请填写预设名称');
        return false;
      }
      setState(() {
        _customPresets[customIndex] = _customPresets[customIndex].copyWith(
          name: name,
          executable: executable,
          args: args,
        );
        _overrides.remove(id);
        _rebuildPresets();
        _loadedFormId = null;
        _syncForm(force: true);
        _formError = null;
      });
      return true;
    }

    final base = kDefaultAgentCliPresets.where((p) => p.id == id).firstOrNull;
    if (base != null) {
      final isDefault =
          base.executable == executable && _listEquals(base.args, args);
      setState(() {
        if (isDefault) {
          _overrides.remove(id);
        } else {
          _overrides[id] = <String, dynamic>{
            'executable': executable,
            'args': args,
          };
        }
        _rebuildPresets();
        _loadedFormId = null;
        _syncForm(force: true);
        _formError = null;
      });
      return true;
    }
    return true;
  }

  void _unfocusEditor() {
    FocusManager.instance.primaryFocus?.unfocus();
  }

  void _selectPreset(String id) {
    if (id == _selectedId) return;
    if (!_commitFormToPending()) return;
    _unfocusEditor();
    setState(() {
      _selectedId = id;
      _loadedFormId = null;
      _syncForm(force: true);
    });
  }

  void _addCustomPreset() {
    if (!_commitFormToPending()) return;
    _unfocusEditor();
    final token = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
    final preset = AgentCliPreset(
      id: 'custom-$token',
      name: '自定义 Agent',
      description: '自定义 ACP 命令',
      executable: 'acp-agent',
      args: const <String>[],
      monogram: '自',
      builtIn: false,
    );
    setState(() {
      _customPresets.add(preset);
      _rebuildPresets();
      _selectedId = preset.id;
      _loadedFormId = null;
      _syncForm(force: true);
    });
  }

  void _deleteSelectedPreset() {
    final id = _selectedId;
    if (id == null || _customPresets.every((p) => p.id != id)) return;
    _unfocusEditor();
    setState(() {
      _customPresets.removeWhere((p) => p.id == id);
      _overrides.remove(id);
      _rebuildPresets();
      _selectedId = _allPresets.isEmpty ? null : _allPresets.first.id;
      _ensureValidDefaultPreset();
      _loadedFormId = null;
      _syncForm(force: true);
    });
  }

  void _restoreDefault() {
    final id = _selectedId;
    if (id == null) return;
    final base = kDefaultAgentCliPresets.where((p) => p.id == id).firstOrNull;
    if (base == null) return;
    _unfocusEditor();
    setState(() {
      _overrides.remove(id);
      _rebuildPresets();
      _loadedFormId = null;
      _syncForm(force: true);
    });
  }

  Future<void> _save() async {
    if (saving || !_commitFormToPending()) return;
    setState(() => saving = true);
    try {
      final c = widget.controller;
      await c.applySettingsResult(
        DesktopSettingsResult(
          preferences: c.currentPreferences().copyWith(
            defaultPresetId: _defaultPresetId,
          ),
          customPresets: List.unmodifiable(_customPresets),
          presetOverrides: Map.of(_overrides),
        ),
      );
      if (mounted) setState(() => saved = true);
    } catch (e) {
      if (mounted) setState(() => _formError = workbenchError(e));
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  void _validate(String _) {
    setState(() {
      saved = false;
      try {
        _parsedPreview = parseCliArguments(_argsController.text);
        _formError = null;
      } on FormatException catch (e) {
        _formError = e.message;
      }
    });
  }

  Future<void> _browse() async {
    final pick = widget.controller.pickExecutableHandler;
    final path = pick == null
        ? (await FilePicker.pickFile(dialogTitle: '选择 Agent 可执行文件'))?.path
        : await pick();
    if (path == null || !mounted) return;
    _executableController.text = path;
    _validate(path);
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final selected = _allPresets
        .where((item) => item.id == _selectedId)
        .firstOrNull;
    final resolved = widget.controller.resolveCliExecutablePath(
      _executableController.text,
      forceRefresh: true,
    );
    return DesktopDetailPane(
      title: '本地命令',
      busy: saving,
      subtitle: '配置本机智能体的 ACP 启动命令。保存后，新连接将使用这些设置。',
      actions: [
        TextButton.icon(
          key: const ValueKey('add-custom-preset-button'),
          onPressed: saving ? null : _addCustomPreset,
          icon: const Icon(LucideIcons.plus, size: 15),
          label: const Text('添加命令'),
        ),
        FilledButton(
          key: const ValueKey('settings-save-button'),
          onPressed: saving ? null : _save,
          child: Text(saved ? '已保存' : '保存'),
        ),
      ],
      child: AbsorbPointer(
        absorbing: saving,
        child: ListView(
          padding: const EdgeInsets.only(bottom: 32),
          children: [
            if (selected != null) ...[
              DesktopDetailSection(
                title: '智能体',
                children: [
                  OmniSettingsTile(
                    title: '选择命令',
                    translateText: false,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 1,
                      vertical: 12,
                    ),
                    trailing: OmniSettingsDropdown<String>(
                      compact: true,
                      value: selected.id,
                      options: [
                        for (final preset in _allPresets)
                          OmniSettingsOption(
                            value: preset.id,
                            label: preset.name,
                          ),
                      ],
                      onChanged: (id) {
                        if (id != null) _selectPreset(id);
                      },
                    ),
                  ),
                ],
              ),
              if (!selected.builtIn)
                WorkbenchField(
                  _nameController,
                  '名称',
                  key: const ValueKey('preset-name-field'),
                  onChanged: _validate,
                ),
              Row(
                children: [
                  Expanded(
                    child: WorkbenchField(
                      _executableController,
                      '可执行文件或绝对路径',
                      key: const ValueKey('preset-executable-field'),
                      onChanged: _validate,
                    ),
                  ),
                  const SizedBox(width: 12),
                  TextButton(onPressed: _browse, child: const Text('浏览…')),
                ],
              ),
              if (resolved != null)
                SelectableText(
                  '已找到 · $resolved',
                  style: TextStyle(fontSize: 12, color: palette.textSecondary),
                )
              else
                Text(
                  '尚未找到此命令，请安装后重新检测或选择文件。',
                  style: TextStyle(fontSize: 12, color: palette.textSecondary),
                ),
              const SizedBox(height: 8),
              WorkbenchField(
                _argsController,
                '启动参数',
                key: const ValueKey('preset-args-field'),
                hint: '例如 --acp',
                onChanged: _validate,
              ),
              if (_formError != null)
                Text(
                  _formError!,
                  key: const ValueKey('preset-args-error'),
                  style: TextStyle(
                    fontSize: 13,
                    color: Theme.of(context).colorScheme.error,
                  ),
                )
              else
                Text(
                  '解析为 ${_parsedPreview.length} 个参数${_parsedPreview.isEmpty ? "" : " · ${_parsedPreview.join("   ")}"}',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: palette.textSecondary,
                  ),
                ),
              const SizedBox(height: 16),
              Align(
                alignment: Alignment.centerLeft,
                child: selected.builtIn
                    ? TextButton.icon(
                        onPressed: _restoreDefault,
                        icon: const Icon(LucideIcons.rotateCcw, size: 15),
                        label: const Text('恢复默认命令'),
                      )
                    : TextButton.icon(
                        onPressed: _deleteSelectedPreset,
                        icon: const Icon(LucideIcons.trash2, size: 15),
                        label: const Text('移除命令'),
                        style: TextButton.styleFrom(
                          foregroundColor: Theme.of(context).colorScheme.error,
                        ),
                      ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

bool _listEquals(List<String> a, List<String> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
