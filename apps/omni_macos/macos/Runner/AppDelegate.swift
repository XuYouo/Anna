import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  override init() {
    super.init()
    Self.augmentPathForChildProcesses()
  }

  private func mainWindow(in app: NSApplication) -> MainFlutterWindow? {
    if let outlet = mainFlutterWindow as? MainFlutterWindow {
      return outlet
    }
    return app.windows.compactMap { $0 as? MainFlutterWindow }.first
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    if let main = mainWindow(in: sender), main.keepRunningOnClose {
      return false
    }
    return true
  }

  override func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    if let main = mainWindow(in: sender) {
      main.restoreFromBackground(self)
      return false
    }
    return true
  }

  override func applicationDidBecomeActive(_ notification: Notification) {
    super.applicationDidBecomeActive(notification)
    if let main = mainWindow(in: NSApp),
       main.isHiddenInBackground,
       !main.isVisible,
       !main.isMiniaturized {
      main.restoreFromBackground(self)
    }
  }

  override func applicationWillTerminate(_ notification: Notification) {
    mainWindow(in: NSApp)?.endBackgroundActivity()
    super.applicationWillTerminate(notification)
  }

  @IBAction func showMainWindow(_ sender: Any?) {
    guard let main = mainWindow(in: NSApp) else { return }
    main.restoreFromBackground(sender)
    NSApp.activate(ignoringOtherApps: true)
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }

  // GUI apps launched from Finder/Dock inherit launchd's minimal PATH
  // (/usr/bin:/bin:/usr/sbin:/sbin). Local ACP CLI executables and runtimes
  // (such as node/npx) installed via Homebrew, npm, pnpm, bun, or mise must be discoverable by
  // Dart Process.run without requiring the user to start the app from a shell.
  private static func augmentPathForChildProcesses() {
    let home = NSHomeDirectory()
    var candidates = (ProcessInfo.processInfo.environment["PATH"] ?? "")
      .split(separator: ":")
      .map(String.init)

    candidates.append(contentsOf: [
      "/opt/homebrew/bin",
      "/opt/homebrew/sbin",
      "/usr/local/bin",
      "/usr/local/sbin",
      "\(home)/.local/bin",
      "\(home)/bin",
      "\(home)/.bun/bin",
      "\(home)/.deno/bin",
      "\(home)/.volta/bin",
      "\(home)/.cargo/bin",
      "\(home)/.npm-global/bin",
      "\(home)/.yarn/bin",
      "\(home)/Library/pnpm",
      "\(home)/.pyenv/shims",
      "\(home)/.asdf/shims",
      "\(home)/.local/share/mise/shims",
      "\(home)/Library/Application Support/fnm/aliases/default/bin",
      "\(home)/.local/share/fnm/aliases/default/bin",
    ])

    let nvmNodesDir = "\(home)/.nvm/versions/node"
    if let versions = try? FileManager.default.contentsOfDirectory(atPath: nvmNodesDir) {
      for version in versions.sorted(by: >) {
        candidates.append("\(nvmNodesDir)/\(version)/bin")
      }
    }

    var seen = Set<String>()
    let merged = candidates.filter { path in
      !path.isEmpty && seen.insert(path).inserted
    }
    setenv("PATH", merged.joined(separator: ":"), 1)
  }
}
