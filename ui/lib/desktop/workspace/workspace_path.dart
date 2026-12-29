/// 面板内部使用的 POSIX 路径工具。
///
/// 有意不引入 `package:path`:这里的每个函数都服务于"不越出工作目录"
/// 的安全判定,语义必须完全可控(规范化、包含关系、相对化),且不给宿主
/// 应用增加传递依赖声明。
library;

/// 纯字符串层面的 POSIX 路径运算,不访问文件系统。
///
/// 所有输入都按绝对路径处理(面板根目录在 [WorkspaceFs] 中已完成符号
/// 链接解析);规范化只合并分隔符并解析 `.` / `..`,不解析链接。
abstract final class WorkspacePath {
  /// 规范化绝对路径:合并重复 `/`,解析 `.` 与 `..`。
  ///
  /// 绝对路径根上的多余 `..`(如 `/a/../../x`)按 POSIX 语义收敛到根。
  static String normalize(String path) {
    if (!isAbsolute(path)) {
      throw ArgumentError.value(path, 'path', '必须是绝对路径');
    }
    final out = <String>[];
    for (final part in path.split('/')) {
      if (part.isEmpty || part == '.') {
        continue;
      }
      if (part == '..') {
        if (out.isNotEmpty && out.last != '..') {
          out.removeLast();
        }
        // 根上的 '..' 仍指向根;保留到 out 会破坏绝对语义,直接丢弃。
        continue;
      }
      out.add(part);
    }
    return out.isEmpty ? '/' : '/${out.join('/')}';
  }

  static bool isAbsolute(String path) => path.startsWith('/');

  /// 拼接根目录与工作目录内的相对路径。
  ///
  /// [relative] 若为绝对路径直接抛错:调用方永远不应该把外部绝对路径
  /// 重新拼回根目录。
  static String join(String base, String relative) {
    if (isAbsolute(relative)) {
      throw ArgumentError.value(relative, 'relative', '不允许拼接绝对路径');
    }
    return normalize('$base/$relative');
  }

  /// [child] 是否严格位于 [parent] 目录内(不含相等)。
  static bool isWithin(String parent, String child) {
    final p = normalize(parent);
    final c = normalize(child);
    if (p == '/') {
      return c != '/';
    }
    return c != p && c.startsWith('$p/');
  }

  /// [child] 是否位于 [parent] 内,或与 [parent] 相等。
  static bool isWithinOrEqual(String parent, String child) {
    final p = normalize(parent);
    final c = normalize(child);
    return c == p || isWithin(p, c);
  }

  /// 计算 [path] 相对 [from] 的路径;相等时返回 `.`。
  static String relativeOf(String path, String from) {
    final p = normalize(path);
    final f = normalize(from);
    if (!isWithinOrEqual(f, p)) {
      throw ArgumentError('路径 $path 不位于 $from 内');
    }
    return p == f ? '.' : p.substring(f == '/' ? 1 : f.length + 1);
  }

  static String basename(String path) {
    final p = normalize(path);
    if (p == '/') {
      return '/';
    }
    return p.substring(p.lastIndexOf('/') + 1);
  }

  static String dirname(String path) {
    final p = normalize(path);
    if (p == '/') {
      return '/';
    }
    final idx = p.lastIndexOf('/');
    return idx == 0 ? '/' : p.substring(0, idx);
  }
}
