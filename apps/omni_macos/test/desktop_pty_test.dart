import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:omni_macos/desktop_pty.dart';

void main() {
  test('交互式终端保持工作目录、输入、行列和退出码', () async {
    final dir = await Directory.systemTemp.createTemp('omni pty 测试');
    final pty = startMacPty(
      dir.path,
      [
        '/bin/sh',
        '-c',
        r'''
test -t 0 && test -t 1 || exit 30
printf 'shell-ready\n'
read word
printf '%s %s %s\n' "$PWD" "$word" "$OMNI_PTY"
stty size
exit 23
''',
      ],
      {...Platform.environment, 'OMNI_PTY': 'mac-host'},
    );
    final ready = Completer<void>();
    final output = StringBuffer();
    final done = Completer<void>();
    pty.output.listen(
      (s) {
        output.write(s);
        if (!ready.isCompleted && output.toString().contains('shell-ready')) {
          ready.complete();
        }
      },
      onDone: done.complete,
      onError: done.completeError,
    );
    try {
      await ready.future.timeout(const Duration(seconds: 5));
      pty.resize(79, 29);
      pty.write('测试输入\r');
      final code = await pty.exitCode.timeout(const Duration(seconds: 5));
      await done.future.timeout(const Duration(seconds: 5));
      expect(code, 23);
      expect(
        output.toString(),
        contains(
          '${dir.uri.pathSegments.where((e) => e.isNotEmpty).last} 测试输入 mac-host',
        ),
      );
      expect(output.toString(), contains('29 79'));
    } finally {
      if (!done.isCompleted) pty.terminate();
      await dir.delete(recursive: true);
    }
  }, skip: !Platform.isMacOS);
}
