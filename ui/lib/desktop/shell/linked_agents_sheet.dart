part of 'desktop_workbench_page.dart';

class _LinkedAgentsSheet extends StatefulWidget {
  const _LinkedAgentsSheet({required this.controller, required this.project});
  final DesktopWorkbenchController controller;
  final String project;

  @override
  State<_LinkedAgentsSheet> createState() => _LinkedAgentsSheetState();
}

class _LinkedAgentsSheetState extends State<_LinkedAgentsSheet> {
  final _name = TextEditingController();
  final _pairing = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _pairing.dispose();
    super.dispose();
  }

  Future<void> _perform(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _error = null;
      _busy = true;
    });
    try {
      await action();
    } on FormatException catch (e) {
      _error = e.message;
    } on StateError catch (e) {
      _error = e.message;
    } on Object {
      _error = '操作失败，请检查网络、配对信息和钥匙串权限';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _link() => _perform(() async {
    await widget.controller.linkAgent(
      project: widget.project,
      name: _name.text,
      pairing: _pairing.text,
    );
    if (!mounted) return;
    _pairing.clear();
    _name.clear();
  });

  Future<void> _unlink(DesktopLinkedAgent item) async {
    if (await confirmWorkbenchAction(
          context,
          title: '移除「${item.name}」？',
          message: '将删除这个项目的配对凭据。已完成的任务仍可查看。',
          action: '移除',
          destructive: true,
        ) &&
        mounted) {
      await _perform(() => widget.controller.unlinkAgent(item));
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.omniPalette;
    final peers = widget.controller.linkedAgentsFor(widget.project);
    return WorkbenchSheet(
      title: '连接其他电脑',
      subtitle: widget.project,
      busy: _busy,
      error: _error,
      height: 360,
      actions: [
        FilledButton(
          onPressed: _busy ? null : _link,
          child: const Text('验证并连接'),
        ),
      ],
      child: ListView(
        children: [
          for (final peer in peers)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(LucideIcons.monitor, size: 18),
              title: Text(
                peer.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                peer.endpoint.cwd,
                style: TextStyle(color: p.textSecondary, fontSize: 12),
              ),
              trailing: IconButton(
                tooltip: '移除配对',
                onPressed: _busy ? null : () => _unlink(peer),
                icon: const Icon(LucideIcons.unlink, size: 16),
              ),
            ),
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              '在另一台电脑打开项目，选择「手机桥接配对」并复制配对信息。本机需能通过 Tailscale 访问对方。',
              style: TextStyle(
                fontSize: 13,
                color: p.textSecondary,
                height: 1.5,
              ),
            ),
          ),
          WorkbenchField(
            _name,
            '电脑名称',
            hint: '例如，工作室 Mac',
            enabled: !_busy,
            autofocus: peers.isEmpty,
          ),
          WorkbenchField(_pairing, '配对信息', obscure: true, enabled: !_busy),
          Text(
            '配对只对当前项目生效。向对方发送任务前会请你确认。',
            style: TextStyle(fontSize: 12, color: p.textTertiary),
          ),
        ],
      ),
    );
  }
}
