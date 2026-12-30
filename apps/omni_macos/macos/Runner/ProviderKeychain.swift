import FlutterMacOS
import Security

/// The Flutter channel handles opaque provider grants. Preferences, the CLI
/// argument list and conversation snapshots never contain the grant.
enum ProviderKeychain {
  private static let queue = DispatchQueue(label: "com.omnimind.omnibot.providerKeychain")

  static func register(with messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "com.omnimind.omnibot.macos/provider", binaryMessenger: messenger
    )
    channel.setMethodCallHandler { call, result in
      guard let args = call.arguments as? [String: String],
            let id = args["id"], id.hasPrefix("provider-") else {
        result(FlutterError(code: "argument", message: "提供商 ID 无效", details: nil))
        return
      }
      let method = call.method
      queue.async {
        let query: [String: Any] = [
          kSecClass as String: kSecClassGenericPassword,
          kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "com.omnimind.omnibot.macos") + ".providers",
          kSecAttrAccount as String: id
        ]
        var status: OSStatus
        var reply: String?
        switch method {
        case "read":
          var found: CFTypeRef?
          var match = query
          match[kSecReturnData as String] = true
          match[kSecMatchLimit as String] = kSecMatchLimitOne
          status = SecItemCopyMatching(match as CFDictionary, &found)
          if let data = found as? Data { reply = String(data: data, encoding: .utf8) }
          if status == errSecItemNotFound { status = errSecSuccess }
        case "write":
          guard let value = args["value"], !value.isEmpty else {
            DispatchQueue.main.async {
              result(FlutterError(code: "argument", message: "密钥为空", details: nil))
            }
            return
          }
          let values = [kSecValueData as String: Data(value.utf8)]
          status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
          if status == errSecItemNotFound {
            let entry = query.merging(values) { _, new in new }
            status = SecItemAdd(entry as CFDictionary, nil)
          }
        case "remove":
          status = SecItemDelete(query as CFDictionary)
          if status == errSecItemNotFound { status = errSecSuccess }
        default:
          DispatchQueue.main.async { result(FlutterMethodNotImplemented) }
          return
        }
        DispatchQueue.main.async { [status, reply] in
          if status == errSecSuccess {
            result(reply)
          } else {
            result(FlutterError(code: "keychain", message: "钥匙串操作失败 (\(status))", details: nil))
          }
        }
      }
    }
  }
}
