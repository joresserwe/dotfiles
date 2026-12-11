#!/bin/bash
set -euo pipefail

dir=$(CDPATH='' cd "$(dirname "$0")" && pwd)
bin="${1:-}"
tmp=$(mktemp -d)
snapshot="$tmp/clipboard.json"
out_png="$tmp/out.png"

save_clipboard() {
	swift - "$snapshot" <<'SWIFT'
import AppKit
import Foundation

struct Entry: Codable {
    let type: String
    let data: String
}

let outPath = CommandLine.arguments[1]
let pb = NSPasteboard.general
var saved: [[Entry]] = []
for item in pb.pasteboardItems ?? [] {
    var entries: [Entry] = []
    for t in item.types {
        if let d = item.data(forType: t) {
            entries.append(Entry(type: t.rawValue, data: d.base64EncodedString()))
        }
    }
    saved.append(entries)
}
let encoded = try JSONEncoder().encode(saved)
try encoded.write(to: URL(fileURLWithPath: outPath))
SWIFT
}

restore_clipboard() {
	if [ -f "$snapshot" ]; then
		swift - "$snapshot" <<'SWIFT' >/dev/null 2>&1 || true
import AppKit
import Foundation

struct Entry: Codable {
    let type: String
    let data: String
}

let inPath = CommandLine.arguments[1]
let raw = try Data(contentsOf: URL(fileURLWithPath: inPath))
let saved = try JSONDecoder().decode([[Entry]].self, from: raw)
let pb = NSPasteboard.general
pb.clearContents()
if !saved.isEmpty {
    var items: [NSPasteboardItem] = []
    for entries in saved {
        let item = NSPasteboardItem()
        for entry in entries {
            if let d = Data(base64Encoded: entry.data) {
                item.setData(d, forType: NSPasteboard.PasteboardType(entry.type))
            }
        }
        items.append(item)
    }
    _ = pb.writeObjects(items)
}
SWIFT
	fi
	rm -rf "$tmp"
}

trap restore_clipboard EXIT
save_clipboard

if [ -z "$bin" ]; then
	bin="$tmp/rustdesk-clipboard"
	/usr/bin/swiftc -O "$dir/clipboard.swift" -o "$bin"
fi

# 1. Seed a 2-item RustDesk pasteboard (item 0: owner marker, item 1: valid 1x1 TIFF)
swift - <<'SWIFT'
import AppKit
import Foundation

let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: 2,
    pixelsHigh: 2,
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
)!
let tiffData = rep.tiffRepresentation!

let ownerItem = NSPasteboardItem()
ownerItem.setData(Data([0x01]), forType: NSPasteboard.PasteboardType("dyn.com.rustdesk.owner"))

let imageItem = NSPasteboardItem()
imageItem.setData(tiffData, forType: .tiff)

let pb = NSPasteboard.general
pb.clearContents()
guard pb.writeObjects([ownerItem, imageItem]) else {
    fputs("failed to write test pasteboard\n", stderr)
    exit(1)
}
SWIFT

# Verify the unfixed 2-item pasteboard reproduces the osascript failure
before_info=$(osascript -e 'clipboard info')
if [ -n "$before_info" ]; then
	echo "FAIL: expected empty osascript clipboard info before merge, got: $before_info" >&2
	exit 1
fi

# 2. Run --once and verify merge + osascript PNGf extraction (exact agy AppleScript path)
"$bin" --once

after_cc=$(swift - <<'SWIFT'
import AppKit
let pb = NSPasteboard.general
let items = pb.pasteboardItems ?? []
guard items.count == 1 else {
    fputs("FAIL: expected 1 pasteboard item after merge, got \(items.count)\n", stderr)
    exit(1)
}
let ownerType = NSPasteboard.PasteboardType("dyn.com.rustdesk.owner")
guard items[0].data(forType: ownerType) == Data([0x01]) else {
    fputs("FAIL: owner marker data missing or modified\n", stderr)
    exit(1)
}
guard let tiff = items[0].data(forType: .tiff), !tiff.isEmpty else {
    fputs("FAIL: TIFF data missing after merge\n", stderr)
    exit(1)
}
print(pb.changeCount)
SWIFT
)

osascript - "$out_png" <<'APPLESCRIPT' >/dev/null
on run argv
	set tempFile to item 1 of argv
	set imageData to the clipboard as «class PNGf»
	set f to open for access POSIX file tempFile with write permission
	set eof f to 0
	write imageData to f
	close access f
end run
APPLESCRIPT

python3 - "$out_png" <<'PY'
import sys
data = open(sys.argv[1], "rb").read()
assert data.startswith(b"\x89PNG\r\n\x1a\n"), f"invalid PNG header: {data[:8]!r}"
PY

# 3. Second --once call must be a no-op (changeCount unchanged)
"$bin" --once
after_cc2=$(swift -e 'import AppKit; print(NSPasteboard.general.changeCount)')
if [ "$after_cc" != "$after_cc2" ]; then
	echo "FAIL: second --once modified clipboard ($after_cc -> $after_cc2)" >&2
	exit 1
fi

# 4. Non-RustDesk 2-item pasteboard must remain untouched
non_rd_cc=$(swift - <<'SWIFT'
import AppKit
let a = NSPasteboardItem()
a.setData(Data("hello".utf8), forType: .string)
let b = NSPasteboardItem()
b.setData(Data("world".utf8), forType: .string)
let pb = NSPasteboard.general
pb.clearContents()
_ = pb.writeObjects([a, b])
print(pb.changeCount)
SWIFT
)
"$bin" --once
non_rd_cc2=$(swift -e 'import AppKit; print(NSPasteboard.general.changeCount)')
non_rd_count=$(swift -e 'import AppKit; print(NSPasteboard.general.pasteboardItems?.count ?? 0)')
if [ "$non_rd_cc" != "$non_rd_cc2" ] || [ "$non_rd_count" != "2" ]; then
	echo "FAIL: non-RustDesk 2-item pasteboard was altered ($non_rd_cc -> $non_rd_cc2, count=$non_rd_count)" >&2
	exit 1
fi

echo "PASS: all rustdesk-clipboard tests passed"
