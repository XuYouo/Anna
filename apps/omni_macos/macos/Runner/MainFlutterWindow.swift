import Cocoa
import FlutterMacOS

/// Non-interactive accessory view that expands AppKit's titlebar container to
/// match the Flutter top toolbar height without intercepting pointer events
/// intended for Flutter buttons positioned inside the integrated titlebar.
private final class PassthroughTitlebarAccessoryView: NSView {
  override func hitTest(_ point: NSPoint) -> NSView? {
    return nil
  }
}

class MainFlutterWindow: NSWindow {
  private static let windowChannelName = "com.omnimind.omnibot.macos/window"
  private let defaultContentSize = NSSize(width: 1280, height: 800)
  private let minimumContentSize = NSSize(width: 960, height: 640)
  private let windowAutosaveName = NSWindow.FrameAutosaveName("OmniBotMacMainWindow")

  private let topBarHeight: CGFloat = 44
  private let trafficLightSize: CGFloat = 12
  private let trafficLightTopOffset: CGFloat = 16
  private let trafficLightLeftOffsets: [CGFloat] = [16, 36, 56]

  private var windowChannel: FlutterMethodChannel?
  private var trafficLightConstraints: [NSLayoutConstraint] = []
  private var fullScreenObservers: [NSObjectProtocol] = []
  private var lastDragSourceEvent: NSEvent?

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
    self.contentViewController = flutterViewController
    title = "OmniBot"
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
    setupWindowChannel(binaryMessenger: flutterViewController.engine.binaryMessenger)
    observeFullScreenTransitions()

    RegisterGeneratedPlugins(registry: flutterViewController)

    super.awakeFromNib()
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

  private func applyWindowBrightness(_ mode: String) {
    switch mode {
    case "dark":
      appearance = NSAppearance(named: .darkAqua)
      backgroundColor = NSColor(srgbRed: 0.094, green: 0.094, blue: 0.094, alpha: 1.0)
    case "light":
      appearance = NSAppearance(named: .aqua)
      backgroundColor = NSColor.white
    default:
      appearance = nil
      backgroundColor = NSColor.windowBackgroundColor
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
