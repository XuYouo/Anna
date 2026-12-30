import 'dart:convert';
import 'dart:io';

import 'workspace_path.dart';

/// 面板里所有文件系统访问的唯一入口。
///
/// 安全约定:
/// - 根目录在 [WorkspaceFs.load] 时解析符号链接得到规范化绝对路径;
/// - 每次访问前都把目标路径做同样的符号链接解析,再校验仍在根内,
///   因此"面板内文件实际是根外符号链接"无法被用来越界读写;
/// - `list` 永远不跟随符号链接:链接条目只标记 [WorkspaceEntry.isSymbolicLink],
///   树/搜索层不进入也不打开。
class WorkspaceFs {
  WorkspaceFs._(this.root);

  /// 已解析符号链接的规范化绝对根路径。
  final String root;

  /// 默认忽略的目录/文件名(树与搜索共用)。
  static const Set<String> defaultIgnoredNames = {
    '.git',
    '.DS_Store',
    '.dart_tool',
    '.gradle',
    '.idea',
    '.svn',
    '.hg',
    '.vscode',
    'node_modules',
    'build',
    'dist',
    'out',
    'Pods',
    '__pycache__',
    '.venv',
    'venv',
    'target',
    '.next',
    '.cache',
    'coverage',
    '.flutter-plugins',
    '.flutter-plugins-dependencies',
  };

  /// 面板内文本编辑的单文件大小上限。
  static const int maxEditBytes = 2 * 1024 * 1024;

  /// 打开工作目录;根不存在或不是目录时抛 [WorkspacePathException]。
  static Future<WorkspaceFs> load(String root) async {
    final canonical = await canonicalize(root);
    final type = await FileSystemEntity.type(canonical, followLinks: true);
    if (type != FileSystemEntityType.directory) {
      throw WorkspacePathException('工作目录不存在或不是目录: $root');
    }
    return WorkspaceFs._(canonical);
  }

  /// 把任意绝对路径解析成"无符号链接"的规范化路径。
  ///
  /// 末段可能不存在(新建文件场景):向上回溯到最近存在的前缀解析,
  /// 剩余片段来自已规范化输入,不可能含 `..` 或再是符号链接。
  static Future<String> canonicalize(String path) async {
    var probe = WorkspacePath.normalize(path);
    var suffix = '';
    while (true) {
      try {
        final resolved = await Directory(probe).resolveSymbolicLinks();
        return WorkspacePath.normalize('$resolved$suffix');
      } on FileSystemException {
        if (probe == '/') {
          throw WorkspacePathException('无法访问路径: $path');
        }
        suffix = '/${WorkspacePath.basename(probe)}$suffix';
        probe = WorkspacePath.dirname(probe);
      }
    }
  }

  /// 相对路径对应的根内绝对路径(纯字符串拼接,不做存在性检查)。
  String absoluteOf(String relativePath) =>
      WorkspacePath.join(root, relativePath);

  /// 校验 [abs] 经符号链接解析后仍在根内,越界时抛 [WorkspacePathException]。
  Future<void> _ensureWithinRoot(String abs) async {
    final canonical = await canonicalize(abs);
    if (!WorkspacePath.isWithinOrEqual(root, canonical)) {
      throw WorkspacePathException('路径越出工作目录: $abs');
    }
  }

  /// 列出目录内容;符号链接只标记、不分类、不递归。
  Future<List<WorkspaceEntry>> listDirectory(
    String relativePath, {
    bool includeIgnored = false,
  }) async {
    final abs = absoluteOf(relativePath);
    await _ensureWithinRoot(abs);
    final entries = <WorkspaceEntry>[];
    try {
      await for (final entity in Directory(abs).list(followLinks: false)) {
        final name = WorkspacePath.basename(entity.path);
        if (name.isEmpty) {
          continue;
        }
        if (!includeIgnored && defaultIgnoredNames.contains(name)) {
          continue;
        }
        final isLink = entity is Link;
        entries.add(
          WorkspaceEntry(
            name: name,
            relativePath: _joinRelative(relativePath, name),
            isDirectory: !isLink && entity is Directory,
            isSymbolicLink: isLink,
          ),
        );
      }
    } on FileSystemException catch (error) {
      throw WorkspacePathException('无法读取目录: ${error.message}');
    }
    entries.sort((a, b) {
      if (a.isDirectory != b.isDirectory) {
        return a.isDirectory ? -1 : 1;
      }
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    return entries;
  }

  /// 读取文本文件,带二进制/超大文件识别。
  Future<WorkspaceReadResult> readText(
    String relativePath, {
    int maxBytes = maxEditBytes,
  }) async {
    final abs = absoluteOf(relativePath);
    // 链接条目直接拒绝(不跟随、不解析目标);越界检查永远执行,
    // 连不存在的 `..` 相对路径也必须先过这一关。
    final type = await FileSystemEntity.type(abs, followLinks: false);
    if (type == FileSystemEntityType.link) {
      return const WorkspaceReadResult(
        WorkspaceReadStatus.notAccessible,
        detail: '符号链接不跟随打开',
      );
    }
    await _ensureWithinRoot(abs);
    if (type == FileSystemEntityType.notFound) {
      return const WorkspaceReadResult(WorkspaceReadStatus.missing);
    }
    if (type != FileSystemEntityType.file) {
      return const WorkspaceReadResult(WorkspaceReadStatus.notAccessible);
    }
    final stat = await File(abs).stat();
    if (stat.size > maxBytes) {
      return WorkspaceReadResult(WorkspaceReadStatus.tooLarge, size: stat.size);
    }
    List<int> bytes;
    try {
      bytes = await File(abs).readAsBytes();
    } on FileSystemException {
      return const WorkspaceReadResult(WorkspaceReadStatus.missing);
    }
    if (bytes.contains(0)) {
      return const WorkspaceReadResult(WorkspaceReadStatus.binary);
    }
    final String text;
    try {
      text = utf8.decode(bytes);
    } on FormatException {
      return const WorkspaceReadResult(WorkspaceReadStatus.binary);
    }
    return WorkspaceReadResult(
      WorkspaceReadStatus.loaded,
      content: WorkspaceFileContent(
        text: text,
        modified: stat.modified,
        size: stat.size,
      ),
    );
  }

  /// 写入文本文件。
  ///
  /// [expectedText] 非空时先比对磁盘当前内容:不一致说明文件被外部修改,
  /// 返回 [WorkspaceWriteStatus.conflict](携带磁盘当前文本),调用方决定
  /// 重载或显式覆盖,面板绝不会静默覆盖外部改动。
  Future<WorkspaceWriteResult> writeText(
    String relativePath,
    String content, {
    String? expectedText,
  }) async {
    final abs = absoluteOf(relativePath);
    final type = await FileSystemEntity.type(abs, followLinks: false);
    if (type == FileSystemEntityType.link) {
      return const WorkspaceWriteResult(
        WorkspaceWriteStatus.notAccessible,
        detail: '符号链接不跟随写入',
      );
    }
    // 越界检查永远执行,不存在的 `..` 相对路径同样拒绝。
    await _ensureWithinRoot(abs);
    if (type == FileSystemEntityType.notFound) {
      return const WorkspaceWriteResult(WorkspaceWriteStatus.missing);
    }
    if (type != FileSystemEntityType.file) {
      return const WorkspaceWriteResult(
        WorkspaceWriteStatus.notAccessible,
        detail: '目标不是普通文件',
      );
    }
    if (expectedText != null) {
      List<int> bytes;
      try {
        bytes = await File(abs).readAsBytes();
      } on FileSystemException {
        return const WorkspaceWriteResult(WorkspaceWriteStatus.missing);
      }
      if (bytes.contains(0)) {
        return const WorkspaceWriteResult(WorkspaceWriteStatus.binaryConflict);
      }
      final String current;
      try {
        current = utf8.decode(bytes);
      } on FormatException {
        return const WorkspaceWriteResult(WorkspaceWriteStatus.binaryConflict);
      }
      if (current != expectedText) {
        return WorkspaceWriteResult(
          WorkspaceWriteStatus.conflict,
          currentText: current,
        );
      }
    }
    try {
      await File(abs).writeAsString(content, flush: true);
    } on FileSystemException catch (error) {
      return WorkspaceWriteResult(
        WorkspaceWriteStatus.notAccessible,
        detail: error.message,
      );
    }
    return const WorkspaceWriteResult(WorkspaceWriteStatus.written);
  }

  /// Restores a single reviewed text file. Never follow a link, create a
  /// missing parent, or replace a file created after the review was opened.
  Future<void> restoreReviewedText(
    String path, {
    required String? expected,
    required String? desired,
  }) async {
    final abs = absoluteOf(path);
    await _ensureWithinRoot(abs);
    if (await canonicalize(abs) != abs) {
      throw const WorkspacePathException('文件路径已改变');
    }
    if (expected == null) {
      if (desired == null) return;
      final file = await File(abs).create(exclusive: true);
      await file.writeAsString(desired, flush: true);
      return;
    }
    if (desired == null) {
      final current = await readText(path);
      if (current.content?.text != expected ||
          current.content?.size != utf8.encode(expected).length) {
        throw const WorkspacePathException('文件已改变，无法移除');
      }
      await File(abs).delete();
      return;
    }
    final result = await writeText(path, desired, expectedText: expected);
    if (result.status != WorkspaceWriteStatus.written) {
      throw WorkspacePathException(result.detail ?? '文件已改变，无法还原');
    }
  }

  /// 按文件名/路径子串搜索(不区分大小写),跳过忽略项与符号链接。
  Future<List<String>> searchFileNames(
    String query, {
    int maxResults = 500,
    int maxScanned = 40000,
    bool Function()? cancelled,
  }) async {
    final needle = query.trim().toLowerCase();
    if (needle.isEmpty) {
      return const [];
    }
    final matches = <String>[];
    final queue = <String>['.'];
    var scanned = 0;
    while (queue.isNotEmpty &&
        cancelled?.call() != true &&
        matches.length < maxResults &&
        scanned < maxScanned) {
      final dir = queue.removeAt(0);
      final List<WorkspaceEntry> entries;
      try {
        entries = await listDirectory(dir);
      } on WorkspacePathException {
        continue;
      }
      for (final entry in entries) {
        scanned++;
        if (matches.length >= maxResults || scanned >= maxScanned) {
          break;
        }
        if (entry.isSymbolicLink) {
          continue;
        }
        if (entry.isDirectory) {
          queue.add(entry.relativePath);
          continue;
        }
        final name = entry.name.toLowerCase();
        final path = entry.relativePath.toLowerCase();
        if (name.contains(needle) || path.contains(needle)) {
          matches.add(entry.relativePath);
        }
      }
    }
    matches.sort();
    return matches;
  }

  static String _joinRelative(String base, String name) =>
      base == '.' || base.isEmpty ? name : '$base/$name';
}

/// 目录里的一个条目。
class WorkspaceEntry {
  const WorkspaceEntry({
    required this.name,
    required this.relativePath,
    required this.isDirectory,
    required this.isSymbolicLink,
  });

  final String name;
  final String relativePath;
  final bool isDirectory;
  final bool isSymbolicLink;

  bool get isFile => !isDirectory && !isSymbolicLink;
}

enum WorkspaceReadStatus { loaded, binary, tooLarge, missing, notAccessible }

/// [WorkspaceFs.readText] 的结果。
class WorkspaceReadResult {
  const WorkspaceReadResult(
    this.status, {
    this.content,
    this.size,
    this.detail,
  });

  final WorkspaceReadStatus status;
  final WorkspaceFileContent? content;
  final int? size;
  final String? detail;
}

/// 成功读出的文本文件内容。
class WorkspaceFileContent {
  const WorkspaceFileContent({
    required this.text,
    required this.modified,
    required this.size,
  });

  final String text;
  final DateTime modified;
  final int size;
}

enum WorkspaceWriteStatus {
  written,
  conflict,
  binaryConflict,
  missing,
  notAccessible,
}

/// [WorkspaceFs.writeText] 的结果。
class WorkspaceWriteResult {
  const WorkspaceWriteResult(this.status, {this.currentText, this.detail});

  final WorkspaceWriteStatus status;

  /// 冲突时磁盘上的当前文本,供"重新加载"使用。
  final String? currentText;
  final String? detail;
}

/// 路径越界、目录不存在等访问类错误。
class WorkspacePathException implements Exception {
  const WorkspacePathException(this.message);

  final String message;

  @override
  String toString() => message;
}
