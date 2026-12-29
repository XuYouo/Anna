import 'dart:io';

/// Thrown when a phone-supplied filesystem path escapes the authorized scope.
class FsScopeException implements Exception {
  FsScopeException(this.message, {this.status = 400});

  final String message;
  final int status;

  @override
  String toString() => message;
}

/// Confines every phone-driven filesystem operation to one real directory.
///
/// Rules:
/// - The root is the realpath of the bridge working directory.
/// - Relative paths resolve against the root; `..` and `~` never leave it.
/// - Any symlink component (final or intermediate) is rejected: the lexical
///   normalized path must equal the fully resolved realpath.
/// - Entries returned to the phone keep their lstat type so symlinks are
///   visible but never followed.
class FsScope {
  FsScope(this.root);

  /// Real path of the authorized directory (no trailing separator).
  final String root;

  String get home => root;

  /// Resolves [rawPath] to a real, symlink-free path inside [root].
  /// The target must exist unless [allowMissing] is true.
  Future<String> resolveInside(String rawPath, {bool allowMissing = false}) {
    return _guard(() async {
      final target = _normalizeInRoot(rawPath);
      if (target == null) {
        throw FsScopeException('path escapes the shared directory');
      }
      if (allowMissing &&
          FileSystemEntity.typeSync(target) == FileSystemEntityType.notFound) {
        return target;
      }
      final real = _realpathNoSymlink(target);
      if (!_contained(real)) {
        throw FsScopeException('path escapes the shared directory');
      }
      return real;
    });
  }

  /// Resolves the parent of [rawPath] and returns the joined target path for
  /// create-style operations (write/upload/move destination). The target
  /// itself may not exist yet, but its parent must be a real directory inside
  /// the scope, and an existing target must not be a symlink.
  Future<String> resolveForCreate(String rawPath) {
    return _guard(() async {
      final target = _normalizeInRoot(rawPath);
      if (target == null) {
        throw FsScopeException('path escapes the shared directory');
      }
      final separator = target.lastIndexOf('/');
      final parent = separator <= 0 ? '/' : target.substring(0, separator);
      final realParent = _realpathNoSymlink(parent);
      if (!_contained(realParent) ||
          FileSystemEntity.typeSync(realParent) !=
              FileSystemEntityType.directory) {
        throw FsScopeException('parent path escapes the shared directory');
      }
      final base = target.substring(separator + 1);
      if (base.isEmpty || base == '.' || base == '..') {
        throw FsScopeException('invalid target name');
      }
      final joined = '$realParent/$base';
      // followLinks:false is mandatory: with the default (true) an existing
      // or dangling symlink reports its TARGET's type and the write below
      // would follow it outside the scope.
      final targetType = FileSystemEntity.typeSync(joined, followLinks: false);
      if (targetType == FileSystemEntityType.link) {
        throw FsScopeException('symlink paths are not allowed');
      }
      return joined;
    });
  }

  /// Creates [rawPath] (and parents) inside the scope and returns its real
  /// path. Used for bridge-owned directories like `.omnibot/attachments`.
  Future<String> ensureDir(String rawPath) {
    return _guard(() async {
      final target = _normalizeInRoot(rawPath);
      if (target == null) {
        throw FsScopeException('path escapes the shared directory');
      }
      // Reject pre-existing symlink components BEFORE creating anything, so
      // a symlinked prefix (e.g. a planted `.omnibot`) can never make the
      // recursive create land outside the scope.
      var probe = root;
      for (final part in target.substring(root.length + 1).split('/')) {
        probe = '$probe/$part';
        if (FileSystemEntity.typeSync(probe, followLinks: false) ==
            FileSystemEntityType.link) {
          throw FsScopeException('symlink paths are not allowed');
        }
      }
      await Directory(target).create(recursive: true);
      final real = _realpathNoSymlink(target);
      if (!_contained(real)) {
        throw FsScopeException('path escapes the shared directory');
      }
      if (FileSystemEntity.typeSync(real, followLinks: false) !=
          FileSystemEntityType.directory) {
        throw FsScopeException('path is not a directory');
      }
      return real;
    });
  }

  /// Lists [rawPath] (default: root) with lstat entry types, sorted
  /// directories first, then name (case-insensitive), matching the bridge
  /// wire format.
  Future<List<Map<String, dynamic>>> listEntries(String rawPath) {
    return _guard(() async {
      final real = await resolveInside(rawPath);
      final type = FileSystemEntity.typeSync(real);
      if (type != FileSystemEntityType.directory) {
        throw FsScopeException('path is not a directory');
      }
      final entries = <(String, FileSystemEntityType)>[];
      for (final entity in Directory(real).listSync(followLinks: false)) {
        final type = FileSystemEntity.typeSync(entity.path, followLinks: false);
        entries.add((entity.path, type));
      }
      int rank(FileSystemEntityType type) =>
          type == FileSystemEntityType.directory ? 0 : 1;
      entries.sort((a, b) {
        final byType = rank(a.$2).compareTo(rank(b.$2));
        if (byType != 0) return byType;
        return a.$1
            .split('/')
            .last
            .toLowerCase()
            .compareTo(b.$1.split('/').last.toLowerCase());
      });
      return entries.map((entry) {
        final name = entry.$1.split('/').last;
        return <String, dynamic>{
          'name': name,
          'path': entry.$1,
          'type': _entryTypeName(entry.$2),
          'hidden': name.startsWith('.'),
        };
      }).toList();
    });
  }

  bool _contained(String realPath) {
    return realPath == root || realPath.startsWith('$root/');
  }

  String _realpathNoSymlink(String target) {
    final real = _resolveRealOrNull(target);
    if (real == null) {
      throw FsScopeException('path does not exist');
    }
    if (real != _normalizeAbsolute(target)) {
      throw FsScopeException('symlink paths are not allowed');
    }
    return real;
  }

  String? _resolveRealOrNull(String target) {
    try {
      return File(target).resolveSymbolicLinksSync();
    } on PathNotFoundException {
      return null;
    } on FileSystemException {
      return null;
    }
  }

  /// Normalizes and lexically confines [rawPath]; returns `null` when the
  /// normalized path leaves [root]. Rejects `~` expansion: the phone only
  /// ever talks about paths inside the shared directory.
  String? _normalizeInRoot(String rawPath) {
    var requested = rawPath.trim();
    if (requested.isEmpty) return root;
    if (requested.startsWith('~')) return null;
    if (!requested.startsWith('/')) {
      requested = '$root/$requested';
    }
    final normalized = _normalizeAbsolute(requested);
    if (normalized != root && !normalized.startsWith('$root/')) {
      return null;
    }
    return normalized;
  }
}

/// Lexical normalization for absolute POSIX paths.
String _normalizeAbsolute(String path) {
  final out = <String>[];
  for (final part in path.split('/')) {
    if (part.isEmpty || part == '.') continue;
    if (part == '..') {
      if (out.isNotEmpty) out.removeLast();
      continue;
    }
    out.add(part);
  }
  return '/${out.join('/')}';
}

String _entryTypeName(FileSystemEntityType type) {
  switch (type) {
    case FileSystemEntityType.directory:
      return 'directory';
    case FileSystemEntityType.file:
      return 'file';
    case FileSystemEntityType.link:
      return 'symlink';
    default:
      return 'other';
  }
}

Future<T> _guard<T>(Future<T> Function() body) async {
  try {
    return await body();
  } on FsScopeException {
    rethrow;
  } on PathNotFoundException {
    throw FsScopeException('path does not exist');
  } on FileSystemException catch (error) {
    throw FsScopeException(
      error.message.isEmpty ? 'filesystem operation failed' : error.message,
    );
  }
}
