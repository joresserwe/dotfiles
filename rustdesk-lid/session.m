#import <Foundation/Foundation.h>
#import <IOKit/pwr_mgt/IOPMLib.h>
#import <notify.h>
#import <sys/sysctl.h>
#import <fcntl.h>
#import <ifaddrs.h>
#import <netinet/in.h>
#import <sys/socket.h>
#import <unistd.h>

// IOKit entry points used by pmset for assertion notifications and disablesleep.
extern IOReturn IOPMAssertionNotify(char *, int);
extern CFDictionaryRef IOPMCopySystemPowerSettings(void);
extern IOReturn IOPMSetSystemPowerSetting(CFStringRef, CFTypeRef);

static const char *marker = "/var/db/com.dotfiles.rustdesk-lid.active";

#ifndef RELEASE_DELAY
#define RELEASE_DELAY 300ULL
#endif

#ifndef RUSTDESK_EXECUTABLE
#define RUSTDESK_EXECUTABLE "/Applications/RustDesk.app/Contents/MacOS/RustDesk"
#endif

#ifndef WAKE_PORT
#define WAKE_PORT 9
#endif

#ifndef WAKE_HOLD
#define WAKE_HOLD 180ULL
#endif

static uint64_t wakeHeldUntil = 0;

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
        static BOOL connected = NO;
        static uint64_t releaseAt = 0;
        int active = activeSession();
        if (active < 0) return;
        if (!observe) {
            uint64_t now = clock_gettime_nsec_np(CLOCK_MONOTONIC);
            if (active) {
                connected = YES;
                releaseAt = 0;
            } else if (connected) {
                if (!releaseAt) {
                    releaseAt = now + RELEASE_DELAY * NSEC_PER_SEC;
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, RELEASE_DELAY * NSEC_PER_SEC),
                                   dispatch_get_main_queue(), ^{ reconcile(NO); });
                }
                if (now < releaseAt) {
                    active = 1;
                } else {
                    connected = NO;
                    releaseAt = 0;
                }
            }
            if (now < wakeHeldUntil) active = 1;
        }
        if (active == lastSession) return;
        if (observe) {
            puts(active ? "connected" : "disconnected");
            fflush(stdout);
        } else if (!setSession(active)) {
            return;
        }
        lastSession = active;
    }
}

static BOOL isLocalAddress(struct in_addr destination) {
    struct ifaddrs *list;
    if (getifaddrs(&list)) return NO;
    BOOL found = NO;
    for (struct ifaddrs *item = list; item && !found; item = item->ifa_next) {
        if (!item->ifa_addr || item->ifa_addr->sa_family != AF_INET) continue;
        found = ((struct sockaddr_in *)item->ifa_addr)->sin_addr.s_addr == destination.s_addr;
    }
    freeifaddrs(list);
    return found;
}

static BOOL isMagicPacket(const unsigned char *packet, size_t size) {
    static const unsigned char sync[6] = {0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF};
    for (size_t start = 0; start + 102 <= size; start++) {
        if (memcmp(packet + start, sync, 6)) continue;
        const unsigned char *mac = packet + start + 6;
        BOOL repeated = memcmp(mac, sync, 6) != 0;
        for (int copy = 1; copy < 16 && repeated; copy++) repeated = !memcmp(mac, mac + copy * 6, 6);
        if (repeated) return YES;
    }
    return NO;
}

static void holdAwake(void) {
    wakeHeldUntil = clock_gettime_nsec_np(CLOCK_MONOTONIC) + WAKE_HOLD * NSEC_PER_SEC;
    reconcile(NO);
    IOPMAssertionID assertion;
    if (IOPMAssertionDeclareUserActivity(CFSTR("Wake request"), kIOPMUserActiveLocal, &assertion) == kIOReturnSuccess)
        IOPMAssertionRelease(assertion);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, WAKE_HOLD * NSEC_PER_SEC),
                   dispatch_get_main_queue(), ^{ reconcile(NO); });
}

static dispatch_source_t listenForWake(dispatch_queue_t queue) {
    int fd = socket(AF_INET, SOCK_DGRAM, 0);
    if (fd < 0) return nil;
    struct sockaddr_in address = {
        .sin_len = sizeof address,
        .sin_family = AF_INET,
        .sin_port = htons(WAKE_PORT),
        .sin_addr.s_addr = htonl(INADDR_ANY),
    };
    int on = 1;
    if (setsockopt(fd, IPPROTO_IP, IP_RECVDSTADDR, &on, sizeof on) ||
        bind(fd, (struct sockaddr *)&address, sizeof address) || fcntl(fd, F_SETFL, O_NONBLOCK)) {
        close(fd);
        return nil;
    }
    dispatch_source_t source = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, fd, 0, queue);
    dispatch_source_set_event_handler(source, ^{
        unsigned char packet[1500];
        union {
            struct cmsghdr header;
            char bytes[CMSG_SPACE(sizeof(struct in_addr))];
        } control;
        struct iovec vector = {.iov_base = packet, .iov_len = sizeof packet};
        struct msghdr message = {.msg_iov = &vector, .msg_iovlen = 1};
        ssize_t size;
        for (;;) {
            message.msg_control = control.bytes;
            message.msg_controllen = sizeof control.bytes;
            if ((size = recvmsg(fd, &message, 0)) <= 0) break;
            struct cmsghdr *header = CMSG_FIRSTHDR(&message);
            struct in_addr destination = {0};
            if (!header || header->cmsg_level != IPPROTO_IP || header->cmsg_type != IP_RECVDSTADDR) continue;
            memcpy(&destination, CMSG_DATA(header), sizeof destination);
            if (isLocalAddress(destination) && isMagicPacket(packet, size)) holdAwake();
        }
    });
    dispatch_source_set_cancel_handler(source, ^{ close(fd); });
    dispatch_resume(source);
    return source;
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
        __attribute__((objc_precise_lifetime)) dispatch_source_t wake = observe ? nil : listenForWake(queue);
        dispatch_main();
    }
}
