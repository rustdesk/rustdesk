// pbdump list              -> JSON: changeCount and, per item of the general pasteboard, each type
//                              with its data size and SHA-256
// pbdump save <type> <file> -> write the data of the first item that has <type> to <file>
// pbdump text <string>      -> replace the pasteboard with a plain string (a non-RustDesk copy)
import AppKit
import CryptoKit

let args = CommandLine.arguments
let pb = NSPasteboard.general
_ = NSApplication.shared

func hex(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }

switch args.count > 1 ? args[1] : "list" {
case "save":
    for item in pb.pasteboardItems ?? [] {
        if let d = item.data(forType: NSPasteboard.PasteboardType(args[2])) {
            try! d.write(to: URL(fileURLWithPath: args[3]))
            print("saved \(d.count)")
            exit(0)
        }
    }
    print("missing \(args[2])")
    exit(1)
case "text":
    pb.clearContents()
    pb.setString(args[2], forType: .string)
    print(pb.changeCount)
default:
    var items: [[String: Any]] = []
    for item in pb.pasteboardItems ?? [] {
        var types: [[String: Any]] = []
        for t in item.types {
            let d = item.data(forType: t)
            types.append(["type": t.rawValue, "size": d?.count ?? -1, "sha256": d.map(hex) ?? ""])
        }
        items.append(["types": types])
    }
    let out: [String: Any] = ["changeCount": pb.changeCount, "items": items]
    print(String(data: try! JSONSerialization.data(withJSONObject: out, options: [.sortedKeys]), encoding: .utf8)!)
}
