#!/bin/bash
set -euo pipefail

dir=$(cd "$(dirname "$0")" && pwd)
build=$(mktemp -d)
trap 'rm -rf "$build"' EXIT
cat "$dir/clipboard.swift" >"$build/main.swift"
cat >>"$build/main.swift" <<'SWIFT'

func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

func bitmap(_ width: Int, _ height: Int, solid: Bool = false) -> NSBitmapImageRep {
    let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: width * 4, bitsPerPixel: 32)!
    let pixels = image.bitmapData!
    var seed: UInt32 = 5
    for i in 0..<(width * height) {
        seed = seed &* 1664525 &+ 1013904223
        for channel in 0..<3 {
            pixels[i * 4 + channel] = solid ? 15 : UInt8(truncatingIfNeeded: seed >> (8 * channel + 8))
        }
        pixels[i * 4 + 3] = 255
    }
    return image
}

typealias Payload = [(NSPasteboard.PasteboardType, Data)]
let args = CommandLine.arguments
let pb = args.count == 1 ? NSPasteboard.withUniqueName() : NSPasteboard(name: .init(args[2]))
defer { if args.count == 1 { pb.releaseGlobally() } }

func child(_ mode: String) -> Process {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: args[0])
    process.arguments = [mode, pb.name.rawValue]
    try! process.run()
    return process
}

@discardableResult
func write(_ payload: Payload, _ more: Payload...) -> Int {
    let items = ([payload] + more).map { pairs in
        let item = NSPasteboardItem()
        for (type, data) in pairs { check(item.setData(data, forType: type), "set \(type)") }
        return item
    }
    pb.clearContents()
    check(pb.writeObjects(items), "seed pasteboard")
    return pb.changeCount
}

func unchanged(_ payload: Payload, connected: Bool = true) {
    let n = write(payload)
    check(!processChange(pb, count: n, windowsClipboard: connected), "should not forward \(payload.map { $0.0 })")
    check(pb.changeCount == n && pb.pasteboardItems?.first?.types == payload.map { $0.0 }, "unexpected rewrite")
    for (type, data) in payload { check(pb.data(forType: type) == data, "changed \(type)") }
}

if args.count > 1 && args[1] == "read" {
    check(pb.data(forType: .png) == nil && pb.data(forType: ownerType) == nil, "duplicate or suppressed image")
    guard let data = pb.data(forType: .tiff), let image = NSBitmapImageRep(data: data) else {
        fputs("FAIL: transfer TIFF unavailable to another process\n", stderr)
        exit(1)
    }
    check(image.pixelsWide * image.pixelsHigh * 4 <= 2 * 1024 * 1024, "reader received the full noisy image")
    exit(0)
}
let input = bitmap(1856, 1222)
let png = input.representation(using: .png, properties: [:])!
let tiff = input.tiffRepresentation!
let both: Payload = [(.png, png), (.tiff, tiff)]
if args.count > 1 && args[1] == "copy" { write(both); exit(0) }
let start = """
[src/flutter.rs:1425] Session 123456789 start, use texture render: false
[src/ui_session_interface.rs:1817] handle_peer_info :PeerInfo { username: "u", hostname: "pc", platform: "Windows", displays: [] }
[src/client.rs:1945] Start client clipboard loop
"""
let stop = "\n[src/client.rs:1982] Stop client clipboard loop\n"
check(connectedWindowsPeer(start) == "123456789", "Windows session not found")
check(connectedWindowsPeer(start + stop) == nil, "closed session matched")
check(connectedWindowsPeer(start + stop + start.replacingOccurrences(of: "Windows", with: "Mac OS")) == nil,
      "non-Windows session matched")
check(connectedWindowsPeer(start + stop + start) == "123456789", "reconnect missed")
let initial = write(both)
var previous = -1
pollPasteboard(pb, lastChangeCount: &previous, windowsClipboard: true)
check(pb.changeCount == initial && previous == initial, "launch replayed the existing clipboard")
let delayed = NSPasteboardItem()
check(delayed.setData(png, forType: .png) && delayed.setData(tiff, forType: .tiff), "delayed image")
let cleared = pb.prepareForNewContents(with: .currentHostOnly)
pollPasteboard(pb, lastChangeCount: &previous, windowsClipboard: true)
check(pb.writeObjects([delayed]) && pb.changeCount == cleared, "unexpected pasteboard change on write")
pollPasteboard(pb, lastChangeCount: &previous, windowsClipboard: true)
check(pb.data(forType: .png) == nil && pb.data(forType: .tiff) != nil, "poll between clear and write skipped image")
check(connectedWindowsPeer(start + "\n[src/client/io_loop.rs:900] Exit io_loop of id=123456789\n") == nil,
      "ended transport matched a live session")
let resume = start.split(separator: "\n").dropFirst().joined(separator: "\n")
check(connectedWindowsPeer(start + stop + resume) == "123456789", "automatic reconnect missed")
// NSPasteboard.addTypes succeeds for the original writer but fails for a separate clipboard agent.
let writer = child("copy")
writer.waitUntilExit()
check(writer.terminationStatus == 0 && pb.data(forType: .png) == png && pb.data(forType: .tiff) == tiff,
      "external image copy failed")
let n = pb.changeCount
check(processChange(pb, count: n, windowsClipboard: true), "large local PNG + TIFF left for duplicate transmission")
let reader = child("read")
let deadline = Date(timeIntervalSinceNow: 1.5)
while reader.isRunning && Date() < deadline { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }
check(!reader.isRunning && reader.terminationStatus == 0, "external TIFF reader failed")
check(pb.data(forType: .png) == nil && pb.data(forType: ownerType) == nil, "RustDesk must read just the transfer image")
let transfer = NSBitmapImageRep(data: pb.data(forType: .tiff)!)!
let w = transfer.pixelsWide, h = transfer.pixelsHigh
check(w * h * 4 <= 2 * 1024 * 1024 && w >= 800 && h >= 500, "unexpected transfer dimensions \(w)×\(h)")
check(abs(Double(w) / Double(h) - 1856.0 / 1222.0) < 0.005, "changed aspect ratio")
RunLoop.main.run(until: Date(timeIntervalSinceNow: 1.2))
check(pb.data(forType: .png) == png && pb.data(forType: .tiff) == tiff, "originals were not restored byte for byte")
check(pb.data(forType: ownerType) == Data([2]), "restored image would be echoed")
check(!processChange(pb, count: pb.changeCount, windowsClipboard: true), "restored item reprocessed")

let flat = bitmap(1856, 1222, solid: true)
let flatN = write([(.tiff, flat.tiffRepresentation!)])
check(processChange(pb, count: flatN, windowsClipboard: true), "TIFF-only image was not processed")
let full = NSBitmapImageRep(data: pb.data(forType: .tiff)!)!
check(full.pixelsWide == 1856 && full.pixelsHigh == 1222, "compressible image was needlessly reduced")
let pngN = write([(.png, png)])
check(processChange(pb, count: pngN, windowsClipboard: true), "large PNG-only image was not processed")
check(pb.data(forType: .png) == nil && pb.data(forType: .tiff) != nil, "PNG-only transfer format")
let second = write(both)
check(processChange(pb, count: second, windowsClipboard: true), "repeat copy was not handled")
let newer = write([(.string, Data("newer".utf8))])
RunLoop.main.run(until: Date(timeIntervalSinceNow: 1.2))
check(pb.changeCount == newer && pb.string(forType: .string) == "newer", "delayed restore lost the next copy")
let stale = write(both)
check(!processChange(pb, count: stale - 1, windowsClipboard: true) && pb.changeCount == stale, "stale count accepted")
unchanged(both, connected: false)
unchanged(both + [(ownerType, Data([1]))])
unchanged(both + [(.fileURL, Data("file:///tmp/a.png".utf8))])
unchanged(both + [(.string, Data("caption".utf8))])
unchanged([(.tiff, Data([0, 1]))])
unchanged([(.tiff, bitmap(8, 8).tiffRepresentation!)])
let small = bitmap(32, 32)
unchanged([(.png, small.representation(using: .png, properties: [:])!), (.tiff, small.tiffRepresentation!)])
let other = write(both, [(.string, Data("other".utf8))])
check(!processChange(pb, count: other, windowsClipboard: true) && pb.changeCount == other, "multi-item copy changed")

let notesType = NSPasteboard.PasteboardType("com.apple.notes.richtext")
let remoteType = NSPasteboard.PasteboardType("com.apple.is-remote-clipboard")
let assetType = NSPasteboard.PasteboardType("com.apple.mobileslideshow.asset.localidentifier")
let jpeg = NSMutableData()
let encoder = CGImageDestinationCreateWithData(jpeg, "public.jpeg" as CFString, 1, nil)!
CGImageDestinationAddImage(encoder, bitmap(37, 19).cgImage!, [kCGImagePropertyOrientation: 6] as CFDictionary)
check(CGImageDestinationFinalize(encoder), "encode JPEG")

func notesPayload(_ bytes: Data, caption: String = "\n") -> Payload {
    let wrapper = FileWrapper(regularFileWithContents: bytes)
    wrapper.preferredFilename = "photo.jpeg"
    let text = NSMutableAttributedString(attachment: NSTextAttachment(fileWrapper: wrapper))
    text.append(NSAttributedString(string: caption))
    let rtfd = text.rtfd(from: NSRange(location: 0, length: text.length), documentAttributes: [:])!
    return [(notesType, Data([1, 2])), (.rtfd, rtfd), (.string, Data("\u{fffc}".utf8)),
            (.fileURL, Data("file:///nonexistent/notes.jpeg".utf8))]
}

func checkPaste(_ payload: Payload) {
    unchanged(payload, connected: false)
    unchanged(payload, connected: true)
    let before = pb.changeCount
    check(normalizePasteboard(pb, expectedChangeCount: before), "missing PNG for \(payload.map { $0.0 })")
    guard let data = pb.data(forType: .png), let image = NSBitmapImageRep(data: data) else {
        fputs("FAIL: unreadable PNG\n", stderr)
        exit(1)
    }
    check(image.pixelsWide == 19 && image.pixelsHigh == 37, "lost orientation or resolution")
    check(pb.pasteboardItems?.count == 1 && pb.pasteboardItems?.first?.types.first == .png, "PNG not first")
    for (type, original) in payload {
        check(pb.pasteboardItems?.first?.data(forType: type) == original, "lost \(type) on paste")
    }
    let count = pb.changeCount
    check(!normalizePasteboard(pb, expectedChangeCount: count) && pb.changeCount == count, "repeated conversion")
}

func skipPaste(_ payload: Payload, _ second: Payload? = nil) {
    let count = second.map { write(payload, $0) } ?? write(payload)
    check(!normalizePasteboard(pb, expectedChangeCount: count) && pb.changeCount == count, "unexpected image conversion")
}

let notes = notesPayload(jpeg as Data)
checkPaste(notes)
let photoURL = URL(fileURLWithPath: args[0]).deletingLastPathComponent().appendingPathComponent("사진 1.jpeg")
try (jpeg as Data).write(to: photoURL)
let photo: Payload = [(.fileURL, Data(photoURL.absoluteString.utf8)), (assetType, Data([7])), (remoteType, Data())]
checkPaste(photo)
checkPaste([photo[0], photo[2]])
let old = write(photo)
let newerText = write([(.string, Data("new copy".utf8))])
check(!normalizePasteboard(pb, expectedChangeCount: old) && pb.changeCount == newerText, "replaced new clipboard")
check(!normalizePasteboard(pb, expectedChangeCount: write(notes) - 1), "accepted stale Notes attachment")
skipPaste(notesPayload(jpeg as Data, caption: "caption"))
skipPaste(notesPayload(Data([1, 2, 3])))
skipPaste(notes + [(.png, png)])
skipPaste(notes + [(.tiff, tiff)])
skipPaste(notes, photo)
skipPaste([(.string, Data("plain text".utf8))])
skipPaste([photo[0]])
skipPaste([photo[0], photo[1]])
skipPaste([(.fileURL, Data("https://invalid.invalid/f.jpeg".utf8)), photo[1], photo[2]])
let symlink = photoURL.deletingLastPathComponent().appendingPathComponent("symlink.jpeg")
try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: photoURL)
skipPaste([(.fileURL, Data(symlink.absoluteString.utf8)), photo[1], photo[2]])
try FileManager.default.removeItem(at: photoURL)
skipPaste(photo)
let sharedRoot = photoURL.deletingLastPathComponent().appendingPathComponent("items")
func seedShared(_ folder: String, _ name: String) throws -> String {
    let folder = sharedRoot.appendingPathComponent(folder)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = folder.appendingPathComponent(name)
    try (jpeg as Data).write(to: file)
    return file.path
}
let uuid = UUID().uuidString
let shared = try seedShared(uuid, "사진 1.jpeg")
check(sharedPhoto(shared, root: sharedRoot) == jpeg as Data, "shared photo not served")
check(sharedPhoto(shared) == nil, "served a photo outside the shared container")
let misplaced = try seedShared("other", "a.jpeg")
let nonImage = try seedShared(uuid, "a.txt")
check(sharedPhoto(misplaced, root: sharedRoot) == nil, "served a non-UUID folder")
check(sharedPhoto(nonImage, root: sharedRoot) == nil, "served a non-image")
check(sharedPhoto(sharedRoot.path + "/\(uuid)/../other/a.jpeg", root: sharedRoot) == nil, "served a parent path")
let sharedLink = sharedRoot.appendingPathComponent(uuid).appendingPathComponent("link.jpeg")
try FileManager.default.createSymbolicLink(atPath: sharedLink.path, withDestinationPath: shared)
check(sharedPhoto(sharedLink.path, root: sharedRoot) == nil, "served a symlink")
print("PASS: isolated Notes RTFD and Universal Clipboard photo paste")

let incoming = write([(ownerType, Data([1]))], both)
check(processChange(pb, count: incoming, windowsClipboard: true), "split RustDesk image not merged")
check(pb.pasteboardItems?.count == 1 && pb.data(forType: .png) == png && pb.data(forType: .tiff) == tiff &&
      pb.data(forType: ownerType) == Data([1]), "incoming RustDesk image or owner changed")
print("PASS: isolated RustDesk image clipboard (1856×1222 → \(w)×\(h), original restored)")
SWIFT
/usr/bin/swiftc -O -D CLIPBOARD_TEST "$build/main.swift" -o "$build/test"
"$build/test"

if command -v kitty >/dev/null; then
	KITTY_TEST_CONFIG="$dir/../kitty" kitty +runpy '
import os, runpy
from pathlib import Path
from kitty.config import load_config
from kitty.options.utils import parse_shortcut

root = Path(os.environ["KITTY_TEST_CONFIG"])
bad = []
config = load_config(str(root / "kitty.conf"), accumulate_bad_lines=bad)
assert not bad, bad
bindings = config.keyboard_modes[""].keymap[parse_shortcut("ctrl+v")]
assert [binding.definition for binding in bindings] == ["kitten key_action.py paste"]
target = runpy.run_path(str(root / "key_action.py"))["image_paste_pid"]
for name in ("codex", "claude", "agy"):
    assert target([dict(pid=1, cmdline=[name, "--model"])]) == 1
for name in ("codex", "claude"):
    assert target([dict(pid=2, cmdline=["Python", "bin/hangul-pty", name])]) == 2
for args in ([], ["nvim"], ["zsh", "-c", "agy"], ["python3", "-m", "codex"], ["echo", "claude"]):
    assert target([dict(pid=3, cmdline=args)]) is None
print("PASS: kitty Ctrl+V and foreground CLI detection")
'
fi
