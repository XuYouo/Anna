import 'package:ui/desktop/desktop_app.dart';
import 'package:ui/desktop/workspace/interactive_terminal.dart';

import 'desktop_pty.dart';

Future<void> main() {
  launchDesktopPty = startMacPty;
  return runOmniDesktop();
}
