#include <linux/bpf.h>
#include <linux/types.h>
#include <bpf/bpf_helpers.h>
#include <bpf/bpf_core_read.h>
#include <bpf/bpf_endian.h>

#include "conntrace.h"

#define AF_INET 2
#define AF_INET6 10
#define REPEAT_NS 60000000000ULL

#pragma clang attribute push(__attribute__((preserve_access_index)), apply_to = record)
struct pt_regs {
    unsigned long di;
    unsigned long si;
};
struct in6_addr {
    union {
        __u8 u6_addr8[16];
    } in6_u;
};
struct sock_common {
    __be32 skc_daddr;
    __be32 skc_rcv_saddr;
    __be16 skc_dport;
    __u16 skc_num;
    unsigned short skc_family;
    struct in6_addr skc_v6_daddr;
    struct in6_addr skc_v6_rcv_saddr;
};
struct sock {
    struct sock_common __sk_common;
};
struct msghdr {
    void *msg_name;
    int msg_namelen;
};
struct qstr {
    const unsigned char *name;
};
struct file_system_type {
    const char *name;
};
struct super_block {
    __u32 s_dev;
    struct file_system_type *s_type;
};
struct dentry {
    struct dentry *d_parent;
    struct qstr d_name;
    struct super_block *d_sb;
};
struct path {
    struct dentry *dentry;
};
struct file {
    struct path f_path;
};
struct mm_struct {
    struct file *exe_file;
};
struct task_struct {
    struct mm_struct *mm;
    struct task_struct *real_parent;
    char comm[16];
};
#pragma clang attribute pop

struct flow {
    __u64 sock;
    __u32 pid;
    __u16 port;
    __u16 family;
    __u8 addr[16];
};

struct {
    __uint(type, BPF_MAP_TYPE_RINGBUF);
    __uint(max_entries, 1 << 20);
} events SEC(".maps");

struct {
    __uint(type, BPF_MAP_TYPE_ARRAY);
    __uint(max_entries, 1);
    __type(key, __u32);
    __type(value, struct pidns);
} config SEC(".maps");

struct {
    __uint(type, BPF_MAP_TYPE_LRU_HASH);
    __uint(max_entries, 8192);
    __type(key, struct flow);
    __type(value, __u64);
} seen SEC(".maps");

static __always_inline int own_pid(__u32 *pid)
{
    struct bpf_pidns_info info = {};
    __u32 zero = 0;
    struct pidns *ns = bpf_map_lookup_elem(&config, &zero);

    if (!ns || bpf_get_ns_current_pid_tgid(ns->dev, ns->ino, &info, sizeof(info)))
        return 0;
    *pid = info.tgid;
    return 1;
}

static __always_inline void describe(struct event *e, __u32 pid)
{
    struct task_struct *task = (struct task_struct *)bpf_get_current_task();
    struct task_struct *parent = task;
    struct dentry *dentry, *up;
    struct super_block *sb;
    __u32 offset = 0;
    long copied;
    int i;

    e->pid = pid;
    e->uid = (__u32)bpf_get_current_uid_gid();
    bpf_get_current_comm(e->comm, sizeof(e->comm));
    for (i = 0; i < PARENTS; i++) {
        parent = BPF_CORE_READ(parent, real_parent);
        e->parents[i][0] = 0;
        if (parent)
            BPF_CORE_READ_STR_INTO(&e->parents[i], parent, comm);
    }

    e->rooted = 0;
    e->fs_dev = 0;
    e->fs_type[0] = 0;
    dentry = BPF_CORE_READ(task, mm, exe_file, f_path.dentry);
    sb = BPF_CORE_READ(dentry, d_sb);
    if (sb) {
        e->fs_dev = BPF_CORE_READ(sb, s_dev);
        bpf_probe_read_kernel_str(e->fs_type, sizeof(e->fs_type), BPF_CORE_READ(sb, s_type, name));
    }
    for (i = 0; i < 32 && dentry; i++) {
        if (offset > PATH_BYTES - NAME_BYTES)
            break;
        copied = bpf_probe_read_kernel_str(&e->path[offset], NAME_BYTES, BPF_CORE_READ(dentry, d_name.name));
        if (copied <= 0)
            break;
        up = BPF_CORE_READ(dentry, d_parent);
        if (up == dentry) {
            e->rooted = 1;
            break;
        }
        offset += copied;
        dentry = up;
    }
    e->path_len = offset;
}

SEC("kprobe/tcp_connect")
int trace_tcp_connect(struct pt_regs *ctx)
{
    struct sock *sk = (struct sock *)BPF_CORE_READ(ctx, di);
    struct event *e;
    __u16 family;
    __u32 pid;

    if (!own_pid(&pid))
        return 0;
    family = BPF_CORE_READ(sk, __sk_common.skc_family);
    if (family != AF_INET && family != AF_INET6)
        return 0;
    e = bpf_ringbuf_reserve(&events, sizeof(*e), 0);
    if (!e)
        return 0;
    e->kind = KIND_TCP;
    e->family = family;
    e->dport = bpf_ntohs(BPF_CORE_READ(sk, __sk_common.skc_dport));
    e->sport = BPF_CORE_READ(sk, __sk_common.skc_num);
    __builtin_memset(e->daddr, 0, sizeof(e->daddr));
    __builtin_memset(e->saddr, 0, sizeof(e->saddr));
    if (family == AF_INET) {
        BPF_CORE_READ_INTO((__be32 *)e->daddr, sk, __sk_common.skc_daddr);
        BPF_CORE_READ_INTO((__be32 *)e->saddr, sk, __sk_common.skc_rcv_saddr);
    } else {
        BPF_CORE_READ_INTO(&e->daddr, sk, __sk_common.skc_v6_daddr.in6_u.u6_addr8);
        BPF_CORE_READ_INTO(&e->saddr, sk, __sk_common.skc_v6_rcv_saddr.in6_u.u6_addr8);
    }
    describe(e, pid);
    bpf_ringbuf_submit(e, 0);
    return 0;
}

static __always_inline int udp_send(struct pt_regs *ctx)
{
    struct sock *sk = (struct sock *)BPF_CORE_READ(ctx, di);
    struct msghdr *msg = (struct msghdr *)BPF_CORE_READ(ctx, si);
    struct flow flow = {};
    struct event *e;
    __u8 name[28] = {};
    void *target;
    __u64 now, *last;
    __u32 pid;
    int length;

    if (!own_pid(&pid))
        return 0;
    target = BPF_CORE_READ(msg, msg_name);
    length = BPF_CORE_READ(msg, msg_namelen);
    if (target && length >= 16) {
        if (length > (int)sizeof(name))
            length = sizeof(name);
        if (bpf_probe_read_kernel(name, length & 31, target))
            return 0;
        flow.family = name[0] | name[1] << 8;
        flow.port = name[2] << 8 | name[3];
        if (flow.family == AF_INET)
            __builtin_memcpy(flow.addr, name + 4, 4);
        else if (length >= 24)
            __builtin_memcpy(flow.addr, name + 8, 16);
    } else {
        flow.family = BPF_CORE_READ(sk, __sk_common.skc_family);
        flow.port = bpf_ntohs(BPF_CORE_READ(sk, __sk_common.skc_dport));
        if (flow.family == AF_INET)
            BPF_CORE_READ_INTO((__be32 *)flow.addr, sk, __sk_common.skc_daddr);
        else
            BPF_CORE_READ_INTO(&flow.addr, sk, __sk_common.skc_v6_daddr.in6_u.u6_addr8);
    }
    if (flow.family != AF_INET && flow.family != AF_INET6)
        return 0;

    if (flow.port != 53) {
        flow.sock = (__u64)sk;
        flow.pid = pid;
        now = bpf_ktime_get_ns();
        last = bpf_map_lookup_elem(&seen, &flow);
        if (last && now - *last < REPEAT_NS)
            return 0;
        bpf_map_update_elem(&seen, &flow, &now, BPF_ANY);
    }

    e = bpf_ringbuf_reserve(&events, sizeof(*e), 0);
    if (!e)
        return 0;
    e->kind = KIND_UDP;
    e->family = flow.family;
    e->dport = flow.port;
    e->sport = BPF_CORE_READ(sk, __sk_common.skc_num);
    __builtin_memcpy(e->daddr, flow.addr, sizeof(e->daddr));
    __builtin_memset(e->saddr, 0, sizeof(e->saddr));
    describe(e, pid);
    bpf_ringbuf_submit(e, 0);
    return 0;
}

SEC("kprobe/udp_sendmsg")
int trace_udp_sendmsg(struct pt_regs *ctx)
{
    return udp_send(ctx);
}

SEC("kprobe/udpv6_sendmsg")
int trace_udpv6_sendmsg(struct pt_regs *ctx)
{
    return udp_send(ctx);
}

char LICENSE[] SEC("license") = "GPL";
