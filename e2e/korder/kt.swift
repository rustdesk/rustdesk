// kt geom | kt click <x>,<y> | kt enter | kt log <text> | kt pass <label> <gap_ms> <text>
// Posts HID-level events and logs with a UTC time. "pass" logs "== FT <label>", waits 1 s, types the text
// (Shift down, letter down, letter up, Shift up; gap ms after every event), then Return.
import Cocoa

func now() -> String {
  let f = DateFormatter(); f.timeZone = TimeZone(identifier: "UTC"); f.dateFormat = "HH:mm:ss.SSS"
  return f.string(from: Date())
}
func log(_ s: String) { print("\(now()) \(s)"); fflush(stdout) }

let src = CGEventSource(stateID: .hidSystemState)
let KC: [Character: CGKeyCode] = ["a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
  "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "o": 31, "u": 32, "i": 34, "p": 35, "l": 37,
  "j": 38, "k": 40, "n": 45, "m": 46]
var shift = false
func flags() -> CGEventFlags {
  // 0x2 = NX_DEVICELSHIFTKEYMASK, 0x100 = NX_NONCOALSESCEDMASK
  CGEventFlags(rawValue: (shift ? CGEventFlags.maskShift.rawValue | 0x2 : 0) | 0x100)
}
func shiftEv(_ down: Bool) {
  shift = down
  let e = CGEvent(keyboardEventSource: src, virtualKey: 56, keyDown: down)!
  e.type = .flagsChanged; e.flags = flags(); e.post(tap: .cghidEventTap)
}
func keyEv(_ c: CGKeyCode, _ down: Bool) {
  let e = CGEvent(keyboardEventSource: src, virtualKey: c, keyDown: down)!
  e.flags = flags(); e.post(tap: .cghidEventTap)
}
func wait(_ ms: Double) {
  if ms <= 0 { return }
  let end = DispatchTime.now().uptimeNanoseconds + UInt64(ms * 1_000_000)
  while DispatchTime.now().uptimeNanoseconds < end {}
}
func type(_ s: String, _ gap: Double) {
  for ch in s {
    let up = ch.isUppercase
    guard let c = KC[Character(ch.lowercased())] else { continue }
    if up { shiftEv(true); wait(gap) }
    keyEv(c, true); wait(gap); keyEv(c, false); wait(gap)
    if up { shiftEv(false); wait(gap) }
  }
}
func enter() { keyEv(36, true); usleep(40000); keyEv(36, false) }
func click(_ x: Double, _ y: Double) {
  let p = CGPoint(x: x, y: y)
  CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)!.post(tap: .cghidEventTap)
  usleep(150000)
  CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: p, mouseButton: .left)!.post(tap: .cghidEventTap)
  usleep(80000)
  CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: p, mouseButton: .left)!.post(tap: .cghidEventTap)
}

let a = CommandLine.arguments
switch a.count > 1 ? a[1] : "" {
case "geom":
  let d = CGDisplayBounds(CGMainDisplayID())
  print("screen \(Int(d.width)) \(Int(d.height))")
  let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
  for w in list where (w[kCGWindowOwnerName as String] as? String) == "RustDesk" && (w[kCGWindowLayer as String] as? Int) == 0 {
    let b = w[kCGWindowBounds as String] as! [String: Any]
    print("win \(Int(b["X"] as! Double)) \(Int(b["Y"] as! Double)) \(Int(b["Width"] as! Double)) \(Int(b["Height"] as! Double))")
  }
case "click":
  let v = a[2].split(separator: ",").map { Double($0)! }; click(v[0], v[1]); log("click \(a[2])")
case "enter": enter(); log("enter")
case "log": log(a[2...].joined(separator: " "))
case "pass":
  log("== FT \(a[2])"); usleep(1_000_000)
  type(a[4], Double(a[3])!); usleep(300_000); enter(); usleep(1_500_000)
default: log("usage")
}
