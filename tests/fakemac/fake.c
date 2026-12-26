// Stands in for macOS, so that vm/main.blood runs on Linux: the few parts of Objective-C, Dispatch and the Virtualization
// framework that it uses, with QEMU as the virtual machine. tests/fakemac.sh builds and uses it.
// It is stricter than macOS where that finds mistakes: a call that macOS would refuse or crash on ends the program.
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/resource.h>
#include <sys/socket.h>
#include <sys/syscall.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
#include <linux/vm_sockets.h>

static void wrong(const char *what) { dprintf(2, "FAKE: %s\n", what); _exit(99); }
#define NEED(ok, what) do { if (!(ok)) wrong(what); } while (0)

// ---- C calls that have other numbers or layouts on macOS
int mac_open(const char *path, int f, ...) {
    va_list a; va_start(a, f); int mode = va_arg(a, int); va_end(a);
    int l = f & 3;
    if (f & 0x200) l |= O_CREAT;
    if (f & 0x400) l |= O_TRUNC;
    if (f & 0x800) l |= O_EXCL;
    if (f & 8) l |= O_APPEND;
    if (f & 0x1000000) l |= O_CLOEXEC;
    return open(path, l, mode);
}
// The caller's block holds a message as macOS lays it out: the port is word 8, and the descriptor the upper half of word 10.
static struct msghdr *linux_message(uint64_t *port, char *control, struct iovec *v, struct msghdr *m) {
    *v = (struct iovec){port, 8};
    *m = (struct msghdr){.msg_iov = v, .msg_iovlen = 1, .msg_control = control, .msg_controllen = CMSG_SPACE(4)};
    return m;
}
ssize_t mac_sendmsg(int fd, uint64_t *b, int flags) {
    char c[CMSG_SPACE(4)] = {0}; struct iovec v; struct msghdr m; linux_message(b + 8, c, &v, &m);
    struct cmsghdr *h = CMSG_FIRSTHDR(&m); int what = b[10] >> 32;
    h->cmsg_len = CMSG_LEN(4); h->cmsg_level = SOL_SOCKET; h->cmsg_type = SCM_RIGHTS; memcpy(CMSG_DATA(h), &what, 4);
    return sendmsg(fd, &m, flags);
}
ssize_t mac_recvmsg(int fd, uint64_t *b, int flags) {
    char c[CMSG_SPACE(4)] = {0}; struct iovec v; struct msghdr m; linux_message(b + 8, c, &v, &m);
    ssize_t n = recvmsg(fd, &m, flags); int what = -1;
    if (n > 0 && CMSG_FIRSTHDR(&m)) memcpy(&what, CMSG_DATA(CMSG_FIRSTHDR(&m)), 4);
    b[10] = ((uint64_t)(uint32_t)what << 32) + 1;
    return n;
}
int mac_bind(int fd, const uint8_t *at, socklen_t n) { uint8_t l[16]; memcpy(l, at, 16); l[0] = at[1]; l[1] = 0; return bind(fd, (void *)l, n); }
ssize_t mac_sendto(int fd, const void *d, size_t n, int f, const uint8_t *at, socklen_t s) { uint8_t l[16]; memcpy(l, at, 16); l[0] = 2; l[1] = 0; return sendto(fd, d, n, f, (void *)l, s); }
ssize_t mac_recvfrom(int fd, void *d, size_t n, int f, uint8_t *at, socklen_t *s) { ssize_t r = recvfrom(fd, d, n, f, (void *)at, s); at[1] = 2; at[0] = 16; return r; }
int mac_setsockopt(int fd, int level, int name, const void *v, socklen_t n) { return setsockopt(fd, level == 0xffff ? SOL_SOCKET : level, name == 0x1001 ? SO_SNDBUF : name, v, n); }
int mac_getrlimit(int what, struct rlimit *r) { return getrlimit(what == 8 ? RLIMIT_NOFILE : what, r); }
int mac_setrlimit(int what, struct rlimit *r) { return setrlimit(what == 8 ? RLIMIT_NOFILE : what, r); }
int sysctlbyname(const char *name, uint64_t *out, size_t *len, void *to, size_t size) {
    *out = !strcmp(name, "hw.memsize") ? 16ull << 30 : !strcmp(name, "hw.logicalcpu") ? 8 : 0;
    return 0;
}
static uint64_t now(clockid_t c) { struct timespec t; clock_gettime(c, &t); return t.tv_sec * 1000000000ull + t.tv_nsec; }
// The file $FAKE_SLEPT says how many seconds this "Mac" has slept so far.
uint64_t mac_clock_gettime_nsec_np(int which) {
    if (which == 8) return now(CLOCK_MONOTONIC);
    char t[32] = {0}; const char *f = getenv("FAKE_SLEPT"); int fd = f ? open(f, O_RDONLY | O_CLOEXEC) : -1;
    if (fd >= 0) { if (read(fd, t, 31) < 0) t[0] = 0; close(fd); }
    return now(CLOCK_REALTIME) + strtoull(t, 0, 10) * 1000000000ull;
}

// ---- Blocks
struct block { void *isa; int flags, reserved; void (*invoke)(void *, void *, void *); struct { unsigned long reserved, size; void (*copy)(void *, void *); void (*dispose)(void *); } *about; };
void *_NSConcreteStackBlock[32], *_NSConcreteMallocBlock[32], *_NSConcreteGlobalBlock[32];
void *_Block_copy(struct block *b) {
    if (b->flags & 1 << 28) return b;
    if (b->flags & 1 << 24) { b->flags += 2; return b; }
    struct block *n = malloc(b->about->size); memcpy(n, b, b->about->size);
    n->flags = (n->flags & ~0xffff) | 1 << 24 | 2;
    if (b->flags & 1 << 25) b->about->copy(n, b);
    return n;
}
void _Block_release(struct block *b) {
    if (b->flags & 1 << 28 || !(b->flags & 1 << 24)) return;
    b->flags -= 2;
    if (b->flags & 0xfffe) return;
    if (b->flags & 1 << 25) b->about->dispose(b);
    free(b);
}

// ---- Dispatch, with everything on the main thread
void *_dispatch_main_q[8], *_dispatch_source_type_read[8], *_dispatch_source_type_proc[8], *_dispatch_source_type_signal[8];
struct source { void **kind; int fd, held, cancelled; void *context; void (*handler)(void *); struct source *next; } *sources;
struct timer { uint64_t when; int wall; void *context; void (*f)(void *); struct block *b; void *arg; int state; struct timer *next; } *timers;
#define WALL (1ull << 63)
uint64_t dispatch_time(uint64_t base, int64_t ns) { NEED(!base, "dispatch_time"); return now(CLOCK_MONOTONIC) + ns; }
uint64_t dispatch_walltime(void *base, int64_t ns) { NEED(!base, "dispatch_walltime"); return (mac_clock_gettime_nsec_np(0) + ns) | WALL; }
// With `state`, the virtual machine changes to it at that time.
static void later(uint64_t when, void (*f)(void *), void *context, struct block *b, void *arg, int state) {
    struct timer **at = &timers, *t = malloc(sizeof *t);
    *t = (struct timer){when & ~WALL, when >> 63, context, f, b, arg, state, 0};
    while (*at) at = &(*at)->next;
    *at = t;
}
void dispatch_after_f(uint64_t when, void *queue, void *context, void (*f)(void *)) { NEED(queue == _dispatch_main_q, "another queue"); later(when, f, context, 0, 0, 0); }
static int bells[65][2];
static void ring(int sig) { if (write(bells[sig][1], "", 1) < 0) return; }
struct source *dispatch_source_create(void **kind, uint64_t handle, uint64_t mask, void *queue) {
    struct source *s = calloc(1, sizeof *s); s->kind = kind; s->held = 1; s->fd = handle;
    if (kind == _dispatch_source_type_signal) { if (pipe2(bells[handle], O_CLOEXEC | O_NONBLOCK)) wrong("pipe"); signal(handle, ring); s->fd = bells[handle][0]; }
    if (kind == _dispatch_source_type_proc) s->fd = syscall(SYS_pidfd_open, handle, 0);
    s->next = sources; return sources = s;
}
void dispatch_set_context(struct source *s, void *c) { s->context = c; }
void dispatch_source_set_event_handler_f(struct source *s, void (*f)(void *)) { s->handler = f; }
void dispatch_resume(struct source *s) { NEED(s->held > 0, "a source was resumed that was not suspended"); s->held--; }
void dispatch_suspend(struct source *s) { s->held++; }
void dispatch_source_cancel(struct source *s) { s->cancelled = 1; }

// ---- The virtual machine
enum { STOPPED, RUNNING, PAUSING, PAUSED, RESUMING };
static struct { char *kernel, *initrd, *line, *disk; uint64_t cpus, memory; int log, cid, state, control; pid_t qemu; void *delegate; } vm;
static char *say(const char *f, ...) { char *s; va_list a; va_start(a, f); if (vasprintf(&s, f, a) < 0) wrong("memory"); va_end(a); return s; }
static void qmp(const char *text) {
    char c, l[4096]; size_t n = 0;
    if (text) dprintf(vm.control, "%s\n", text);
    for (;;) {
        if (read(vm.control, &c, 1) != 1) return;
        if (c != '\n') { if (n < sizeof l - 1) l[n++] = c; continue; }
        l[n] = 0; n = 0;
        if (strstr(l, "\"return\"") || strstr(l, "\"QMP\"")) return;
        if (strstr(l, "\"error\"")) wrong(l);
    }
}
static void boot(void) {
    char *monitor = say("%s/qmp", getenv("FAKE_DIR")); unlink(monitor); vm.cid = atoi(getenv("FAKE_CID"));
    if (!(vm.qemu = fork())) {
        for (int i = 3; i < 256; i++) if (i != vm.log) close(i);
        dup2(vm.log, 1); dup2(vm.log, 2); setpgid(0, 0);
        execlp("qemu-system-aarch64", "qemu-system-aarch64", "-M", "virt,gic-version=3", "-cpu", "max,pauth-impdef=on", "-accel", "tcg,thread=multi", "-smp", say("%d", (int)vm.cpus),
            "-m", say("%lu", vm.memory >> 20), "-nodefaults", "-display", "none", "-no-reboot", "-kernel", vm.kernel, "-initrd", vm.initrd, "-append", say("%s panic=1 capillary.button=3", vm.line),
            "-device", "virtio-serial-pci", "-chardev", "stdio,id=con,signal=off", "-device", "virtconsole,chardev=con", "-device", "virtio-rng-pci", "-device", "virtio-balloon-pci",
            "-device", say("vhost-vsock-pci,guest-cid=%d", vm.cid), "-drive", say("if=none,id=data,file=%s,format=raw,cache=unsafe", vm.disk), "-device", "virtio-blk-pci,drive=data",
            "-netdev", "user,id=net", "-device", "virtio-net-pci,netdev=net,romfile=", "-qmp", say("unix:%s,server=on,wait=off", monitor), NULL);
        _exit(127);
    }
    struct sockaddr_un at = {AF_UNIX}; strncpy(at.sun_path, monitor, 107);
    vm.control = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
    for (int i = 0; connect(vm.control, (void *)&at, sizeof at); i++) { NEED(i < 500, "QEMU does not start"); usleep(20000); }
    qmp(0); qmp("{\"execute\":\"qmp_capabilities\"}"); vm.state = RUNNING;
}

// ---- Objective-C. An object only has what a test needs: a text, a number and a list.
struct object { const char *class; char *text; long n; struct object *list[8]; uint64_t extra[]; };
static struct { const char *sel; void *f; } methods[8];
static struct object *make(const char *class, const char *text) { struct object *o = calloc(1, sizeof *o + 512); o->class = class; o->text = text ? strdup(text) : 0; return o; }
void *mac_objc_getClass(const char *name) { return !strcmp(name, "VZLinuxRosettaDirectoryShare") ? 0 : make("class", name); }
char *mac_sel_registerName(const char *name) { return strdup(name); }
void *mac_objc_allocateClassPair(void *parent, const char *name, size_t extra) { return make("class", name); }
char mac_class_addMethod(void *c, char *sel, void *f, const char *types) { for (int i = 0; i < 8; i++) if (!methods[i].sel) { methods[i].sel = sel; methods[i].f = f; return 1; } return 0; }
void mac_objc_registerClassPair(void *c) {}
void *class_createInstance(void *c, size_t extra) { NEED(extra <= 512, "too much state"); return make("delegate", 0); }
void *object_getIndexedIvars(struct object *o) { return o->extra; }
void *objc_autoreleasePoolPush(void) { return 0; }
void objc_autoreleasePoolPop(void *p) {}
void *objc_retain(void *o) { return o; }
void objc_release(void *o) {}
void *objc_autorelease(void *o) { return o; }
void *objc_retainAutoreleasedReturnValue(void *o) { return o; }
int __objc_personality_v0(void) { return 0; }

static void call(struct block *b, void *x, void *y) { b->invoke(b, x, y); }
// The answer to a call comes later, as on macOS, and takes some time.
static void answer(void *b, void *arg, int ms, int state) { later(now(CLOCK_MONOTONIC) + ms * 1000000ull, 0, 0, _Block_copy(b), arg, state); }
static void *dial(int port) {
    NEED(vm.state == RUNNING, "a connection while the virtual machine does not run");
    int fd = socket(AF_VSOCK, SOCK_STREAM | SOCK_CLOEXEC, 0); struct timeval t = {1, 0};
    setsockopt(fd, AF_VSOCK, SO_VM_SOCKETS_CONNECT_TIMEOUT, &t, sizeof t);
    struct sockaddr_vm at = {.svm_family = AF_VSOCK, .svm_port = port, .svm_cid = vm.cid};
    if (connect(fd, (void *)&at, sizeof at)) { close(fd); return 0; }
    struct object *c = make("connection", 0); c->n = fd; return c;
}

static void *objc_msgSend(struct object *o, const char *sel, void *a, void *b, void *c) {
#define IS(s) (!strcmp(sel, s))
    static struct object *one;
    if (!one) one = make("device", 0);
    if (!o) return 0;
    if (IS("alloc") || IS("new")) return make(o->text, 0);
    if (IS("stringWithUTF8String:")) return make("string", a);
    if (IS("fileURLWithPath:") || IS("URLWithString:")) return a;
    if (IS("UTF8String")) return o->text;
    if (IS("localizedDescription")) return o;
    if (IS("arrayWithObject:")) { o = make("array", 0); o->list[0] = a; return o; }
    if (IS("arrayByAddingObject:")) return o;
    if (IS("firstObject")) return o->list[0];
    if (IS("initWithKernelURL:")) { vm.kernel = ((struct object *)a)->text; return o; }
    if (IS("setInitialRamdiskURL:")) { vm.initrd = ((struct object *)a)->text; return 0; }
    if (IS("setCommandLine:")) { vm.line = ((struct object *)a)->text; return 0; }
    if (IS("initWithURL:readOnly:error:")) { vm.disk = ((struct object *)a)->text; return o; }
    if (IS("initWithFileDescriptor:")) { vm.log = (int)(long)a; return o; }
    if (IS("setCPUCount:")) { vm.cpus = (uint64_t)a; return 0; }
    if (IS("setMemorySize:")) { vm.memory = (uint64_t)a; return 0; }
    if (IS("validateWithError:")) return (void *)1;
    if (IS("setDelegate:")) { vm.delegate = a; return 0; }
    if (IS("fileDescriptor")) return (void *)o->n;
    if (IS("close")) { close(o->n); o->n = -1; return 0; }
    if (IS("socketDevices") || IS("memoryBalloonDevices")) { o = make("array", 0); o->list[0] = one; return o; }
    if (IS("startWithCompletionHandler:")) { NEED(vm.state == STOPPED, "started twice"); boot(); answer(a, 0, 50, 0); return 0; }
    if (IS("connectToPort:completionHandler:")) { void *conn = dial((int)(long)a); struct block *k = _Block_copy(b); later(0, 0, conn ? 0 : make("error", "refused"), k, conn, 0); return 0; }
    if (IS("setTargetVirtualMachineMemorySize:")) {
        uint64_t n = (uint64_t)a; NEED(n % (1 << 20) == 0 && n <= vm.memory && n >= 128 << 20, "a bad size for the balloon");
        qmp(say("{\"execute\":\"balloon\",\"arguments\":{\"value\":%lu}}", n)); return 0;
    }
    if (IS("pauseWithCompletionHandler:")) {
        if (getenv("FAKE_INSOMNIA")) { answer(a, make("error", "not today"), 20, 0); return 0; }
        NEED(vm.state == RUNNING, "a pause while the virtual machine does not run"); qmp("{\"execute\":\"stop\"}"); vm.state = PAUSING; answer(a, 0, 100, PAUSED); return 0;
    }
    if (IS("resumeWithCompletionHandler:")) { NEED(vm.state == PAUSED, "a resume while the virtual machine is not paused"); vm.state = RESUMING; qmp("{\"execute\":\"cont\"}"); answer(a, 0, 100, RUNNING); return 0; }
    if (IS("requestStopWithError:")) { NEED(vm.state == RUNNING, "a stop request while the virtual machine does not run"); qmp("{\"execute\":\"system_powerdown\"}"); return (void *)1; }
    if (IS("stopWithCompletionHandler:")) { kill(vm.qemu, 9); answer(a, 0, 10, 0); return 0; }
    if (!strncmp(sel, "set", 3) || !strncmp(sel, "init", 4)) return o;
    return wrong(sel), NULL;
}

#include "messages.h"

void CFRunLoopRun(void) {
    int guest = syscall(SYS_pidfd_open, vm.qemu, 0); NEED(guest >= 0, "QEMU has ended: see console.log");
    for (;;) {
        struct pollfd p[64] = {{guest, POLLIN, 0}}; struct source *who[64]; int n = 1; int64_t wait = -1;
        for (struct source *s = sources; s; s = s->next) if (!s->held && !s->cancelled) { who[n] = s; p[n++] = (struct pollfd){s->fd, POLLIN, 0}; }
        for (struct timer *t = timers; t; t = t->next) {
            // A clock that jumps does not end a poll, so this looks again soon.
            int64_t left = (int64_t)(t->when - (t->wall ? mac_clock_gettime_nsec_np(0) : now(CLOCK_MONOTONIC))) / 1000000 + 1;
            if (t->when == 0 || left < 0) left = 0;
            if (t->wall && left > 200) left = 200;
            if (wait < 0 || left < wait) wait = left;
        }
        if (poll(p, n, wait) < 0) continue;
        if (p[0].revents) {
            for (int i = 0; i < 8; i++) if (methods[i].sel && !strcmp(methods[i].sel, "guestDidStopVirtualMachine:")) ((void (*)(void *, char *, void *))methods[i].f)(vm.delegate, "", (void *)&vm);
            wrong("nobody listens for the end of the virtual machine");
        }
        // One thing at a time, because each of them can change what is there. A source fires again while it has data.
        struct timer **at = &timers, *t;
        for (; (t = *at); at = &t->next) if (t->when <= (t->wall ? mac_clock_gettime_nsec_np(0) : now(CLOCK_MONOTONIC))) break;
        if (t) {
            *at = t->next;
            if (t->b) {
                if (t->state) vm.state = t->state;
                call(t->b, t->arg, t->context); _Block_release(t->b);
            } else t->f(t->context);
            free(t); continue;
        }
        for (int i = 1; i < n; i++) if (p[i].revents && !(p[i].revents & POLLNVAL)) {
            char c; if (who[i]->kind == _dispatch_source_type_signal && read(who[i]->fd, &c, 1) < 0) continue;
            who[i]->handler(who[i]->context); break;
        }
    }
}
