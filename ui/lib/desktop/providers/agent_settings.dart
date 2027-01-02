part of 'provider_page.dart';

String _authLabel(DesktopAgentCatalog info, {bool detail = false}) {
  final status = info.auth;
  return switch (status.state) {
    'authenticated' => [
      if (detail || status.label.isEmpty) '已登录',
      if (status.label.isNotEmpty) status.label,
    ].join(' · '),
    'unauthenticated' => '未登录',
    'not_required' => '无需登录',
    _ => info.ready ? 'ACP 已连接' : '账号状态未知',
  };
}

String _timeLabel(DateTime? date) {
  if (date == null) return '';
  String pad(int n) => n.toString().padLeft(2, '0');
  final local = date.toLocal();
  return '${local.month} 月 ${local.day} 日  ${pad(local.hour)}:${pad(local.minute)}';
}

class _AgentHeading extends StatelessWidget {
  const _AgentHeading(this.label, {this.action});
  final String label;
  final Widget? action;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(9, 0, 0, 4),
    child: Row(
      children: [
        Expanded(
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w500,
              color: context.omniPalette.textSecondary,
            ),
          ),
        ),
        ?action,
      ],
    ),
  );
}

class _SettingLine extends StatelessWidget {
  const _SettingLine(this.title, this.value);
  final String title;
  final String value;
  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 13),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            flex: 3,
            child: Text(
              title,
              style: TextStyle(fontSize: 13.5, color: palette.textPrimary),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            flex: 5,
            child: SelectableText(
              value,
              textAlign: TextAlign.right,
              style: TextStyle(
                fontSize: 13,
                height: 1.4,
                color: palette.textSecondary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _InstallHint extends StatelessWidget {
  const _InstallHint({required this.preset});
  final AgentCliPreset preset;
  @override
  Widget build(BuildContext context) {
    final metadata = kDesktopCliInstallMetadata[preset.brandId];
    final cmd = metadata?.installCommand;
    final bundled = metadata?.baseCliCommand;
    return DesktopDetailSection(
      title: '安装',
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 13),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                bundled != null
                    ? '内置 ACP 适配器需要本机的 $bundled 命令。'
                    : '未找到 ${preset.executable}，可在启动设置中指定路径。',
                style: TextStyle(
                  color: context.omniPalette.textSecondary,
                  fontSize: 13,
                ),
              ),
              if (cmd != null)
                Row(
                  children: [
                    Expanded(
                      child: SelectableText(
                        cmd,
                        style: const TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 12,
                        ),
                      ),
                    ),
                    DesktopToolbarIconButton(
                      icon: LucideIcons.copy,
                      tooltip: '复制安装命令',
                      onPressed: () => _copyValue(context, cmd),
                    ),
                  ],
                ),
            ],
          ),
        ),
      ],
    );
  }
}

Future<void> _copyValue(BuildContext context, String value) async {
  await Clipboard.setData(ClipboardData(text: value));
  if (context.mounted) {
    showDesktopNotification(
      context,
      '已复制',
      tone: DesktopNotificationTone.success,
      duration: const Duration(milliseconds: 1600),
    );
  }
}

class _LaunchSummary extends StatelessWidget {
  const _LaunchSummary({
    required this.preset,
    required this.controller,
    required this.onEdit,
    this.onRemove,
  });
  final AgentCliPreset preset;
  final DesktopWorkbenchController controller;
  final VoidCallback onEdit;
  final VoidCallback? onRemove;
  @override
  Widget build(BuildContext context) {
    final prefs = controller.modelPreferences(preset.id);
    return DesktopDetailSection(
      title: '启动设置',
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (onRemove != null)
            DesktopToolbarIconButton(
              key: const ValueKey('remove-agent-launcher'),
              onPressed: onRemove,
              icon: LucideIcons.trash2,
              tooltip: '移除本地命令',
            ),
          TextButton.icon(
            key: const ValueKey('edit-agent-launcher'),
            onPressed: onEdit,
            icon: const Icon(LucideIcons.pencil, size: 13),
            label: const Text('编辑'),
          ),
        ],
      ),
      children: [
        _SettingLine('启动命令', preset.executable),
        if (preset.homeVariable != null)
          _SettingLine(
            '配置目录',
            preset.configHome.isNotEmpty
                ? preset.configHome
                : (Platform.environment[preset.homeVariable] ??
                      (preset.homeVariable == 'CODEX_HOME'
                          ? '~/.codex'
                          : '~/.claude')),
          ),
        _SettingLine(
          '启动参数',
          preset.args.isEmpty ? '无' : formatCliArguments(preset.args),
        ),
        if (desktopAdapterName(preset.executable) == 'claude-agent-acp')
          OmniSettingsTile(
            title: '空闲时压缩',
            subtitle: '上下文达到 20 万 tokens 后生效。提前压缩可能产生用量，重新连接后应用设置。',
            translateText: false,
            trailing: OmniSettingsDropdown<DesktopIdleCompaction>(
              dropdownKey: const ValueKey('agent-idle-compaction'),
              value: prefs.idleCompaction,
              compact: true,
              options: [
                for (final option in DesktopIdleCompaction.values)
                  OmniSettingsOption(value: option, label: option.label),
              ],
              onChanged: (mode) {
                if (mode != null) {
                  controller.saveModelPreferences(
                    preset.id,
                    prefs.copyWith(idleCompaction: mode),
                  );
                }
              },
            ),
          ),
        if (isCodexAdapter(preset.executable, preset.args))
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        '预测下一句',
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        '空输入框按 Tab 填入。每轮结束后可能额外调用一次模型，重新连接后生效。',
                        style: TextStyle(
                          fontSize: 12.5,
                          height: 1.45,
                          color: context.omniPalette.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 14),
                OmniSettingsSwitch(
                  key: const ValueKey('agent-suggestions'),
                  compact: true,
                  value: prefs.suggestions,
                  onToggle: (v) => controller.saveModelPreferences(
                    preset.id,
                    prefs.copyWith(suggestions: v),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _AgentLaunchEditor extends StatefulWidget {
  const _AgentLaunchEditor({
    super.key,
    required this.preset,
    required this.controller,
    required this.onFinish,
  });
  final AgentCliPreset? preset;
  final DesktopWorkbenchController controller;
  final ValueChanged<String?> onFinish;
  @override
  State<_AgentLaunchEditor> createState() => _AgentLaunchEditorState();
}

class _AgentLaunchEditorState extends State<_AgentLaunchEditor> {
  late final p =
      widget.preset ??
      AgentCliPreset(
        id: 'custom-${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}',
        name: '',
        executable: '',
        description: '自定义 ACP 命令',
      );
  late final name = TextEditingController(text: p.name);
  late final command = TextEditingController(text: p.executable);
  late final arguments = TextEditingController(
    text: formatCliArguments(p.args),
  );
  late final home = TextEditingController(text: p.configHome);
  late String? _homeVariable = p.homeVariable;

  void _updateCommand(String executable) {
    final variable = p.copyWith(executable: executable.trim()).homeVariable;
    // A partially typed path can temporarily have no recognized adapter.
    if (variable == null || variable == _homeVariable) return;
    _homeVariable = variable;
    home.clear();
  }

  String? error;
  bool saving = false;
  bool get changed =>
      name.text != p.name ||
      command.text != p.executable ||
      arguments.text != formatCliArguments(p.args) ||
      home.text != p.configHome;

  @override
  void dispose() {
    for (final field in [name, command, arguments, home]) {
      field.dispose();
    }
    super.dispose();
  }

  void _restore() {
    final base = kDefaultAgentCliPresets.singleWhere((item) => item.id == p.id);
    setState(() {
      name.text = base.name;
      command.text = base.executable;
      _homeVariable = base.homeVariable;
      arguments.text = formatCliArguments(base.args);
      home.clear();
      error = null;
    });
  }

  Future<void> _browse({required bool folder}) async {
    try {
      final pick = widget.controller.pickExecutableHandler;
      final path = folder
          ? (await FilePicker.pickDirectory(dialogTitle: '选择智能体配置目录'))?.path
          : pick == null
          ? (await FilePicker.pickFile(dialogTitle: '选择智能体可执行文件'))?.path
          : await pick();
      if (!mounted || path == null) return;
      setState(() {
        (folder ? home : command).text = path;
        if (!folder) _updateCommand(path);
      });
    } catch (e) {
      if (mounted) setState(() => error = workbenchError(e));
    }
  }

  Future<void> _save() async {
    if (saving) return;
    setState(() {
      saving = true;
      error = null;
    });
    try {
      if (command.text.trim().isEmpty || name.text.trim().isEmpty) {
        throw StateError('请填写名称和启动命令');
      }
      final item = p.copyWith(
        name: name.text.trim(),
        executable: command.text.trim(),
        args: parseCliArguments(arguments.text),
      );
      var path = item.homeVariable == null ? '' : home.text.trim();
      if (path.startsWith('~/')) {
        path = '${Platform.environment["HOME"]}${path.substring(1)}';
      }
      if (path.isNotEmpty &&
          (!path.startsWith('/') || !await Directory(path).exists())) {
        throw StateError('请选择已有的配置目录，或留空使用默认配置');
      }
      if (!mounted) return;
      final updated = item.copyWith(configHome: path);
      if ((agentLaunchKey(p) != agentLaunchKey(updated)) &&
          widget.controller.conversations.any((r) => r.presetId == p.id) &&
          !await confirmWorkbenchAction(
            context,
            title: '使用新的启动配置？',
            message: '已保存的聊天记录会保留，相关会话将重新连接并交接上下文，定时任务将暂停。',
            action: '保存设置',
          )) {
        return;
      }
      if (!mounted) return;
      await widget.controller.saveAgentLauncher(updated);
      if (mounted) widget.onFinish(p.id);
    } catch (e) {
      if (mounted) setState(() => error = workbenchError(e));
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final creating = widget.preset == null;
    final executable = command.text.trim();
    final pathKey = p.copyWith(executable: executable).homeVariable;
    final resolved = widget.controller.resolveCliExecutablePath(executable);
    final hintStyle = TextStyle(
      color: context.omniPalette.textSecondary,
      fontSize: 12.5,
    );
    String? invalid;
    List<String> parsed = const [];
    try {
      parsed = parseCliArguments(arguments.text);
    } on FormatException catch (e) {
      invalid = e.message;
    }
    return DesktopDetailPane(
      title: creating ? '添加本地命令' : '启动设置',
      busy: saving,
      error: error,
      subtitle: creating ? '选择支持 ACP 的可执行文件，或输入本机命令。命令与参数分开填写。' : p.name,
      actions: [
        TextButton(
          onPressed: saving ? null : () => widget.onFinish(null),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const ValueKey('save-agent-launcher'),
          onPressed: saving || invalid != null ? null : _save,
          child: const Text('保存'),
        ),
      ],
      bodyBuilder: (context, contentPadding) => ListView(
        padding: contentPadding.copyWith(bottom: 24),
        children: [
          WorkbenchField(
            name,
            '显示名称',
            key: const ValueKey('agent-display-name'),
            autofocus: creating,
            enabled: !saving,
          ),
          WorkbenchField(
            command,
            'ACP 启动命令',
            key: const ValueKey('agent-command'),
            enabled: !saving,
            hint: '例如 opencode 或 /opt/homebrew/bin/opencode',
            onChanged: (value) => setState(() => _updateCommand(value)),
            suffix: IconButton(
              onPressed: () => _browse(folder: false),
              icon: const Icon(LucideIcons.folderOpen, size: 16),
              tooltip: '选择可执行文件',
            ),
          ),
          if (executable.isNotEmpty)
            SelectableText(
              resolved == null ? '尚未找到此命令。可选择文件，或安装后重新检测。' : '已找到 · $resolved',
              style: hintStyle,
            ),
          WorkbenchField(
            arguments,
            '启动参数',
            key: const ValueKey('agent-args'),
            hint: '可选，使用引号保留空格',
            enabled: !saving,
            onChanged: (_) => setState(() {}),
          ),
          if (invalid != null)
            Text(
              invalid,
              key: const ValueKey('preset-args-error'),
              style: hintStyle.copyWith(
                color: Theme.of(context).colorScheme.error,
              ),
            )
          else if (arguments.text.isNotEmpty)
            Text(
              '解析为 ${parsed.length} 个参数 · ${parsed.join("   ")}',
              style: hintStyle,
            ),
          if (pathKey != null) ...[
            WorkbenchField(
              home,
              '配置目录 · $pathKey',
              key: const ValueKey('agent-home'),
              enabled: !saving,
              hint: '留空使用命令行的默认账号',
              suffix: IconButton(
                onPressed: () => _browse(folder: true),
                icon: const Icon(LucideIcons.folderOpen, size: 16),
                tooltip: '选择配置目录',
              ),
            ),
            Text(
              '登录和会话会使用同一配置目录。可为不同账号选择不同的目录。',
              style: TextStyle(
                color: context.omniPalette.textSecondary,
                fontSize: 12.5,
              ),
            ),
          ],
          if (p.builtIn)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                key: const ValueKey('restore-agent-launcher'),
                onPressed: saving ? null : _restore,
                icon: const Icon(LucideIcons.rotateCcw, size: 14),
                label: const Text('恢复默认命令'),
              ),
            ),
          const SizedBox(height: 16),
          Text(
            '命令和参数会保存在本机，请通过账号登录或钥匙串配置密钥。',
            style: TextStyle(
              color: context.omniPalette.textSecondary,
              fontSize: 12.5,
            ),
          ),
        ],
      ),
    );
  }
}

class _AgentAccount extends StatefulWidget {
  const _AgentAccount({
    super.key,
    required this.controller,
    required this.preset,
    required this.onAdded,
  });
  final DesktopWorkbenchController controller;
  final AgentCliPreset preset;
  final ValueChanged<String> onAdded;
  @override
  State<_AgentAccount> createState() => _AgentAccountState();
}

class _AgentAccountState extends State<_AgentAccount> {
  bool open = false;
  String? error;
  AgentCliPreset get p => widget.preset;
  DesktopWorkbenchController get c => widget.controller;

  Future<void> _add() async {
    final name = await editWorkbenchText(
      context,
      title: '添加独立账号',
      hint: '账号的显示名称',
      initial: '${p.name} 2',
      action: '添加',
    );
    if (!mounted || name == null || name.trim().isEmpty) return;
    try {
      final next = await c.addAgentAccount(p, name);
      if (mounted) widget.onAdded(next.id);
    } catch (e) {
      if (mounted) setState(() => error = workbenchError(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final cache = c.catalogFor(p.id);
    final available = c.canManageAccount(p.id);
    final status = cache?.auth;
    final label = status?.email.isNotEmpty == true
        ? status!.email
        : cache == null
        ? '连接以查看登录方式'
        : status?.state == 'unknown'
        ? '智能体未提供账号信息'
        : _authLabel(cache);
    final colors = context.omniPalette;
    return DesktopDetailSection(
      title: '账号',
      trailing: p.homeVariable == null
          ? null
          : TextButton.icon(
              key: ValueKey('add-account-${p.id}'),
              icon: const Icon(LucideIcons.plus, size: 14),
              onPressed: _add,
              label: const Text('添加独立账号'),
            ),
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Row(
            children: [
              Expanded(
                child: SelectableText(
                  label,
                  style: TextStyle(fontSize: 13, color: colors.textSecondary),
                ),
              ),
              const SizedBox(width: 8),
              TextButton(
                key: ValueKey('manage-account-${p.id}'),
                onPressed: available || open
                    ? () => setState(() => open = !open)
                    : null,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      open
                          ? '收起'
                          : status?.state == 'unauthenticated'
                          ? '登录'
                          : '管理',
                    ),
                    const SizedBox(width: 4),
                    Icon(
                      open ? LucideIcons.chevronUp : LucideIcons.chevronDown,
                      size: 13,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        if (error != null)
          Text(
            error!,
            style: TextStyle(
              fontSize: 13,
              color: Theme.of(context).colorScheme.error,
            ),
          ),
        if (!available && !c.inspectingAgent(p.id))
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 10),
            child: Text(
              '请先结束使用此账号的任务、队列与手机桥接。',
              style: TextStyle(fontSize: 12.5),
            ),
          ),
        if (open)
          _InlineAgentLogin(
            preset: p,
            enabled: available,
            onSuccess: () {
              setState(() => open = false);
              unawaited(c.accountChanged(p));
            },
          ),
      ],
    );
  }
}

class _AgentModelList extends StatefulWidget {
  const _AgentModelList({
    super.key,
    required this.preset,
    required this.controller,
  });
  final DesktopWorkbenchController controller;
  final AgentCliPreset preset;
  @override
  State<_AgentModelList> createState() => _AgentModelListState();
}

class _AgentModelListState extends State<_AgentModelList> {
  String get id => widget.preset.id;
  DesktopWorkbenchController get c => widget.controller;
  DesktopModelPreferences get prefs => c.modelPreferences(id);
  String query = '';

  Future<void> _add() async {
    final input = await editWorkbenchText(
      context,
      title: '添加自定义模型',
      hint: '输入智能体支持的模型 ID',
      action: '添加',
    );
    if (!mounted || input == null || input.trim().isEmpty) return;
    final model = input.trim();
    final present = c.catalogFor(id)?.model(model) != null;
    c.saveModelPreferences(
      id,
      prefs.copyWith(
        hidden: {...prefs.hidden}..remove(model),
        custom: {...prefs.custom, if (!present) model},
      ),
    );
  }

  void _show(String model, bool value) {
    final hidden = {...prefs.hidden};
    if (value) {
      hidden.remove(model);
    } else {
      hidden.add(model);
    }
    c.saveModelPreferences(id, prefs.copyWith(hidden: hidden));
  }

  void _remove(String model) {
    c.saveModelPreferences(
      id,
      prefs.copyWith(
        custom: {...prefs.custom}..remove(model),
        hidden: {...prefs.hidden}..remove(model),
        favorites: {...prefs.favorites}..remove(model),
        clear: prefs.selected == model,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.omniPalette;
    final models = c.modelsFor(id, includeHidden: true);
    final allHidden = models.every((m) => prefs.hidden.contains(m.id));
    final visible = models.where(
      (e) => '${e.name} ${e.id}'.toLowerCase().contains(query),
    );
    return DesktopDetailSection(
      title: '模型',
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (models.isNotEmpty)
            TextButton(
              key: const ValueKey('toggle-all-models'),
              onPressed: () => c.saveModelPreferences(
                id,
                prefs.copyWith(
                  hidden: allHidden
                      ? <String>{}
                      : models.map((m) => m.id).toSet(),
                ),
              ),
              child: Text(allHidden ? '全部显示' : '全部隐藏'),
            ),
          if (c.providerFor(id) == null)
            TextButton.icon(
              key: const ValueKey('add-custom-model'),
              onPressed: _add,
              icon: const Icon(LucideIcons.plus, size: 13),
              label: const Text('添加自定义模型'),
            ),
        ],
      ),
      children: [
        if (models.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 14),
            child: Text(
              c.inspectingAgent(id)
                  ? '正在读取模型列表…'
                  : c.catalogFor(id) == null
                  ? '重新检测以读取模型，或添加自定义模型 ID。'
                  : '智能体未返回模型列表，可使用它的默认模型或添加模型 ID。',
              style: TextStyle(fontSize: 13, color: colors.textSecondary),
            ),
          ),
        if (models.isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Text(
              '关闭后将从输入框的选择器隐藏，已有对话仍保留原模型。',
              style: TextStyle(fontSize: 12.5, color: colors.textSecondary),
            ),
          ),
        if (models.length > 10)
          TextField(
            key: const ValueKey('settings-model-filter'),
            onChanged: (s) => setState(() => query = s.trim().toLowerCase()),
            style: const TextStyle(fontSize: 13),
            decoration: const InputDecoration(
              hintText: '搜索名称或模型 ID',
              isDense: true,
              border: InputBorder.none,
              prefixIcon: Icon(LucideIcons.search, size: 15),
              prefixIconConstraints: BoxConstraints(minWidth: 30),
            ),
          ),
        if (visible.isEmpty && query.isNotEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 16),
            child: Text('没有匹配的模型'),
          ),
        for (final m in visible)
          Padding(
            key: ValueKey('agent-model-${m.id}'),
            padding: const EdgeInsets.symmetric(vertical: 7),
            child: Row(
              children: [
                ProviderVendorIcon.model(
                  m.id,
                  displayName: m.name,
                  fallbackAgentId: id,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 8,
                    runSpacing: 3,
                    children: [
                      if (m.name != m.id)
                        Text(
                          m.name,
                          style: TextStyle(
                            fontSize: 13.5,
                            color: colors.textPrimary,
                          ),
                        ),
                      SelectableText(
                        m.id,
                        style: TextStyle(
                          fontSize: m.name == m.id ? 13 : 12,
                          fontFamily: 'monospace',
                          color: m.name == m.id
                              ? colors.textPrimary
                              : colors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                if (prefs.custom.contains(m.id))
                  DesktopToolbarIconButton(
                    icon: LucideIcons.trash2,
                    tooltip: '移除自定义模型',
                    onPressed: () => _remove(m.id),
                  ),
                DesktopToolbarIconButton(
                  icon: LucideIcons.copy,
                  tooltip: '复制模型 ID',
                  onPressed: () => _copyValue(context, m.id),
                  iconSize: 14,
                ),
                const SizedBox(width: 7),
                OmniSettingsSwitch(
                  key: ValueKey('model-visible-${m.id}'),
                  compact: true,
                  value: !prefs.hidden.contains(m.id),
                  onToggle: (v) => _show(m.id, v),
                ),
              ],
            ),
          ),
      ],
    );
  }
}
