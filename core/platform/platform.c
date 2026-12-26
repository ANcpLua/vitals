/* System calls behind vitals_platform.h. Sealed. */
#ifdef __linux__
#define _GNU_SOURCE
#endif
#include "vitals_platform.h"

#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#ifdef __APPLE__
#include <errno.h>
#include <fcntl.h>
#include <libproc.h>
#include <mach/mach_time.h>
#include <sys/event.h>
#include <sys/proc_info.h>
#include <sys/resource.h>
#include <sys/sysctl.h>

/* CLOCK_UPTIME_RAW stands still while the Mac sleeps, so sleep fills no purse. */
uint64_t vp_now_us(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000; }

void vp_nap(uint64_t us) {
    static int queue = -1;
    if (us <= 100000 && queue < 0) queue = kqueue();
    if (us <= 100000 && queue >= 0) {
        struct kevent timer, rang;
        EV_SET(&timer, 1, EVFILT_TIMER, EV_ADD | EV_ONESHOT, NOTE_USECONDS | NOTE_CRITICAL, (intptr_t)us, NULL);
        const struct timespec most = {.tv_sec = 1};
        if (kevent(queue, &timer, 1, &rang, 1, &most) >= 0) return;
        if (errno == EINTR) return;
    }
    nanosleep(&(struct timespec){.tv_sec = (time_t)(us / 1000000), .tv_nsec = (long)(us % 1000000) * 1000}, NULL);
}

/* proc_pid_rusage counts in Mach ticks, which are not nanoseconds on Apple silicon. */
static int64_t ticks_us(uint64_t ticks) {
    static mach_timebase_info_data_t base;
    if (base.denom == 0) mach_timebase_info(&base);
    return (int64_t)((double)ticks * base.numer / base.denom / 1000.0);
}

bool vp_read(pid_t pid, vp_usage *out) {
    struct rusage_info_v4 use;
    struct proc_bsdinfo info;
    if (proc_pid_rusage(pid, RUSAGE_INFO_V4, (rusage_info_t *)&use) != 0) return false;
    /* 1: also one that has ended and that nobody has waited for */
    if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 1, &info, sizeof info) != (int)sizeof info) return false;
    *out = (vp_usage){
        .started = use.ri_proc_start_abstime,
        .started_us = (uint64_t)ticks_us(use.ri_proc_start_abstime),
        .parent = (pid_t)info.pbi_ppid,
        .cpu_us = ticks_us(use.ri_user_time + use.ri_system_time),
        .reaped_us = ticks_us(use.ri_child_user_time + use.ri_child_system_time),
        .ram = (int64_t)use.ri_phys_footprint,
        .ended = use.ri_proc_exit_abstime != 0,
    };
    return true;
}

static int listed(uint32_t type, uint32_t which, pid_t *out) {
    const int bytes = proc_listpids(type, which, out, VP_MAX_PIDS * (int)sizeof(pid_t));
    return bytes <= 0 ? 0 : bytes / (int)sizeof(pid_t);
}

int vp_all(pid_t *out) { return listed(PROC_ALL_PIDS, 0, out); }
static int children_of(pid_t parent, pid_t *out) { return listed(PROC_PPID_ONLY, (uint32_t)parent, out); }
static int group_of(pid_t group, pid_t *out) { return listed(PROC_PGRP_ONLY, (uint32_t)group, out); }
bool vp_path(pid_t pid, char *out, uint32_t size) { return proc_pidpath(pid, out, size) > 0; }

/* The system answers with the number of arguments, the path of the program, some zeros, and then the
 * arguments, each with a zero at its end. */
bool vp_argument(pid_t pid, char *out, uint32_t size) {
    int name[] = {CTL_KERN, KERN_PROCARGS2, (int)pid}, count = 0;
    size_t length = 1 << 20;
    char *all = malloc(length);
    const bool read = all && sysctl(name, 3, all, &length, NULL, 0) == 0 && length > sizeof count;
    if (read) {
        memcpy(&count, all, sizeof count);
        const char *at = all + sizeof count, *const end = all + length;
        while (at < end && *at) at++;       /* the path */
        while (at < end && !*at) at++;
        while (at < end && *at) at++;       /* the program's own name */
        at++;
        snprintf(out, size, "%.*s", count > 1 && at < end ? (int)(end - at) : 0, at < end ? at : "");
    }
    free(all);
    return read;
}

int vp_watcher(void) {
    const int queue = kqueue();
    if (queue >= 0) fcntl(queue, F_SETFD, FD_CLOEXEC);
    return queue;
}

static bool watch_one(int watcher, const char *path, int who) {
    const int file = open(path, O_EVTONLY | O_CLOEXEC);
    if (file < 0) return false;
    struct kevent wanted;
    EV_SET(&wanted, file, EVFILT_VNODE, EV_ADD | EV_ONESHOT,
           NOTE_WRITE | NOTE_EXTEND | NOTE_DELETE | NOTE_RENAME | NOTE_REVOKE, 0, (void *)(intptr_t)who);
    if (kevent(watcher, &wanted, 1, NULL, 0, NULL) == 0) return true;
    close(file);
    return false;
}

int vp_changed(int watcher) {
    struct kevent event;
    const struct timespec now = {0, 0};
    if (kevent(watcher, NULL, 0, &event, 1, &now) != 1) return -1;
    close((int)event.ident);
    return (int)(intptr_t)event.udata;
}

#else
#include <dirent.h>
#include <sys/inotify.h>

/* Linux only runs the tests, so one table for all watchers will do. */
static struct { int number, who; } watched[4096];

int vp_watcher(void) { return inotify_init1(IN_CLOEXEC | IN_NONBLOCK); }

static bool watch_one(int watcher, const char *path, int who) {
    const int number = inotify_add_watch(watcher, path, IN_MODIFY | IN_CREATE | IN_DELETE | IN_MOVE | IN_MOVE_SELF | IN_DELETE_SELF);
    if (number < 0) return false;
    watched[number % 4096].number = number;
    watched[number % 4096].who = who;
    return true;
}

int vp_changed(int watcher) {
    static _Alignas(struct inotify_event) char buffer[4096];
    static ssize_t have, at;
    for (;;) {
        if (at >= have) {
            have = read(watcher, buffer, sizeof buffer);
            at = 0;
            if (have <= 0) { have = 0; return -1; }
        }
        const struct inotify_event *event = (const struct inotify_event *)(const void *)(buffer + at);
        at += (ssize_t)(sizeof *event + event->len);
        if ((event->mask & IN_IGNORED) || watched[event->wd % 4096].number != event->wd) continue;
        /* Once each, but not with IN_ONESHOT: that takes the watch away a little after the event has come, and then
         * takes away the next one as well, if somebody was quick to ask for it. */
        watched[event->wd % 4096].number = -1;
        inotify_rm_watch(watcher, event->wd);
        return watched[event->wd % 4096].who;
    }
}

uint64_t vp_now_us(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (uint64_t)t.tv_sec * 1000000u + (uint64_t)t.tv_nsec / 1000u;
}

void vp_nap(uint64_t us) {
    nanosleep(&(struct timespec){.tv_sec = (time_t)(us / 1000000), .tv_nsec = (long)(us % 1000000) * 1000}, NULL);
}

bool vp_read(pid_t pid, vp_usage *out) {
    char name[64], line[1024];
    snprintf(name, sizeof name, "/proc/%d/stat", (int)pid);
    FILE *file = fopen(name, "r");
    if (!file) return false;
    const size_t got = fread(line, 1, sizeof line - 1, file);
    fclose(file);
    line[got] = 0;
    const char *rest = strrchr(line, ')');   /* the name in brackets may hold spaces */
    char state;
    int parent;
    unsigned long user, sys, started;
    long child_user, child_sys, pages;
    if (!rest || sscanf(rest + 1, " %c %d %*d %*d %*d %*d %*u %*u %*u %*u %*u %lu %lu %ld %ld %*d %*d %*d %*d %lu %*u %ld",
                        &state, &parent, &user, &sys, &child_user, &child_sys, &started, &pages) != 8) return false;
    const int64_t tick = 1000000 / sysconf(_SC_CLK_TCK);
    /* That clock also runs while the machine sleeps, the other does not. */
    struct timespec awake, all;
    clock_gettime(CLOCK_MONOTONIC, &awake);
    clock_gettime(CLOCK_BOOTTIME, &all);
    const int64_t slept = (int64_t)(all.tv_sec - awake.tv_sec) * 1000000 + (all.tv_nsec - awake.tv_nsec) / 1000;
    *out = (vp_usage){.started = started, .started_us = (uint64_t)((int64_t)started * tick - slept), .parent = parent, .cpu_us = (int64_t)(user + sys) * tick,
                      .reaped_us = (child_user + child_sys) * tick, .ram = pages * sysconf(_SC_PAGESIZE), .ended = state == 'Z'};
    return state != 'X';
}

int vp_all(pid_t *out) {
    DIR *dir = opendir("/proc");
    if (!dir) return 0;
    int count = 0;
    for (struct dirent *e; count < VP_MAX_PIDS && (e = readdir(dir));) {
        const int pid = atoi(e->d_name);
        if (pid > 0) out[count++] = pid;
    }
    closedir(dir);
    return count;
}

static int children_of(pid_t parent, pid_t *out) {
    char name[64];
    snprintf(name, sizeof name, "/proc/%d/task", (int)parent);
    DIR *dir = opendir(name);
    if (!dir) return 0;
    int count = 0;
    for (struct dirent *e; (e = readdir(dir));) {
        char list[384];
        snprintf(list, sizeof list, "%s/%s/children", name, e->d_name);
        FILE *file = e->d_name[0] == '.' ? NULL : fopen(list, "r");
        if (!file) continue;
        for (int pid; count < VP_MAX_PIDS && fscanf(file, "%d", &pid) == 1;) out[count++] = pid;
        fclose(file);
    }
    closedir(dir);
    return count;
}

static int group_of(pid_t group, pid_t *out) {
    const int all = vp_all(out);
    int count = 0;
    for (int i = 0; i < all; i++) if (getpgid(out[i]) == group) out[count++] = out[i];
    return count;
}

bool vp_path(pid_t pid, char *out, uint32_t size) {
    char name[64];
    snprintf(name, sizeof name, "/proc/%d/exe", (int)pid);
    const ssize_t got = readlink(name, out, size - 1);
    if (got <= 0) return false;
    out[got] = 0;
    return true;
}

bool vp_argument(pid_t pid, char *out, uint32_t size) {
    char name[64], all[4096] = "";
    snprintf(name, sizeof name, "/proc/%d/cmdline", (int)pid);
    FILE *file = fopen(name, "r");
    if (!file) return false;
    const size_t got = fread(all, 1, sizeof all - 1, file), first = strlen(all) + 1;
    fclose(file);
    snprintf(out, size, "%s", first < got ? all + first : "");
    return got > 0;
}
#endif

static pid_t *copy_of(const pid_t *found, int *count) {
    pid_t *own = *count > 0 ? malloc((size_t)*count * sizeof *own) : NULL;
    if (!own) { *count = 0; return NULL; }
#ifdef __APPLE__
    memcpy(own, found, (size_t)*count * sizeof *own);
#else
    /* The newest first, as macOS lists them, so that a test on Linux sees the same order. */
    for (int i = 0; i < *count; i++) own[i] = found[*count - 1 - i];
#endif
    return own;
}

static pid_t found[VP_MAX_PIDS];
pid_t *vp_children(pid_t parent, int *count) { *count = children_of(parent, found); return copy_of(found, count); }
pid_t *vp_group(pid_t group, int *count) { *count = group_of(group, found); return copy_of(found, count); }

int vp_signal_below(pid_t pid, int number) {
    int n, all = 0;
    pid_t *children = vp_children(pid, &n);
    for (int i = 0; i < n; i++) {
        if (children[i] <= 1 || children[i] == pid) continue;
        if (number != SIGCONT) kill(children[i], SIGSTOP);
        all += 1 + vp_signal_below(children[i], number);
        if (number != SIGSTOP) kill(children[i], number);
    }
    free(children);
    return all;
}

void vp_watch(int watcher, const char *path, int who) {
    char at[1024];
    snprintf(at, sizeof at, "%s", path);
    while (!watch_one(watcher, at, who)) {
        char *slash = strrchr(at, '/');
        if (!slash || slash == at) return;
        *slash = 0;
    }
}
