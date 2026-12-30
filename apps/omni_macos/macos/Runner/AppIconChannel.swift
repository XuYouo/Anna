import Cocoa
import FlutterMacOS

/// Uses the same stable slots and preference as the Flutter and Android hosts.
/// The bundle stays read-only, including when launched from the installer.
enum AppIconChannel {
  private static let preference = "flutter.app_icon_variant"
  private static let primary = "ink"
  private static let alternatives: Set<String> = ["cobalt", "camellia", "paper", "mint", "orbit"]

  @discardableResult
  static func apply(_ slot: String) -> Bool {
    if slot == primary {
      NSApp.applicationIconImage = nil
      return true
    }
    guard alternatives.contains(slot),
          let url = Bundle.main.url(forResource: slot, withExtension: "icns", subdirectory: "AppIcons"),
          let image = NSImage(contentsOf: url), image.isValid else { return false }
    NSApp.applicationIconImage = image
    return true
  }

  static func register(with messenger: FlutterBinaryMessenger) {
    let defaults = UserDefaults.standard
    var active = primary
    if let stored = defaults.string(forKey: preference), stored != primary, apply(stored) {
      active = stored
    }
    let channel = FlutterMethodChannel(
      name: "cn.com.omnimind.bot/app_state", binaryMessenger: messenger
    )
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "getAppIconVariant":
        result(active)
      case "setAppIconVariant":
        guard let args = call.arguments as? [String: Any],
              let slot = args["variant"] as? String, apply(slot) else {
          result(FlutterError(code: "invalid_icon", message: "无法加载应用图标", details: nil))
          return
        }
        active = slot
        defaults.set(slot, forKey: preference)
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }
}
