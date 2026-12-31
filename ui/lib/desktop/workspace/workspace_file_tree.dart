import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ui/desktop/shell/desktop_notifications.dart';

import 'workspace_change_notifier.dart';
import 'workspace_fs.dart';

/// 文件树控制器:懒加载目录、展开状态、刷新与"显示忽略项"。
///
/// 一个 cwd 对应一个实例;切换目录时面板会整体重建,不会串目录。
class FileTreeController extends WorkspaceChangeNotifier {
  FileTreeController({required this.fs, this.includeIgnored = false});

  final WorkspaceFs fs;

  bool includeIgnored;
  List<WorkspaceEntry>? rootChildren;
  String? loadError;
  bool loadingRoot = false;

  final Set<String> _expanded = <String>{};
  final Map<String, List<WorkspaceEntry>> _children =
      <String, List<WorkspaceEntry>>{};
  final Map<String, String> _errors = <String, String>{};
  final Set<String> _loading = <String>{};
  final Set<String> _emptyDirs = <String>{};

  bool isExpanded(String relativePath) => _expanded.contains(relativePath);

  bool isLoading(String relativePath) => _loading.contains(relativePath);

  bool isEmptyDir(String relativePath) => _emptyDirs.contains(relativePath);

  String? errorOf(String relativePath) => _errors[relativePath];

  List<WorkspaceEntry>? childrenOf(String relativePath) =>
      relativePath == '.' ? rootChildren : _children[relativePath];

  /// 首次加载根目录。
  Future<void> loadRoot() async {
    if (loadingRoot || rootChildren != null) {
      return;
    }
    loadingRoot = true;
    loadError = null;
    notifyListeners();
    try {
      rootChildren = await fs.listDirectory(
        '.',
        includeIgnored: includeIgnored,
      );
    } on WorkspacePathException catch (error) {
      loadError = error.message;
    } finally {
      loadingRoot = false;
      notifyListeners();
    }
  }

  Future<void> toggle(String relativePath) async {
    if (_expanded.remove(relativePath)) {
      notifyListeners();
      return;
    }
    _expanded.add(relativePath);
    await ensureChildren(relativePath);
  }

  /// 加载(或复用)目录 children;失败的目录记录错误并允许重试。
  Future<void> ensureChildren(String relativePath) async {
    if (_children.containsKey(relativePath) ||
        _loading.contains(relativePath)) {
      return;
    }
    if (relativePath == '.' && rootChildren != null) {
      return;
    }
    _loading.add(relativePath);
    _errors.remove(relativePath);
    notifyListeners();
    try {
      final entries = await fs.listDirectory(
        relativePath,
        includeIgnored: includeIgnored,
      );
      _children[relativePath] = entries;
      if (entries.isEmpty) {
        _emptyDirs.add(relativePath);
      } else {
        _emptyDirs.remove(relativePath);
      }
    } on WorkspacePathException catch (error) {
      _errors[relativePath] = error.message;
    } finally {
      _loading.remove(relativePath);
      notifyListeners();
    }
  }

  /// 重新扫描根目录与所有已展开目录,保留展开状态。
  Future<void> refresh() async {
    _children.clear();
    _errors.clear();
    _emptyDirs.clear();
    final expanded = _expanded.toSet();
    rootChildren = null;
    notifyListeners();
    await loadRoot();
    for (final dir in expanded) {
      await ensureChildren(dir);
    }
  }

  Future<void> setIncludeIgnored(bool value) async {
    if (includeIgnored == value) {
      return;
    }
    includeIgnored = value;
    // 缓存按过滤口径生成,必须整体失效。
    _children.clear();
    _emptyDirs.clear();
    rootChildren = null;
    notifyListeners();
    await loadRoot();
    for (final dir in _expanded) {
      await ensureChildren(dir);
    }
  }
}

/// 文件树面板(含刷新/忽略项工具行)。
class WorkspaceFileTreePane extends StatelessWidget {
  const WorkspaceFileTreePane({
    super.key,
    required this.controller,
    required this.onOpenFile,
    required this.onAttach,
  });

  final FileTreeController controller;
  final ValueChanged<String> onOpenFile;

  /// 把文件绝对路径引用到聊天。
  final ValueChanged<String> onAttach;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        _TreeToolbar(controller: controller),
        const Divider(height: 1),
        Expanded(
          child: AnimatedBuilder(
            animation: controller,
            builder: (context, _) {
              if (controller.loadingRoot && controller.rootChildren == null) {
                return const Center(child: CircularProgressIndicator());
              }
              final error = controller.loadError;
              if (error != null) {
                return _TreeErrorView(
                  message: error,
                  onRetry: controller.loadRoot,
                );
              }
              final rows = _flattenRows(controller);
              if (rows.isEmpty) {
                return const Center(child: Text('空目录'));
              }
              return ListView.builder(
                itemCount: rows.length,
                itemBuilder: (context, index) {
                  final row = rows[index];
                  if (row.entry == null) {
                    return _TreePlaceholderRow(row: row);
                  }
                  return _TreeFileRow(
                    entry: row.entry!,
                    depth: row.depth,
                    controller: controller,
                    onOpenFile: onOpenFile,
                    onAttach: onAttach,
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }
}

class _TreeToolbar extends StatelessWidget {
  const _TreeToolbar({required this.controller});

  final FileTreeController controller;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      children: [
        const SizedBox(width: 8),
        Text(
          '文件',
          style: Theme.of(context).textTheme.labelLarge
              ?.copyWith(color: scheme.onSurfaceVariant),
        ),
        const Spacer(),
        IconButton(
          tooltip: '刷新',
          icon: const Icon(Icons.refresh, size: 18),
          onPressed: controller.refresh,
        ),
        AnimatedBuilder(
          animation: controller,
          builder: (context, _) {
            return IconButton(
              tooltip: controller.includeIgnored ? '隐藏忽略文件' : '显示忽略文件',
              icon: Icon(
                controller.includeIgnored
                    ? Icons.visibility
                    : Icons.visibility_off,
                size: 18,
              ),
              onPressed: () =>
                  controller.setIncludeIgnored(!controller.includeIgnored),
            );
          },
        ),
      ],
    );
  }
}

class _TreeRow {
  const _TreeRow({this.entry, required this.depth, this.placeholderText});

  final WorkspaceEntry? entry;
  final int depth;
  final String? placeholderText;

  bool get isPlaceholder => entry == null;
}

List<_TreeRow> _flattenRows(FileTreeController controller) {
  final rows = <_TreeRow>[];
  final root = controller.rootChildren;
  if (root == null) {
    return rows;
  }
  void walk(String dirRelative, List<WorkspaceEntry> children, int depth) {
    for (final entry in children) {
      rows.add(_TreeRow(entry: entry, depth: depth));
      if (!entry.isDirectory || !controller.isExpanded(entry.relativePath)) {
        continue;
      }
      final kids = controller.childrenOf(entry.relativePath);
      if (controller.errorOf(entry.relativePath) != null) {
        rows.add(_TreeRow(depth: depth + 1, placeholderText: '读取失败,点击重试'));
      } else if (kids == null || controller.isLoading(entry.relativePath)) {
        rows.add(_TreeRow(depth: depth + 1, placeholderText: '加载中…'));
      } else if (kids.isEmpty) {
        rows.add(_TreeRow(depth: depth + 1, placeholderText: '（空）'));
      } else {
        walk(entry.relativePath, kids, depth + 1);
      }
    }
  }

  walk('.', root, 0);
  return rows;
}

class _TreeErrorView extends StatelessWidget {
  const _TreeErrorView({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.folder_off_outlined,
            size: 32,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              message,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
          const SizedBox(height: 8),
          TextButton(onPressed: onRetry, child: const Text('重试')),
        ],
      ),
    );
  }
}

class _TreePlaceholderRow extends StatelessWidget {
  const _TreePlaceholderRow({required this.row});

  final _TreeRow row;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        left: 16 + row.depth * 14,
        right: 12,
        top: 4,
        bottom: 4,
      ),
      child: Text(
        row.placeholderText ?? '',
        style: Theme.of(context).textTheme.bodySmall
            ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
      ),
    );
  }
}

class _TreeFileRow extends StatelessWidget {
  const _TreeFileRow({
    required this.entry,
    required this.depth,
    required this.controller,
    required this.onOpenFile,
    required this.onAttach,
  });

  final WorkspaceEntry entry;
  final int depth;
  final FileTreeController controller;
  final ValueChanged<String> onOpenFile;
  final ValueChanged<String> onAttach;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final expanded = controller.isExpanded(entry.relativePath);
    final icon = entry.isSymbolicLink
        ? Icon(Icons.link, size: 16, color: scheme.tertiary)
        : entry.isDirectory
        ? Icon(
            expanded ? Icons.folder_open : Icons.folder_outlined,
            size: 16,
            color: scheme.primary,
          )
        : Icon(
            Icons.insert_drive_file_outlined,
            size: 16,
            color: scheme.onSurfaceVariant,
          );
    return InkWell(
      onTap: () {
        if (entry.isSymbolicLink) {
          return;
        }
        if (entry.isDirectory) {
          controller.toggle(entry.relativePath);
        } else {
          onOpenFile(entry.relativePath);
        }
      },
      onSecondaryTapUp: (details) =>
          _showContextMenu(context, details.globalPosition),
      onLongPress: () => _showContextMenu(context, const Offset(80, 80)),
      child: Container(
        padding: EdgeInsets.only(left: 8 + depth * 14, right: 4),
        height: 30,
        child: Row(
          children: [
            icon,
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                entry.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: entry.isDirectory
                      ? scheme.onSurface
                      : scheme.onSurfaceVariant,
                ),
              ),
            ),
            if (entry.isFile)
              IconButton(
                tooltip: '引用到聊天',
                visualDensity: VisualDensity.compact,
                iconSize: 14,
                icon: Icon(Icons.attach_file, color: scheme.onSurfaceVariant),
                onPressed: () =>
                    onAttach(controller.fs.absoluteOf(entry.relativePath)),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _showContextMenu(BuildContext context, Offset position) async {
    if (entry.isSymbolicLink) {
      return;
    }
    final isDirectory = entry.isDirectory;
    final action = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(
        position.dx,
        position.dy,
        position.dx + 1,
        position.dy + 1,
      ),
      items: [
        if (isDirectory)
          const PopupMenuItem(value: 'toggle', child: Text('展开/折叠')),
        if (!isDirectory)
          const PopupMenuItem(value: 'open', child: Text('打开文件')),
        const PopupMenuItem(value: 'attach', child: Text('引用路径到聊天')),
        const PopupMenuItem(value: 'copy', child: Text('复制绝对路径')),
      ],
    );
    if (action == null || !context.mounted) {
      return;
    }
    switch (action) {
      case 'toggle':
        controller.toggle(entry.relativePath);
      case 'open':
        onOpenFile(entry.relativePath);
      case 'attach':
        onAttach(controller.fs.absoluteOf(entry.relativePath));
      case 'copy':
        await Clipboard.setData(
          ClipboardData(text: controller.fs.absoluteOf(entry.relativePath)),
        );
        if (context.mounted) {
          showDesktopNotification(
            context,
            '已复制绝对路径',
            tone: DesktopNotificationTone.success,
            duration: const Duration(milliseconds: 1600),
          );
        }
    }
  }
}
