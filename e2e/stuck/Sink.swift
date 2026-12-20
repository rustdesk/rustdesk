// Stuck-modifier repro: a full-screen text view on the macOS host that logs every key and click it
// gets, with the event's modifier flags and the HID / combined-session flag state at that moment.
import Cocoa

let path = "/tmp/e2e-stuck/sink.log"

func stamp() -> String {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f.string(from: Date())
}

func log(_ s: String) {
    let line = "\(stamp()) \(s)\n"
    if let h = FileHandle(forWritingAtPath: path) {
        h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); h.closeFile()
    } else {
        try? line.write(toFile: path, atomically: false, encoding: .utf8)
    }
}

func names(_ f: NSEvent.ModifierFlags) -> String {
    var n: [String] = []
    if f.contains(.command) { n.append("cmd") }
    if f.contains(.shift) { n.append("shift") }
    if f.contains(.option) { n.append("opt") }
    if f.contains(.control) { n.append("ctrl") }
    if f.contains(.function) { n.append("fn") }
    return n.isEmpty ? "-" : n.joined(separator: "+")
}

func state() -> String {
    let hid = CGEventSource.flagsState(.hidSystemState).rawValue
    let comb = CGEventSource.flagsState(.combinedSessionState).rawValue
    return String(format: "hid=0x%llx comb=0x%llx", hid, comb) + " ns=\(names(NSEvent.modifierFlags))"
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var window: NSWindow!
    func applicationDidFinishLaunching(_ notification: Notification) {
        let frame = NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1024, height: 768)
        window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.title = "Stuck modifier sink"
        let tv = NSTextView(frame: window.contentView!.bounds)
        tv.autoresizingMask = [.width, .height]
        tv.font = NSFont.monospacedSystemFont(ofSize: 18, weight: .regular)
        window.contentView!.addSubview(tv)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(tv)
        NSApp.activate(ignoringOtherApps: true)
        NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged, .leftMouseDown]) { e in
            switch e.type {
            case .keyDown, .keyUp:
                log("\(e.type == .keyDown ? "keyDown" : "keyUp") kc=\(e.keyCode) chars=\(e.characters ?? "") flags=\(names(e.modifierFlags)) \(state())")
            case .flagsChanged:
                log("flagsChanged kc=\(e.keyCode) flags=\(names(e.modifierFlags)) \(state())")
            default:
                log("mouseDown flags=\(names(e.modifierFlags)) \(state())")
            }
            return e
        }
        log("sink ready")
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
            if !NSApp.isActive { log("sink inactive, front app \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?")") }
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
