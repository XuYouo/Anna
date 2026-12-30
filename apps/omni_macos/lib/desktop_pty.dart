import 'dart:io';

import 'package:pty2/pty2.dart';
import 'package:ui/desktop/workspace/interactive_terminal.dart';

DesktopPty startMacPty(
  String cwd,
  List<String> command,
  Map<String, String> environment,
) {
  final process = PseudoTerminal.start(
    command.first,
    command.skip(1).toList(),
    workingDirectory: cwd,
    environment: environment,
  );
  return (
    output: process.out,
    exitCode: process.exitCode,
    write: process.write,
    resize: process.resize,
    terminate: () {
      process.kill(ProcessSignal.sighup);
      process.exitCode
          .timeout(
            const Duration(seconds: 2),
            onTimeout: () {
              process.kill(ProcessSignal.sigkill);
              return -1;
            },
          )
          .ignore();
    },
  );
}
