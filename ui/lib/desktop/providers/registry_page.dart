part of 'provider_page.dart';

class AgentRegistryPage extends StatefulWidget {
  const AgentRegistryPage({
    super.key,
    required this.controller,
    required this.onFinish,
    this.createRegistry,
  });
  final DesktopWorkbenchController controller;
  final ValueChanged<String?> onFinish;
  final DesktopAgentRegistry Function(void Function(String))? createRegistry;
  @override
  State<AgentRegistryPage> createState() => _AgentRegistryPageState();
}

class _AgentRegistryPageState extends State<AgentRegistryPage> {
  final search = TextEditingController();
  late final DesktopAgentRegistry registry;
  List<RegistryAgent> entries = const [];
  String? error;
  String? progress;
  String? installing;
  bool loading = true;
  bool saving = false;

  @override
  void initState() {
    super.initState();
    void report(String status) {
      if (mounted) setState(() => progress = status);
    }

    registry =
        widget.createRegistry?.call(report) ??
        DesktopAgentRegistry(onStatus: report);
    _load();
  }

  Future<void> _load() async {
    setState(() {
      loading = true;
      error = null;
    });
    try {
      entries = await registry.list();
    } catch (e) {
      error = workbenchError(e);
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  @override
  void dispose() {
    registry.close();
    search.dispose();
    super.dispose();
  }

  Future<void> _add(RegistryAgent entry, bool update) async {
    final action = update ? '更新' : '添加';
    final enabled = entry.kind != AgentDistribution.unsupported;
    final details = [
      '${entry.name}  ${entry.version} · ${entry.label}',
      if (entry.source.isNotEmpty) entry.source,
      if (entry.license.isNotEmpty) '许可 · ${entry.license}',
      if (enabled) ...[
        entry.install,
        if (entry.kind == AgentDistribution.binary) 'SHA-256 · ${entry.digest}',
        if (entry.command.isNotEmpty || entry.args.isNotEmpty)
          '启动参数 · ${[if (entry.kind == AgentDistribution.binary) entry.command, ...entry.args].join(" ")}',
        for (final f in entry.flags.entries) '${f.key}=${f.value}',
        '',
        if (entry.kind == AgentDistribution.npm)
          '优先使用本机 Node.js 和 npm，缺少时下载应用专用副本。安装时禁用包脚本。',
        if (entry.kind == AgentDistribution.uvx) '首次运行时由本机 uvx 安装此版本。',
        if (update) '更新会暂停关联的定时任务，下次对话会重新连接。',
        '运行时，第三方程序将使用当前 Mac 账户的权限，可访问本地文件和网络。请确认你信任该发布者。',
      ] else
        '这个版本没有提供可校验的 macOS 安装包或兼容的启动参数。请按发布者说明安装后，在「模型提供商」中选择「添加本地命令」。',
    ];
    final yes = await confirmWorkbenchAction(
      context,
      title: enabled ? '$action${entry.name}？' : '手动安装',
      message: details.join('\n'),
      action: enabled ? action : '知道了',
    );
    if (!mounted || !yes || !enabled || installing != null) return;
    setState(() {
      installing = entry.id;
      error = null;
      progress = '正在准备 ${entry.name}…';
    });
    try {
      final item = await registry.install(entry);
      if (!mounted) return;
      setState(() {
        saving = true;
        progress = '正在保存…';
      });
      await widget.controller.saveAgentLauncher(item);
      if (mounted) widget.onFinish(item.id);
    } catch (e) {
      if (mounted) {
        setState(() {
          installing = null;
          progress = null;
          error = workbenchError(e);
          saving = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final query = search.text.trim().toLowerCase();
    final filtered = entries
        .where(
          (entry) =>
              query.isEmpty ||
              '${entry.name} ${entry.id} ${entry.description} ${entry.install}'
                  .toLowerCase()
                  .contains(query),
        )
        .toList();
    final existing = {for (final p in widget.controller.customPresets) p.id: p};
    final palette = context.omniPalette;
    return PopScope(
      canPop: !saving,
      child: DesktopDetailPane(
        title: 'ACP 目录',
        subtitle: '来自 Agent Client Protocol 官方目录 · 仅在你确认后添加第三方程序。',
        error: error,
        busy: loading || installing != null,
        actions: [
          if (installing == null)
            TextButton.icon(
              icon: const Icon(LucideIcons.refreshCw, size: 15),
              onPressed: loading ? null : _load,
              label: const Text('刷新'),
            ),
          TextButton(
            onPressed: saving
                ? null
                : () {
                    registry.close();
                    widget.onFinish(null);
                  },
            child: Text(loading || installing != null ? '取消' : '返回'),
          ),
        ],
        bodyBuilder: (context, contentPadding) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: contentPadding,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  WorkbenchField(
                    search,
                    '搜索名称或包名',
                    autofocus: true,
                    onChanged: (_) => setState(() {}),
                  ),
                  const NodeTransferProgress(),
                  if (progress != null)
                    Padding(
                      padding: const EdgeInsets.all(8),
                      child: Text(
                        progress!,
                        style: TextStyle(
                          color: palette.accentPrimary,
                          fontSize: 12,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            Expanded(
              child: filtered.isEmpty
                  ? Center(
                      child: Text(
                        loading
                            ? '正在载入目录…'
                            : error == null
                            ? '没有匹配的智能体'
                            : '暂时无法载入目录',
                        style: TextStyle(
                          color: palette.textSecondary,
                          fontSize: 13,
                        ),
                      ),
                    )
                  : ListView.separated(
                      padding: contentPadding,
                      itemCount: filtered.length,
                      separatorBuilder: (_, _) =>
                          Divider(height: 1, color: palette.borderSubtle),
                      itemBuilder: (context, i) {
                        final entry = filtered[i];
                        final installed = existing[entry.presetId];
                        final current =
                            installed != null &&
                            installed.description ==
                                'ACP · ${entry.version} · ${entry.label}' &&
                            widget.controller.isPresetInstalled(installed);
                        final action =
                            entry.kind == AgentDistribution.unsupported
                            ? '说明'
                            : current
                            ? '重新安装'
                            : installed != null
                            ? '更新'
                            : '添加';
                        return OmniSettingsTile(
                          title: entry.name,
                          translateText: false,
                          tileKey: ValueKey('registry-${entry.id}'),
                          leading: AgentBrandIcon(
                            agentId: entry.id,
                            size: 18,
                            fallbackColor: palette.textSecondary,
                          ),
                          subtitle:
                              '${entry.version} · ${entry.label}${current ? " · 已添加" : ""}',
                          bottomNote: entry.description.isEmpty
                              ? null
                              : entry.description,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 9,
                          ),
                          showChevron: false,
                          trailing: TextButton(
                            key: ValueKey('registry-add-${entry.id}'),
                            onPressed: installing == null && !loading
                                ? () => _add(entry, installed != null)
                                : null,
                            child: Text(action),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
