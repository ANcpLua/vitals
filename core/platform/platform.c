/* System calls behind vitals_platform.h. Sealed. */
#ifdef __linux__
#define _GNU_SOURCE
#endif
#include "vitals_platform.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#ifdef __APPLE__
#include <fcntl.h>
#include <libproc.h>
#include <mach/mach_time.h>
#include <sys/event.h>
#include <sys/proc_info.h>
#include <sys/resource.h>

/* CLOCK_UPTIME_RAW stands still while the Mac sleeps, so sleep fills no purse. */
uint64_t vp_now_us(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000; }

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
    if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof info) != (int)sizeof info) return false;
    *out = (vp_usage){
        .started = use.ri_proc_start_abstime,
        .parent = (pid_t)info.pbi_ppid,
        .cpu_us = ticks_us(use.ri_user_time + use.ri_system_time),
        .reaped_us = ticks_us(use.ri_child_user_time + use.ri_child_system_time),
        .ram = (int64_t)use.ri_phys_footprint,
    };
    return true;
}

static int listed(uint32_t type, uint32_t which, pid_t *out, int capacity) {
    const int bytes = proc_listpids(type, which, out, capacity * (int)sizeof(pid_t));
    return bytes <= 0 ? 0 : bytes / (int)sizeof(pid_t);
}

int vp_all(pid_t *out, int capacity) { return listed(PROC_ALL_PIDS, 0, out, capacity); }
int vp_children(pid_t parent, pid_t *out, int capacity) {
    return listed(PROC_PPID_ONLY, (uint32_t)parent, out, capacity);
}
bool vp_path(pid_t pid, char *out, uint32_t size) { return proc_pidpath(pid, out, size) > 0; }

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
    const int number = inotify_add_watch(watcher, path, IN_MODIFY | IN_CREATE | IN_DELETE | IN_MOVE | IN_MOVE_SELF | IN_DELETE_SELF | IN_ONESHOT);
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
        if (!(event->mask & IN_IGNORED) && watched[event->wd % 4096].number == event->wd) return watched[event->wd % 4096].who;
    }
}

uint64_t vp_now_us(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (uint64_t)t.tv_sec * 1000000u + (uint64_t)t.tv_nsec / 1000u;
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
    *out = (vp_usage){.started = started, .parent = parent, .cpu_us = (int64_t)(user + sys) * tick,
                      .reaped_us = (child_user + child_sys) * tick, .ram = pages * sysconf(_SC_PAGESIZE)};
    return state != 'Z';
}

int vp_all(pid_t *out, int capacity) {
    DIR *dir = opendir("/proc");
    if (!dir) return 0;
    int count = 0;
    for (struct dirent *e; count < capacity && (e = readdir(dir));) {
        const int pid = atoi(e->d_name);
        if (pid > 0) out[count++] = pid;
    }
    closedir(dir);
    return count;
}

int vp_children(pid_t parent, pid_t *out, int capacity) {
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
        for (int pid; count < capacity && fscanf(file, "%d", &pid) == 1;) out[count++] = pid;
        fclose(file);
    }
    closedir(dir);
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
#endif

void vp_watch(int watcher, const char *path, int who) {
    char at[1024];
    snprintf(at, sizeof at, "%s", path);
    while (!watch_one(watcher, at, who)) {
        char *slash = strrchr(at, '/');
        if (!slash || slash == at) return;
        *slash = 0;
    }
}
