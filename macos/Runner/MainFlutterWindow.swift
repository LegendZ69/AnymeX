import Cocoa
import FlutterMacOS

final class LiquidGlassWindowViewController: NSViewController {
  let flutterViewController: FlutterViewController
  let backdropView: NSVisualEffectView

  init(flutterViewController: FlutterViewController) {
    self.flutterViewController = flutterViewController
    self.backdropView = NSVisualEffectView()
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func loadView() {
    let container = NSView(frame: NSRect(x: 0, y: 0, width: 1280, height: 800))
    container.wantsLayer = true
    container.layer?.backgroundColor = NSColor.clear.cgColor

    backdropView.frame = container.bounds
    backdropView.autoresizingMask = [.width, .height]
    backdropView.blendingMode = .behindWindow
    backdropView.material = .underWindowBackground
    backdropView.state = .active
    container.addSubview(backdropView)

    addChild(flutterViewController)
    flutterViewController.view.frame = container.bounds
    flutterViewController.view.autoresizingMask = [.width, .height]
    container.addSubview(flutterViewController.view)

    self.view = container
  }

  func configure(
    enabled: Bool,
    isOled: Bool,
    appearanceMode: String,
    materialName: String
  ) {
    let showVibrancy = enabled && !isOled
    backdropView.isHidden = !showVibrancy
    backdropView.state = showVibrancy ? .active : .inactive

    switch materialName {
    case "hudWindow":
      backdropView.material = .hudWindow
    case "sidebar":
      backdropView.material = .sidebar
    case "popover":
      backdropView.material = .popover
    case "headerView":
      backdropView.material = .headerView
    default:
      backdropView.material = .underWindowBackground
    }

    if isOled {
      flutterViewController.backgroundColor = .black
    } else if showVibrancy {
      flutterViewController.backgroundColor = .clear
    } else {
      flutterViewController.backgroundColor = .clear
    }

    let appearance: NSAppearance?
    switch appearanceMode {
    case "dark":
      appearance = NSAppearance(named: .darkAqua)
    case "light":
      appearance = NSAppearance(named: .aqua)
    default:
      appearance = nil
    }
    backdropView.appearance = appearance
    view.window?.appearance = appearance
  }
}

class MainFlutterWindow: NSWindow {
  private var windowChannel: FlutterMethodChannel?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    flutterViewController.backgroundColor = .clear

    let hostViewController = LiquidGlassWindowViewController(
      flutterViewController: flutterViewController
    )

    let windowFrame = self.frame
    self.isOpaque = false
    self.backgroundColor = .clear
    self.contentViewController = hostViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    NativeLiquidGlassPlugin.register(
      with: flutterViewController.registrar(forPlugin: "NativeLiquidGlassPlugin")
    )

    let channel = FlutterMethodChannel(
      name: "anymex/liquid_glass_window",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    channel.setMethodCallHandler { [weak hostViewController] call, result in
      guard let host = hostViewController else {
        result(false)
        return
      }
      if call.method == "configure", let args = call.arguments as? [String: Any] {
        let enabled = args["enabled"] as? Bool ?? true
        let isOled = args["isOled"] as? Bool ?? false
        let appearanceMode = args["appearance"] as? String ?? "system"
        let material = args["material"] as? String ?? "underWindowBackground"
        DispatchQueue.main.async {
          host.configure(
            enabled: enabled,
            isOled: isOled,
            appearanceMode: appearanceMode,
            materialName: material
          )
          result(true)
        }
      } else {
        result(FlutterMethodNotImplemented)
      }
    }
    self.windowChannel = channel

    super.awakeFromNib()
  }
}
