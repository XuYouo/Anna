import Cocoa
import FlutterMacOS
import SystemConfiguration

/// Non-interactive accessory view that expands AppKit's titlebar container to
/// match the Flutter top toolbar height without intercepting pointer events
/// intended for Flutter buttons positioned inside the integrated titlebar.
private final class PassthroughTitlebarAccessoryView: NSView {
  override func hitTest(_ point: NSPoint) -> NSView? {
    return nil
  }
}

class MainFlutterWindow: NSWindow, NSDraggingDestination {
  private static let windowChannelName = "com.xuyouo.anna.macos/window"
  private let defaultContentSize = NSSize(width: 1280, height: 800)
  private let minimumContentSize = NSSize(width: 960, height: 640)
  private let windowAutosaveName = NSWindow.FrameAutosaveName("AnnaMainWindow")

  private let topBarHeight: CGFloat = 44
  private let trafficLightSize: CGFloat = 12
  private let trafficLightTopOffset: CGFloat = 16
  private let trafficLightLeftOffsets: [CGFloat] = [16, 36, 56]

  private var windowChannel: FlutterMethodChannel?
  private var flutterViewController: FlutterViewController?
  private var sidebarEffectView: NSVisualEffectView?
  private var sidebarWidthConstraint: NSLayoutConstraint?
  private var contentBackdropView: NSView?
  private var brightnessMode: String = ""
  private var sidebarTranslucentEnabled = false
  private var sidebarEffectWidth: CGFloat = 0
  private var trafficLightConstraints: [NSLayoutConstraint] = []
  private var fullScreenObservers: [NSObjectProtocol] = []
  private var lastDragSourceEvent: NSEvent?
  private var keepRunningOnClose = false

  override func performClose(_ sender: Any?) {
    if keepRunningOnClose {
      orderOut(sender)
    } else {
      super.performClose(sender)
    }
  }

  deinit {
    for observer in fullScreenObservers {
      NotificationCenter.default.removeObserver(observer)
    }
    fullScreenObservers.removeAll()
    windowChannel?.setMethodCallHandler(nil)
  }

  override func sendEvent(_ event: NSEvent) {
    if event.type == .leftMouseDown || event.type == .leftMouseDragged {
      lastDragSourceEvent = event
    } else if event.type == .leftMouseUp {
      lastDragSourceEvent = nil
    }
    super.sendEvent(event)
  }

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    self.flutterViewController = flutterViewController

    let hostViewController = NSViewController()
    let hostView = NSView(frame: frame)
    hostView.wantsLayer = true
    hostViewController.view = hostView

    let effectView = NSVisualEffectView()
    effectView.translatesAutoresizingMaskIntoConstraints = false
    effectView.material = .sidebar
    effectView.blendingMode = .behindWindow
    effectView.state = .followsWindowActiveState
    effectView.isHidden = true
    hostView.addSubview(effectView)

    let backdropView = NSView()
    backdropView.translatesAutoresizingMaskIntoConstraints = false
    backdropView.wantsLayer = true
    backdropView.isHidden = true
    hostView.addSubview(backdropView)

    hostViewController.addChild(flutterViewController)
    let flutterView = flutterViewController.view
    flutterView.translatesAutoresizingMaskIntoConstraints = false
    hostView.addSubview(flutterView)

    let widthConstraint = effectView.widthAnchor.constraint(equalToConstant: 0)
    NSLayoutConstraint.activate([
      effectView.leadingAnchor.constraint(equalTo: hostView.leadingAnchor),
      effectView.topAnchor.constraint(equalTo: hostView.topAnchor),
      effectView.bottomAnchor.constraint(equalTo: hostView.bottomAnchor),
      widthConstraint,

      backdropView.leadingAnchor.constraint(equalTo: effectView.trailingAnchor),
      backdropView.trailingAnchor.constraint(equalTo: hostView.trailingAnchor),
      backdropView.topAnchor.constraint(equalTo: hostView.topAnchor),
      backdropView.bottomAnchor.constraint(equalTo: hostView.bottomAnchor),

      flutterView.leadingAnchor.constraint(equalTo: hostView.leadingAnchor),
      flutterView.trailingAnchor.constraint(equalTo: hostView.trailingAnchor),
      flutterView.topAnchor.constraint(equalTo: hostView.topAnchor),
      flutterView.bottomAnchor.constraint(equalTo: hostView.bottomAnchor),
    ])

    self.sidebarEffectView = effectView
    self.sidebarWidthConstraint = widthConstraint
    self.contentBackdropView = backdropView
    self.contentViewController = hostViewController

    title = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Anna"
    contentMinSize = minimumContentSize

    configureIntegratedTitlebar()

    if !setFrameUsingName(windowAutosaveName, force: false) || !isFrameOnScreen(frame) {
      applyDefaultContentSize()
    } else {
      let currentContent = contentRect(forFrameRect: frame).size
      let clamped = NSSize(
        width: max(currentContent.width, minimumContentSize.width),
        height: max(currentContent.height, minimumContentSize.height)
      )
      if clamped != currentContent {
        setContentSize(clamped)
        center()
      }
    }
    setFrameAutosaveName(windowAutosaveName)

    layoutTrafficLights()
    AppIconChannel.register(with: flutterViewController.engine.binaryMessenger)
    ProviderKeychain.register(with: flutterViewController.engine.binaryMessenger)
    setupWindowChannel(binaryMessenger: flutterViewController.engine.binaryMessenger)
    registerForDraggedTypes([.fileURL])
    observeFullScreenTransitions()

    RegisterGeneratedPlugins(registry: flutterViewController)

    super.awakeFromNib()
    makeFirstResponder(flutterView)
  }

  private let fileOptions: [NSPasteboard.ReadingOptionKey: Any] = [
    .urlReadingFileURLsOnly: true
  ]

  @IBAction func pasteFromMenu(_ sender: Any?) {
    let paste = #selector(NSText.paste(_:))
    guard isKeyWindow, let channel = windowChannel else {
      NSApp.sendAction(paste, to: nil, from: sender)
      return
    }
    let original = firstResponder
    channel.invokeMethod("pasteFromMenu", arguments: nil) { [weak self] handled in
      guard handled as? Bool != true, let self, self.isKeyWindow,
            self.firstResponder === original else { return }
      NSApp.sendAction(paste, to: nil, from: sender)
    }
  }

  // Read only in response to an explicit paste in a focused chat composer.
  // Finder can also publish a thumbnail; keep the original file URLs instead.
  private func readClipboardImages(_ board: NSPasteboard, result: @escaping FlutterResult) {
    if board.availableType(from: [.fileURL]) != nil {
      let urls = board.readObjects(forClasses: [NSURL.self], options: fileOptions) as? [URL]
      result(urls?.filter { $0.isFileURL && !$0.hasDirectoryPath }.map(\.path))
      return
    }
    // A copied image may also advertise its source URL as plain text.
    // Keep rich text selections on the platform text paste path.
    guard board.availableType(from: [.rtf, .rtfd]) == nil,
          let type = board.availableType(from: [.png, .tiff]),
          let data = board.data(forType: type) else {
      result(nil)
      return
    }
    DispatchQueue.global(qos: .userInitiated).async {
      do {
        let png = type == .png ? data : NSBitmapImageRep(data: data)?
          .representation(using: .png, properties: [:])
        guard let png, !png.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        let directory = try FileManager.default.url(
          for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        ).appendingPathComponent(Bundle.main.bundleIdentifier ?? "Anna")
          .appendingPathComponent("PastedImages")
        try FileManager.default.createDirectory(
          at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        let url = directory.appendingPathComponent("Paste-\(UUID().uuidString).png")
        try png.write(to: url, options: .atomic)
        DispatchQueue.main.async { result([url.path]) }
      } catch {
        DispatchQueue.main.async {
          result(FlutterError(code: "paste_image", message: error.localizedDescription, details: nil))
        }
      }
    }
  }

  // AppKit's draggingLocation is in window points. Flutter hit-tests in
  // logical pixels from the top left, even on a Retina screen.
  private func fileDragPosition(_ sender: NSDraggingInfo) -> [String: Any]? {
    guard let view = contentViewController?.view, sender.draggingSourceOperationMask.contains(.copy)
    else { return nil }
    let point = view.convert(sender.draggingLocation, from: nil)
    return [
      "x": point.x - view.bounds.minX,
      "y": view.isFlipped ? point.y - view.bounds.minY : view.bounds.maxY - point.y
    ]
  }

  func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    guard sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: fileOptions)
    else { return [] }
    return draggingUpdated(sender)
  }

  func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
    guard let point = fileDragPosition(sender) else { return [] }
    windowChannel?.invokeMethod("fileDrag", arguments: point)
    return .copy
  }

  func draggingExited(_ sender: NSDraggingInfo?) {
    windowChannel?.invokeMethod("fileDrag", arguments: nil)
  }

  func draggingEnded(_ sender: NSDraggingInfo) {
    draggingExited(sender)
  }

  func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    guard var payload = fileDragPosition(sender),
          let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: fileOptions) as? [URL]
    else { return false }
    let paths = urls.filter(\.isFileURL).map(\.path)
    guard !paths.isEmpty else { return false }
    payload["paths"] = paths
    windowChannel?.invokeMethod("fileDrop", arguments: payload)
    return true
  }

  private func configureIntegratedTitlebar() {
    styleMask.insert(.fullSizeContentView)
    titlebarAppearsTransparent = true
    titleVisibility = .hidden
    isMovableByWindowBackground = false
    if #available(macOS 15.0, *) {
      isMovable = true
    }

    let accessory = NSTitlebarAccessoryViewController()
    let view = PassthroughTitlebarAccessoryView(
      frame: NSRect(x: 0, y: 0, width: 0, height: topBarHeight)
    )
    accessory.view = view
    addTitlebarAccessoryViewController(accessory)
  }

  private func layoutTrafficLights() {
    guard !styleMask.contains(.fullScreen),
          let closeButton = standardWindowButton(.closeButton),
          let minButton = standardWindowButton(.miniaturizeButton),
          let zoomButton = standardWindowButton(.zoomButton),
          let titlebarView = closeButton.superview
    else {
      return
    }

    NSLayoutConstraint.deactivate(trafficLightConstraints)
    trafficLightConstraints.removeAll()

    let buttons = [closeButton, minButton, zoomButton]
    for (index, button) in buttons.enumerated() {
      guard index < trafficLightLeftOffsets.count else { break }
      button.translatesAutoresizingMaskIntoConstraints = false
      button.setFrameSize(NSSize(width: trafficLightSize, height: trafficLightSize))
      if button.intrinsicContentSize.width > 0 && button.intrinsicContentSize.height > 0 {
        button.setBoundsSize(button.intrinsicContentSize)
      }
      let top = button.topAnchor.constraint(
        equalTo: titlebarView.topAnchor,
        constant: trafficLightTopOffset
      )
      let left = button.leadingAnchor.constraint(
        equalTo: titlebarView.leadingAnchor,
        constant: trafficLightLeftOffsets[index]
      )
      let width = button.widthAnchor.constraint(equalToConstant: trafficLightSize)
      let height = button.heightAnchor.constraint(equalToConstant: trafficLightSize)
      trafficLightConstraints.append(contentsOf: [top, left, width, height])
    }

    NSLayoutConstraint.activate(trafficLightConstraints)
    titlebarView.layoutSubtreeIfNeeded()
  }

  private func setupWindowChannel(binaryMessenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: Self.windowChannelName,
      binaryMessenger: binaryMessenger
    )
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      switch call.method {
      case "readClipboardImages":
        self.readClipboardImages(.general, result: result)
      case "startDragging":
        if let event = self.resolveDragEvent() {
          self.performDrag(with: event)
        }
        result(nil)
      case "toggleZoom":
        self.handleTitlebarDoubleClick()
        result(nil)
      case "setBrightness":
        let mode = (call.arguments as? String) ?? ""
        self.applyWindowBrightness(mode)
        result(nil)
      case "setSidebarEffect":
        let args = call.arguments as? [String: Any]
        let enabled = (args?["enabled"] as? Bool) ?? false
        let width = (args?["width"] as? NSNumber)?.doubleValue ?? 0
        self.applySidebarEffect(enabled: enabled, width: CGFloat(max(0, width)))
        result(nil)
      case "backgroundSchedules":
        self.keepRunningOnClose = (call.arguments as? Bool) ?? false
        result(nil)
      case "systemProxySettings":
        // Read only manual endpoint and bypass fields at launch of a helper.
        // Never expose authentication data or mutate the app's environment.
        let settings = SCDynamicStoreCopyProxies(nil) as? [String: Any] ?? [:]
        let keys: Set<String> = [
          "HTTPEnable", "HTTPProxy", "HTTPPort",
          "HTTPSEnable", "HTTPSProxy", "HTTPSPort",
          "SOCKSEnable", "SOCKSProxy", "SOCKSPort", "ExceptionsList",
        ]
        result(settings.filter { keys.contains($0.key) })
      case "isFullScreen":
        result(self.styleMask.contains(.fullScreen))
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    self.windowChannel = channel
  }

  private func resolveDragEvent() -> NSEvent? {
    if let current = NSApp.currentEvent,
       current.type == .leftMouseDown || current.type == .leftMouseDragged {
      return current
    }
    return lastDragSourceEvent
  }

  private func handleTitlebarDoubleClick() {
    let action = UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") ?? "Maximize"
    switch action {
    case "Minimize":
      miniaturize(nil)
    case "None":
      break
    default:
      performZoom(nil)
    }
  }

  private func resolvedSolidBackdropColor() -> NSColor {
    switch brightnessMode {
    case "dark":
      return NSColor(srgbRed: 0.094, green: 0.094, blue: 0.094, alpha: 1.0)
    case "light":
      return NSColor.white
    default:
      return NSColor.windowBackgroundColor
    }
  }

  private func applyWindowBrightness(_ mode: String) {
    brightnessMode = mode
    switch mode {
    case "dark":
      appearance = NSAppearance(named: .darkAqua)
    case "light":
      appearance = NSAppearance(named: .aqua)
    default:
      appearance = nil
    }
    updateSidebarEffectPresentation(forceShadowUpdate: false)
  }

  private func applySidebarEffect(enabled: Bool, width: CGFloat) {
    let wasActive = sidebarTranslucentEnabled && sidebarEffectWidth > 0.5
    sidebarTranslucentEnabled = enabled
    sidebarEffectWidth = max(0, width)
    let isActive = sidebarTranslucentEnabled && sidebarEffectWidth > 0.5
    updateSidebarEffectPresentation(forceShadowUpdate: wasActive != isActive)
  }

  private func updateSidebarEffectPresentation(forceShadowUpdate: Bool) {
    let active = sidebarTranslucentEnabled && sidebarEffectWidth > 0.5
    let solidColor = resolvedSolidBackdropColor()

    sidebarWidthConstraint?.constant = active ? sidebarEffectWidth : 0
    sidebarEffectView?.isHidden = !active
    contentBackdropView?.isHidden = !active
    effectiveAppearance.performAsCurrentDrawingAppearance {
      self.contentBackdropView?.layer?.backgroundColor = solidColor.cgColor
    }

    if active {
      isOpaque = false
      backgroundColor = .clear
      flutterViewController?.backgroundColor = .clear
    } else {
      isOpaque = true
      backgroundColor = solidColor
      flutterViewController?.backgroundColor = solidColor
    }

    if forceShadowUpdate {
      invalidateShadow()
    }
  }

  private func observeFullScreenTransitions() {
    let center = NotificationCenter.default
    let willEnter = center.addObserver(
      forName: NSWindow.willEnterFullScreenNotification,
      object: self,
      queue: .main
    ) { [weak self] _ in
      self?.windowChannel?.invokeMethod("onFullScreenChanged", arguments: true)
    }
    let didEnter = center.addObserver(
      forName: NSWindow.didEnterFullScreenNotification,
      object: self,
      queue: .main
    ) { [weak self] _ in
      self?.windowChannel?.invokeMethod("onFullScreenChanged", arguments: true)
    }
    let didExit = center.addObserver(
      forName: NSWindow.didExitFullScreenNotification,
      object: self,
      queue: .main
    ) { [weak self] _ in
      guard let self = self else { return }
      self.layoutTrafficLights()
      self.windowChannel?.invokeMethod("onFullScreenChanged", arguments: false)
    }
    fullScreenObservers = [willEnter, didEnter, didExit]
  }

  private func applyDefaultContentSize() {
    let visibleSize = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame.size
    var target = defaultContentSize
    if let visibleSize {
      target.width = min(target.width, max(minimumContentSize.width, visibleSize.width - 80))
      target.height = min(target.height, max(minimumContentSize.height, visibleSize.height - 120))
    }
    setContentSize(target)
    center()
  }

  private func isFrameOnScreen(_ rect: NSRect) -> Bool {
    guard rect.origin.x.isFinite, rect.origin.y.isFinite, rect.width >= 200, rect.height >= 200 else {
      return false
    }
    return NSScreen.screens.contains { screen in
      screen.visibleFrame.intersection(rect).width >= 200
        && screen.visibleFrame.intersection(rect).height >= 200
    }
  }
}
