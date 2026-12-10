import Cocoa
import FlutterMacOS
import UniformTypeIdentifiers

class MainFlutterWindow: NSWindow {
  private var platformChannel: FlutterMethodChannel?
  private var sleepActivity: NSObjectProtocol?

  deinit {
    if let activity = sleepActivity {
      ProcessInfo.processInfo.endActivity(activity)
      sleepActivity = nil
    }
  }

  override func awakeFromNib() {
    NSWindow.allowsAutomaticWindowTabbing = false
    self.tabbingMode = .disallowed
    self.collectionBehavior.insert(.fullScreenPrimary)

    let flutterViewController = FlutterViewController()
    let surfaceColor = NSColor(name: nil) { appearance in
      if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
        return NSColor(
          srgbRed: 0x0E / 255.0,
          green: 0x15 / 255.0,
          blue: 0x13 / 255.0,
          alpha: 1.0
        )
      }
      return NSColor(
        srgbRed: 0xF4 / 255.0,
        green: 0xFB / 255.0,
        blue: 0xF9 / 255.0,
        alpha: 1.0
      )
    }
    flutterViewController.backgroundColor = surfaceColor
    self.backgroundColor = surfaceColor

    self.contentViewController = flutterViewController
    self.title = "PhyloSurf"
    self.contentMinSize = NSSize(width: 760, height: 520)

    let autosaveName: NSWindow.FrameAutosaveName = "PhyloSurfMainWindow"
    if !self.setFrameUsingName(autosaveName) {
      let defaultSize = NSSize(width: 1280, height: 800)
      if let visibleFrame = (self.screen ?? NSScreen.main)?.visibleFrame {
        let targetSize = NSSize(
          width: min(defaultSize.width, visibleFrame.width),
          height: min(defaultSize.height, visibleFrame.height)
        )
        let origin = NSPoint(
          x: visibleFrame.minX + ((visibleFrame.width - targetSize.width) / 2.0).rounded(.down),
          y: visibleFrame.minY + ((visibleFrame.height - targetSize.height) / 2.0).rounded(.down)
        )
        self.setFrame(NSRect(origin: origin, size: targetSize), display: false)
      } else {
        self.setFrame(NSRect(origin: self.frame.origin, size: defaultSize), display: false)
        self.center()
      }
    }
    _ = self.setFrameAutosaveName(autosaveName)

    let channel = FlutterMethodChannel(
      name: "phylosurf/macos_platform",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      self.handlePlatformMethodCall(call, result: result)
    }
    self.platformChannel = channel

    RegisterGeneratedPlugins(registry: flutterViewController)

    super.awakeFromNib()
  }

  private func handlePlatformMethodCall(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any]

    switch call.method {
    case "setWindowTitle":
      let rawTitle = (args?["title"] as? String ?? call.arguments as? String)?
        .trimmingCharacters(in: .whitespacesAndNewlines)
      if let title = rawTitle, !title.isEmpty {
        self.title = title
      } else {
        self.title = "PhyloSurf"
      }
      result(nil)

    case "revealInFinder":
      guard let path = args?["path"] as? String,
            !path.isEmpty,
            FileManager.default.fileExists(atPath: path) else {
        result(false)
        return
      }
      NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
      result(true)

    case "savePdfFile", "saveSvgFile":
      let suggestedName = args?["suggestedName"] as? String
      let title = args?["title"] as? String
      let isSvg = call.method == "saveSvgFile"
      DispatchQueue.main.async {
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.allowedContentTypes = [isSvg ? .svg : .pdf]
        if let suggestedName = suggestedName, !suggestedName.isEmpty {
          panel.nameFieldStringValue = suggestedName
        }
        if let title = title, !title.isEmpty {
          panel.title = title
          panel.message = title
        } else {
          panel.message = "Choose where to save your cladogram"
        }
        if self.isVisible {
          panel.beginSheetModal(for: self) { response in
            result(response == .OK ? panel.url?.path : nil)
          }
        } else {
          let response = panel.runModal()
          result(response == .OK ? panel.url?.path : nil)
        }
      }

    case "openFile":
      guard let path = args?["path"] as? String,
            !path.isEmpty,
            FileManager.default.fileExists(atPath: path) else {
        result(false)
        return
      }
      result(NSWorkspace.shared.open(URL(fileURLWithPath: path)))

    case "closeWindow":
      self.performClose(nil)
      result(nil)

    case "showWindow":
      if self.isMiniaturized {
        self.deminiaturize(nil)
      }
      self.makeKeyAndOrderFront(nil)
      NSApp.activate(ignoringOtherApps: true)
      result(nil)

    case "setPreventSleep":
      let enabled = (args?["enabled"] as? Bool) ?? false
      if enabled {
        if self.sleepActivity == nil {
          self.sleepActivity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled],
            reason: "Downloading and indexing NCBI Taxonomy database"
          )
        }
      } else if let activity = self.sleepActivity {
        ProcessInfo.processInfo.endActivity(activity)
        self.sleepActivity = nil
      }
      result(nil)

    case "shareText":
      guard let text = args?["text"] as? String,
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            let contentView = self.contentView else {
        result(false)
        return
      }

      let bounds = contentView.bounds
      let targetRect: NSRect
      if let rawX = Self.cgFloatArg(args?["x"]),
         let rawY = Self.cgFloatArg(args?["y"]),
         let rawWidth = Self.cgFloatArg(args?["width"]),
         let rawHeight = Self.cgFloatArg(args?["height"]) {
        let safeWidth = max(1.0, min(rawWidth, max(1.0, bounds.width)))
        let safeHeight = max(1.0, min(rawHeight, max(1.0, bounds.height)))
        let appKitX = bounds.minX + rawX
        let appKitY = contentView.isFlipped
          ? (bounds.minY + rawY)
          : (bounds.maxY - rawY - safeHeight)
        let maxOriginX = max(bounds.minX, bounds.maxX - safeWidth)
        let maxOriginY = max(bounds.minY, bounds.maxY - safeHeight)
        let clampedX = min(max(appKitX, bounds.minX), maxOriginX)
        let clampedY = min(max(appKitY, bounds.minY), maxOriginY)
        targetRect = NSRect(x: clampedX, y: clampedY, width: safeWidth, height: safeHeight)
      } else {
        targetRect = NSRect(x: bounds.midX, y: bounds.midY, width: 1.0, height: 1.0)
      }

      DispatchQueue.main.async {
        let picker = NSSharingServicePicker(items: [text])
        picker.show(relativeTo: targetRect, of: contentView, preferredEdge: .minY)
      }
      result(true)

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private static func cgFloatArg(_ value: Any?) -> CGFloat? {
    if let doubleValue = value as? Double, doubleValue.isFinite {
      return CGFloat(doubleValue)
    }
    if let intValue = value as? Int {
      return CGFloat(intValue)
    }
    return nil
  }
}
