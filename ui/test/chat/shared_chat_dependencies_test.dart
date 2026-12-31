import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// A conditional URI may follow the default import on the same line. Only
// scan complete directives so an ordinary if statement cannot add an edge.
final _directives = RegExp(
  r'''^\s*(?:import|export|part)\s+(['"][^;]+);''',
  multiLine: true,
);
final _uris = RegExp(r'''(?:^|\)\s*)['"]([^'"]+)['"]''');

Iterable<String> _libraries(String code) sync* {
  for (final directive in _directives.allMatches(code)) {
    for (final uri in _uris.allMatches(directive.group(1)!)) {
      yield uri.group(1)!;
    }
  }
}

void main() {
  test('includes all conditional imports, exports and parts', () {
    expect(
      _libraries("""
      import 'events_stub.dart' if (dart.library.js_interop) 'events.dart';
      export 'stub.dart'
          if (dart.library.io) 'native.dart'
          if (dart.library.js_interop) 'browser.dart' show Entry;
      part 'layout.dart';
      part of 'parent.dart';
      final paths = [if (ready) 'unrelated.dart'];
    """),
      [
        'events_stub.dart',
        'events.dart',
        'stub.dart',
        'native.dart',
        'browser.dart',
        'layout.dart',
      ],
    );
  });

  test('shared chat and hosts keep transitive dependencies one-way', () {
    final root = Directory('lib').absolute.uri;
    final imports = <Uri, List<Uri>>{};
    final violations = <String>{};
    String relative(Uri uri) => uri.path.substring(root.path.length);

    List<Uri> dependencies(Uri source) {
      final result = <Uri>[];
      final code = File.fromUri(source).readAsStringSync();
      for (final path in _libraries(code)) {
        if (relative(source).startsWith('chat/') &&
            const {
              'dart:io',
              'dart:html',
              'dart:ffi',
              'dart:js_interop',
            }.contains(path)) {
          violations.add('${relative(source)} -> $path');
        }
        if (!path.endsWith('.dart')) continue;
        final target = path.startsWith('package:ui/')
            ? root.resolve(path.substring('package:ui/'.length))
            : source.resolve(path);
        if (target.scheme == 'file' && target.path.startsWith(root.path)) {
          result.add(target);
        }
      }
      return result;
    }

    void verify(List<String> entries, {String? host}) {
      final forbidden = [
        for (final other in ['features/home', 'desktop', 'web'])
          if (host != other) '$other/',
      ];
      final seen = <Uri>{};
      void visit(Uri source) {
        if (!seen.add(source)) return;
        for (final target in imports.putIfAbsent(
          source,
          () => dependencies(source),
        )) {
          if (forbidden.any(relative(target).startsWith)) {
            violations.add(
              '${host ?? 'shared'} via ${relative(source)} -> ${relative(target)}',
            );
          } else {
            visit(target);
          }
        }
      }

      for (final entry in entries) {
        if (entry.endsWith('.dart')) {
          visit(root.resolve(entry));
          continue;
        }
        final dir = Directory.fromUri(root.resolve(entry));
        for (final file in dir.listSync(recursive: true).whereType<File>()) {
          if (file.path.endsWith('.dart')) visit(file.uri);
        }
      }
    }

    verify(['features/home', 'main_standard.dart'], host: 'features/home');
    verify(['web', 'web_main.dart'], host: 'web');
    verify(['desktop'], host: 'desktop');
    verify([
      'chat',
      'widgets/conversations',
      'widgets/workspace',
      'widgets/permissions',
      'features/artifacts',
      'services/agent_event_reducer.dart',
      'services/omnibot_resource_service.dart',
      'services/permission_service.dart',
      'models/authorize_page_args.dart',
      'widgets/app_icon_setting.dart',
      'models/chat_browser_session_snapshot.dart',
      'constants/execution_permissions.dart',
    ]);
    expect(violations, isEmpty);
  });
}
