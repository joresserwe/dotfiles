#!/bin/bash
set -euo pipefail
dir=$(cd "$(dirname "$0")" && pwd)
build=$(mktemp -d)
trap 'rm -rf "$build"' EXIT
if [[ ${1:-} == --exercise && $(/Library/PrivilegedHelperTools/com.dotfiles.rustdesk-lid status) == connected ]]; then
    echo "Run --exercise from the local Mac after disconnecting RustDesk; it changes the display arrangement." >&2
    exit 1
fi
cat "$dir/displays.swift" > "$build/test.swift"
cat >> "$build/test.swift" <<'SWIFT'

let names = CommandLine.arguments
let a = names[2], b = names[3]
let prefs = UserDefaults(suiteName: "com.dotfiles.rustdesk-displays.test")!
switch names[1] {
case "check":
    for count in [1, 2, 3] {
        precondition(releaseAction(active: true, screenCount: count, uninstalling: false) == (count == 1 ? "remove" : "disable"))
        precondition(releaseAction(active: false, screenCount: count, uninstalling: false) == nil)
        for active in [true, false] {
            precondition(releaseAction(active: active, screenCount: count, uninstalling: true) == "remove")
        }
    }
    let profiles = try saved("virtualDisplays", as: [Profile].self)
    let ids = try activeDisplays()
    for screen in NSScreen.screens {
        let n = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as! NSNumber
        precondition(ids.contains(n.uint32Value))
        if let profile = profiles.first(where: { $0.name == screen.localizedName }) {
            precondition(profile.matches(n.uint32Value))
            let id = n.uint32Value
            let mode = CGDisplayCopyDisplayMode(id)!
            defer { prefs.removeObject(forKey: "lastMode." + a) }
            precondition(creationSettings(a, state: prefs)["width"] == "1920")
            rememberMode(mode, for: a, state: prefs)
            let settings = creationSettings(a, state: prefs)
            let scale = settings["hidpi"] == "true" ? 2 : 1
            precondition(Int(settings["width"]!)! * scale == mode.pixelWidth)
            precondition(Int(settings["height"]!)! * scale == mode.pixelHeight)
            precondition(Double(settings["refresh"]!) == (mode.refreshRate > 0 ? mode.refreshRate : 60))
        }
    }
    if let p = profiles.first(where: { $0.name == primaryName }), p.matches(CGMainDisplayID()) {
        let again = try reconcile(true, state: prefs)
        precondition(!again)
    }
    print("Active display identities and unchanged connected layout verified.")
case "toggle": try toggleSecondary(b, session: { true })
case "connected", "disconnected":
    try reconcile(names[1] != "disconnected",
                  primary: a, secondary: b, state: prefs)
case "inspect":
    for screen in NSScreen.screens where [a, b].contains(screen.localizedName) {
        let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as! NSNumber
        guard let m = CGDisplayCopyDisplayMode(id.uint32Value), m.width == 1920, m.height == 1080,
              m.pixelWidth == 3840, m.pixelHeight == 2160 else { exit(1) }
        print(screen.localizedName)
    }
case "main": print(CGMainDisplayID())
case "profile", "secondary-profile":
    let name = names[1] == "profile" ? a : b
    guard let p = try saved("virtualDisplays", as: [Profile].self).first(where: { $0.name == name }),
          let serial = p.serial else { exit(1) }
    print(serial)
default: exit(2)
}
SWIFT
/usr/bin/swiftc -D DISPLAY_TEST "$build/test.swift" -o "$build/test"
first="RustDesk test $$ A"
second="RustDesk test $$ B"
probe() { "$build/test" "$1" "$first" "$second"; }
if [[ ${1:-} != --exercise ]]; then probe check; exit; fi
wait_for() {
    for ((i=0; i<40; i++)); do
        if [[ $(probe inspect | sort) == "$1" ]]; then return; fi
        if [[ -n ${2:-} ]] && (( i % 10 == 0 )); then probe "$2"; fi
        sleep .15
    done
    echo "Expected [$1], found [$(probe inspect | sort)]" >&2
    return 1
}
cleanup() {
    for name in "$second" "$first"; do
        open -g "simpledisplay://remove?name=${name// /%20}"
        sleep .5
    done
    rm -rf "$build"
}
trap cleanup EXIT
original=$(probe main)
probe connected
wait_for "$first" connected
profile=$(probe profile)
probe toggle
wait_for "$first"$'\n'"$second"
secondary_profile=$(probe secondary-profile)
probe toggle
wait_for "$first"
[[ $(probe secondary-profile) == "$secondary_profile" ]]
probe toggle
wait_for "$first"$'\n'"$second"
probe disconnected
wait_for "" disconnected
[[ $(probe profile) == "$profile" ]]
[[ $(probe secondary-profile) == "$secondary_profile" ]]
probe connected
wait_for "$first" connected
[[ $(probe profile) == "$profile" ]]
probe disconnected
wait_for "" disconnected
[[ $(probe main) == "$original" ]]
echo "Passed 4K primary creation, secondary on/off, disconnect, reconnect, and local main preservation."
