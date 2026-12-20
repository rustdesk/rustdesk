// Usage: pbpaste <pasteboard name | general> [json]
// Lists the pasteboard items and their types, then pastes into an off-screen NSTextView the way
// Edit > Paste does (readSelectionFromPasteboard:) and counts the inserted attachments.
import AppKit
import CryptoKit

let name = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "general"
let pb = name == "general" ? NSPasteboard.general : NSPasteboard(name: NSPasteboard.Name(name))
_ = NSApplication.shared
var out: [String: Any] = ["changeCount": pb.changeCount]
var items: [[String: Any]] = []
for item in pb.pasteboardItems ?? [] {
    var types: [String] = []
    for t in item.types {
        let d = item.data(forType: t)
        let h = d.map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined().prefix(12) } ?? "-"
        types.append("\(t.rawValue)=\(d?.count ?? -1):\(h)")
    }
    items.append(["types": types])
}
out["items"] = items
let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
tv.isRichText = true
tv.importsGraphics = true
tv.isEditable = true
let ok = tv.readSelection(from: pb)
let s = tv.textStorage!
var attachments: [String] = []
s.enumerateAttribute(.attachment, in: NSRange(location: 0, length: s.length)) { v, _, _ in
    if let a = v as? NSTextAttachment {
        let fw = a.fileWrapper
        var desc = "\(fw?.preferredFilename ?? "?") \(fw?.regularFileContents?.count ?? -1)B"
        if let img = a.image ?? (fw?.regularFileContents).flatMap({ NSImage(data: $0) }) {
            let rep = img.representations.first
            desc += " \(rep?.pixelsWide ?? 0)x\(rep?.pixelsHigh ?? 0)"
        }
        attachments.append(desc)
    }
}
let text = s.string.replacingOccurrences(of: "\u{FFFC}", with: "<obj>")
out["paste"] = ["ok": ok, "attachments": attachments.count, "detail": attachments, "text": text]
let data = try! JSONSerialization.data(withJSONObject: out, options: [.sortedKeys])
print(String(data: data, encoding: .utf8)!)
