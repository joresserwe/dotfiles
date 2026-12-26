import AppKit

let command = Array(CommandLine.arguments.dropFirst())
guard !command.isEmpty else { exit(2) }

var pending: DispatchWorkItem?

func schedule() {
    pending?.cancel()
    let item = DispatchWorkItem {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: command[0])
        process.arguments = Array(command.dropFirst())
        do { try process.run() } catch { NSLog("aerospace-monitors: %@", String(describing: error)) }
    }
    pending = item
    // One display change posts several notifications while macOS settles the layout.
    DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: item)
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let layout = NotificationCenter.default.addObserver(
    forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in schedule() }
// A process that lived through a screen lock can stop receiving display changes, so launchd
// starts a fresh one after each unlock.
let unlock = DistributedNotificationCenter.default().addObserver(
    forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { _ in exit(0) }
schedule()
withExtendedLifetime((layout, unlock)) { app.run() }
