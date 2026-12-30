import 'package:ui/desktop/desktop_app.dart';
import 'package:ui/desktop/shell/desktop_dictation.dart';
import 'package:ui/desktop/workspace/interactive_terminal.dart';

import 'desktop_pty.dart';
import 'mac_dictation.dart';

Future<void> main() {
  launchDesktopPty = startMacPty;
  desktopDictation = MacDictation();
  return runOmniDesktop();
}
