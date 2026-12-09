#ifndef CONNTRACE_H
#define CONNTRACE_H

#define KIND_TCP 1
#define KIND_UDP 2
#define PARENTS 3
#define NAME_BYTES 256
#define PATH_BYTES 4096

struct pidns {
    __u64 dev;
    __u64 ino;
};

/* path holds the executable's dentry names, leaf first, each NUL terminated.
 * The walk ends at the root of the executable's filesystem, which is not the
 * root of the mount tree for anything outside the root filesystem. */
struct event {
    __u32 pid;
    __u32 uid;
    __u32 fs_dev;
    __u16 kind;
    __u16 family;
    __u16 dport;
    __u16 sport;
    __u16 rooted;
    __u16 path_len;
    __u8 daddr[16];
    __u8 saddr[16];
    char comm[16];
    char parents[PARENTS][16];
    char fs_type[16];
    char path[PATH_BYTES];
};

#endif
