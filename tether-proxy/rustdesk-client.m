#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <libproc.h>
#import <sys/socket.h>
#import <sys/stat.h>
#import <unistd.h>

static BOOL networkIdle(pid_t pid) {
    int size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, NULL, 0);
    if (size <= 0) return NO;
    NSMutableData *fds = [NSMutableData dataWithLength:size + 16 * sizeof(struct proc_fdinfo)];
    int bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, fds.mutableBytes, (int)fds.length);
    if (bytes <= 0 || bytes >= (int)fds.length) return NO;
    const struct proc_fdinfo *items = fds.bytes;
    for (size_t i = 0; i < (size_t)bytes / sizeof(*items); i++) {
        if (items[i].proc_fdtype != PROX_FDTYPE_SOCKET) continue;
        struct socket_fdinfo info;
        if (proc_pidfdinfo(pid, items[i].proc_fd, PROC_PIDFDSOCKETINFO, &info, sizeof(info)) != sizeof(info))
            return NO;
        if (info.psi.soi_family == AF_INET || info.psi.soi_family == AF_INET6) return NO;
    }
    return YES;
}

static BOOL windowIdle(NSArray *windows, pid_t pid, BOOL *visible) {
    if (!windows) return NO;
    *visible = NO;
    for (NSDictionary *window in windows) {
        // RustDesk keeps offscreen session windows and title bars at the normal window level.
        if ([window[(id)kCGWindowOwnerPID] intValue] != pid || [window[(id)kCGWindowLayer] intValue] ||
            ![window[(id)kCGWindowIsOnscreen] boolValue]) continue;
        if (*visible) return NO;
        *visible = YES;
    }
    return YES;
}

static int refresh(const char *marker, NSString *bundleID, NSString *executable) {
    struct stat change;
    if (stat(marker, &change)) return 1;
    NSArray *apps = [NSRunningApplication runningApplicationsWithBundleIdentifier:bundleID];
    NSRunningApplication *client = nil;
    for (NSRunningApplication *app in apps) {
        if (app.activationPolicy != NSApplicationActivationPolicyRegular) continue;
        if (client) return 1;
        client = app;
    }
    if (!client) return 0;
    pid_t pid = client.processIdentifier;
    struct proc_bsdinfo info;
    if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof(info)) != sizeof(info)) return 1;
    if (info.pbi_start_tvsec > (uint64_t)change.st_mtimespec.tv_sec ||
        (info.pbi_start_tvsec == (uint64_t)change.st_mtimespec.tv_sec &&
         info.pbi_start_tvusec >= (uint64_t)change.st_mtimespec.tv_nsec / 1000)) return 0;
    if (apps.count != 2 || ![client.executableURL.path isEqual:executable] ||
        !client.finishedLaunching || client.active) return 1;
    BOOL visible = NO;
    NSArray *windows = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly,
                                                                  kCGNullWindowID));
    if (!windowIdle(windows, pid, &visible) || !networkIdle(pid)) return 1;
    BOOL hide = client.hidden || !visible;
    NSURL *url = client.bundleURL;
    if (!url || client.active || ![client terminate]) return 1;
    for (int i = 0; i < 30 && !client.terminated; i++)
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
    if (!client.terminated) return 1;
    for (NSRunningApplication *app in [NSRunningApplication runningApplicationsWithBundleIdentifier:bundleID])
        if (!app.terminated && app.activationPolicy == NSApplicationActivationPolicyRegular) return 0;
    NSTask *open = [NSTask new];
    open.executableURL = [NSURL fileURLWithPath:@"/usr/bin/open"];
    // The background server is registered under the same bundle ID.
    open.arguments = hide ? @[@"-n", @"-g", @"-j", url.path] : @[@"-n", @"-g", url.path];
    if (![open launchAndReturnError:NULL]) return 2;
    [open waitUntilExit];
    return open.terminationStatus == 0 ? 0 : 2;
}

int main(int argc, const char *argv[]) {
    if (argc != 2 || !geteuid()) return 1;
    @autoreleasepool {
        return refresh(argv[1], @"com.carriez.rustdesk", @"/Applications/RustDesk.app/Contents/MacOS/RustDesk");
    }
}
