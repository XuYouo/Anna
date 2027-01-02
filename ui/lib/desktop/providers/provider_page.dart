import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:ui/desktop/desktop_controller.dart';
import 'package:ui/desktop/desktop_models.dart';
import 'package:ui/desktop/providers/desktop_provider.dart';
import 'package:ui/desktop/providers/agent_registry.dart';
import 'package:ui/desktop/providers/agent_catalog.dart';
import 'package:ui/desktop/runtime/desktop_runtime.dart';
import 'package:ui/desktop/desktop_window_chrome.dart';
import 'package:ui/desktop/shell/workbench_sheet.dart';
import 'package:ui/desktop/shell/desktop_detail.dart';
import 'package:ui/desktop/shell/desktop_input_field.dart';
import 'package:ui/desktop/shell/desktop_notifications.dart';
import 'package:ui/theme/theme_context.dart';
import 'package:ui/widgets/agent_brand_icon.dart';
import 'package:ui/widgets/flclash/popup.dart';
import 'package:ui/widgets/glass_popup.dart';
import 'package:ui/widgets/omni_menu.dart';
import 'package:ui/services/provider_presets.dart';
import 'package:ui/widgets/model_identity_label.dart';
import 'package:ui/widgets/provider_preset_strip.dart';
import 'package:ui/widgets/provider_vendor_icon.dart';
import 'package:ui/widgets/settings_ui.dart';
import 'package:ui/desktop/workspace/interactive_terminal.dart';
import 'package:url_launcher/url_launcher.dart';

part 'registry_page.dart';
part 'agent_settings.dart';

enum _ProviderKind { local, api }

class DesktopProvidersPage extends StatefulWidget {
  const DesktopProvidersPage({
    super.key,
    required this.controller,
    required this.onSelected,
    required this.onOpenRegistry,
    required this.onOpenRuntime,
    this.initialPresetId,
    this.conversationId,
  });
  final DesktopWorkbenchController controller;
  final String? conversationId;
  final String? initialPresetId;
  final ValueChanged<AgentCliPreset> onSelected;
  final VoidCallback onOpenRegistry;
  final VoidCallback onOpenRuntime;
  @override
  State<DesktopProvidersPage> createState() => DesktopProvidersPageState();
}

class DesktopProvidersPageState extends State<DesktopProvidersPage> {
  final _editor = GlobalKey<_ProviderEditorState>();
  DesktopProvider? _profile;
  final _agentEditor = GlobalKey<_AgentLaunchEditorState>();
  AgentCliPreset? _editingAgent;
  String? _selected;
  String? get selectedPresetId => _selected;
  _ProviderKind? _editing;
  bool get editing => _editing != null;
  bool _removing = false;
  bool get busy =>
      _removing ||
      _editor.currentState?.loading == true ||
      _agentEditor.currentState?.saving == true;
  bool get hasChanges =>
      _editor.currentState?.hasChanges == true ||
      _agentEditor.currentState?.changed == true;

  @override
  void initState() {
    super.initState();
    _selected =
        widget.initialPresetId ??
        c.recordById(widget.conversationId)?.presetId ??
        c.defaultPresetId;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(c.fillBundledCatalog());
    });
  }

  void closeEditor([DesktopProvider? profile]) {
    setState(() {
      _editing = null;
      _profile = null;
      _editingAgent = null;
      if (profile != null) {
        _selected = profile.id;
        _checks.remove(profile.id);
      }
      error = null;
    });
  }

  DesktopWorkbenchController get c => widget.controller;
  final _checks = <String, String>{};
  final _checking = <String>{};
  String? error;

  Future<void> _probe(AgentCliPreset preset) async {
    if (!_checking.add(preset.id)) return;
    setState(() {
      _checks.remove(preset.id);
      error = null;
    });
    Directory? temporary;
    try {
      final directory = c.recordById(widget.conversationId)?.cwd;
      if (directory == null) {
        temporary = await Directory.systemTemp.createTemp('omni-check-');
      }
      final result = await c.checkProvider(
        preset,
        directory ?? temporary!.path,
      );
      _checks[preset.id] = [
        'ACP 已连接',
        if (result.model != null) result.model!,
        if (result.models > 0) '${result.models} 个模型',
        if (result.modes.isNotEmpty) '${result.modes.length} 种模式',
      ].join(' · ');
    } catch (e) {
      _checks[preset.id] = '连接失败 · ${workbenchError(e)}';
    } finally {
      if (temporary != null && await temporary.exists()) {
        await temporary.delete(recursive: true);
      }
      _checking.remove(preset.id);
      if (mounted) setState(() {});
    }
  }

  Future<void> _testModel(DesktopProvider profile) async {
    final model = await showWorkbenchSheet<String>(
      context,
      (ctx) => WorkbenchSheet(
        title: '测试模型回复',
        height: 330,
        subtitle:
            '将向 ${profile.baseUrl} 发送一条只要求回复 OK 的测试消息，可能产生费用。不会发送项目或聊天记录。',
        child: ListView(
          children: [
            for (final id in profile.models)
              OmniSettingsTile(
                title: id,
                translateText: false,
                leading: ProviderVendorIcon.model(
                  id,
                  fallbackAgentId: profile.id,
                ),
                onTap: () => Navigator.pop(ctx, id),
              ),
          ],
        ),
      ),
      width: 510,
    );
    if (!mounted || model == null || !_checking.add(profile.id)) return;
    setState(() {
      _checks[profile.id] = '正在测试 $model…';
      error = null;
    });
    try {
      final duration = await c.testProviderModel(profile, model);
      _checks[profile.id] =
          '已收到 $model 回复 · ${(duration.inMilliseconds / 1000).toStringAsFixed(1)} 秒';
    } catch (e) {
      _checks[profile.id] = '请求失败 · ${workbenchError(e)}';
    } finally {
      _checking.remove(profile.id);
      if (mounted) setState(() {});
    }
  }

  void _edit([DesktopProvider? provider]) {
    setState(() {
      _profile = provider;
      _editing = _ProviderKind.api;
    });
  }

  void _editLauncher([AgentCliPreset? preset]) {
    setState(() {
      _editingAgent = preset;
      _editing = _ProviderKind.local;
    });
  }

  Future<void> _addProvider(BuildContext source) async {
    final anchor = glassPopupAnchorFromContext(source);
    if (anchor == null) return;
    final kind = await showOmniMenu<_ProviderKind>(
      context: context,
      sourceContext: source,
      anchor: anchor,
      width: 218,
      items: [
        for (final option in [
          (
            _ProviderKind.local,
            LucideIcons.terminal,
            '添加本地命令',
            'add-custom-preset-button',
          ),
          (
            _ProviderKind.api,
            LucideIcons.keyRound,
            '添加 API 提供商',
            'add-api-provider',
          ),
        ])
          OmniPopupMenuItem(
            key: ValueKey(option.$4),
            value: option.$1,
            child: Row(
              children: [
                Icon(option.$2, size: OmniMenuStyle.iconSize),
                const SizedBox(width: OmniMenuStyle.iconGap),
                Expanded(child: Text(option.$3)),
              ],
            ),
          ),
      ],
    );
    if (!mounted || kind == null) return;
    if (kind == _ProviderKind.local) {
      _editLauncher();
    } else {
      _edit();
    }
  }

  Future<void> _removeLauncher(AgentCliPreset p) async {
    if (_removing ||
        !await confirmWorkbenchAction(
          context,
          title: '移除「${p.name}」？',
          message: '将移除此启动配置并暂停相关定时任务。程序、账号目录和历史对话会保留，已有会话可切换提供商后继续。',
          action: '移除',
          destructive: true,
        ) ||
        !mounted) {
      return;
    }
    setState(() => _removing = true);
    try {
      await c.removeAgentLauncher(p.id);
      if (mounted && _selected == p.id) _select(c.defaultPresetId);
    } catch (e) {
      if (mounted) setState(() => error = workbenchError(e));
    } finally {
      if (mounted) setState(() => _removing = false);
    }
  }

  void _select(String id) => setState(() {
    _selected = id;
    error = null;
  });

  Future<void> _remove(DesktopProvider p) async {
    if (!await confirmWorkbenchAction(
      context,
      title: '移除「${p.name}」？',
      message: '将移除配置和钥匙串中的密钥，暂停相关定时任务。已有对话记录会保留，切换到其他提供商后可继续。',
      action: '移除',
      destructive: true,
    )) {
      return;
    }
    try {
      await c.removeProvider(p.id);
    } catch (e) {
      if (mounted) setState(() => error = workbenchError(e));
    }
  }

  Widget _row(AgentCliPreset p, bool active) {
    final colors = context.omniPalette;
    final cached = c.catalogFor(p.id);
    final installed = c.isPresetInstalled(p);
    final profile = c.providerFor(p.id);
    final failed = c.agentFailure(p.id) != null;
    final connected = profile != null || installed && cached?.ready == true;
    final checking = c.inspectingAgent(p.id);
    final hint = profile != null
        ? '${profile.models.length} 个模型'
        : !installed
        ? '未安装'
        : failed
        ? '检测失败'
        : cached == null
        ? (checking ? '检测中…' : '待检测')
        : _authLabel(cached);
    final color = failed
        ? Theme.of(context).colorScheme.error
        : connected
        ? const Color(0xff18af79)
        : colors.textTertiary;
    return Material(
      color: active
          ? colors.textPrimary.withValues(alpha: .075)
          : Colors.transparent,
      borderRadius: BorderRadius.circular(9),
      child: InkWell(
        key: ValueKey('provider-use-${p.id}'),
        borderRadius: BorderRadius.circular(9),
        onTap: () => _select(p.id),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          child: Row(
            children: [
              AgentBrandIcon(
                agentId: p.id,
                size: 19,
                fallbackColor: colors.textSecondary,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            p.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w500,
                              color: installed
                                  ? colors.textPrimary
                                  : colors.textSecondary,
                            ),
                          ),
                        ),
                        if (cached?.version?.isNotEmpty == true &&
                            installed) ...[
                          const SizedBox(width: 5),
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 72),
                            child: Text(
                              'v${cached!.version!.replaceFirst(RegExp(r"^v"), "")}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11,
                                color: colors.textTertiary,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 2),
                    Row(
                      children: [
                        if (checking)
                          const SizedBox.square(
                            dimension: 9,
                            child: CircularProgressIndicator(strokeWidth: 1.4),
                          )
                        else
                          DecoratedBox(
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: color,
                            ),
                            child: const SizedBox.square(dimension: 6),
                          ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            hint,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              color: colors.textSecondary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              if (c.defaultPresetId == p.id)
                Tooltip(
                  message: '默认提供商',
                  child: Icon(
                    Icons.star_rounded,
                    size: 15,
                    color: colors.textSecondary,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _navigation(List<AgentCliPreset> presets, AgentCliPreset current) {
    final colors = context.omniPalette;
    return ListView(
      primary: false,
      key: const PageStorageKey('settings-providers'),
      padding: const EdgeInsets.only(right: 12, bottom: 16),
      children: [
        _AgentHeading(
          '本机智能体',
          action: TextButton.icon(
            key: const ValueKey('open-registry'),
            icon: const Icon(LucideIcons.library, size: 13),
            label: const Text('ACP 目录', style: TextStyle(fontSize: 12)),
            style: TextButton.styleFrom(
              foregroundColor: colors.textSecondary,
              padding: const EdgeInsets.symmetric(horizontal: 6),
            ),
            onPressed: widget.onOpenRegistry,
          ),
        ),
        for (final p in presets)
          if (c.providerFor(p.id) == null) _row(p, p.id == current.id),
        const SizedBox(height: 16),
        _AgentHeading(
          'API 提供商',
          action: DesktopToolbarIconButton(
            tooltip: '添加 API 提供商',
            icon: LucideIcons.plus,
            onPressed: () => _edit(),
          ),
        ),
        for (final p in c.providers) _row(p.preset, p.id == current.id),
        if (c.providers.isEmpty)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => _edit(),
              icon: Icon(
                LucideIcons.keyRound,
                size: 15,
                color: colors.textSecondary,
              ),
              label: Text(
                '连接自己的模型',
                style: TextStyle(color: colors.textSecondary),
              ),
            ),
          ),
        const SizedBox(height: 16),
        Divider(height: 1, color: colors.borderSubtle),
        const SizedBox(height: 10),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            key: const ValueKey('node-settings'),
            onPressed: widget.onOpenRuntime,
            icon: Icon(
              LucideIcons.package,
              size: 15,
              color: colors.textSecondary,
            ),
            label: Text(
              'Node.js 运行环境',
              style: TextStyle(color: colors.textSecondary),
            ),
          ),
        ),
      ],
    );
  }

  Widget _agentContent(
    AgentCliPreset p, {
    EdgeInsetsGeometry padding = const EdgeInsets.only(bottom: 30),
  }) {
    final colors = context.omniPalette;
    final installed = c.isPresetInstalled(p);
    final current = c.recordById(widget.conversationId)?.presetId == p.id;
    final profile = c.providerFor(p.id);
    final cached = c.catalogFor(p.id);
    final testing = _checking.contains(p.id);
    final checking = c.inspectingAgent(p.id);
    final updated = _timeLabel(cached?.checkedAt);
    final errorMessage = c.agentFailure(p.id);
    return ListView(
      key: PageStorageKey('agent-pane-${p.id}'),
      primary: false,
      padding: padding,
      children: [
        Row(
          children: [
            AgentBrandIcon(
              agentId: p.id,
              size: 23,
              fallbackColor: colors.textSecondary,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    p.name,
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w600,
                      color: colors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    [
                      if (profile != null)
                        profile.api.label
                      else if (!installed)
                        '未安装'
                      else if (cached != null) ...[
                        _authLabel(cached, detail: true),
                        if (cached.version?.isNotEmpty == true)
                          'v${cached.version!.replaceFirst(RegExp(r"^v"), "")}',
                      ] else
                        '已找到启动程序',
                      if (current) '当前会话',
                    ].join(' · '),
                    style: TextStyle(fontSize: 12, color: colors.textSecondary),
                  ),
                ],
              ),
            ),
            DesktopToolbarIconButton(
              tooltip: c.defaultPresetId == p.id ? '默认提供商' : '设为默认提供商',
              icon: LucideIcons.star,
              active: c.defaultPresetId == p.id,
              onPressed: installed ? () => c.setDefaultPreset(p.id) : null,
            ),
            if (installed && !current && widget.conversationId != null)
              TextButton(
                onPressed: () => widget.onSelected(p),
                child: const Text('切换至此'),
              ),
          ],
        ),
        const SizedBox(height: 14),
        if (profile == null) ...[
          Row(
            children: [
              Expanded(
                child: Text(
                  checking
                      ? '正在检测账号和模型…'
                      : updated.isEmpty
                      ? '尚未检测模型'
                      : '上次检测 · $updated',
                  style: TextStyle(fontSize: 12, color: colors.textSecondary),
                ),
              ),
              TextButton.icon(
                key: ValueKey('detect-${p.id}'),
                onPressed: checking ? null : () => c.inspectAgent(p),
                icon: const Icon(LucideIcons.refreshCw, size: 13),
                label: const Text('重新检测'),
              ),
            ],
          ),
          if (errorMessage != null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: SelectableText(
                '${cached == null ? "" : "以下为上次检测结果。"}$errorMessage',
                style: TextStyle(
                  fontSize: 12.5,
                  color: Theme.of(context).colorScheme.error,
                ),
              ),
            ),
          if (!installed)
            _InstallHint(preset: p)
          else
            _AgentAccount(
              key: ValueKey('account-${p.id}'),
              preset: p,
              controller: c,
              onAdded: _select,
            ),
          _LaunchSummary(
            preset: p,
            controller: c,
            onEdit: () => _editLauncher(p),
            onRemove: p.builtIn || _removing ? null : () => _removeLauncher(p),
          ),
        ] else ...[
          DesktopDetailSection(
            title: '连接',
            children: [
              _SettingLine('服务地址', profile.baseUrl),
              _SettingLine('API Key', profile.hasCredential ? '已存入钥匙串' : '未设置'),
              _SettingLine('工具调用', profile.tools ? '允许' : '关闭'),
            ],
          ),
          Wrap(
            spacing: 5,
            runSpacing: 4,
            children: [
              TextButton.icon(
                icon: const Icon(LucideIcons.pencil, size: 14),
                onPressed: () => _edit(profile),
                label: const Text('编辑提供商'),
              ),
              TextButton.icon(
                icon: const Icon(LucideIcons.plugZap, size: 14),
                onPressed: testing ? null : () => _probe(p),
                label: const Text('检查 ACP 连接'),
              ),
              TextButton.icon(
                key: ValueKey('test-model-${p.id}'),
                icon: const Icon(LucideIcons.activity, size: 14),
                onPressed: testing ? null : () => _testModel(profile),
                label: const Text('测试模型回复'),
              ),
              DesktopToolbarIconButton(
                tooltip: '移除提供商',
                icon: LucideIcons.trash2,
                onPressed: () => _remove(profile),
              ),
            ],
          ),
          if (_checks[p.id] != null)
            SelectableText(
              _checks[p.id]!,
              style: TextStyle(fontSize: 12.5, color: colors.textSecondary),
            ),
          const SizedBox(height: 18),
        ],
        if (installed || cached != null)
          _AgentModelList(
            key: ValueKey('models-${p.id}'),
            preset: p,
            controller: c,
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (editing) {
      if (_editing == _ProviderKind.local) {
        return _AgentLaunchEditor(
          key: _agentEditor,
          preset: _editingAgent,
          controller: c,
          onFinish: (id) {
            if (id != null) _selected = id;
            closeEditor();
          },
        );
      }
      return _ProviderEditor(
        key: _editor,
        controller: c,
        profile: _profile,
        onFinish: closeEditor,
      );
    }
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        final items = c.presetsOrderedByAvailability;
        final selected =
            items.where((p) => p.id == _selected).firstOrNull ?? items.first;
        return DesktopDetailPane(
          title: '模型提供商',
          maxWidth: 1100,
          error: error,
          busy: c.refreshingAgents,
          actions: [
            TextButton.icon(
              key: const ValueKey('refresh-all-agents'),
              onPressed: c.refreshingAgents ? null : c.refreshAllAgents,
              icon: const Icon(LucideIcons.refreshCw, size: 15),
              label: Text(c.refreshingAgents ? '正在检测…' : '全部重新检测'),
            ),
            FlClashPopupSource(
              color: Theme.of(context).colorScheme.primary,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(9),
              ),
              glass: false,
              builder: (source) => FilledButton.icon(
                key: const ValueKey('provider-add'),
                icon: const Icon(LucideIcons.plus, size: 15),
                onPressed: () => _addProvider(source),
                label: const Text('添加提供商'),
              ),
            ),
          ],
          bodyBuilder: (context, contentPadding) => Column(
            children: [
              Padding(
                padding: contentPadding,
                child: const NodeTransferProgress(),
              ),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, box) {
                    final contentWidth = math.max(
                      0.0,
                      box.maxWidth - contentPadding.horizontal,
                    );
                    if (contentWidth < 550) {
                      return Column(
                        children: [
                          Padding(
                            padding: contentPadding,
                            child: Row(
                              children: [
                                Expanded(
                                  child: OmniSettingsDropdown<String>(
                                    dropdownKey: const ValueKey(
                                      'provider-list',
                                    ),
                                    value: selected.id,
                                    compact: true,
                                    showSelectedLeading: true,
                                    maxWidth: contentWidth,
                                    searchHint: '搜索提供商',
                                    options: [
                                      for (final p in items)
                                        OmniSettingsOption(
                                          value: p.id,
                                          label: p.name,
                                          leading: AgentBrandIcon(
                                            agentId: p.id,
                                            size: 16,
                                          ),
                                        ),
                                    ],
                                    onChanged: (id) {
                                      if (id != null) _select(id);
                                    },
                                  ),
                                ),
                                TextButton(
                                  key: const ValueKey('open-registry'),
                                  onPressed: widget.onOpenRegistry,
                                  child: const Text('ACP 目录'),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 15),
                          Expanded(
                            child: _agentContent(
                              selected,
                              padding: contentPadding.copyWith(bottom: 30),
                            ),
                          ),
                        ],
                      );
                    }
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SizedBox(width: contentPadding.left),
                        SizedBox(
                          width: (contentWidth * .284).clamp(195, 254),
                          child: _navigation(items, selected),
                        ),
                        VerticalDivider(
                          width: 1,
                          thickness: .65,
                          color: context.omniPalette.borderSubtle,
                        ),
                        SizedBox(width: contentWidth < 710 ? 18 : 28),
                        Expanded(
                          child: _agentContent(
                            selected,
                            padding: EdgeInsets.fromLTRB(
                              0,
                              0,
                              contentPadding.right,
                              30,
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _ProviderEditor extends StatefulWidget {
  const _ProviderEditor({
    super.key,
    required this.controller,
    required this.onFinish,
    this.profile,
  });
  final DesktopWorkbenchController controller;
  final ValueChanged<DesktopProvider?> onFinish;
  final DesktopProvider? profile;

  @override
  State<_ProviderEditor> createState() => _ProviderEditorState();
}

class _ProviderEditorState extends State<_ProviderEditor> {
  DesktopProvider? get previous => widget.profile;

  // A desktop API connection only offers protocols supported by its
  // adapter. Interactive account sign-in belongs to local agents.
  static final _presets = kProviderPresets
      .where(
        (item) =>
            !item.isChatGptOAuth &&
            item.wireProtocol != ProviderWireProtocol.geminiInteractions,
      )
      .toList(growable: false);

  String get _presetValue {
    final url = base.text.trim().replaceFirst(RegExp(r'/+$'), '');
    return _presets.where((item) => item.baseUrl == url).firstOrNull?.value ??
        'custom';
  }

  void _selectWire(DesktopWireApi? value) {
    if (loading || value == null || value == api) return;
    final target = switch (_presetValue) {
      'openai_compatible' when value == DesktopWireApi.anthropic => 'anthropic',
      'anthropic' when value != DesktopWireApi.anthropic => 'openai_compatible',
      _ => null,
    };
    if (previous == null && target != null) {
      _usePreset(
        _presets.firstWhere((item) => item.value == target),
        protocol: value,
      );
    } else {
      setState(() => api = value);
    }
  }

  Future<void> _usePreset(
    ProviderPresetOption preset, {
    DesktopWireApi? protocol,
  }) async {
    if (loading) return;
    if (preset.value == _presetValue) {
      if (name.text.trim().isEmpty && !preset.isCustom) {
        name.text = preset.resolvedDefaultName(english: false);
      }
      return;
    }
    if ((secret.text.isNotEmpty || models.text.isNotEmpty) &&
        !await confirmWorkbenchAction(
          context,
          title: '切换服务商？',
          message: '将清空当前表单中未保存的密钥与模型列表，避免把密钥发送到其他地址。',
          action: '切换',
        )) {
      return;
    }
    if (!mounted) return;
    setState(() {
      error = null;
      if (isDefaultPresetName(name.text)) {
        name.text = preset.isCustom
            ? ''
            : preset.resolvedDefaultName(english: false);
      }
      base.text = preset.baseUrl;
      secret.clear();
      models.clear();
      api =
          protocol ??
          switch (preset.wireProtocol) {
            ProviderWireProtocol.anthropicMessages => DesktopWireApi.anthropic,
            ProviderWireProtocol.openAiResponses => DesktopWireApi.responses,
            _ => DesktopWireApi.chat,
          };
    });
  }

  late final id = previous?.id ?? DesktopProvider.newId();
  late final name = TextEditingController(text: previous?.name);
  late final base = TextEditingController(
    text: previous?.baseUrl ?? 'https://api.openai.com/v1',
  );
  final secret = TextEditingController();
  late final models = TextEditingController(text: previous?.models.join('\n'));
  late final contextSize = TextEditingController(
    text: '${previous?.contextSize ?? 128000}',
  );
  late final output = TextEditingController(
    text: '${previous?.maxOutput ?? 8192}',
  );
  late DesktopWireApi api = previous?.api ?? DesktopWireApi.chat;
  late bool tools = previous?.tools ?? true;
  late bool vision = previous?.vision ?? false;
  late bool reasoning = previous?.reasoning ?? false;
  late bool makeDefault = previous == null
      ? widget.controller.providers.isEmpty
      : widget.controller.defaultPresetId == id;
  bool withoutKey = false;
  bool loading = false;
  bool get hasChanges =>
      name.text != (previous?.name ?? '') ||
      base.text != (previous?.baseUrl ?? 'https://api.openai.com/v1') ||
      secret.text.isNotEmpty ||
      models.text != (previous?.models.join('\n') ?? '') ||
      api != (previous?.api ?? DesktopWireApi.chat) ||
      contextSize.text != (previous?.contextSize ?? 128000).toString() ||
      output.text != (previous?.maxOutput ?? 8192).toString() ||
      tools != (previous?.tools ?? true) ||
      vision != (previous?.vision ?? false) ||
      reasoning != (previous?.reasoning ?? false) ||
      withoutKey;
  String? error;
  List<String> get _ids => models.text
      .split(RegExp(r'[\n,，]+'))
      .map((v) => v.trim())
      .where((v) => v.isNotEmpty)
      .toSet()
      .toList();

  @override
  void dispose() {
    for (final field in [name, base, secret, models, contextSize, output]) {
      field.dispose();
    }
    super.dispose();
  }

  String _root() => DesktopProvider.normalizeUrl(base.text, api);

  Future<void> _discover() async {
    if (loading) return;
    setState(() {
      loading = true;
      error = null;
    });
    try {
      final url = _root();
      final protocol = api;
      var key = withoutKey ? '' : secret.text.trim();
      if (!withoutKey && key.isEmpty && previous?.hasCredential == true) {
        if (previous?.baseUrl != url || previous?.api != protocol) {
          throw StateError('地址或协议已更改，请重新填写密钥');
        }
        key = await widget.controller.providerService.credential(previous!);
      }
      final ids = await widget.controller.providerService.fetchModels(
        api: protocol,
        baseUrl: url,
        key: key,
      );
      if (!mounted || base.text.isEmpty || url != _root() || protocol != api) {
        return;
      }
      final selected = await showWorkbenchSheet<List<String>>(
        context,
        (_) => _ModelSearch(ids: ids, selected: _ids),
      );
      if (selected != null && mounted) models.text = selected.join('\n');
    } catch (e) {
      error = workbenchError(e);
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> _save() async {
    if (loading) return;
    setState(() {
      loading = true;
      error = null;
    });
    try {
      final key = secret.text.trim();
      final profile = DesktopProvider(
        id: id,
        name: name.text.trim(),
        baseUrl: _root(),
        api: api,
        models: _ids,
        hasCredential:
            !withoutKey && (key.isNotEmpty || previous?.hasCredential == true),
        tools: tools,
        vision: vision,
        reasoning: reasoning,
        revision: (previous?.revision ?? 0) + 1,
        contextSize: int.tryParse(contextSize.text.trim()) ?? 0,
        maxOutput: int.tryParse(output.text.trim()) ?? 0,
      );
      profile.validate();
      if (previous != null &&
          (profile.baseUrl != previous!.baseUrl ||
              profile.api != previous!.api)) {
        if (!await confirmWorkbenchAction(
          context,
          title: '更换模型服务地址或协议？',
          message: '后续请求和交接内容将发送到 ${profile.baseUrl}。原会话会重置连接，相关定时任务将暂停。',
          action: '更换',
        )) {
          if (mounted) setState(() => loading = false);
          return;
        }
      }
      if (!mounted) return;
      await widget.controller.saveProvider(
        profile,
        key: key.isEmpty ? null : key,
        makeDefault: makeDefault,
      );
      if (mounted) widget.onFinish(profile);
    } catch (e) {
      if (mounted) {
        setState(() {
          error = workbenchError(e);
          loading = false;
        });
      }
    }
  }

  Widget _toggle(
    String title,
    bool value,
    ValueChanged<bool> changed, {
    String? subtitle,
  }) => OmniSettingsTile(
    title: title,
    subtitle: subtitle,
    translateText: false,
    padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 10),
    onTap: () => changed(!value),
    trailing: OmniSettingsSwitch(
      compact: true,
      value: value,
      onToggle: changed,
    ),
  );

  @override
  Widget build(BuildContext context) => DesktopDetailPane(
    title: previous == null ? '添加 API 提供商' : '编辑 API 提供商',
    busy: loading,
    error: error,
    subtitle: '连接模型服务，选择此工作台可以使用的模型。',
    actions: [
      TextButton(
        onPressed: loading ? null : () => widget.onFinish(null),
        child: const Text('取消'),
      ),
      FilledButton(
        key: const ValueKey('provider-save'),
        onPressed: loading ? null : _save,
        child: const Text('保存'),
      ),
    ],
    bodyBuilder: (context, contentPadding) => AbsorbPointer(
      absorbing: loading,
      child: ListView(
        padding: contentPadding.copyWith(top: 4, bottom: 34),
        children: [
          if (previous == null) ...[
            ProviderPresetStrip(
              presets: _presets,
              selectedValue: _presetValue,
              english: false,
              enabled: !loading,
              onSelected: _usePreset,
            ),
            const SizedBox(height: 10),
          ],
          WorkbenchField(
            name,
            '名称',
            key: const ValueKey('provider-name'),
            hint: '例如，本地模型',
            autofocus: true,
          ),
          OmniSettingsTile(
            title: '接口协议',
            translateText: false,
            showChevron: false,
            padding: const EdgeInsets.fromLTRB(2, 8, 0, 8),
            trailing: OmniSettingsDropdown<DesktopWireApi>(
              dropdownKey: const ValueKey('provider-protocol'),
              compact: true,
              maxWidth: 252,
              menuMinWidth: 232,
              value: api,
              options: [
                for (final value in DesktopWireApi.values)
                  OmniSettingsOption(value: value, label: value.label),
              ],
              onChanged: _selectWire,
            ),
          ),
          WorkbenchField(
            base,
            '服务地址',
            key: const ValueKey('provider-url'),
            onChanged: (_) => setState(() {}),
            hint: 'http://127.0.0.1:11434/v1',
          ),
          WorkbenchField(
            secret,
            previous?.hasCredential == true
                ? 'API 密钥（留空保留原密钥）'
                : 'API 密钥（本地服务可留空）',
            key: const ValueKey('provider-key'),
            obscure: true,
            enabled: !withoutKey,
          ),
          if (previous?.hasCredential == true)
            _toggle(
              '移除已保存的密钥',
              withoutKey,
              (v) => setState(() => withoutKey = v),
            ),
          Row(
            children: [
              Expanded(
                child: Text(
                  '密钥保存在 macOS 钥匙串',
                  style: TextStyle(
                    fontSize: 12,
                    color: context.omniPalette.textSecondary,
                  ),
                ),
              ),
              TextButton.icon(
                key: const ValueKey('provider-discover'),
                onPressed: loading ? null : _discover,
                icon: const Icon(LucideIcons.refreshCw, size: 14),
                label: const Text('获取模型列表'),
              ),
            ],
          ),
          WorkbenchField(
            models,
            '模型 ID，每行一个，第一行为默认模型',
            key: const ValueKey('provider-models'),
            lines: 4,
          ),
          Row(
            children: [
              Expanded(child: WorkbenchField(contextSize, '上下文窗口（tokens）')),
              const SizedBox(width: 12),
              Expanded(child: WorkbenchField(output, '最大输出（tokens）')),
            ],
          ),
          const SizedBox(height: 15),
          DesktopDetailSection(
            title: '模型能力与偏好',
            children: [
              _toggle(
                '允许工具调用',
                tools,
                (v) => setState(() => tools = v),
                subtitle: '关闭后仅对话，不自动加载项目指令或技能，适合不支持工具的模型。',
              ),
              _toggle('支持图片输入', vision, (v) => setState(() => vision = v)),
              _toggle(
                '支持推理强度',
                reasoning,
                (v) => setState(() => reasoning = v),
              ),
              if (widget.controller.defaultPresetId != id)
                _toggle(
                  '用作新会话默认提供商',
                  makeDefault,
                  (v) => setState(() => makeDefault = v),
                ),
            ],
          ),
        ],
      ),
    ),
  );
}

class _ModelSearch extends StatefulWidget {
  const _ModelSearch({required this.ids, required this.selected});
  final List<String> ids;
  final List<String> selected;
  @override
  State<_ModelSearch> createState() => _ModelSearchState();
}

class _ModelSearchState extends State<_ModelSearch> {
  late final selected = widget.selected.toSet();
  final search = TextEditingController();
  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final visible = {...widget.ids, ...widget.selected}
        .where((e) => e.toLowerCase().contains(search.text.toLowerCase()))
        .toList();
    return WorkbenchSheet(
      title: '选择模型',
      actions: [
        FilledButton(
          onPressed: selected.isEmpty
              ? null
              : () => Navigator.pop(context, selected.toList()),
          child: Text('确认选择（${selected.length}）'),
        ),
        TextButton(
          onPressed: () => setState(() => selected.addAll(visible)),
          child: const Text('全选搜索结果'),
        ),
        TextButton(
          onPressed: () => setState(() => selected.clear()),
          child: const Text('清空'),
        ),
      ],
      child: Column(
        children: [
          WorkbenchField(
            search,
            '搜索模型 ID',
            autofocus: true,
            onChanged: (_) => setState(() {}),
          ),
          Expanded(
            child: ListView.builder(
              itemCount: visible.length,
              itemBuilder: (_, i) {
                final model = visible[i];
                return CheckboxListTile(
                  dense: true,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: ModelIdentityLabel(modelId: model),
                  value: selected.contains(model),
                  onChanged: (v) => setState(() {
                    if (v == true) {
                      selected.add(model);
                    } else {
                      selected.remove(model);
                    }
                  }),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class NodeTransferProgress extends StatelessWidget {
  const NodeTransferProgress({super.key});

  @override
  Widget build(BuildContext context) {
    final runtime = DesktopNodeRuntime.shared;
    return ListenableBuilder(
      listenable: runtime,
      builder: (context, _) {
        if (!runtime.preparing) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      runtime.status,
                      style: TextStyle(
                        fontSize: 12,
                        color: context.omniPalette.textSecondary,
                      ),
                    ),
                  ),
                  DesktopToolbarIconButton(
                    tooltip: '取消下载',
                    icon: LucideIcons.x,
                    onPressed: runtime.cancelDownload,
                  ),
                ],
              ),
              LinearProgressIndicator(value: runtime.progress, minHeight: 2),
            ],
          ),
        );
      },
    );
  }
}

class DesktopNodePage extends StatefulWidget {
  const DesktopNodePage({super.key});
  @override
  State<DesktopNodePage> createState() => _DesktopNodePageState();
}

class _DesktopNodePageState extends State<DesktopNodePage> {
  final runtime = DesktopNodeRuntime.shared;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _check();
    });
  }

  Future<void> _check({bool install = false}) async {
    try {
      if (install) {
        await runtime.ensureReady();
      } else {
        await runtime.inspect();
      }
    } catch (_) {
      // The shared download state reports the actionable failure inline.
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: runtime,
    builder: (context, _) {
      final info = runtime.selected;
      final loading =
          runtime.preparing || runtime.phase == DesktopNodePhase.detecting;
      return DesktopDetailPane(
        title: '运行环境',
        subtitle: '内置适配器和 API 提供商使用 Node.js。本机 ACP 命令保留自己的运行环境。',
        actions: [
          if (info == null && !loading)
            FilledButton.icon(
              key: const ValueKey('node-prepare'),
              icon: const Icon(LucideIcons.download, size: 15),
              onPressed: () => _check(install: true),
              label: const Text('立即准备'),
            ),
          TextButton.icon(
            onPressed: loading ? null : _check,
            icon: const Icon(LucideIcons.refreshCw, size: 15),
            label: const Text('重新检测'),
          ),
        ],
        bodyBuilder: (context, contentPadding) => ListView(
          padding: contentPadding,
          children: [
            DesktopDetailSection(
              title: 'Node.js',
              children: [
                if (runtime.preparing)
                  const NodeTransferProgress()
                else
                  OmniSettingsTile(
                    icon: LucideIcons.package,
                    translateText: false,
                    showChevron: false,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 2,
                      vertical: 16,
                    ),
                    title: runtime.status,
                    subtitle: info?.path ?? '首次使用适配器时自动准备，也可以现在下载。',
                  ),
                for (final row in const [
                  (
                    '优先使用本机版本',
                    '自动查找 Node.js ≥ ${DesktopNodeRuntime.minimumVersion}，包括 Homebrew、nvm、fnm 和 Volta。',
                  ),
                  (
                    '按需下载',
                    '本机没有兼容版本时，按当前 Mac 架构从 nodejs.org 下载约 50 MB。校验通过后在应用目录中离线复用。',
                  ),
                  ('系统环境', '专用副本仅供本应用使用，不会替换本机 Node.js 或更改终端设置。'),
                ])
                  OmniSettingsTile(
                    title: row.$1,
                    subtitle: row.$2,
                    translateText: false,
                    showChevron: false,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 2,
                      vertical: 16,
                    ),
                  ),
              ],
            ),
          ],
        ),
      );
    },
  );
}

class _InlineAgentLogin extends StatefulWidget {
  const _InlineAgentLogin({
    required this.preset,
    required this.onSuccess,
    required this.enabled,
  });
  final AgentCliPreset preset;
  final bool enabled;
  final VoidCallback onSuccess;
  @override
  State<_InlineAgentLogin> createState() => _InlineAgentLoginState();
}

class _InlineAgentLoginState extends State<_InlineAgentLogin> {
  final _keyField = TextEditingController();
  String? keyMethod;
  // A device authorization code must remain visible after the browser opens.
  // Only keep the agent message while the authorization is in progress.
  String? _authorizationPrompt;
  DesktopAgentLogin? login;
  String? error;
  String? active;

  @override
  void initState() {
    super.initState();
    _discover();
  }

  @override
  void dispose() {
    _keyField.dispose();
    login?.close().ignore();
    super.dispose();
  }

  Future<void> _discover() async {
    try {
      final match = await DesktopAgentLogin.discover(widget.preset);
      if (!mounted) {
        await match.close();
        return;
      }
      setState(() => login = match);
    } catch (e) {
      if (mounted) setState(() => error = workbenchError(e));
    }
  }

  Future<void> _authenticate(String id) async {
    if (active != null || !mounted || !widget.enabled) return;
    final key = login!.acceptsKey(id) ? _keyField.text.trim() : null;
    if (key != null && key.isEmpty) {
      setState(() => error = '请输入 API Key');
      return;
    }
    _keyField.clear();
    setState(() {
      active = id;
      error = null;
    });
    try {
      final ok = await login!.authenticate(
        id,
        apiKey: key,
        authorize: (uri, message) async {
          if (!mounted ||
              !await confirmWorkbenchAction(
                context,
                title: '前往 ${uri.host} 登录？',
                message: '$message\n\n$uri',
                action: '在浏览器中打开',
              )) {
            return false;
          }
          if (!mounted || !widget.enabled) return false;
          setState(() => _authorizationPrompt = message);
          return launchUrl(uri, mode: LaunchMode.externalApplication);
        },
        terminal: (command, env) async {
          if (!mounted ||
              !await confirmWorkbenchAction(
                context,
                title: '启动终端登录？',
                message: [
                  formatCliArguments(command),
                  if (env.isNotEmpty) '环境变量 · ${env.keys.join('、')}',
                ].join('\n'),
                action: '启动',
              )) {
            return false;
          }
          if (!mounted) return false;
          return showAgentLogin(context, command, environment: env);
        },
      );
      if (!mounted) return;
      if (ok) {
        widget.onSuccess();
        return;
      }
      setState(() {
        active = null;
        error = '登录未完成';
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          active = null;
          error = workbenchError(e);
        });
      }
    } finally {
      if (mounted && _authorizationPrompt != null) {
        setState(() => _authorizationPrompt = null);
      }
    }
  }

  Future<void> _logout() async {
    if (!widget.enabled || active != null || login == null) return;
    if (!await confirmWorkbenchAction(
          context,
          title: '退出 ${widget.preset.name}？',
          message: '将退出这个配置目录下的账号。使用同一目录的命令行也会退出登录。',
          action: '退出登录',
          destructive: true,
        ) ||
        !mounted ||
        !widget.enabled) {
      return;
    }
    setState(() {
      active = 'logout';
      error = null;
    });
    try {
      await login!.logout();
      if (mounted) widget.onSuccess();
    } catch (e) {
      if (mounted) {
        setState(() {
          active = null;
          error = workbenchError(e);
        });
      }
    }
  }

  List<String>? _terminalCommand() {
    final p = widget.preset;
    if (!p.builtIn && p.homeVariable == null) return null;
    final command = switch (p.brandId) {
      'codex' => ['codex', 'login'],
      'claude-code' => ['claude', 'auth', 'login'],
      'opencode' => ['opencode', 'auth', 'login'],
      'gemini-cli' => ['gemini'],
      'kimi-code' => ['kimi', 'login'],
      _ => null,
    };
    if (command == null) return null;
    final file = resolveDesktopAgentExecutable(command.first);
    return file == null ? null : [file, ...command.skip(1)];
  }

  Future<void> _terminal(List<String> command) async {
    if (!widget.enabled || active != null) return;
    setState(() => active = 'terminal');
    try {
      final ok = await showAgentLogin(
        context,
        command,
        environment: widget.preset.launchEnvironment,
      );
      if (!mounted) return;
      if (ok) {
        widget.onSuccess();
        return;
      }
      setState(() {
        active = null;
        error = '终端登录未完成';
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          active = null;
          error = workbenchError(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final color = context.omniPalette;
    final enabled = active == null && widget.enabled;
    final command = _terminalCommand();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (login == null && error == null || active != null)
            const LinearProgressIndicator(minHeight: 2),
          const SizedBox(height: 6),
          Text(
            active != null
                ? '请完成授权，收起面板会中止登录。'
                : login?.methods.isEmpty == true
                ? '此智能体未提供 ACP 登录方式。可通过命令行完成配置后重新检测。'
                : '账号凭据由智能体保管，切换会同步影响同一配置目录下的命令行。',
            style: TextStyle(
              fontSize: 12.5,
              color: color.textSecondary,
              height: 1.4,
            ),
          ),
          if (_authorizationPrompt != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: SelectableText(
                _authorizationPrompt!,
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          if (error != null)
            SelectableText(
              error!,
              style: TextStyle(
                color: Theme.of(context).colorScheme.error,
                fontSize: 13,
              ),
            ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 4,
            runSpacing: 5,
            children: [
              if (login != null)
                for (final m in login!.methods)
                  TextButton.icon(
                    key: ValueKey('agent-auth-${m.id}'),
                    icon: Icon(
                      login!.acceptsKey(m.id)
                          ? LucideIcons.keyRound
                          : m.type == 'terminal'
                          ? LucideIcons.terminal
                          : LucideIcons.logIn,
                      size: 14,
                    ),
                    label: Text(switch (m.id) {
                      'chat-gpt' => 'ChatGPT 账号',
                      'chat-gpt-device-code' => '设备码登录',
                      _ => m.name,
                    }),
                    onPressed: !enabled
                        ? null
                        : () {
                            if (login!.acceptsKey(m.id)) {
                              setState(() => keyMethod = m.id);
                              return;
                            }
                            setState(() {
                              keyMethod = null;
                              _keyField.clear();
                            });
                            _authenticate(m.id);
                          },
                  ),
              if (command != null)
                TextButton.icon(
                  onPressed: enabled ? () => _terminal(command) : null,
                  icon: const Icon(LucideIcons.terminal, size: 14),
                  label: const Text('终端登录'),
                ),
              if (login?.supportsLogout == true &&
                  login?.status.state != 'unauthenticated')
                TextButton(
                  key: const ValueKey('agent-logout'),
                  onPressed: enabled ? _logout : null,
                  style: TextButton.styleFrom(
                    foregroundColor: Theme.of(context).colorScheme.error,
                  ),
                  child: const Text('退出登录'),
                ),
            ],
          ),
          if (keyMethod != null)
            Row(
              children: [
                Expanded(
                  child: WorkbenchField(
                    _keyField,
                    'API Key',
                    key: const ValueKey('agent-auth-key'),
                    obscure: true,
                    autofocus: true,
                    enabled: enabled,
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  key: const ValueKey('agent-auth-submit'),
                  onPressed: enabled ? () => _authenticate(keyMethod!) : null,
                  child: const Text('登录'),
                ),
              ],
            ),
        ],
      ),
    );
  }
}
