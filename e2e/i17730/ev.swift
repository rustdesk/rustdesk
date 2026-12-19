// ev geom | ev seq "<tokens>": posts HID-level events and logs each step with a UTC time.
// Tokens: md:<code>/mu:<code> modifier down/up (58 Option_L, 61 Option_R), t:<code> key tap,
// s:<ms> sleep, m:<x>,<y> move, c:<x>,<y> click, l:<text> log line (use _ for spaces).
import Cocoa

func now() -> String {
  let f = DateFormatter(); f.timeZone = TimeZone(identifier: "UTC"); f.dateFormat = "HH:mm:ss.SSS"
  return f.string(from: Date())
}
func log(_ s: String) { print("\(now()) \(s)"); fflush(stdout) }

let src = CGEventSource(stateID: .hidSystemState)
var flags: UInt64 = 0
var pos = CGEvent(source: nil)!.location

func mod(_ code: CGKeyCode, _ down: Bool) {
  let bit: UInt64 = code == 58 ? 0x20 : 0x40  // NX_DEVICELALTKEYMASK / NX_DEVICERALTKEYMASK
  if down { flags |= bit } else { flags &= ~bit }
  if flags & 0x60 != 0 { flags |= CGEventFlags.maskAlternate.rawValue } else { flags &= ~CGEventFlags.maskAlternate.rawValue }
  let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down)!
  e.type = .flagsChanged
  e.flags = CGEventFlags(rawValue: flags | 0x100)
  e.post(tap: .cghidEventTap)
}
func key(_ code: CGKeyCode, _ down: Bool) {
  let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down)!
  e.flags = CGEventFlags(rawValue: flags | 0x100)
  e.post(tap: .cghidEventTap)
}
func move(to p: CGPoint) {
  let steps = 12
  for i in 1...steps {
    let q = CGPoint(x: pos.x + (p.x - pos.x) * CGFloat(i) / CGFloat(steps), y: pos.y + (p.y - pos.y) * CGFloat(i) / CGFloat(steps))
    CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: q, mouseButton: .left)!.post(tap: .cghidEventTap)
    usleep(15000)
  }
  pos = p
}
func click(_ p: CGPoint) {
  move(to: p)
  CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: p, mouseButton: .left)!.post(tap: .cghidEventTap)
  usleep(80000)
  CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: p, mouseButton: .left)!.post(tap: .cghidEventTap)
}
func pt(_ s: Substring) -> CGPoint { let v = s.split(separator: ",").map { Double($0)! }; return CGPoint(x: v[0], y: v[1]) }

let a = CommandLine.arguments
if a.count > 1 && a[1] == "geom" {
  let d = CGDisplayBounds(CGMainDisplayID())
  print("screen \(Int(d.width)) \(Int(d.height))")
  let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
  for w in list where (w[kCGWindowOwnerName as String] as? String) == "RustDesk" && (w[kCGWindowLayer as String] as? Int) == 0 {
    let b = w[kCGWindowBounds as String] as! [String: Any]
    print("win \(b["X"]!) \(b["Y"]!) \(b["Width"]!) \(b["Height"]!) \((w[kCGWindowName as String] as? String)?.count ?? -1)")
  }
} else if a.count > 2 && a[1] == "seq" {
  for t in a[2].split(separator: " ") {
    let kv = t.split(separator: ":", maxSplits: 1); let k = kv[0]; let v = kv.count > 1 ? kv[1] : ""
    switch k {
    case "md": mod(CGKeyCode(v)!, true); log("down \(v) flags=0x\(String(flags, radix: 16))")
    case "mu": mod(CGKeyCode(v)!, false); log("up \(v) flags=0x\(String(flags, radix: 16))")
    case "t": key(CGKeyCode(v)!, true); usleep(60000); key(CGKeyCode(v)!, false); log("tap \(v)")
    case "s": usleep(UInt32(Int(v)! * 1000))
    case "m": move(to: pt(v)); log("move \(v)")
    case "c": click(pt(v)); log("click \(v)")
    case "l": log(v.replacingOccurrences(of: "_", with: " "))
    default: log("bad token \(t)")
    }
  }
}
