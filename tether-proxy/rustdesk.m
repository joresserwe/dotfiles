#import <Foundation/Foundation.h>
#import <SystemConfiguration/SystemConfiguration.h>
#import <arpa/inet.h>
#import <launch.h>
#import <libproc.h>
#import <poll.h>
#import <sys/socket.h>
#import <sys/un.h>
#import <unistd.h>

static NSString *const stateFile = @"/var/db/com.dotfiles.tether-proxy-rustdesk";
static const char *rustdesk = "/Applications/RustDesk.app/Contents/MacOS/RustDesk";

static NSString *proxyTarget(NSDictionary *network, NSDictionary *proxies) {
    NSString *host = network[@"Router"];
    struct in_addr address;
    if (![host isKindOfClass:NSString.class] || inet_pton(AF_INET, host.UTF8String, &address) != 1 ||
        ![proxies[@"SOCKSEnable"] boolValue] || ![host isEqual:proxies[@"SOCKSProxy"]]) return nil;
    int port = [proxies[@"SOCKSPort"] intValue];
    if (port == 10808 && [proxies[@"HTTPEnable"] boolValue] &&
        [proxies[@"HTTPProxy"] isEqual:@"127.0.0.1"]) {
        host = @"127.0.0.1";
        port = [proxies[@"HTTPPort"] intValue];
    }
    if (port < 1 || port > 65535) return nil;
    return [NSString stringWithFormat:@"socks5://%@:%d", host, port];
}

static BOOL ownedBy(int fd, uid_t uid) {
    uid_t user;
    gid_t group;
    return !getpeereid(fd, &user, &group) && user == uid;
}

static int connectRustDesk(uid_t uid) {
    struct sockaddr_un addr = {.sun_family = AF_UNIX};
    snprintf(addr.sun_path, sizeof(addr.sun_path), "/tmp/RustDesk-%u/ipc", uid);
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return -1;
    pid_t pid;
    socklen_t size = sizeof(pid);
    char path[PROC_PIDPATHINFO_MAXSIZE];
    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) || !ownedBy(fd, uid) ||
        getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &size) ||
        proc_pidpath(pid, path, sizeof(path)) <= 0 || strcmp(path, rustdesk)) {
        close(fd);
        return -1;
    }
    return fd;
}

// RustDesk's BytesCodec stores the header width minus one in the two low bits of a little-endian length.
static BOOL sendSocks(int fd, id value) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:@{@"t": @"Socks", @"c": value}
                                                   options:0 error:NULL];
    if (!data.length || data.length > 0x3fff) return NO;
    size_t width = data.length <= 0x3f ? 1 : 2;
    uint16_t header = CFSwapInt16HostToLittle((data.length << 2) | (width - 1));
    return send(fd, &header, width, 0) == (ssize_t)width &&
           send(fd, data.bytes, data.length, 0) == (ssize_t)data.length;
}

static id getSocks(int fd) {
    if (!sendSocks(fd, NSNull.null)) return nil;
    uint8_t header[4] = {0};
    if (recv(fd, header, 1, MSG_WAITALL) != 1) return nil;
    int extra = header[0] & 3;
    if (extra && recv(fd, header + 1, extra, MSG_WAITALL) != extra) return nil;
    size_t len = (header[0] >> 2) | (header[1] << 6) | (header[2] << 14) | (header[3] << 22);
    if (!len || len > 65536) return nil;
    NSMutableData *data = [NSMutableData dataWithLength:len];
    if (recv(fd, data.mutableBytes, len, MSG_WAITALL) != (ssize_t)len) return nil;
    id message = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (![message isKindOfClass:NSDictionary.class] || ![message[@"t"] isEqual:@"Socks"]) return nil;
    id value = message[@"c"];
    if (value == NSNull.null || [value isKindOfClass:NSDictionary.class]) return value;
    return nil;
}

static NSDictionary *socks(NSString *url) {
    return @{@"proxy": url, @"username": @"", @"password": @""};
}

static BOOL saveState(NSString *path, NSString *value) {
    if (!value) return !unlink(path.fileSystemRepresentation) || errno == ENOENT;
    return [[value stringByAppendingString:@"\n"] writeToFile:path atomically:YES
                                                    encoding:NSUTF8StringEncoding error:NULL];
}

static NSString *reconcile(int fd, NSString *request, NSString *path) {
    BOOL off = [request isEqual:@"off"];
    BOOL status = [request isEqual:@"status"];
    NSError *error = nil;
    NSString *state = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:&error];
    if (error && error.code != NSFileReadNoSuchFileError) return @"STATE ERROR";
    NSArray *saved = [state componentsSeparatedByString:@"\n"];
    BOOL manual = [saved.firstObject isEqual:@"manual"];
    if (off && (!state || manual)) return saveState(path, nil) ? @"OFF" : @"STATE ERROR";

    id current = getSocks(fd);
    if (!current) return @"UNAVAILABLE";
    BOOL empty = current == NSNull.null;
    NSString *url = empty ? nil : current[@"proxy"];
    BOOL owned = [url isKindOfClass:NSString.class] && [url hasPrefix:@"socks5://"] &&
                 [saved containsObject:url] && [current isEqual:socks(url)];
    if (status) {
        if (empty) return @"OFF";
        return owned ? [NSString stringWithFormat:@"ON (%@)", url] : @"MANUAL (preserved)";
    }
    if (off && !owned) return saveState(path, nil) ? @"OFF" : @"STATE ERROR";
    if (!off && !owned && (!empty || (state && ![saved.firstObject isEqual:@"pending"]))) {
        return saveState(path, @"manual") ? @"MANUAL (preserved)" : @"STATE ERROR";
    }

    id expected = off ? NSNull.null : socks(request);
    if (![current isEqual:expected]) {
        // A lost readback must leave both possible endpoints recoverable without saving any credentials.
        NSString *pending = [NSString stringWithFormat:@"pending\n%@\n%@", owned ? url : @"", off ? @"" : request];
        if (!saveState(path, pending)) return @"STATE ERROR";
        if (!sendSocks(fd, socks(off ? @"" : request)) || ![getSocks(fd) isEqual:expected])
            return @"UNCONFIRMED";
    }
    if (!saveState(path, off ? nil : request)) return @"STATE ERROR";
    return off ? @"OFF" : [NSString stringWithFormat:@"ON (%@)", request];
}

static NSString *handle(NSString *request, uid_t uid) {
    if (![request isEqual:@"status"] && ![request isEqual:@"off"]) {
        NSDictionary *network = CFBridgingRelease(SCDynamicStoreCopyValue(NULL, CFSTR("State:/Network/Global/IPv4")));
        NSDictionary *proxies = CFBridgingRelease(SCDynamicStoreCopyProxies(NULL));
        if (![request isEqual:proxyTarget(network, proxies)]) return @"NETWORK MISMATCH";
    }
    int fd = connectRustDesk(uid);
    NSString *result = reconcile(fd, request, stateFile);
    if (fd >= 0) close(fd);
    return result;
}

int main(int argc, const char *argv[]) {
    if (argc != 2 || geteuid() != 0 || atoi(argv[1]) <= 0) return 1;
    uid_t uid = (uid_t)atoi(argv[1]);
    int *sockets;
    size_t count;
    if (launch_activate_socket("Control", &sockets, &count) || count != 1) return 1;
    struct pollfd listener = {.fd = sockets[0], .events = POLLIN};
    free(sockets);
    signal(SIGPIPE, SIG_IGN);
    while (poll(&listener, 1, 1000) > 0 && (listener.revents & POLLIN)) {
        @autoreleasepool {
            int client = accept(listener.fd, NULL, NULL);
            if (client < 0) break;
            alarm(4);
            FILE *input = fdopen(client, "r");
            if (!input) { close(client); continue; }
            char line[128];
            if (ownedBy(client, uid) && fgets(line, sizeof(line), input)) {
                char *newline = strchr(line, '\n');
                if (newline) {
                    *newline = 0;
                    NSString *request = [NSString stringWithUTF8String:line];
                    if (request) dprintf(client, "%s\n", handle(request, uid).UTF8String);
                }
            }
            fclose(input);
            alarm(0);
        }
    }
    return 0;
}
