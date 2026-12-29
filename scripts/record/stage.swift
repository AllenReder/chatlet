// A small stage for recordings: a backdrop, a menu bar and a pointer, none of them real, on a
// display that is not there either. It films only its own windows and the panel's.
// record.ts drives it with one JSON object per line and gets one line back for each.
import AppKit
import ApplicationServices
import ImageIO
import ScreenCaptureKit
import SwiftUI

struct Command: Decodable {
  let id: Int
  let run: String
  var name, text, folder, wallpaper: String?
  var width, height, menuBar: CGFloat?
  var pid: pid_t?
  var fps: Int32?
  var on: Bool?
}

struct Reply: Encodable {
  let id: Int
  var error: String?
  var x, y, width, height: CGFloat?
  /// How long each frame stays, in milliseconds.
  var frames: [Int]?
}

struct Problem: Error { let words: String }

@MainActor @Observable final class Set {
  var icon = true
  var pointer = CGPoint(x: 380, y: 420)
  var pointerShown = false
  var pressed = false
}

struct Backdrop: View {
  let set: Set
  let bar: CGFloat
  let wallpaper: CGImage

  var body: some View {
    Color.clear.overlay {
      Image(decorative: wallpaper, scale: 2).resizable().scaledToFill()
    }
    .clipped()
    .overlay(alignment: .top) {
      ZStack {
        Color.black.opacity(0.15)
        Image(systemName: "bubble.left.and.text.bubble.right")
          .resizable().scaledToFit().frame(width: 18, height: 18)
          .opacity(set.icon ? 1 : 0)
        HStack(spacing: 14) {
          Spacer()
          Image(systemName: "wifi")
          Image(systemName: "battery.75percent")
          Text("9:41").fontWeight(.medium)
        }
        .font(.system(size: 13))
        .padding(.trailing, 16)
      }
      .foregroundStyle(.white)
      .frame(height: bar)
    }
  }
}

struct Pointer: View {
  let set: Set

  var body: some View {
    let arrow = NSCursor.arrow
    Image(nsImage: arrow.image)
      .scaleEffect(set.pressed ? 0.82 : 1, anchor: .topLeading)
      .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
      .offset(x: set.pointer.x - arrow.hotSpot.x, y: set.pointer.y - arrow.hotSpot.y)
      .opacity(set.pointerShown ? 1 : 0)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }
}

/// AppKit would push an ordinary window out from under the menu bar.
final class StageWindow: NSWindow {
  override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Writes every new frame as a PNG. A still picture brings no frames, only a longer duration.
final class Film: NSObject, SCStreamOutput, @unchecked Sendable {
  let queue = DispatchQueue(label: "film")
  private let writers = OperationQueue()
  private let folder: URL
  private var times: [Double] = []

  init(folder: URL) {
    self.folder = folder
    writers.maxConcurrentOperationCount = 6
  }

  func stream(
    _ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType
  ) {
    let info = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
    guard
      let status = (info as? [[SCStreamFrameInfo: Any]])?.first?[.status] as? Int,
      SCFrameStatus(rawValue: status) == .complete, let buffer = sample.imageBuffer
    else { return }
    let image = CIImage(cvPixelBuffer: buffer)
    let url = folder.appending(path: String(format: "%05d.png", times.count))
    times.append(sample.presentationTimeStamp.seconds)
    // The stream reuses its buffers, so take a copy before returning.
    guard let copy = Self.context.createCGImage(image, from: image.extent) else { return }
    writers.addOperation { Self.write(copy, to: url) }
  }

  func finish() -> [Int] {
    let end = CMClockGetTime(CMClockGetHostTimeClock()).seconds
    return queue.sync {
      writers.waitUntilAllOperationsAreFinished()
      let start = times.first ?? 0
      // Round the moments, not the lengths, so a long film does not drift.
      let marks = (times + [end]).map { Int((($0 - start) * 1000).rounded()) }
      return zip(marks, marks.dropFirst()).map { max(1, $1 - $0) }
    }
  }

  private static let context = CIContext()

  private static func write(_ image: CGImage, to url: URL) {
    let size = CGRect(x: 0, y: 0, width: image.width, height: image.height)
    guard
      let canvas = CGContext(
        data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return }
    canvas.addPath(CGPath(roundedRect: size, cornerWidth: 28, cornerHeight: 28, transform: nil))
    canvas.clip()
    canvas.draw(image, in: size)
    guard let rounded = canvas.makeImage(),
      let file = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)
    else { return }
    CGImageDestinationAddImage(file, rounded, nil)
    CGImageDestinationFinalize(file)
  }
}

@MainActor final class Stage {
  private let set = Set()
  private var windows: [NSWindow] = []
  private var display: CGVirtualDisplay?
  // The stage and its display, in points from the top left of the primary screen.
  private var frame = CGRect.zero
  private var bounds = CGRect.zero
  private var film: (Film, SCStream)?

  func perform(_ command: Command) async throws -> Reply {
    var reply = Reply(id: command.id)
    switch command.run {
    case "open":
      guard AXIsProcessTrusted(), CGPreflightScreenCaptureAccess() else {
        throw Problem(
          words: "Allow your terminal under Accessibility and Screen Recording in System Settings")
      }
      let anchor = try await open(
        width: command.width!, height: command.height!, wallpaper: command.wallpaper!)
      (reply.x, reply.y) = (anchor.minX, anchor.minY)
      (reply.width, reply.height) = (anchor.width, anchor.height)
    case "icon": set.icon = command.on!
    case "point": await point(at: try find(command.name!, in: command.pid!).center)
    case "click":
      let target = try find(command.name!, in: command.pid!)
      await point(at: target.center)
      await press()
      if AXUIElementPerformAction(target.element, kAXPressAction as CFString) != .success {
        throw Problem(words: "\(command.name!) cannot be pressed")
      }
    case "clickIcon":
      await point(at: CGPoint(x: frame.midX + 3, y: frame.minY + 20))
      await press()
    case "rest":
      withAnimation(.easeIn(duration: 0.25)) { set.pointerShown = false }
    case "type": try await type(command.text!, in: command.pid!)
    case "record":
      try await record(
        to: URL(filePath: command.folder!), pid: command.pid!, height: command.height!,
        fps: command.fps!)
    case "stop":
      if let (film, stream) = film {
        try await stream.stopCapture()
        reply.frames = film.finish()
      }
      film = nil
      (set.pointer, set.pointerShown) = (CGPoint(x: 380, y: 420), false)
    default: throw Problem(words: "Unknown command \(command.run)")
    }
    return reply
  }

  private func addDisplay() async throws -> NSScreen {
    let descriptor = CGVirtualDisplayDescriptor()
    descriptor.queue = .main
    descriptor.name = "menubots stage"
    (descriptor.maxPixelsWide, descriptor.maxPixelsHigh) = (2560, 2880)
    descriptor.sizeInMillimeters = CGSize(width: 298, height: 336)
    (descriptor.vendorID, descriptor.productID, descriptor.serialNum) = (0xC4A7, 0xC4A7, 1)
    let settings = CGVirtualDisplaySettings()
    settings.hiDPI = 1
    // macOS offers the smaller mode in Retina only when both sizes are listed.
    settings.modes = [
      CGVirtualDisplayMode(width: 2560, height: 2880, refreshRate: 60),
      CGVirtualDisplayMode(width: 1280, height: 1440, refreshRate: 60),
    ]
    guard let display = CGVirtualDisplay(descriptor: descriptor), display.apply(settings) else {
      throw Problem(words: "This version of macOS does not offer a virtual display")
    }
    self.display = display
    // Retina modes are left out unless asked for, and a much smaller desktop has none that work.
    let all = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
    var retina: CGDisplayMode?
    for _ in 0..<50 where retina == nil {
      try await Task.sleep(for: .milliseconds(40))
      let modes = CGDisplayCopyAllDisplayModes(display.displayID, all) as? [CGDisplayMode] ?? []
      retina = modes.first {
        $0.width == 1280 && $0.pixelWidth == 2560 && $0.isUsableForDesktopGUI()
      }
    }
    guard let retina else { throw Problem(words: "The virtual display has no Retina mode") }
    // Let it touch only the far corner of the real screen, so the mouse cannot wander over.
    let main = CGDisplayBounds(CGMainDisplayID())
    var change: CGDisplayConfigRef?
    CGBeginDisplayConfiguration(&change)
    CGConfigureDisplayWithDisplayMode(change, display.displayID, retina, nil)
    CGConfigureDisplayOrigin(change, display.displayID, Int32(main.maxX), Int32(main.maxY))
    CGCompleteDisplayConfiguration(change, .forSession)
    let number = NSDeviceDescriptionKey("NSScreenNumber")
    for _ in 0..<50 {
      try await Task.sleep(for: .milliseconds(60))
      let bounds = CGDisplayBounds(display.displayID)
      if bounds.minX >= main.maxX,
        let screen = NSScreen.screens.first(where: {
          $0.deviceDescription[number] as? CGDirectDisplayID == display.displayID
            && $0.frame.minX == bounds.minX && $0.backingScaleFactor == 2
        })
      {
        self.bounds = bounds
        return screen
      }
    }
    throw Problem(words: "The virtual display did not appear")
  }

  private func open(width: CGFloat, height: CGFloat, wallpaper: String) async throws -> CGRect {
    // Wallpapers are far larger than the stage. The shorter side still has to fill it.
    let size = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceThumbnailMaxPixelSize: max(width, height) * 4,
    ] as CFDictionary
    guard
      let file = CGImageSourceCreateWithURL(URL(filePath: wallpaper) as CFURL, nil),
      let picture = CGImageSourceCreateThumbnailAtIndex(file, 0, size)
    else { throw Problem(words: "Choose a picture with --wallpaper: cannot read \(wallpaper)") }
    let screen = try await addDisplay()
    let bar = max(NSStatusBar.system.thickness, screen.frame.maxY - screen.visibleFrame.maxY)
    frame = CGRect(x: bounds.midX - width / 2, y: bounds.minY, width: width, height: height)
    func add(_ view: some View, level: Int) {
      let window = StageWindow(
        contentRect: CGRect(
          x: frame.minX, y: screen.frame.maxY - height, width: width, height: height),
        styleMask: .borderless, backing: .buffered, defer: false)
      let host = NSHostingView(rootView: view.ignoresSafeArea())
      host.sizingOptions = []
      window.contentView = host
      window.backgroundColor = .clear
      window.isOpaque = false
      window.hasShadow = false
      window.ignoresMouseEvents = true
      window.collectionBehavior = [.canJoinAllSpaces, .stationary]
      window.level = .init(level)
      window.orderFrontRegardless()
      windows.append(window)
    }
    add(Backdrop(set: set, bar: bar, wallpaper: picture), level: NSWindow.Level.floating.rawValue)
    // Above the panel, which sits just over the menu bar.
    add(Pointer(set: set), level: NSWindow.Level.popUpMenu.rawValue)
    return CGRect(x: frame.midX - 17, y: frame.minY, width: 34, height: bar)
  }

  private func record(to folder: URL, pid: pid_t, height: CGFloat, fps: Int32) async throws {
    let content = try await SCShareableContent.excludingDesktopWindows(
      false, onScreenWindowsOnly: false)
    let cast = content.applications.filter { [pid, getpid()].contains($0.processID) }
    guard cast.count == 2, let screen = content.displays.first(where: { $0.displayID == display?.displayID })
    else { throw Problem(words: "The panel is not running") }
    let settings = SCStreamConfiguration()
    settings.sourceRect = CGRect(
      x: frame.minX - bounds.minX, y: 0, width: frame.width, height: height)
    settings.width = Int(frame.width * 2)
    settings.height = Int(height * 2)
    settings.minimumFrameInterval = CMTime(value: 1, timescale: fps)
    settings.showsCursor = false
    settings.colorSpaceName = CGColorSpace.sRGB
    settings.queueDepth = 8
    let film = Film(folder: folder)
    let filter = SCContentFilter(display: screen, including: cast, exceptingWindows: [])
    let stream = SCStream(filter: filter, configuration: settings, delegate: nil)
    try stream.addStreamOutput(film, type: .screen, sampleHandlerQueue: film.queue)
    try await stream.startCapture()
    self.film = (film, stream)
  }

  // The pointer is only drawn. Buttons are pressed through accessibility, so the real one stays put.
  private func point(at target: CGPoint) async {
    let place = CGPoint(x: target.x - frame.minX, y: target.y - frame.minY)
    if !set.pointerShown { withAnimation(.easeOut(duration: 0.2)) { set.pointerShown = true } }
    let way = hypot(place.x - set.pointer.x, place.y - set.pointer.y)
    let duration = min(0.75, 0.3 + way / 900)
    withAnimation(.timingCurve(0.35, 0, 0.15, 1, duration: duration)) { set.pointer = place }
    try? await Task.sleep(for: .seconds(duration + 0.1))
  }

  private func press() async {
    withAnimation(.easeOut(duration: 0.08)) { set.pressed = true }
    try? await Task.sleep(for: .milliseconds(100))
    withAnimation(.easeOut(duration: 0.15)) { set.pressed = false }
  }

  private func type(_ text: String, in pid: pid_t) async throws {
    guard let field = elements(in: pid).first(where: { ["AXTextField", "AXTextArea"].contains($0.role) })
    else { throw Problem(words: "There is no reply field") }
    var typed = ""
    for character in text {
      typed.append(character)
      AXUIElementSetAttributeValue(field.element, kAXValueAttribute as CFString, typed as CFString)
      try? await Task.sleep(for: .milliseconds(character == " " ? 70 : 38))
    }
  }

  private struct Element {
    let element: AXUIElement
    let role, name: String
    let enabled: Bool
    let center: CGPoint
  }

  private func find(_ name: String, in pid: pid_t) throws -> Element {
    let all = elements(in: pid).filter { $0.role == "AXButton" || $0.role == "AXCheckBox" }
    guard let match = all.last(where: { $0.name.hasPrefix(name) }) else {
      throw Problem(words: "No button \(name) among \(all.map(\.name))")
    }
    guard match.enabled else { throw Problem(words: "\(name) is disabled") }
    return match
  }

  private func elements(in pid: pid_t) -> [Element] {
    func value(_ element: AXUIElement, _ key: String) -> AnyObject? {
      var value: AnyObject?
      AXUIElementCopyAttributeValue(element, key as CFString, &value)
      return value
    }
    var found: [Element] = []
    func walk(_ element: AXUIElement, _ depth: Int) {
      guard depth < 40 else { return }
      var origin = CGPoint.zero
      var size = CGSize.zero
      if let place = value(element, kAXPositionAttribute), let extent = value(element, kAXSizeAttribute)
      {
        AXValueGetValue(place as! AXValue, .cgPoint, &origin)
        AXValueGetValue(extent as! AXValue, .cgSize, &size)
      }
      let names = [kAXTitleAttribute, kAXDescriptionAttribute].map { value(element, $0) as? String }
      found.append(
        Element(
          element: element, role: value(element, kAXRoleAttribute) as? String ?? "",
          name: names.compactMap { $0 }.first { !$0.isEmpty } ?? "",
          enabled: value(element, kAXEnabledAttribute) as? Bool ?? true,
          center: CGPoint(x: origin.x + size.width / 2, y: origin.y + size.height / 2)))
      for child in value(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
        walk(child, depth + 1)
      }
    }
    let app = AXUIElementCreateApplication(pid)
    for window in value(app, kAXWindowsAttribute) as? [AXUIElement] ?? [] { walk(window, 0) }
    return found
  }
}

@main @MainActor struct Main {
  static func main() {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let stage = Stage()
    DispatchQueue.global().async {
      while let line = readLine() {
        guard let command = try? JSONDecoder().decode(Command.self, from: Data(line.utf8)) else { break }
        Task { @MainActor in
          var reply = Reply(id: command.id)
          do { reply = try await stage.perform(command) } catch let problem as Problem {
            reply.error = problem.words
          } catch { reply.error = error.localizedDescription }
          var data = try! JSONEncoder().encode(reply)
          data.append(0x0a)
          FileHandle.standardOutput.write(data)
        }
      }
      exit(0)
    }
    app.run()
  }
}
