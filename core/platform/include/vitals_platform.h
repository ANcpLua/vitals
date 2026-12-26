/* What the guard and the adapter host need from the system, on macOS and, for tests, Linux.
 * Sealed. No decisions here: those are in core/rule. */
#ifndef VITALS_PLATFORM_H
#define VITALS_PLATFORM_H

#include <stdbool.h>
#include <stdint.h>
#include <sys/types.h>

typedef struct {
    uint64_t started;      /* tells a process from a later one with the same number */
    uint64_t started_us;   /* the same on the clock of vp_now_us */
    pid_t parent;
    int64_t cpu_us;        /* own CPU time since it started */
    int64_t reaped_us;     /* CPU time of its children that have ended and were waited for */
    int64_t ram;           /* bytes: the physical footprint on macOS, resident memory on Linux; 0 once it has ended */
    bool ended;            /* and nobody has waited for it yet, so its CPU time is in no other's `reaped_us` */
} vp_usage;

uint64_t vp_now_us(void);
/* Sleeps, or less when a signal comes. A short sleep is not put off to save energy, as macOS does with others: there
 * 20 ms became 63 ms (macOS 27, 2026-12-24). */
void vp_nap(uint64_t us);
bool vp_read(pid_t pid, vp_usage *out);
enum { VP_MAX_PIDS = 16384 };
/* Returns how many process numbers it wrote, at most VP_MAX_PIDS. */
int vp_all(pid_t *out);
/* The children of a process, also those that have ended and were not waited for. To be freed; NULL for none. */
pid_t *vp_children(pid_t parent, int *count);
/* The processes of a process group. To be freed as well. */
pid_t *vp_group(pid_t group, int *count);
/* The path of the program a process runs; false when it is gone or not ours to see. */
bool vp_path(pid_t pid, char *out, uint32_t size);
/* The first argument a process was started with, "" when it has none; false when that cannot be read. */
bool vp_argument(pid_t pid, char *out, uint32_t size);
/* Sends a signal to everything below `pid`, at any depth, and returns to how many. Who is to stop or to
 * end is stopped before its children are looked for, so that it cannot start others meanwhile. */
int vp_signal_below(pid_t pid, int number);

/* Watches files and folders without looking at them again and again. One event at most arrives per
 * path until it is watched anew, however often it is written to. The number returned can be waited
 * for with poll. */
int vp_watcher(void);
/* Watches `path` for `who`, or the nearest folder above it that exists. */
void vp_watch(int watcher, const char *path, int who);
/* The next `who` whose path has changed, or -1. */
int vp_changed(int watcher);

#endif
