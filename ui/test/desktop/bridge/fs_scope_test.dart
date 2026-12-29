import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ui/desktop/bridge/fs_scope.dart';

void main() {
  late Directory workspace;
  late FsScope scope;
  late String root;

  setUp(() async {
    // Resolve symlinks: on macOS Directory.systemTemp lives under /var,
    // which is a symlink to /private/var.
    final temp = await Directory.systemTemp.createTemp('fs_scope_test_');
    workspace = Directory(temp.resolveSymbolicLinksSync());
    root = workspace.path;
    scope = FsScope(root);
  });

  tearDown(() async {
    await workspace.delete(recursive: true);
  });

  group('resolveInside', () {
    test('returns the root for an empty path', () async {
      expect(await scope.resolveInside(''), root);
    });

    test('resolves relative paths against the root', () async {
      await Directory('$root/sub').create();
      expect(await scope.resolveInside('sub'), '$root/sub');
      expect(await scope.resolveInside('./sub/'), '$root/sub');
    });

    test('rejects .. escapes', () async {
      expect(() => scope.resolveInside('..'), throwsA(isA<FsScopeException>()));
      expect(
        () => scope.resolveInside('sub/../../etc'),
        throwsA(isA<FsScopeException>()),
      );
    });

    test('rejects ~ expansion', () async {
      expect(() => scope.resolveInside('~'), throwsA(isA<FsScopeException>()));
      expect(
        () => scope.resolveInside('~/secrets'),
        throwsA(isA<FsScopeException>()),
      );
    });

    test('rejects absolute paths outside the root', () async {
      expect(
        () => scope.resolveInside('/etc/passwd'),
        throwsA(isA<FsScopeException>()),
      );
      expect(() => scope.resolveInside('/'), throwsA(isA<FsScopeException>()));
    });

    test('rejects a symlink entry pointing outside', () async {
      final outside = await Directory.systemTemp.createTemp('outside_');
      try {
        final realOutside = outside.resolveSymbolicLinksSync();
        await Link('$root/escape').create(realOutside);
        expect(
          () => scope.resolveInside('escape'),
          throwsA(
            isA<FsScopeException>().having(
              (e) => e.message,
              'message',
              contains('symlink'),
            ),
          ),
        );
      } finally {
        await outside.delete(recursive: true);
      }
    });

    test('rejects a symlinked intermediate directory', () async {
      final outside = await Directory.systemTemp.createTemp('outside_');
      try {
        final realOutside = outside.resolveSymbolicLinksSync();
        await Link('$root/linkdir').create(realOutside);
        await File('$realOutside/data.txt').writeAsString('secret');
        expect(
          () => scope.resolveInside('linkdir/data.txt'),
          throwsA(isA<FsScopeException>()),
        );
      } finally {
        await outside.delete(recursive: true);
      }
    });

    test('rejects a nonexistent path', () async {
      expect(
        () => scope.resolveInside('missing.txt'),
        throwsA(isA<FsScopeException>()),
      );
    });
  });

  group('resolveForCreate', () {
    test('accepts a missing file inside an existing directory', () async {
      await Directory('$root/new').create();
      final target = await scope.resolveForCreate('new/file.txt');
      expect(target, startsWith(root));
      expect(target, endsWith('/new/file.txt'));
    });

    test('rejects a missing parent directory', () async {
      expect(
        () => scope.resolveForCreate('deep/missing/file.txt'),
        throwsA(isA<FsScopeException>()),
      );
    });

    test('rejects .. escapes in the parent', () async {
      expect(
        () => scope.resolveForCreate('../evil.txt'),
        throwsA(isA<FsScopeException>()),
      );
    });

    test('rejects a symlinked parent', () async {
      final outside = await Directory.systemTemp.createTemp('outside_');
      try {
        await Link('$root/linkdir').create(outside.resolveSymbolicLinksSync());
        expect(
          () => scope.resolveForCreate('linkdir/file.txt'),
          throwsA(isA<FsScopeException>()),
        );
      } finally {
        await outside.delete(recursive: true);
      }
    });

    test('rejects an existing or dangling symlink target', () async {
      final outside = await Directory.systemTemp.createTemp('outside_');
      try {
        final realOutside = outside.resolveSymbolicLinksSync();
        await File('$realOutside/real.txt').writeAsString('secret');
        // Existing symlink whose target is outside.
        await Link('$root/existing.txt').create('$realOutside/real.txt');
        // Dangling symlink inside the scope.
        await Link('$root/dangling.txt').create('$root/never_created.txt');
        expect(
          () => scope.resolveForCreate('existing.txt'),
          throwsA(isA<FsScopeException>()),
        );
        expect(
          () => scope.resolveForCreate('dangling.txt'),
          throwsA(isA<FsScopeException>()),
        );
        expect(
          await File('$realOutside/real.txt').readAsString(),
          'secret',
          reason: 'the outside file must be untouched',
        );
        expect(
          FileSystemEntity.typeSync(
            '$root/never_created.txt',
            followLinks: false,
          ),
          isNot(FileSystemEntityType.file),
        );
      } finally {
        await outside.delete(recursive: true);
      }
    });
  });

  group('ensureDir', () {
    test('creates nested directories inside the scope', () async {
      final dir = await scope.ensureDir('.omnibot/attachments');
      expect(dir, startsWith(root));
      expect(
        FileSystemEntity.typeSync(dir, followLinks: false),
        FileSystemEntityType.directory,
      );
    });

    test('rejects a pre-existing symlinked prefix before creating', () async {
      final outside = await Directory.systemTemp.createTemp('outside_');
      try {
        final realOutside = outside.resolveSymbolicLinksSync();
        await Link('$root/.omnibot').create(realOutside);
        expect(
          () => scope.ensureDir('.omnibot/attachments'),
          throwsA(isA<FsScopeException>()),
        );
        expect(
          Directory('$realOutside/attachments').existsSync(),
          isFalse,
          reason: 'nothing may be created outside the scope',
        );
      } finally {
        await outside.delete(recursive: true);
      }
    });
  });

  group('listEntries', () {
    test('lists files and directories sorted directories first', () async {
      await Directory('$root/zdir').create();
      await File('$root/zfile.txt').writeAsString('x');
      await File('$root/.hidden').writeAsString('h');
      final entries = await scope.listEntries('');
      final names = entries.map((e) => e['name'] as String).toList();
      expect(names, containsAll(<String>['zdir', 'zfile.txt', '.hidden']));
      final dirs = entries.where((e) => e['type'] == 'directory').toList();
      expect(dirs, isNotEmpty);
      // Directories come first.
      expect(entries.first['type'], 'directory');
      final hidden = entries.firstWhere((e) => e['name'] == '.hidden');
      expect(hidden['hidden'], isTrue);
      for (final entry in entries) {
        expect((entry['path'] as String), startsWith(root));
      }
    });

    test('reports symlink entries without following them', () async {
      await File('$root/plain.txt').writeAsString('x');
      await Link('$root/alias').create('$root/plain.txt');
      final entries = await scope.listEntries('');
      final alias = entries.firstWhere((e) => e['name'] == 'alias');
      expect(alias['type'], 'symlink');
    });

    test('rejects listing a file', () async {
      await File('$root/plain.txt').writeAsString('x');
      expect(
        () => scope.listEntries('plain.txt'),
        throwsA(isA<FsScopeException>()),
      );
    });
  });
}
