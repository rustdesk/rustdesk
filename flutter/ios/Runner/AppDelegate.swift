import UIKit
import Flutter
import AVFoundation

@main
@objc class AppDelegate: FlutterAppDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    do {
      // Mix remote audio with other apps while still respecting silent mode.
      try AVAudioSession.sharedInstance().setCategory(.ambient)
    } catch {
      NSLog("Failed to configure audio mixing: %@", error.localizedDescription)
    }
    dummyMethodToEnforceBundling();
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  // With the UIScene life cycle, the FlutterViewController only exists once the scene
  // connects, and FlutterAppDelegate reaches its engine through `window`. A launch URL
  // also arrives with the scene instead of in launchOptions, so forward it to plugins here.
  func sceneWillConnect(window: UIWindow?, launchURL: URL?) {
    self.window = window
    GeneratedPluginRegistrant.register(with: self)
    registerPasteboardChannel()
    var launchOptions: [UIApplication.LaunchOptionsKey: Any] = [:]
    if let launchURL = launchURL {
      launchOptions[.url] = launchURL
    }
    _ = super.application(UIApplication.shared, didFinishLaunchingWithOptions: launchOptions)
  }
    
  // Lets the client poll UIPasteboard.changeCount and hasStrings, which do not
  // trigger the paste permission prompt, so it reads the pasteboard only after
  // a change to text, and write peer text while knowing the resulting count.
  private var pasteboardChannelRegistered = false

  private func registerPasteboardChannel() {
    if pasteboardChannelRegistered { return }
    guard let registrar = self.registrar(forPlugin: "RustDeskPasteboard") else { return }
    pasteboardChannelRegistered = true
    let channel = FlutterMethodChannel(
      name: "rustdesk/pasteboard", binaryMessenger: registrar.messenger())
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "changeCount":
        result(UIPasteboard.general.changeCount)
      case "hasStrings":
        result(UIPasteboard.general.hasStrings)
      case "setString":
        // Writes text received from the peer and returns the change count
        // before and after the write. The count is read on the next run loop
        // turn, as UIPasteboard may update it only after the current one.
        let before = UIPasteboard.general.changeCount
        UIPasteboard.general.string = call.arguments as? String ?? ""
        DispatchQueue.main.async {
          result([before, UIPasteboard.general.changeCount])
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  public func dummyMethodToEnforceBundling() {
      dummy_method_to_enforce_bundling();
    session_get_rgba(nil, 0);
  }
}
