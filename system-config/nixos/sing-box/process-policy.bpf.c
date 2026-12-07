#include <linux/bpf.h>
#include <linux/errno.h>
#include <asm/socket.h>
#include <bpf/bpf_helpers.h>
#include <bpf/bpf_core_read.h>
#include <bpf/bpf_tracing.h>

#pragma clang attribute push(__attribute__((preserve_access_index)), apply_to = record)
struct qstr { const unsigned char *name; };
struct dentry { struct qstr d_name; };
struct path { struct dentry *dentry; };
struct file { struct path f_path; };
struct mm_struct { struct file *exe_file; unsigned long arg_start; unsigned long arg_end; };
struct task_struct { struct mm_struct *mm; };
struct sock_common { unsigned short skc_family; };
struct sock { struct sock_common __sk_common; unsigned int sk_mark; };
struct socket { struct sock *sk; };
#pragma clang attribute pop

#define DIRECT_MARK 0x01450000
#define ROUTER_MARK_MASK 0xFFFF0000
enum { INET_FAMILY = 2, INET6_FAMILY = 10 };

struct executable_name {
    char basename[256];
};

struct {
    __uint(type, BPF_MAP_TYPE_HASH);
    __uint(max_entries, 1024);
    __type(key, struct executable_name);
    __type(value, int);
} executable_marks SEC(".maps");

struct {
    __uint(type, BPF_MAP_TYPE_TASK_STORAGE);
    __uint(map_flags, BPF_F_NO_PREALLOC);
    __type(key, int);
    __type(value, int);
} policies SEC(".maps");

// The 512-byte BPF stack cannot hold both buffers, so they live in task storage: per task, so two
// execs on one CPU never share them. The storage is zeroed on creation and deleted after each use.
struct scratch {
    char arg[256];
    struct executable_name name;
};

struct {
    __uint(type, BPF_MAP_TYPE_TASK_STORAGE);
    __uint(map_flags, BPF_F_NO_PREALLOC);
    __type(key, int);
    __type(value, struct scratch);
} scratch_buffer SEC(".maps");

static __always_inline int explicit_policy(struct task_struct *task)
{
    struct executable_name name = {};
    const unsigned char *basename = BPF_CORE_READ(task, mm, exe_file, f_path.dentry, d_name.name);
    if (bpf_probe_read_kernel_str(name.basename, sizeof(name.basename), basename) < 0)
        return 0;
    int *mark = bpf_map_lookup_elem(&executable_marks, &name);
    return mark ? *mark : 0;
}

// A script runs as "interpreter script": the first argument after argv[0] that is not an option names it.
// shortcut: only argv[1..3] and names under 255 bytes, so "python3 -u -X dev x.py" is missed; widen if needed.
static __always_inline int match_arguments(struct task_struct *task, struct scratch *scratch)
{
    unsigned long position = BPF_CORE_READ(task, mm, arg_start);
    unsigned long end = BPF_CORE_READ(task, mm, arg_end);
    for (int index = 0; index < 4; index++) {
        if (position >= end)
            return 0;
        long length = bpf_probe_read_user_str(scratch->arg, sizeof(scratch->arg), (void *)position);
        if (length <= 0 || length >= sizeof(scratch->arg))
            return 0;
        position += length;
        if (index == 0 || scratch->arg[0] == '-')
            continue;
        unsigned int start = 0;
        for (int i = 0; i < 255; i++) {
            int at = (int)length - 2 - i;
            if (at < 0)
                break;
            if (scratch->arg[at & 255] == '/') {
                start = at + 1;
                break;
            }
        }
        bpf_probe_read_kernel_str(scratch->name.basename, sizeof(scratch->name.basename),
                                  &scratch->arg[start & 255]);
        int *mark = bpf_map_lookup_elem(&executable_marks, &scratch->name);
        return mark ? *mark : 0;
    }
    return 0;
}

static __always_inline int argument_policy(struct task_struct *task)
{
    struct scratch *scratch =
        bpf_task_storage_get(&scratch_buffer, task, 0, BPF_LOCAL_STORAGE_GET_F_CREATE);
    if (!scratch)
        return 0;
    int mark = match_arguments(task, scratch);
    bpf_task_storage_delete(&scratch_buffer, task);
    return mark;
}

SEC("tp_btf/sched_process_fork")
int BPF_PROG(on_fork, struct task_struct *parent, struct task_struct *child)
{
    int *policy = bpf_task_storage_get(&policies, parent, 0, 0);
    if (policy)
        bpf_task_storage_get(&policies, child, policy, BPF_LOCAL_STORAGE_GET_F_CREATE);
    else if ((bpf_get_current_pid_tgid() >> 32) == 1) {
        int direct = DIRECT_MARK;
        bpf_task_storage_get(&policies, child, &direct, BPF_LOCAL_STORAGE_GET_F_CREATE);
    }
    return 0;
}

SEC("tp_btf/sched_process_exec")
int BPF_PROG(on_exec, struct task_struct *task)
{
    int mark = explicit_policy(task);
    if (!mark) {
        // An argument only claims a process that has no tunnel yet, so a routed process is never moved by it.
        int *current = bpf_task_storage_get(&policies, task, 0, 0);
        if (!current || *current == DIRECT_MARK)
            mark = argument_policy(task);
    }
    if (mark) {
        int *policy = bpf_task_storage_get(&policies, task, &mark, BPF_LOCAL_STORAGE_GET_F_CREATE);
        if (policy)
            *policy = mark;
    }
    return 0;
}

static __always_inline int route_socket(void *ctx)
{
    struct task_struct *task = bpf_get_current_task_btf();
    int *policy = bpf_task_storage_get(&policies, task, 0, 0);
    if (!policy)
        return 1;
    int mark = *policy;
    if (mark == DIRECT_MARK) {
        int actual = 0;
        if (bpf_getsockopt(ctx, SOL_SOCKET, SO_MARK, &actual, sizeof(actual)) != 0)
            return 0;
        if (actual && (actual & ROUTER_MARK_MASK) != DIRECT_MARK)
            return 1;
    }
    return bpf_setsockopt(ctx, SOL_SOCKET, SO_MARK, &mark, sizeof(mark)) == 0;
}

SEC("cgroup/sock_create")
int socket_created(struct bpf_sock *sock)
{
    struct task_struct *task = bpf_get_current_task_btf();
    int *policy = bpf_task_storage_get(&policies, task, 0, 0);
    if (policy)
        sock->mark = *policy;
    return 1;
}

SEC("cgroup/connect4") int connect4(void *ctx) { return route_socket(ctx); }
SEC("cgroup/connect6") int connect6(void *ctx) { return route_socket(ctx); }
static __always_inline int check_datagram_policy(void *ctx)
{
    struct task_struct *task = bpf_get_current_task_btf();
    int *policy = bpf_task_storage_get(&policies, task, 0, 0);
    int expected = policy ? *policy : 0;
    int actual = 0;
    if (bpf_getsockopt(ctx, SOL_SOCKET, SO_MARK, &actual, sizeof(actual)) != 0)
        return 0;
    if ((expected == 0 || expected == DIRECT_MARK) && actual &&
        (actual & ROUTER_MARK_MASK) != DIRECT_MARK)
        return 1;
    return actual == expected;
}

SEC("cgroup/sendmsg4") int sendmsg4(void *ctx) { return check_datagram_policy(ctx); }
SEC("cgroup/sendmsg6") int sendmsg6(void *ctx) { return check_datagram_policy(ctx); }

SEC("lsm/socket_sendmsg")
int BPF_PROG(guard_inherited_socket, struct socket *socket, void *message, int size, int ret)
{
    if (ret)
        return ret;
    struct task_struct *task = bpf_get_current_task_btf();
    int *policy = bpf_task_storage_get(&policies, task, 0, 0);
    if (!policy || *policy == DIRECT_MARK)
        return 0;
    struct sock *sock = BPF_CORE_READ(socket, sk);
    unsigned short family = BPF_CORE_READ(sock, __sk_common.skc_family);
    if (family != INET_FAMILY && family != INET6_FAMILY)
        return 0;
    return BPF_CORE_READ(sock, sk_mark) == *policy ? 0 : -EPERM;
}

char bpf_license[] SEC("license") = "GPL";
