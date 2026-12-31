part of 'desktop_composer.dart';

/// Controls that follow the draft's destination, including the transient
/// pre-send selection. Neither selecting a project nor opening a menu starts ACP.
class DesktopProjectBar extends StatelessWidget implements PreferredSizeWidget {
  @override
  Size get preferredSize => const Size.fromHeight(32);

  const DesktopProjectBar({
    super.key,
    required this.projects,
    required this.selected,
    required this.pick,
    required this.onPair,
    this.onSelect,
  });

  final List<DesktopProjectGroup> projects;
  final String? selected;
  final VoidCallback? pick;
  final VoidCallback onPair;
  final ValueChanged<String?>? onSelect;

  Future<void> _choose(BuildContext anchor) async {
    if (onSelect == null || (projects.isEmpty && selected == null)) {
      pick?.call();
      return;
    }
    final choice = await _composerMenu<String>(anchor, [
      _composerEntry(
        anchor,
        '',
        '无项目',
        LucideIcons.folderClosed,
        detail: '发送首条消息时创建独立目录',
        selected: selected == null,
      ),
      for (final project in projects)
        _composerEntry(
          anchor,
          project.cwd,
          project.name,
          LucideIcons.folder,
          detail: project.cwd,
          selected: project.cwd == selected,
        ),
      const PopupMenuDivider(),
      _composerEntry(anchor, 'open', '打开其他目录…', LucideIcons.folderOpen),
    ]);
    if (!anchor.mounted || choice == null) return;
    if (choice == 'open') {
      pick?.call();
    } else if (choice != (selected ?? '')) {
      onSelect?.call(choice.isEmpty ? null : choice);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.omniPalette;
    final path = selected;
    final project = projects.where((item) => item.cwd == path).firstOrNull;
    final name = path == null
        ? '选择项目'
        : project?.name ?? desktopProjectDisplayName(path);
    return LayoutBuilder(
      builder: (context, box) {
        final compact = box.maxWidth < 285;
        return Row(
          children: [
            Tooltip(
              message: '任务在本机运行，点击配对手机',
              child: TextButton(
                key: const ValueKey('desktop-computer-button'),
                style: _composerButtonStyle(colors.textPrimary),
                onPressed: onPair,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(LucideIcons.laptop, size: 15),
                    if (!compact) ...[
                      const SizedBox(width: 6),
                      const Text('本机'),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(width: 3),
            Flexible(
              child: Tooltip(
                message: path ?? '当前无项目。直接发送将为本次会话创建独立目录。',
                child: _composerMenuSource(
                  builder: (anchor) => TextButton(
                    key: const ValueKey('welcome-open-directory-button'),
                    onPressed: pick == null
                        ? null
                        : () => unawaited(_choose(anchor)),
                    style: _composerButtonStyle(
                      path == null ? colors.textSecondary : colors.textPrimary,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(LucideIcons.folder, size: 14),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class DesktopPermissionButton extends StatelessWidget {
  const DesktopPermissionButton({
    super.key,
    required this.controller,
    this.record,
    this.overridePolicy,
    this.overridePresetId,
    this.onOverrideSelected,
  });

  final DesktopWorkbenchController controller;
  final DesktopConversationRecord? record;
  final DesktopPermissionPolicy? overridePolicy;
  final String? overridePresetId;
  final ValueChanged<DesktopPermissionPolicy>? onOverrideSelected;

  DesktopPermissionPolicy get policy =>
      overridePolicy ?? record?.permissionPolicy ?? controller.newChatPermission;

  Future<void> _choose(BuildContext context) async {
    final c = controller;
    final id = record?.id;
    final draftKey = c.newChatDraftKey;
    final presetId = overridePresetId ?? record?.presetId ?? c.defaultPresetId;
    final before = policy;
    final parent = c.recordById(record?.thread.parentId);
    final max = record?.thread.kind == DesktopThreadKind.delegated
        ? parent?.permissionPolicy ?? DesktopPermissionPolicy.ask
        : DesktopPermissionPolicy.allow;
    bool isCurrent() {
      if (!context.mounted) return false;
      if (onOverrideSelected != null) return true;
      if (id == null) {
        return c.selectedConversationId == null &&
            draftKey == c.newChatDraftKey &&
            c.defaultPresetId == presetId &&
            c.newChatPermission == before;
      }
      final active = c.recordById(id);
      return active != null &&
          active.cwd == record!.cwd &&
          active.presetId == presetId &&
          active.permissionPolicy == before;
    }

    final value = await _composerMenu<DesktopPermissionPolicy>(context, [
      for (final option in DesktopPermissionPolicy.values)
        _composerEntry(
          context,
          option,
          option.label,
          switch (option) {
            DesktopPermissionPolicy.ask => LucideIcons.shieldCheck,
            DesktopPermissionPolicy.edits => LucideIcons.filePenLine,
            DesktopPermissionPolicy.allow => LucideIcons.shieldAlert,
          },
          detail: option.index > max.index
              ? '已受父会话的权限限制'
              : switch (option) {
                  DesktopPermissionPolicy.ask => '逐次确认 Agent 发来的工具请求',
                  DesktopPermissionPolicy.edits => '仅自动批准工作目录内的文件编辑',
                  DesktopPermissionPolicy.allow => '自动批准命令、文件编辑和外部工具请求',
                },
          selected: before == option,
          enabled: option.index <= max.index,
        ),
    ]);
    if (value == null || before == value || !context.mounted || !isCurrent()) {
      return;
    }
    if (!await confirmDesktopToolPolicy(context, value) || !isCurrent()) return;
    if (onOverrideSelected != null) {
      onOverrideSelected!(value);
    } else if (id == null) {
      c.setNewChatPermission(value);
    } else {
      c.setPermissionPolicy(id, value);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.omniPalette;
    final provider = controller.providerFor(
      overridePresetId ?? record?.presetId ?? controller.defaultPresetId,
    );
    final chatOnly = provider?.tools == false;
    final elevated = !chatOnly && policy == DesktopPermissionPolicy.allow;
    final color = elevated
        ? (context.isDarkTheme
              ? const Color(0xffffad72)
              : const Color(0xff9f420d))
        : palette.textSecondary;
    return Tooltip(
      message: chatOnly
          ? '此提供商已关闭工具'
          : '工具审批 · ${policy.label}\n仅控制 Agent 交给应用的审批请求',
      child: _composerMenuSource(
        builder: (anchor) => TextButton(
          key: const ValueKey('desktop-permission-button'),
          onPressed: chatOnly ? null : () => unawaited(_choose(anchor)),
          style: _composerButtonStyle(color),
          child: Text(
            chatOnly ? '纯对话' : policy.label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ),
    );
  }
}

// Share the trigger outline and return animation with the model picker.
Widget _composerMenuSource({required WidgetBuilder builder}) =>
    FlClashPopupSource(
      glass: false,
      color: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      builder: builder,
    );

ButtonStyle _composerButtonStyle(Color color) => TextButton.styleFrom(
  foregroundColor: color,
  iconColor: color,
  minimumSize: const Size(0, 28),
  padding: const EdgeInsets.symmetric(horizontal: 7),
  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
  textStyle: const TextStyle(
    fontSize: 13,
    height: 1.2,
    fontWeight: FontWeight.w500,
  ),
  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
);

Future<T?> _composerMenu<T>(
  BuildContext context,
  List<PopupMenuEntry<T>> items,
) async {
  final anchor = glassPopupAnchorFromContext(context);
  if (anchor == null) return null;
  return showOmniMenu<T>(
    context: context,
    sourceContext: context,
    anchor: anchor,
    width: 310,
    preferBelow: false,
    items: items,
  );
}

OmniPopupMenuItem<T> _composerEntry<T>(
  BuildContext context,
  T value,
  String title,
  IconData icon, {
  String? detail,
  bool selected = false,
  bool enabled = true,
}) {
  final palette = context.omniPalette;
  return OmniPopupMenuItem<T>(
    value: value,
    selected: selected,
    enabled: enabled,
    child: Row(
      children: [
        Icon(icon, size: 16, color: palette.textSecondary),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 13),
              ),
              if (detail != null)
                Text(
                  detail,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: palette.textSecondary,
                  ),
                ),
            ],
          ),
        ),
        if (selected)
          Icon(LucideIcons.check, size: 15, color: palette.brandPrimary),
      ],
    ),
  );
}
