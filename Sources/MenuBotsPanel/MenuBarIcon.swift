import AppKit

/// Holds a place in the menu bar for hosts that have no icon there.
@MainActor final class MenuBarIcon {
  private final class Press: NSObject {
    let run: () -> Void
    init(run: @escaping () -> Void) { self.run = run }
    @objc func fire() { run() }
  }

  private let slot = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
  private let press: Press
  private var picture: NSImage?
  /// While the panel draws the picture itself. The empty slot stays and still takes clicks.
  var hidden = false {
    didSet { draw() }
  }

  init(pressed: @escaping () -> Void) {
    press = Press(run: pressed)
    slot.button?.target = press
    slot.button?.action = #selector(Press.fire)
  }

  func show(_ picture: NSImage, name: String) {
    self.picture = picture
    slot.button?.toolTip = name
    slot.button?.setAccessibilityLabel(name)
    draw()
  }

  private func draw() { slot.button?.image = hidden ? nil : picture }

  /// Nothing while a full menu bar has no room for it. A new icon also starts out at the bottom of
  /// the screen for a moment, where the panel must not follow.
  var anchor: Anchor? {
    guard let button = slot.button, let window = button.window, let screen = window.screen
    else { return nil }
    let place = window.convertToScreen(button.convert(button.bounds, to: nil))
    let bar = screen.frame.divided(atDistance: screen.menuBarHeight, from: .maxYEdge).slice
    guard !place.isEmpty, bar.contains(CGPoint(x: place.midX, y: place.midY)) else { return nil }
    return Anchor(
      x: place.minX, y: NSScreen.screens[0].frame.maxY - place.maxY,
      width: place.width, height: place.height)
  }
}

extension NSScreen {
  /// Taller beside a camera. A menu bar that hides itself takes no room, so count the usual height.
  var menuBarHeight: CGFloat {
    max(NSStatusBar.system.thickness, frame.maxY - visibleFrame.maxY)
  }
}

extension AppIdentity {
  /// Drawn like any other menu bar icon: the picture's shape in the color of the menu bar.
  @MainActor var mark: NSImage {
    let picture = icon.flatMap { source -> NSImage? in
      guard source.hasPrefix("data:image/png;base64,"), let comma = source.firstIndex(of: ","),
        let data = Data(base64Encoded: String(source[source.index(after: comma)...]))
      else { return nil }
      return NSImage(data: data)
    }
    let mark: NSImage
    if let picture {
      picture.size = NSSize(width: 18, height: 18)
      mark = picture
    } else {
      mark =
        NSImage(systemSymbolName: "bubble.left.and.text.bubble.right", accessibilityDescription: nil)
        ?? NSImage()
    }
    mark.isTemplate = true
    return mark
  }
}
