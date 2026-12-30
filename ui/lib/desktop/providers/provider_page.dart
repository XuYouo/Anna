import 'dart:io';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:ui/desktop/desktop_controller.dart';
import 'package:ui/desktop/desktop_models.dart';
import 'package:ui/desktop/providers/desktop_provider.dart';
import 'package:ui/desktop/providers/agent_registry.dart';
import 'package:ui/desktop/runtime/desktop_runtime.dart';
import 'package:ui/desktop/desktop_window_chrome.dart';
import 'package:ui/desktop/shell/workbench_sheet.dart';
import 'package:ui/desktop/shell/desktop_detail.dart';
import 'package:ui/theme/theme_context.dart';
import 'package:ui/widgets/agent_brand_icon.dart';
import 'package:ui/widgets/settings_ui.dart';
import 'package:ui/desktop/workspace/interactive_terminal.dart';
import 'package:url_launcher/url_launcher.dart';

part 'registry_page.dart';

class DesktopProvidersPage extends StatefulWidget {
  const DesktopProvidersPage({
    super.key,
    required this.controller,
    required this.onSelected,
    required this.onOpenRegistry,
    required this.onOpenRuntime,
    this.conversationId,
  });
  final DesktopWorkbenchController controller;
  final String? conversationId;
  final ValueChanged<AgentCliPreset> onSelected;
  final VoidCallback onOpenRegistry;
  final VoidCallback onOpenRuntime;
  @override
  State<DesktopProvidersPage> createState() => DesktopProvidersPageState();
}

class DesktopProvidersPageState extends State<DesktopProvidersPage> {
  final _editor = GlobalKey<_ProviderEditorState>();
  DesktopProvider? _profile;
  bool editing = false;
  bool get busy => _editor.currentState?.loading ?? false;
  bool get hasChanges => _editor.currentState?.hasChanges ?? false;

  void closeEditor([DesktopProvider? profile]) {
    setState(() {
      editing = false;
      _profile = null;
      if (profile != null) _checks.remove(profile.id);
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
                icon: LucideIcons.send,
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
      editing = true;
    });
  }

  Future<void> _login(List<String> command) async {
    try {
      await showAgentLogin(context, command);
    } catch (e) {
      if (mounted) setState(() => error = '登录无法启动，${workbenchError(e)}');
    }
  }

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

  List<String>? _loginCommand(AgentCliPreset preset) {
    if (!preset.builtIn) return null;
    final cmd = switch (preset.id) {
      'codex' => ['codex', 'login'],
      'claude-code' => ['claude', 'auth', 'login'],
      'opencode' => ['opencode', 'auth', 'login'],
      'gemini-cli' => ['gemini'],
      'kimi-code' => ['kimi', 'login'],
      _ => null,
    };
    if (cmd == null) return null;
    final bin = resolveDesktopAgentExecutable(cmd.first);
    return bin == null ? null : [bin, ...cmd.skip(1)];
  }

  Widget _item(AgentCliPreset preset) {
    final profile = c.providerFor(preset.id);
    final installed = c.isPresetInstalled(preset);
    final login = _loginCommand(preset);
    final active = c.recordById(widget.conversationId)?.presetId == preset.id;
    final checking = _checking.contains(preset.id);
    final check = _checks[preset.id];
    final palette = context.omniPalette;
    final info = profile != null
        ? '${profile.api.label} · ${profile.models.length} 个模型${profile.tools ? '' : ' · 纯对话'}'
        : installed
        ? '已检测到程序 · ${preset.shortCommandLabel}'
        : switch (preset.id) {
            'codex' => '请安装 Codex CLI，应用内含 ACP 适配器',
            'claude-code' => '请安装 Claude Code，应用内含 ACP 适配器',
            _ => '未找到 ${preset.executable}，可在「本地命令」中指定路径',
          };
    return OmniSettingsTile(
      tileKey: ValueKey('provider-use-${preset.id}'),
      title: preset.name,
      translateText: false,
      padding: const EdgeInsets.symmetric(horizontal: 1, vertical: 13),
      leading: profile != null
          ? Icon(LucideIcons.boxes, size: 18, color: palette.accentPrimary)
          : AgentBrandIcon(
              agentId: preset.id,
              size: 19,
              fallbackColor: palette.textSecondary,
            ),
      subtitle: check ?? (checking ? '正在启动并检查 ACP 会话…' : info),
      showChevron: false,
      onTap: installed && !checking ? () => widget.onSelected(preset) : null,
      bottomNote: active ? '当前会话使用中' : null,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (login != null)
            DesktopToolbarIconButton(
              tooltip: '登录 ${preset.name}',
              icon: LucideIcons.logIn,
              onPressed: () => _login(login),
            ),
          if (profile == null && installed && login == null)
            DesktopToolbarIconButton(
              tooltip: '连接 ${preset.name} 账户',
              icon: LucideIcons.logIn,
              onPressed: checking
                  ? null
                  : () async {
                      final ok = await showWorkbenchSheet<bool>(
                        context,
                        (_) => _AgentLoginSheet(preset: preset),
                        width: 560,
                      );
                      if (mounted && ok == true) {
                        setState(() => _checks[preset.id] = '已登录 · 新会话将使用当前账户');
                      }
                    },
            ),
          if (installed)
            DesktopToolbarIconButton(
              tooltip: '检查 ACP 连接',
              icon: LucideIcons.plugZap,
              onPressed: checking ? null : () => _probe(preset),
            ),
          if (profile != null) ...[
            DesktopToolbarIconButton(
              key: ValueKey('test-model-${profile.id}'),
              tooltip: '测试模型回复',
              icon: LucideIcons.activity,
              onPressed: checking ? null : () => _testModel(profile),
            ),
            DesktopToolbarIconButton(
              tooltip: '编辑提供商',
              icon: LucideIcons.pencil,
              onPressed: () => _edit(profile),
            ),
            DesktopToolbarIconButton(
              tooltip: '移除提供商',
              icon: LucideIcons.trash2,
              onPressed: () => _remove(profile),
            ),
          ],
          DesktopToolbarIconButton(
            tooltip: c.defaultPresetId == preset.id ? '默认提供商' : '设为默认提供商',
            icon: LucideIcons.star,
            active: c.defaultPresetId == preset.id,
            onPressed: installed ? () => c.setDefaultPreset(preset.id) : null,
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (editing) {
      return _ProviderEditor(
        key: _editor,
        controller: c,
        profile: _profile,
        onFinish: closeEditor,
      );
    }
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) => DesktopDetailPane(
        title: '模型提供商',
        subtitle: widget.conversationId == null
            ? '管理 API 和本机智能体。点击名称设为新会话的默认提供商。'
            : '点击名称切换当前会话的提供商。星标用于设置新会话的默认提供商。',
        error: error,
        actions: [
          FilledButton.icon(
            key: const ValueKey('provider-add'),
            icon: const Icon(LucideIcons.plus, size: 15),
            onPressed: () => _edit(),
            label: const Text('添加提供商'),
          ),
        ],
        child: ListView(
          key: const PageStorageKey('settings-providers'),
          children: [
            const NodeTransferProgress(),
            DesktopDetailSection(
              title: 'API 提供商',
              children: [
                if (c.providers.isEmpty)
                  OmniSettingsTile(
                    title: '连接自己的模型',
                    translateText: false,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 1,
                      vertical: 16,
                    ),
                    icon: LucideIcons.keyRound,
                    onTap: () => _edit(),
                    subtitle: '支持 OpenAI 兼容接口、Responses、Anthropic 和本地服务',
                  ),
                for (final p in c.providers) _item(p.preset),
              ],
            ),
            DesktopDetailSection(
              title: '本机智能体',
              trailing: TextButton.icon(
                key: const ValueKey('open-registry'),
                icon: const Icon(LucideIcons.library, size: 15),
                onPressed: widget.onOpenRegistry,
                label: const Text('浏览 ACP 目录'),
              ),
              children: [
                for (final p in c.presetsOrderedByAvailability)
                  if (c.providerFor(p.id) == null) _item(p),
              ],
            ),
            DesktopDetailSection(
              title: '运行环境',
              children: [
                OmniSettingsTile(
                  title: 'Node.js',
                  translateText: false,
                  tileKey: const ValueKey('node-settings'),
                  onTap: widget.onOpenRuntime,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 2,
                    vertical: 14,
                  ),
                  subtitle: DesktopNodeRuntime.shared.status,
                ),
              ],
            ),
          ],
        ),
      ),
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
      FilledButton(
        key: const ValueKey('provider-save'),
        onPressed: loading ? null : _save,
        child: const Text('保存'),
      ),
      TextButton(
        onPressed: loading ? null : () => widget.onFinish(null),
        child: const Text('取消'),
      ),
    ],
    child: AbsorbPointer(
      absorbing: loading,
      child: ListView(
        padding: const EdgeInsets.only(top: 4, bottom: 34),
        children: [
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
              compact: true,
              maxWidth: 252,
              menuMinWidth: 232,
              value: api,
              options: [
                for (final value in DesktopWireApi.values)
                  OmniSettingsOption(value: value, label: value.label),
              ],
              onChanged: (value) {
                if (value == null) return;
                if (base.text == 'https://api.openai.com/v1' &&
                    value == DesktopWireApi.anthropic) {
                  base.text = 'https://api.anthropic.com';
                }
                if (base.text == 'https://api.anthropic.com' &&
                    value != DesktopWireApi.anthropic) {
                  base.text = 'https://api.openai.com/v1';
                }
                setState(() => api = value);
              },
            ),
          ),
          WorkbenchField(
            base,
            '服务地址',
            key: const ValueKey('provider-url'),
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
                  title: Text(model),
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
        child: ListView(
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

class _AgentLoginSheet extends StatefulWidget {
  const _AgentLoginSheet({required this.preset});
  final AgentCliPreset preset;
  @override
  State<_AgentLoginSheet> createState() => _AgentLoginSheetState();
}

class _AgentLoginSheetState extends State<_AgentLoginSheet> {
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
    if (active != null || !mounted) return;
    setState(() {
      active = id;
      error = null;
    });
    try {
      final ok = await login!.authenticate(
        id,
        authorize: (uri, message) async {
          if (!mounted ||
              !await confirmWorkbenchAction(
                context,
                title: '前往 ${uri.host} 登录？',
                message: '$message\\n\\n$uri',
                action: '在浏览器中打开',
              )) {
            return false;
          }
          return mounted &&
              await launchUrl(uri, mode: LaunchMode.externalApplication);
        },
        terminal: (command, env) async {
          if (!mounted ||
              !await confirmWorkbenchAction(
                context,
                title: '启动终端登录？',
                message: [
                  formatCliArguments(command),
                  if (env.isNotEmpty) '环境变量 · ${env.keys.join('、')}',
                ].join('\\n'),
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
        Navigator.pop(context, true);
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
    }
  }

  @override
  Widget build(BuildContext context) => WorkbenchSheet(
    title: '登录 · ${widget.preset.name}',
    subtitle: active == null ? '登录凭据由所选智能体保管。' : '请完成授权，关闭此面板会中止登录。',
    height: 300,
    error: error,
    child: ListView(
      children: [
        const NodeTransferProgress(),
        if (login == null && error == null || active != null)
          const LinearProgressIndicator(minHeight: 2),
        if (login?.methods.isEmpty == true)
          const Text('此智能体未提供 ACP 登录方式。可在终端中登录后重新连接。'),
        for (final method in login?.methods ?? [])
          OmniSettingsTile(
            title: method.name,
            translateText: false,
            subtitle: method.description,
            icon: method.type == 'terminal'
                ? LucideIcons.terminal
                : LucideIcons.logIn,
            onTap: active == null ? () => _authenticate(method.id) : null,
          ),
      ],
    ),
  );
}
