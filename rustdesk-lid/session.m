#import <Foundation/Foundation.h>
#import <IOKit/pwr_mgt/IOPMLib.h>
#import <notify.h>
#import <sys/sysctl.h>
#import <fcntl.h>
#import <unistd.h>

// IOKit entry points used by pmset for assertion notifications and disablesleep.
extern IOReturn IOPMAssertionNotify(char *, int);
extern CFDictionaryRef IOPMCopySystemPowerSettings(void);
extern IOReturn IOPMSetSystemPowerSetting(CFStringRef, CFTypeRef);

static const char *marker = "/var/db/com.dotfiles.rustdesk-lid.active";

#ifndef RUSTDESK_EXECUTABLE
#define RUSTDESK_EXECUTABLE "/Applications/RustDesk.app/Contents/MacOS/RustDesk"
#endif

static BOOL isServer(pid_t pid) {
    int mib[] = {CTL_KERN, KERN_PROCARGS2, pid};
    size_t size = 0;
    if (sysctl(mib, 3, NULL, &size, NULL, 0) || size <= sizeof(int)) return NO;
    NSMutableData *data = [NSMutableData dataWithLength:size];
    if (sysctl(mib, 3, data.mutableBytes, &size, NULL, 0) || size <= sizeof(int)) return NO;

    // KERN_PROCARGS2 starts with argc, the executable path, NUL padding, then argv.
    const char *path = (const char *)data.bytes + sizeof(int);
    const char *end = (const char *)data.bytes + size;
    const char *arg = memchr(path, 0, end - path);
    if (!arg || strcmp(path, RUSTDESK_EXECUTABLE)) return NO;
    while (arg < end && !*arg) arg++;
    const char *separator = memchr(arg, 0, end - arg);
    return *(const int *)data.bytes >= 2 && separator &&
           end - separator > (ptrdiff_t)sizeof("--server") &&
           !memcmp(separator + 1, "--server", sizeof("--server"));
}

static int activeSession(void) {
    CFDictionaryRef raw = NULL;
    if (IOPMCopyAssertionsByProcess(&raw) != kIOReturnSuccess || !raw) return -1;
    NSDictionary *byPID = CFBridgingRelease(raw);
    for (NSNumber *pid in byPID) {
        for (NSDictionary *item in byPID[pid]) {
            if ([item[@"Process Name"] isEqual:@"RustDesk"] &&
                [item[(__bridge NSString *)kIOPMAssertionTypeKey] isEqual:@"PreventUserIdleDisplaySleep"] &&
                [item[(__bridge NSString *)kIOPMAssertionLevelKey] intValue] != 0 &&
                isServer(pid.intValue)) return 1;
        }
    }
    return 0;
}

static BOOL setSession(int active) {
    if (!active) {
        if (access(marker, F_OK) != 0) return errno == ENOENT;
        if (IOPMSetSystemPowerSetting(CFSTR("SleepDisabled"), kCFBooleanFalse) != kIOReturnSuccess) return NO;
        return unlink(marker) == 0;
    }
    NSDictionary *settings = CFBridgingRelease(IOPMCopySystemPowerSettings());
    if (!settings) return NO;
    if ([settings[@"SleepDisabled"] boolValue]) return YES;
    int fd = open(marker, O_CREAT | O_WRONLY | O_NOFOLLOW, 0600);
    if (fd < 0) return NO;
    close(fd);
    return IOPMSetSystemPowerSetting(CFSTR("SleepDisabled"), kCFBooleanTrue) == kIOReturnSuccess;
}

static void reconcile(BOOL observe) {
    @autoreleasepool {
        static int lastSession = -1;
        int active = activeSession();
        if (active < 0 || active == lastSession) return;
        if (observe) {
            puts(active ? "connected" : "disconnected");
            fflush(stdout);
        } else if (!setSession(active)) {
            return;
        }
        lastSession = active;
    }
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc == 2 && !strcmp(argv[1], "status")) {
            int active = activeSession();
            if (active < 0) return 1;
            puts(active ? "connected" : "disconnected");
            return 0;
        }
        BOOL observe = argc == 2 && !strcmp(argv[1], "observe");
        if (!observe && (argc != 1 || geteuid() != 0)) return 1;

        char name[] = "com.apple.system.powermanagement.assertions.anychange";
        dispatch_queue_t queue = dispatch_get_main_queue();
        int token;
        if (IOPMAssertionNotify(name, 1) != kIOReturnSuccess ||
            notify_register_dispatch(name, &token, queue, ^(int __unused tokenValue) {
                static BOOL queued = NO;
                if (queued) return;
                queued = YES;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 4), queue, ^{
                    queued = NO;
                    reconcile(observe);
                });
            }) != NOTIFY_STATUS_OK) return 1;

        // Reconcile after missed notifications, including a powerd restart.
        __attribute__((objc_precise_lifetime)) dispatch_source_t timer =
            dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, queue);
        dispatch_source_set_timer(timer, DISPATCH_TIME_NOW, 60 * NSEC_PER_SEC, 5 * NSEC_PER_SEC);
        dispatch_source_set_event_handler(timer, ^{ reconcile(observe); });
        dispatch_resume(timer);
        dispatch_main();
    }
}
