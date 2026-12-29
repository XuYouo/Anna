import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:ui/desktop/desktop_models.dart';
import 'package:ui/desktop/desktop_storage.dart';
import 'package:ui/desktop/runtime/desktop_runtime.dart';
import 'package:ui/features/home/widgets/home_search_header.dart';
import 'package:ui/theme/theme_context.dart';
import 'package:ui/widgets/omni_glass.dart';
import 'package:ui/widgets/omni_glass_routes.dart';
import 'package:ui/widgets/omni_menu.dart';
import 'package:ui/widgets/omni_segmented_slider.dart';
import 'package:ui/widgets/omni_status_tag.dart';
import 'package:ui/widgets/settings_detail_sheet.dart';
import 'package:ui/widgets/settings_section_title.dart';
import 'package:ui/widgets/settings_ui.dart';

typedef PickExecutableFn = Future<String?> Function();

class DesktopSettingsResult {
  final DesktopPreferences preferences;
  final List<AgentCliPreset> customPresets;
  final Map<String, Map<String, dynamic>> presetOverrides;

  const DesktopSettingsResult({
    required this.preferences,
    required this.customPresets,
    required this.presetOverrides,
  });
}

Future<DesktopSettingsResult?> showDesktopSettingsDialog(
  BuildContext context, {
  required DesktopPreferences initialPreferences,
  required List<AgentCliPreset> effectivePresets,
  required List<AgentCliPreset> customPresets,
  required Map<String, Map<String, dynamic>> presetOverrides,
  PickExecutableFn? onPickExecutable,
}) {
  return showOmniGlassBottomSheet<DesktopSettingsResult>(
    context: context,
    backgroundColor: Colors.transparent,
    elevation: 0,
    isScrollControlled: true,
    isDismissible: true,
    enableDrag: true,
    useSafeArea: true,
    showDragHandle: false,
    constraints: const BoxConstraints(maxWidth: 820),
    builder: (_) => DesktopSettingsDialog(
      initialPreferences: initialPreferences,
      effectivePresets: effectivePresets,
      customPresets: customPresets,
      presetOverrides: presetOverrides,
      onPickExecutable: onPickExecutable,
    ),
  );
}

class DesktopSettingsDialog extends StatefulWidget {
  final DesktopPreferences initialPreferences;
  final List<AgentCliPreset> effectivePresets;
  final List<AgentCliPreset> customPresets;
  final Map<String, Map<String, dynamic>> presetOverrides;
  final PickExecutableFn? onPickExecutable;

  const DesktopSettingsDialog({
    super.key,
    required this.initialPreferences,
    required this.effectivePresets,
    required this.customPresets,
    required this.presetOverrides,
    this.onPickExecutable,
  });

  @override
  State<DesktopSettingsDialog> createState() => _DesktopSettingsDialogState();
}

class _DesktopSettingsDialogState extends State<DesktopSettingsDialog> {
  late ThemeMode _themeMode = _parseThemeMode(
    widget.initialPreferences.themeMode,
  );
  late bool _sendWithEnter = widget.initialPreferences.sendWithEnter;
  late String _defaultPresetId = widget.initialPreferences.defaultPresetId;

  late final List<AgentCliPreset> _customPresets = List<AgentCliPreset>.of(
    widget.customPresets,
  );
  late final Map<String, Map<String, dynamic>> _overrides = {
    for (final entry in widget.presetOverrides.entries)
      entry.key: Map<String, dynamic>.from(entry.value),
  };

  List<AgentCliPreset> _allPresets = const <AgentCliPreset>[];
  String? _selectedId;
  int _sectionIndex = 0;

  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _executableController = TextEditingController();
  final TextEditingController _argsController = TextEditingController();

  String? _formError;
  List<String> _parsedPreview = const <String>[];
  String? _loadedFormId;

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

  void _ensureValidDefaultPreset() {
    if (_allPresets.any((p) => p.id == _defaultPresetId)) return;
    _defaultPresetId = _allPresets.isEmpty ? '' : _allPresets.first.id;
  }

  void _syncForm({bool force = false}) {
    final id = _selectedId;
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

  void _save() {
    if (!_commitFormToPending()) return;
    final next = widget.initialPreferences.copyWith(
      themeMode: switch (_themeMode) {
        ThemeMode.light => 'light',
        ThemeMode.dark => 'dark',
        ThemeMode.system => 'system',
      },
      sendWithEnter: _sendWithEnter,
      defaultPresetId: _defaultPresetId.isNotEmpty
          ? _defaultPresetId
          : widget.initialPreferences.defaultPresetId,
    );
    Navigator.of(context).pop(
      DesktopSettingsResult(
        preferences: next,
        customPresets: List<AgentCliPreset>.unmodifiable(_customPresets),
        presetOverrides: Map<String, Map<String, dynamic>>.from(_overrides),
      ),
    );
  }

  static String? _resolveLocalExecutable(String command) {
    final trimmed = command.trim();
    if (trimmed.isEmpty) return null;
    try {
      final resolved = resolveDesktopAgentExecutable(trimmed);
      if (resolved == null || resolved.trim().isEmpty) return null;
      final stat = File(resolved).statSync();
      if (stat.type == FileSystemEntityType.file && stat.mode & 0x49 != 0) {
        return resolved;
      }
      return null;
    } on Object {
      return null;
    }
  }

  static bool _isAcpConfiguredPreset(AgentCliPreset preset) {
    final command = desktopFileName(preset.executable).toLowerCase();
    if (command.endsWith('-acp')) return true;
    return preset.args.any((arg) {
      final lower = arg.toLowerCase();
      return lower == 'acp' ||
          lower == '--acp' ||
          lower == '--experimental-acp';
    });
  }

  @override
  Widget build(BuildContext context) {
    final bodyHeight = (MediaQuery.sizeOf(context).height - 210).clamp(
      250.0,
      420.0,
    );
    return SettingsDetailSheet(
      title: '工作台设置',
      avoidKeyboard: true,
      headerAction: IconButton(
        key: const ValueKey('settings-close-button'),
        tooltip: '关闭',
        onPressed: () => Navigator.of(context).pop(),
        icon: const Icon(LucideIcons.x, size: 20),
      ),
      body: SizedBox(
        height: bodyHeight,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            OmniSegmentedSlider<int>(
              key: const ValueKey('settings-section-slider'),
              keyPrefix: 'settings-section',
              value: _sectionIndex,
              height: 38,
              options: const [
                OmniSegmentedOption<int>(
                  value: 0,
                  label: 'Agent CLI 预设',
                  id: 'presets',
                ),
                OmniSegmentedOption<int>(
                  value: 1,
                  label: '通用与快捷键',
                  id: 'general',
                ),
              ],
              onChanged: (next) => setState(() => _sectionIndex = next),
            ),
            const SizedBox(height: 12),
            Expanded(
              child: IndexedStack(
                index: _sectionIndex,
                children: [
                  _buildPresetsTab(context),
                  _buildGeneralTab(context),
                ],
              ),
            ),
          ],
        ),
      ),
      actions: [
        FilledButton(
          key: const ValueKey('settings-save-button'),
          onPressed: _save,
          child: const Text('保存'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          style: settingsDetailSheetActionStyle(context),
          child: const Text('取消'),
        ),
      ],
    );
  }

  Widget _buildPresetsTab(BuildContext context) {
    final palette = context.omniPalette;
    final selected = _allPresets.where((p) => p.id == _selectedId).firstOrNull;
    final isCustom = selected != null && !selected.builtIn;
    final hasDefault =
        selected?.builtIn == true &&
        kDefaultAgentCliPresets.any((p) => p.id == selected?.id);

    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          width: 232,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: ListView.builder(
                  padding: EdgeInsets.zero,
                  itemCount: _allPresets.length,
                  itemBuilder: (context, index) {
                    final preset = _allPresets[index];
                    final active = preset.id == _selectedId;
                    final foundPath = _resolveLocalExecutable(
                      preset.executable,
                    );
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Material(
                        color: active
                            ? palette.accentPrimary.withValues(alpha: 0.1)
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(14),
                        child: InkWell(
                          onTap: () => _selectPreset(preset.id),
                          borderRadius: BorderRadius.circular(14),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 9,
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        preset.name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 13.5,
                                          fontWeight: active
                                              ? FontWeight.w600
                                              : FontWeight.w500,
                                          color: palette.textPrimary,
                                        ),
                                      ),
                                    ),
                                    if (preset.id == _defaultPresetId) ...[
                                      const SizedBox(width: 4),
                                      const OmniStatusTag(
                                        label: '默认',
                                        tone: OmniStatusTone.info,
                                      ),
                                    ],
                                  ],
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  preset.executable,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontFamily: 'monospace',
                                    color: palette.textTertiary,
                                  ),
                                ),
                                const SizedBox(height: 6),
                                OmniStatusTag(
                                  key: ValueKey(
                                    'preset-list-status-${preset.id}',
                                  ),
                                  label: foundPath != null
                                      ? '已找到可执行文件'
                                      : '未找到可执行文件',
                                  tone: foundPath != null
                                      ? OmniStatusTone.success
                                      : OmniStatusTone.warning,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(height: 6),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  key: const ValueKey('add-custom-preset-button'),
                  onPressed: _addCustomPreset,
                  icon: const Icon(LucideIcons.plus, size: 15),
                  label: const Text('新增自定义 CLI'),
                ),
              ),
            ],
          ),
        ),
        VerticalDivider(width: 16, thickness: 1, color: palette.borderSubtle),
        Expanded(
          child: selected == null
              ? const Center(child: Text('暂无预设'))
              : KeyedSubtree(
                  key: ValueKey('preset-form-${selected.id}'),
                  child: ListView(
                    padding: const EdgeInsets.only(left: 4, bottom: 12),
                    children: [
                      Text(
                        isCustom ? '预设名称' : '预设名称（内置）',
                        style: TextStyle(
                          fontSize: 12,
                          color: palette.textSecondary,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 8),
                      if (isCustom)
                        TextField(
                          key: const ValueKey('preset-name-field'),
                          controller: _nameController,
                          textInputAction: TextInputAction.next,
                          onChanged: (_) {
                            if (_formError != null) {
                              setState(() => _formError = null);
                            }
                          },
                          decoration: omniSettingsInputDecoration(
                            context,
                            hintText: '名称',
                          ),
                        )
                      else
                        // Pure text presentation: a read-only TextField still
                        // registers an editable AX node on macOS.
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 11,
                          ),
                          decoration: BoxDecoration(
                            color: palette.surfaceSecondary.withValues(
                              alpha: 0.55,
                            ),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Text(
                            selected.name,
                            key: const ValueKey('preset-name-field'),
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              color: palette.textPrimary,
                            ),
                          ),
                        ),
                      const SizedBox(height: 12),
                      _buildAvailabilitySummary(selected),
                      const SizedBox(height: 14),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Expanded(
                            child: TextField(
                              key: const ValueKey('preset-executable-field'),
                              controller: _executableController,
                              onChanged: (_) => setState(() {
                                _formError = null;
                              }),
                              style: const TextStyle(
                                fontFamily: 'monospace',
                                fontSize: 13,
                              ),
                              decoration: omniSettingsInputDecoration(
                                context,
                                labelText: '可执行文件命令或路径',
                                hintText:
                                    '如 claude-agent-acp 或 /usr/local/bin/...',
                              ),
                            ),
                          ),
                          if (widget.onPickExecutable != null) ...[
                            const SizedBox(width: 8),
                            OutlinedButton(
                              onPressed: () async {
                                final path = await widget.onPickExecutable!();
                                if (path == null || path.trim().isEmpty) return;
                                _executableController.text = path.trim();
                                if (mounted) {
                                  setState(() => _formError = null);
                                }
                              },
                              child: const Text('浏览…'),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 14),
                      TextField(
                        key: const ValueKey('preset-args-field'),
                        controller: _argsController,
                        onChanged: (value) {
                          setState(() {
                            try {
                              _parsedPreview = parseCliArguments(value);
                              _formError = null;
                            } on FormatException catch (error) {
                              _formError = error.message;
                            }
                          });
                        },
                        style: const TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 13,
                        ),
                        decoration: omniSettingsInputDecoration(
                          context,
                          labelText: '启动参数（支持引号包裹空格）',
                          hintText: '如 acp --model sonnet',
                        ),
                      ),
                      const SizedBox(height: 10),
                      if (_formError != null)
                        Text(
                          _formError!,
                          key: const ValueKey('preset-args-error'),
                          style: TextStyle(
                            fontSize: 12,
                            color: Theme.of(context).colorScheme.error,
                          ),
                        )
                      else
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              '解析为 ${_parsedPreview.length} 个参数：',
                              style: TextStyle(
                                fontSize: 12,
                                color: palette.textTertiary,
                              ),
                            ),
                            for (final arg in _parsedPreview.take(12))
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 7,
                                  vertical: 3,
                                ),
                                decoration: BoxDecoration(
                                  color: palette.surfaceSecondary,
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  arg,
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontFamily: 'monospace',
                                    color: palette.textSecondary,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      const SizedBox(height: 16),
                      Wrap(
                        spacing: 4,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          if (selected.id != _defaultPresetId)
                            TextButton(
                              onPressed: () => setState(
                                () => _defaultPresetId = selected.id,
                              ),
                              child: const Text('设为默认 Agent'),
                            ),
                          if (hasDefault)
                            TextButton(
                              onPressed: _restoreDefault,
                              child: const Text('恢复内置默认'),
                            ),
                          if (isCustom)
                            TextButton.icon(
                              key: const ValueKey(
                                'delete-custom-preset-button',
                              ),
                              onPressed: _deleteSelectedPreset,
                              icon: const Icon(
                                LucideIcons.trash2,
                                size: 15,
                                color: Color(0xFFE05252),
                              ),
                              label: const Text(
                                '删除预设',
                                style: TextStyle(color: Color(0xFFE05252)),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '提示：已有运行中会话的改动将在下次启动或重新连接时生效。',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: palette.textTertiary,
                        ),
                      ),
                    ],
                  ),
                ),
        ),
      ],
    );
  }

  Widget _buildAvailabilitySummary(AgentCliPreset preset) {
    final palette = context.omniPalette;
    final resolved = _resolveLocalExecutable(preset.executable);
    final found = resolved != null;
    final acpConfigured = _isAcpConfiguredPreset(preset);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            OmniStatusTag(
              key: const ValueKey('preset-found-status'),
              label: found ? '已找到可执行文件' : '未找到可执行文件',
              tone: found ? OmniStatusTone.success : OmniStatusTone.warning,
            ),
            if (found && acpConfigured)
              const OmniStatusTag(
                key: ValueKey('preset-acp-status'),
                label: 'ACP 已配置，待连接',
                tone: OmniStatusTone.info,
              )
            else if (found)
              const OmniStatusTag(
                key: ValueKey('preset-acp-status'),
                label: 'ACP 参数待确认',
                tone: OmniStatusTone.neutral,
              ),
            if (preset.id == _defaultPresetId)
              const OmniStatusTag(
                label: '默认 Agent',
                tone: OmniStatusTone.neutral,
              ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          found
              ? '本机路径：$resolved\n${acpConfigured ? '启动会话时会验证 ACP 连接' : '请确认该命令支持 ACP'}'
              : '未在 PATH 或常见安装目录中找到该可执行文件，请检查命令或浏览选择路径。',
          style: TextStyle(fontSize: 11.5, color: palette.textTertiary),
        ),
      ],
    );
  }

  Widget _buildGeneralTab(BuildContext context) {
    final palette = context.omniPalette;
    const shortcuts = <(String, String)>[
      ('新建会话', '⌘ N'),
      ('打开项目目录', '⌘ O'),
      ('展开 / 收起侧栏', '⌘ B'),
      ('快速搜索会话', '⌘ K'),
      ('打开设置', '⌘ ,'),
      ('发送消息', '⌘ Enter / Enter'),
      ('输入框换行', 'Shift Enter'),
      ('停止当前生成', 'Esc'),
    ];
    final effectiveDefault = _allPresets.any((p) => p.id == _defaultPresetId)
        ? _defaultPresetId
        : (_allPresets.isEmpty ? '' : _allPresets.first.id);

    return ListView(
      padding: EdgeInsets.zero,
      children: [
        const SettingsSectionTitle(label: '外观主题', bottomPadding: 8),
        OmniSegmentedSlider<ThemeMode>(
          key: const ValueKey('theme-mode-slider'),
          keyPrefix: 'theme-mode-option',
          value: _themeMode,
          options: const [
            OmniSegmentedOption<ThemeMode>(
              value: ThemeMode.system,
              label: '跟随系统',
              icon: LucideIcons.sunMoon,
              id: 'system',
            ),
            OmniSegmentedOption<ThemeMode>(
              value: ThemeMode.light,
              label: '浅色',
              icon: LucideIcons.sun,
              id: 'light',
            ),
            OmniSegmentedOption<ThemeMode>(
              value: ThemeMode.dark,
              label: '深色',
              icon: LucideIcons.moon,
              id: 'dark',
            ),
          ],
          onChanged: (next) => setState(() => _themeMode = next),
        ),
        const SizedBox(height: 20),
        OmniSettingsGroup(
          title: '默认 Agent',
          translateTitle: false,
          dividerIndent: 18,
          children: [
            if (_allPresets.isEmpty)
              const OmniSettingsTile(
                title: '默认 Agent',
                subtitle: '暂无可用预设',
                translateText: false,
              )
            else
              OmniSettingsTile(
                title: '默认 Agent',
                subtitle: '新建会话时默认使用的 CLI 预设',
                translateText: false,
                showChevron: false,
                trailing: OmniSettingsDropdown<String>(
                  dropdownKey: const ValueKey('default-preset-dropdown'),
                  value: effectiveDefault,
                  options: [
                    for (final preset in _allPresets)
                      OmniSettingsOption<String>(
                        value: preset.id,
                        label: preset.name,
                      ),
                  ],
                  onChanged: (next) {
                    if (next != null) {
                      setState(() => _defaultPresetId = next);
                    }
                  },
                ),
              ),
          ],
        ),
        const SizedBox(height: 20),
        OmniSettingsGroup(
          title: '发送方式',
          translateTitle: false,
          dividerIndent: 18,
          children: [
            OmniSettingsTile(
              title: '按 Enter 发送消息',
              subtitle: '开启后 Enter 发送、Shift+Enter 换行；关闭后 Enter 换行、⌘Enter 发送',
              translateText: false,
              onTap: () => setState(() => _sendWithEnter = !_sendWithEnter),
              trailing: OmniSettingsSwitch(
                value: _sendWithEnter,
                onToggle: (value) => setState(() => _sendWithEnter = value),
              ),
            ),
          ],
        ),
        const SizedBox(height: 20),
        OmniSettingsGroup(
          title: '键盘快捷键',
          translateTitle: false,
          dividerIndent: 18,
          children: [
            for (final entry in shortcuts)
              OmniSettingsTile(
                title: entry.$1,
                trailingText: entry.$2,
                trailingTextColor: palette.textSecondary,
                translateText: false,
                showChevron: false,
                padding: const EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: 12,
                ),
              ),
          ],
        ),
      ],
    );
  }

  static ThemeMode _parseThemeMode(String raw) {
    return switch (raw) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };
  }
}

bool _listEquals(List<String> a, List<String> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

Future<String?> showDesktopQuickSearchDialog(
  BuildContext context, {
  required List<DesktopConversationRecord> conversations,
  required List<DesktopProjectGroup> projects,
  required Set<String> busyIds,
}) {
  return showOmniGlassBottomSheet<String>(
    context: context,
    backgroundColor: Colors.transparent,
    elevation: 0,
    isScrollControlled: true,
    isDismissible: true,
    enableDrag: true,
    useSafeArea: true,
    showDragHandle: false,
    constraints: const BoxConstraints(maxWidth: 680),
    builder: (_) => DesktopQuickSearchDialog(
      conversations: conversations,
      projects: projects,
      busyIds: busyIds,
    ),
  );
}

class DesktopQuickSearchDialog extends StatefulWidget {
  final List<DesktopConversationRecord> conversations;
  final List<DesktopProjectGroup> projects;
  final Set<String> busyIds;

  const DesktopQuickSearchDialog({
    super.key,
    required this.conversations,
    required this.projects,
    required this.busyIds,
  });

  @override
  State<DesktopQuickSearchDialog> createState() =>
      _DesktopQuickSearchDialogState();
}

class _DesktopQuickSearchDialogState extends State<DesktopQuickSearchDialog> {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focusNode = FocusNode();
  String _lastQuery = '';
  int _highlightIndex = 0;
  List<DesktopConversationRecord> _results =
      const <DesktopConversationRecord>[];

  @override
  void initState() {
    super.initState();
    _updateResults('');
    _controller.addListener(_onControllerChanged);
  }

  @override
  void dispose() {
    _controller.removeListener(_onControllerChanged);
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    if (_controller.text == _lastQuery) return;
    _updateResults(_controller.text);
  }

  void _updateResults(String query) {
    _lastQuery = query;
    final q = query.trim().toLowerCase();
    final list = <DesktopConversationRecord>[...widget.conversations]
      ..sort((a, b) {
        if (a.archived != b.archived) return a.archived ? 1 : -1;
        if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
        return b.updatedAt.compareTo(a.updatedAt);
      });
    if (!mounted) return;
    setState(() {
      _results = q.isEmpty
          ? list.take(30).toList(growable: false)
          : list
                .where(
                  (c) =>
                      c.title.toLowerCase().contains(q) ||
                      c.cwd.toLowerCase().contains(q) ||
                      c.lastPreview.toLowerCase().contains(q),
                )
                .take(40)
                .toList(growable: false);
      _highlightIndex = 0;
    });
  }

  void _confirmHighlighted() {
    if (_results.isEmpty) return;
    final index = _highlightIndex.clamp(0, _results.length - 1);
    Navigator.of(context).pop(_results[index].id);
  }

  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
      if (_results.isNotEmpty) {
        setState(
          () => _highlightIndex = (_highlightIndex + 1) % _results.length,
        );
      }
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
      if (_results.isNotEmpty) {
        setState(
          () => _highlightIndex =
              (_highlightIndex - 1 + _results.length) % _results.length,
        );
      }
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.enter) {
      _confirmHighlighted();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      Navigator.of(context).maybePop();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  String _projectLabel(String cwd) {
    for (final project in widget.projects) {
      if (project.cwd == cwd) return project.name;
    }
    return desktopProjectDisplayName(cwd);
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final maxHeight = MediaQuery.sizeOf(context).height * 0.78;
    return Focus(
      onKeyEvent: _onKeyEvent,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: OmniGlassSheet(
          child: Material(
            type: MaterialType.transparency,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                HomeSearchHeader(
                  searching: true,
                  agentSwitcher: const Text('搜索会话'),
                  updateIndicator: const SizedBox.shrink(),
                  controller: _controller,
                  focusNode: _focusNode,
                  isSearching: false,
                  searchFieldKey: const ValueKey('quick-search-field'),
                  onSearch: _focusNode.requestFocus,
                  onClose: () => Navigator.of(context).maybePop(),
                  menuButton: IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.of(context).maybePop(),
                    icon: const Icon(LucideIcons.x, size: 20),
                  ),
                ),
                Divider(
                  height: 1,
                  thickness: 0.65,
                  color: palette.borderSubtle,
                ),
                Flexible(
                  child: _results.isEmpty
                      ? Padding(
                          padding: const EdgeInsets.all(28),
                          child: Text(
                            '未找到匹配的会话',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: palette.textTertiary,
                              fontSize: 13,
                            ),
                          ),
                        )
                      : ListView.builder(
                          shrinkWrap: true,
                          padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
                          itemCount: _results.length,
                          itemBuilder: (context, index) {
                            final item = _results[index];
                            final highlighted = index == _highlightIndex;
                            final busy = widget.busyIds.contains(item.id);
                            return Padding(
                              padding: const EdgeInsets.only(bottom: 2),
                              child: Container(
                                key: ValueKey('quick-search-item-${item.id}'),
                                decoration: BoxDecoration(
                                  color: highlighted
                                      ? palette.accentPrimary.withValues(
                                          alpha: 0.1,
                                        )
                                      : null,
                                  borderRadius: BorderRadius.circular(14),
                                ),
                                child: MouseRegion(
                                  onEnter: (_) {
                                    if (_highlightIndex != index) {
                                      setState(() => _highlightIndex = index);
                                    }
                                  },
                                  child: OmniMenuItem(
                                    label: item.title,
                                    subtitle:
                                        '${_projectLabel(item.cwd)} · ${desktopShortCwd(item.cwd, maxLength: 40)}',
                                    selected: highlighted,
                                    leading: busy
                                        ? SizedBox.square(
                                            dimension: 16,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 1.8,
                                              color: palette.accentPrimary,
                                            ),
                                          )
                                        : Icon(
                                            item.archived
                                                ? LucideIcons.archive
                                                : LucideIcons.bot,
                                            size: 18,
                                            color: palette.textSecondary,
                                          ),
                                    trailing: item.archived
                                        ? const OmniStatusTag(
                                            label: '已归档',
                                            tone: OmniStatusTone.neutral,
                                          )
                                        : highlighted
                                        ? Icon(
                                            LucideIcons.cornerDownLeft,
                                            size: 15,
                                            color: palette.textTertiary,
                                          )
                                        : null,
                                    onTap: () =>
                                        Navigator.of(context).pop(item.id),
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
