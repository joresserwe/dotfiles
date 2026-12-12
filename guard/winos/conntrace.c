#include <arpa/inet.h>
#include <errno.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#include <bpf/bpf.h>
#include <bpf/libbpf.h>
#include <linux/types.h>

#include "conntrace.h"

#define LOG_LIMIT (32L * 1024 * 1024)

static volatile sig_atomic_t stopping;
static const char *log_path;
static FILE *out;

static void stop(int signal_number)
{
    (void)signal_number;
    stopping = 1;
}

static int quiet(enum libbpf_print_level level, const char *format, va_list args)
{
    if (level == LIBBPF_DEBUG || level == LIBBPF_INFO)
        return 0;
    return vfprintf(stderr, format, args);
}

static void clean(char *text)
{
    for (; *text; text++)
        if ((unsigned char)*text < 0x20 || *text == 0x7f)
            *text = '?';
}

static void address(const struct event *e, const __u8 *raw, char *text, size_t size)
{
    static const __u8 mapped[12] = {0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff};

    if (e->family == AF_INET)
        inet_ntop(AF_INET, raw, text, size);
    else if (!memcmp(raw, mapped, sizeof(mapped)))
        inet_ntop(AF_INET, raw + 12, text, size);
    else
        inet_ntop(AF_INET6, raw, text, size);
}

static int handle(void *context, void *data, size_t size)
{
    const struct event *e = data;
    char dst[INET6_ADDRSTRLEN] = "", src[INET6_ADDRSTRLEN] = "";
    char comm[17] = "", fs_type[17] = "", parents[PARENTS][17] = {{0}};
    char path[PATH_BYTES + 64];
    const char *names[64];
    struct timespec now;
    size_t used = 0, offset = 0;
    int count = 0, i;

    (void)context;
    if (size < sizeof(*e) || e->path_len > PATH_BYTES)
        return 0;
    address(e, e->daddr, dst, sizeof(dst));
    address(e, e->saddr, src, sizeof(src));
    memcpy(comm, e->comm, 16);
    memcpy(fs_type, e->fs_type, 16);
    clean(comm);
    clean(fs_type);
    for (i = 0; i < PARENTS; i++) {
        memcpy(parents[i], e->parents[i], 16);
        clean(parents[i]);
    }

    while (offset < e->path_len && count < 64) {
        size_t length = strnlen(e->path + offset, e->path_len - offset);

        names[count++] = e->path + offset;
        offset += length + 1;
    }
    path[0] = 0;
    if (count && !e->rooted)
        used = snprintf(path, sizeof(path), "?");
    for (i = count - 1; i >= 0; i--)
        used += snprintf(path + used, sizeof(path) - used, "/%.*s", NAME_BYTES, names[i]);
    if (!count)
        snprintf(path, sizeof(path), "-");
    clean(path);

    clock_gettime(CLOCK_REALTIME, &now);
    fprintf(out, "%lld.%03ld\t%s\t%u\t%u\t%s\t%s\t%u\t%s\t%u\t%s<%s<%s\t%u\t%s\t%s\n",
            (long long)now.tv_sec, now.tv_nsec / 1000000, e->kind == KIND_TCP ? "tcp" : "udp",
            e->pid, e->uid, comm, dst, e->dport, src, e->sport,
            parents[0], parents[1], parents[2], e->fs_dev, fs_type, path);
    return 0;
}

static int reopen(void)
{
    struct stat status;

    if (!log_path) {
        out = stdout;
        return 0;
    }
    if (out)
        fclose(out);
    if (!stat(log_path, &status) && status.st_size >= LOG_LIMIT) {
        char rotated[4096];

        snprintf(rotated, sizeof(rotated), "%s.1", log_path);
        rename(log_path, rotated);
    }
    out = fopen(log_path, "a");
    return out ? 0 : -1;
}

int main(int argc, char **argv)
{
    struct bpf_object *object;
    struct bpf_program *program;
    struct ring_buffer *ring = NULL;
    struct sigaction action = {0};
    struct pidns ns;
    struct stat status;
    __u32 zero = 0;
    int result = 1;

    if (argc < 2 || argc > 3) {
        fprintf(stderr, "Usage: %s PROGRAM.bpf.o [LOG]\n", argv[0]);
        return 2;
    }
    log_path = argc == 3 ? argv[2] : NULL;
    if (reopen()) {
        perror(log_path);
        return 1;
    }
    if (stat("/proc/self/ns/pid", &status)) {
        perror("/proc/self/ns/pid");
        return 1;
    }
    ns.dev = status.st_dev;
    ns.ino = status.st_ino;

    libbpf_set_print(quiet);
    object = bpf_object__open_file(argv[1], NULL);
    if (!object || bpf_object__load(object)) {
        fprintf(stderr, "could not load %s: %s\n", argv[1], strerror(errno));
        return 1;
    }
    if (bpf_map_update_elem(bpf_object__find_map_fd_by_name(object, "config"), &zero, &ns, BPF_ANY)) {
        perror("config");
        goto done;
    }
    bpf_object__for_each_program(program, object) {
        if (!bpf_program__attach(program)) {
            fprintf(stderr, "could not attach %s: %s\n", bpf_program__name(program), strerror(errno));
            goto done;
        }
    }
    ring = ring_buffer__new(bpf_object__find_map_fd_by_name(object, "events"), handle, NULL, NULL);
    if (!ring) {
        perror("ring buffer");
        goto done;
    }

    action.sa_handler = stop;
    sigemptyset(&action.sa_mask);
    sigaction(SIGTERM, &action, NULL);
    sigaction(SIGINT, &action, NULL);
    while (!stopping) {
        int polled = ring_buffer__poll(ring, -1);

        if (polled < 0 && polled != -EINTR) {
            fprintf(stderr, "ring buffer: %s\n", strerror(-polled));
            goto done;
        }
        if (polled > 0) {
            fflush(out);
            if (log_path && ftell(out) >= LOG_LIMIT && reopen()) {
                perror(log_path);
                goto done;
            }
        }
    }
    result = 0;

done:
    ring_buffer__free(ring);
    bpf_object__close(object);
    return result;
}
