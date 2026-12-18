// Lock state, locking and typing for the #17647 macOS e2e, independent of RustDesk.
//   mh locked        1 when the session's screen is locked, else 0
//   mh lock          lock now through login.framework's SACLockScreenImmediate
//   mh fus           fast user switching to the login window (SACSwitchToLoginWindow)
//   mh type          type the line read from stdin (a-z, 0-9) on the US layout
//   mh key <code>    press one virtual key, e.g. 36 Return, 51 Delete
//   mh keylog <secs> print every key event in the session (listen-only tap) for <secs> seconds
import CoreGraphics
import Foundation

let codes: [Character: CGKeyCode] = [
    "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12,
    "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23,
    "9": 25, "7": 26, "8": 28, "0": 29, "o": 31, "u": 32, "i": 34, "p": 35, "l": 37, "j": 38, "k": 40,
    "n": 45, "m": 46,
]

func press(_ code: CGKeyCode) {
    let src = CGEventSource(stateID: .hidSystemState)
    for down in [true, false] {
        guard let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down) else { exit(3) }
        e.post(tap: .cghidEventTap)
        usleep(down ? 30_000 : 60_000)
    }
}

let args = CommandLine.arguments
switch args.count > 1 ? args[1] : "" {
case "locked":
    let d = CGSessionCopyCurrentDictionary() as? [String: Any]
    print((d?["CGSSessionScreenIsLocked"] as? NSNumber)?.boolValue == true ? 1 : 0)
case "lock":
    guard let h = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_NOW),
        let f = dlsym(h, "SACLockScreenImmediate")
    else { print("no SACLockScreenImmediate"); exit(4) }
    typealias Fn = @convention(c) () -> Int32
    print("SACLockScreenImmediate", unsafeBitCast(f, to: Fn.self)())
case "fus":
    guard let h = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_NOW),
        let f = dlsym(h, "SACSwitchToLoginWindow")
    else { print("no SACSwitchToLoginWindow"); exit(4) }
    typealias Fn = @convention(c) () -> Int32
    print("SACSwitchToLoginWindow", unsafeBitCast(f, to: Fn.self)())
case "type":
    for ch in readLine() ?? "" {
        guard let c = codes[ch] else { exit(5) }
        press(c)
    }
case "key":
    press(CGKeyCode(Int(args[2]) ?? 0))
case "keylog":
    let secs = Double(args.count > 2 ? args[2] : "60") ?? 60
    let types: [CGEventType] = [.keyDown, .keyUp, .flagsChanged]
    let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
    guard let tap = CGEvent.tapCreate(
        tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly, eventsOfInterest: mask,
        callback: { _, type, event, _ in
            let f = event.flags
            print(String(format: "%.3f", Date().timeIntervalSince1970),
                  type == .keyDown ? "down" : type == .keyUp ? "up" : "flags",
                  event.getIntegerValueField(.keyboardEventKeycode),
                  f.contains(.maskCommand) ? "cmd" : "-", f.contains(.maskControl) ? "ctrl" : "-")
            fflush(stdout)
            return Unmanaged.passUnretained(event)
        }, userInfo: nil)
    else { print("TAP-FAILED"); exit(6) }
    CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
    CGEvent.tapEnable(tap: tap, enable: true)
    print("TAP-OK")
    fflush(stdout)
    CFRunLoopRunInMode(.defaultMode, secs, false)
default:
    exit(2)
}
