import Cocoa
import FlutterMacOS
import Testing
@testable import Anna

struct RunnerTests {
  @Test @MainActor
  func sidebarEffectKeepsFlutterInputAcrossTheWindow() throws {
    let window = try #require(NSApp.windows.compactMap { $0 as? MainFlutterWindow }.first)
    let content = try #require(window.contentView)
    let frame = try #require(content.superview)
    let sidebar = try #require(content.subviews.compactMap { $0 as? NSVisualEffectView }.first)
    let previousWidth = sidebar.frame.width
    let previouslyEnabled = !sidebar.isHidden
    defer { window.applySidebarEffect(enabled: previouslyEnabled, width: previousWidth) }

    let points = [CGFloat(80), content.bounds.midX].map {
      content.convert(NSPoint(x: $0, y: content.bounds.midY), to: frame)
    }
    window.applySidebarEffect(enabled: false, width: 0)
    frame.layoutSubtreeIfNeeded()
    let targets = try points.map { point in try #require(frame.hitTest(point)) }
    #expect(window.contentViewController is FlutterViewController)
    for width: CGFloat in [260, 320, 0, 260] {
      window.applySidebarEffect(enabled: true, width: width)
      frame.layoutSubtreeIfNeeded()
      #expect(sidebar.isHidden == (width == 0))
      #expect(sidebar.frame.width == width)
      #expect(window.backgroundColor.alphaComponent == 1)
      #expect(!window.ignoresMouseEvents)
      #expect(sidebar.hitTest(points[0]) == nil)
      for (point, target) in zip(points, targets) {
        #expect(frame.hitTest(point) === target)
      }
    }
  }

  // Compare at a fixed display size because AppKit can flatten the ICNS layers.
  @MainActor
  private func pixels(_ image: NSImage) throws -> Data {
    let size = 64
    let bitmap = try #require(NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
      colorSpaceName: .deviceRGB, bytesPerRow: size * 4, bitsPerPixel: 32))
    let context = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = context
    image.draw(in: NSRect(x: 0, y: 0, width: size, height: size),
               from: .zero, operation: .copy, fraction: 1)
    let data = try #require(bitmap.bitmapData)
    return Data(bytes: data, count: size * size * 4)
  }

  @Test @MainActor
  func applicationIdentityAndDockIcons() throws {
    let bundle = Bundle.main
    #expect(bundle.bundleIdentifier == "com.xuyouo.anna.macos")
    #expect(bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String == "Anna")
    #expect(bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == "0.0.0.1")
    #expect(bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String == "1")
    #expect(bundle.executableURL?.lastPathComponent == "Anna")
    let previous = NSApp.applicationIconImage
    defer { NSApp.applicationIconImage = previous }

    #expect(AppIconChannel.apply("ink"))
    let original = try pixels(#require(NSApp.applicationIconImage))
    var portraits: Set<Data> = [original]
    for name in ["cobalt", "camellia", "paper", "mint", "orbit"] {
      let url = try #require(bundle.url(forResource: name, withExtension: "icns", subdirectory: "AppIcons"))
      let expected = try pixels(#require(NSImage(contentsOf: url)))
      #expect(AppIconChannel.apply(name))
      let actual = try pixels(#require(NSApp.applicationIconImage))
      // AppKit rounds color channels when converting to the Dock's color space.
      // Allow less than one level of mean absolute error per 8-bit channel.
      let difference = zip(actual, expected).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
      #expect(difference < expected.count, "Dock artwork for \(name)")
      portraits.insert(actual)
    }
    #expect(portraits.count == 6)
    let selected = NSApp.applicationIconImage
    #expect(!AppIconChannel.apply("../AppIcon"))
    #expect(NSApp.applicationIconImage === selected)
    #expect(AppIconChannel.apply("ink"))
    let restored = try pixels(#require(NSApp.applicationIconImage))
    #expect(restored == original)
  }

  @Test @MainActor
  func commandWHidesWindowInBackgroundByDefaultWithoutExiting() throws {
    let window = try #require(NSApp.windows.compactMap { $0 as? MainFlutterWindow }.first)
    let delegate = try #require(NSApp.delegate as? AppDelegate)
    let previousKeepRunning = window.keepRunningOnClose
    defer {
      window.setKeepRunningOnClose(previousKeepRunning)
      window.restoreFromBackground(nil)
    }

    // Background running is enabled by default so closing/hiding never terminates the app.
    #expect(window.keepRunningOnClose)
    #expect(!delegate.applicationShouldTerminateAfterLastWindowClosed(NSApp))

    let mainMenu = try #require(NSApp.mainMenu)
    let windowMenu = try #require(mainMenu.items.first { $0.submenu?.title == "Window" }?.submenu)
    let closeItem = try #require(
      windowMenu.items.first {
        $0.keyEquivalent == "w" &&
          $0.keyEquivalentModifierMask.intersection(.deviceIndependentFlagsMask) == .command
      }
    )
    #expect(closeItem.action == #selector(NSWindow.performClose(_:)))
    #expect(windowMenu.items.contains { $0.action == #selector(AppDelegate.showMainWindow(_:)) })

    window.restoreFromBackground(nil)
    #expect(window.isVisible)
    #expect(!window.isHiddenInBackground)

    // Pressing Command+W routes through the main menu to MainFlutterWindow.performClose
    // and hides the window without tearing down the FlutterViewController.
    let cmdW = try #require(
      NSEvent.keyEvent(
        with: .keyDown,
        location: .zero,
        modifierFlags: .command,
        timestamp: 0,
        windowNumber: window.windowNumber,
        context: nil,
        characters: "w",
        charactersIgnoringModifiers: "w",
        isARepeat: false,
        keyCode: 13
      )
    )
    #expect(mainMenu.performKeyEquivalent(with: cmdW))
    #expect(!window.isVisible)
    #expect(window.isHiddenInBackground)
    #expect(window.contentViewController is FlutterViewController)

    // Clicking the Dock icon reopens the same hidden window.
    #expect(!delegate.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false))
    #expect(window.isVisible)
    #expect(!window.isHiddenInBackground)

    // Hiding again and switching back to the app (e.g. Command+Tab) restores the window.
    window.performClose(nil)
    #expect(!window.isVisible)
    #expect(window.isHiddenInBackground)
    delegate.applicationDidBecomeActive(
      Notification(name: NSApplication.didBecomeActiveNotification)
    )
    #expect(window.isVisible)
    #expect(!window.isHiddenInBackground)

    // Disabling background running restores terminate-on-last-window-closed behavior.
    window.setKeepRunningOnClose(false)
    #expect(delegate.applicationShouldTerminateAfterLastWindowClosed(NSApp))
  }
}
