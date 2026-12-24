/* vitals-guard: holds all of Vitals to the budget from outside. Sealed.
 *
 * It finds the menu bar process, adds up its CPU time and memory with everything it started, asks
 * the rule (core/rule) and does what the rule says: slow (written to a small file the app reads),
 * pause (SIGSTOP until the purse has filled), end the most expensive guest. It never reads what
 * the app is, only what it costs, so no change to a window can get around it. A child of the menu
 * bar with everything below it is one window or tool, held and continued as one.
 *
 * With --only-watch it measures and says what it would do, and touches nothing. That needs no root.
 *
 * Installed by core/install-guard.sh as a LaunchDaemon owned by root. It starts no program that
 * an agent can write; the only program it runs is Apple's caffeinate. */
#ifdef __linux__
#define _GNU_SOURCE
#endif
#include "vitals_core.h"
#include "vitals_platform.h"

#include <fcntl.h>
#include <inttypes.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

enum { MAX_MEMBERS = 512, MAX_PIDS = 16384 };

typedef struct {
    pid_t pid, parent;
    uint64_t started;
    vc_group group;
    pid_t top;          /* the child of the menu bar it belongs to; itself for the menu bar */
    bool stopped;       /* by us */
    bool seen;
    int64_t own_us;     /* CPU time at the last look: its own, and that of its ended children */
    int64_t reaped_us;
    int64_t credit_us;  /* of ended children that were charged while they lived */
    int64_t episode_us; /* used since its group was last fine: who is the expensive one */
    int64_t ram;
    int64_t step_us;    /* only for a top: what it used with all below it since the last look, */
    int64_t recent_us;  /* lately (vc_recent), */
    bool held;          /* and whether it is held while the windows' purse is empty */
} member;

static member members[MAX_MEMBERS];
static int member_count;
static const char *program = "/Vitals.app/Contents/MacOS/vitals";
static const char *adapter_host = "vitals-host";   /* next to the program */
static const char *state_file = "/var/run/vitals-guard.state";
static bool only_watch;
static bool any_parent;     /* tests: the watched program is not a child of launchd there */
static volatile sig_atomic_t leaving;

static void leave(int number) { (void)number; leaving = 1; }

static bool alive(const member *m) {
    vp_usage use;
    return vp_read(m->pid, &use) && use.started == m->started;
}

/* A process number can be given out again, so look before every signal. */
static void tell(member *m, int number) {
    if (!only_watch && alive(m)) kill(m->pid, number);
}

/* Parents stop first and continue last: the adapter host stops its adapters again when it goes on,
 * so it has to be the last to hear of it. A parent always comes before its children here. */
static void set_stopped(int i, bool stop) {
    if (members[i].stopped != stop) tell(&members[i], stop ? SIGSTOP : SIGCONT);
    members[i].stopped = stop;
}

static void let_go(void) {
    for (int i = member_count - 1; i >= 0; i--) set_stopped(i, false);
}

static member *find(pid_t pid, uint64_t started) {
    for (int i = 0; i < member_count; i++) {
        if (members[i].pid == pid && members[i].started == started) return &members[i];
    }
    return NULL;
}

/* The member with this number that was seen in this look. */
static member *current(pid_t pid) {
    for (int i = 0; i < member_count; i++) {
        if (members[i].pid == pid && members[i].seen) return &members[i];
    }
    return NULL;
}

static bool runs(pid_t pid, const char *ending) {
    char path[4096];
    if (!vp_path(pid, path, sizeof path)) return false;
    const size_t length = strlen(path), wanted = strlen(ending);
    return length >= wanted && strcmp(path + length - wanted, ending) == 0;
}

static bool is_menu_bar(pid_t pid, const vp_usage *use) {
    return (any_parent || use->parent == 1) && runs(pid, program);
}

/* The adapter host is the program of that name in the same folder as the menu bar's. */
static bool is_adapter_host(pid_t pid) {
    char path[4096];
    const char *slash = strrchr(program, '/');
    const int folder = slash ? (int)(slash - program) : 0;
    snprintf(path, sizeof path, "%.*s/%s", folder, program, adapter_host);
    return runs(pid, path);
}

/* Notes one process. A fresh one is charged from its start, except in the first look, which must
 * not charge hours that are long over. */
static bool note(pid_t pid, const vp_usage *use, pid_t top, bool first_look, vc_sample *sum) {
    member *m = find(pid, use->started);
    if (m && m->seen) return false;
    if (!m) {
        if (member_count == MAX_MEMBERS) return false;
        m = &members[member_count++];
        *m = (member){.pid = pid, .started = use->started, .top = top == 0 ? pid : top};
        if (first_look) {
            m->own_us = use->cpu_us;
            m->reaped_us = use->reaped_us;
            tell(m, SIGCONT);   /* a guard that ended abruptly may have left it paused */
        }
    }
    /* Asked every time: a process that was only just started may still run its shell. */
    const member *head = pid == m->top ? NULL : current(m->top);
    m->group = top == 0 ? VC_MENU_BAR : head ? head->group : is_adapter_host(pid) ? VC_ADAPTERS : VC_WINDOWS;
    m->step_us = use->cpu_us > m->own_us ? use->cpu_us - m->own_us : 0;
    m->own_us += m->step_us;
    m->episode_us += m->step_us;
    m->parent = use->parent;
    m->ram = use->ram;
    m->seen = true;
    sum->cpu_us[m->group] += m->step_us;
    sum->ram[m->group] += use->ram;
    return true;
}

static void walk(pid_t pid, pid_t top, bool first_look, vc_sample *sum, int depth) {
    vp_usage use;
    if (depth > 16 || !vp_read(pid, &use) || !note(pid, &use, top, first_look, sum)) return;
    pid_t children[256];
    const int count = vp_children(pid, children, 256);
    for (int i = 0; i < count; i++) {
        if (children[i] != pid && children[i] > 1) walk(children[i], top == 0 ? children[i] : top, first_look, sum, depth + 1);
    }
}

/* The time of ended children shows up in their parent. What was charged while they lived is not
 * charged again; the rest, and children too short to be seen, is charged to that parent. */
static void settle(vc_sample *sum) {
    for (int i = 0; i < member_count; i++) {
        const member *gone = &members[i];
        if (gone->seen) continue;
        for (int k = 0; k < member_count; k++) {
            if (members[k].seen && members[k].pid == gone->parent) members[k].credit_us += gone->own_us + gone->reaped_us;
        }
    }
    int kept = 0;
    for (int i = 0; i < member_count; i++) {
        if (members[i].seen) members[kept++] = members[i];
    }
    member_count = kept;
    for (int i = 0; i < member_count; i++) {
        member *m = &members[i];
        vp_usage use;
        if (!vp_read(m->pid, &use) || use.started != m->started || use.reaped_us <= m->reaped_us) continue;
        const int64_t reaped = use.reaped_us - m->reaped_us;
        const int64_t known = reaped < m->credit_us ? reaped : m->credit_us;
        m->reaped_us = use.reaped_us;
        m->credit_us -= known;
        m->step_us += reaped - known;
        m->episode_us += reaped - known;
        sum->cpu_us[m->group] += reaped - known;
    }
}

static vc_sample look(uint64_t now_us, bool first_look, bool search) {
    static pid_t roots[16], pids[MAX_PIDS];
    static int root_count;
    vc_sample sum = {.now_us = now_us};
    vp_usage use;
    if (search) {
        root_count = 0;
        /* The installed menu bar is a child of launchd, so only those are looked at. */
        const int count = any_parent ? vp_all(pids, MAX_PIDS) : vp_children(1, pids, MAX_PIDS);
        for (int i = 0; i < count && root_count < 16; i++) {
            if (pids[i] <= 1 || pids[i] == getpid() || !vp_read(pids[i], &use)) continue;
            if (is_menu_bar(pids[i], &use)) roots[root_count++] = pids[i];
        }
    }
    for (int i = 0; i < member_count; i++) members[i].seen = false;
    for (int i = 0; i < root_count; i++) {
        if (vp_read(roots[i], &use) && is_menu_bar(roots[i], &use)) walk(roots[i], 0, first_look, &sum, 0);
    }
    settle(&sum);
    /* The guard is part of what Vitals costs. */
    static int64_t own;
    if (vp_read(getpid(), &use)) {
        if (!first_look) sum.cpu_us[VC_MENU_BAR] += use.cpu_us - own;
        own = use.cpu_us;
    }
    return sum;
}

/* Which windows are held: none while their purse is fine, else the most expensive (vc_hold). */
static void choose(bool empty, uint64_t elapsed_us) {
    static int tops[MAX_MEMBERS];
    static int64_t recent[MAX_MEMBERS];
    static bool held[MAX_MEMBERS];
    int count = 0;
    for (int i = 0; i < member_count; i++) {
        if (members[i].group != VC_WINDOWS) continue;
        member *top = current(members[i].top);
        if (top && top != &members[i]) top->step_us += members[i].step_us;
    }
    for (int i = 0; i < member_count; i++) {
        member *m = &members[i];
        if (m->group != VC_WINDOWS || m->top != m->pid) continue;
        m->recent_us = vc_recent(m->recent_us, elapsed_us, m->step_us);
        tops[count] = i;
        recent[count] = m->recent_us;
        held[count++] = empty && m->held;
    }
    if (empty) vc_hold(recent, held, count);
    for (int i = 0; i < count; i++) members[tops[i]].held = held[i];
}

static bool wants_stop(const member *m, const vc_budget *b) {
    if (m->group != VC_WINDOWS || !b->paused[VC_WINDOWS]) return b->paused[m->group];
    const member *top = current(m->top);
    return !top || top->held;
}

static void hold(const vc_verdict *v) {
    static bool stop[MAX_MEMBERS];
    for (int i = 0; i < member_count; i++) stop[i] = wants_stop(&members[i], &v->budget);
    for (int i = 0; i < member_count; i++) if (stop[i]) set_stopped(i, true);
    for (int i = member_count - 1; i >= 0; i--) if (!stop[i]) set_stopped(i, false);
    for (int i = 0; i < member_count; i++) if (v->action[members[i].group] == VC_RUN) members[i].episode_us = 0;
}

/* The most expensive process of a group, or for memory the largest that is not the menu bar. */
static void end_guest(vc_group group, bool for_memory) {
    member *worst = NULL;
    for (int i = 0; i < member_count; i++) {
        member *m = &members[i];
        if (m->group == VC_MENU_BAR || (!for_memory && m->group != group)) continue;
        if (!worst || (for_memory ? m->ram > worst->ram : m->episode_us > worst->episode_us)) worst = m;
    }
    if (!worst) return;
    fprintf(stderr, "%s guest %d: %.1f s CPU, %.0f MB\n", only_watch ? "would end" : "ended", (int)worst->pid,
            (double)worst->episode_us / 1e6, (double)worst->ram / 1e6);
    tell(worst, SIGKILL);
    worst->stopped = false;
}

/* launchd starts the menu bar again. Vitals keeps the Mac awake with its lid closed, so hold that
 * for the seconds in between. */
static void restart_host(void) {
    if (only_watch) return;
#ifdef __APPLE__
    char *const arguments[] = {"/usr/bin/caffeinate", "-di", "-t", "30", NULL};
    pid_t helper;
    posix_spawn(&helper, arguments[0], NULL, NULL, arguments, NULL);
#endif
    for (int i = 0; i < member_count; i++) {
        if (members[i].group != VC_MENU_BAR) continue;
        fprintf(stderr, "restarted the menu bar %d: %.0f MB\n", (int)members[i].pid, (double)members[i].ram / 1e6);
        tell(&members[i], SIGKILL);
    }
}

static const char *word(vc_action action) {
    static const char *const words[] = {"run", "slow", "pause", "end"};
    return words[action];
}

/* The measured mean of the last ten minutes, the number the Definition of Done is about. */
enum { MINUTES = VC_PROMISE_WINDOW_S / 60 };
static int64_t minute_us[MINUTES];
static uint64_t started_us;

static bool measure(uint64_t now_us, const vc_sample *s) {
    static uint64_t minute;
    const uint64_t current = (now_us - started_us) / 60000000;
    const bool turned = current != minute;
    for (; minute < current; minute++) minute_us[(minute + 1) % MINUTES] = 0;
    for (int g = 0; g < VC_GROUPS; g++) minute_us[current % MINUTES] += s->cpu_us[g];
    return turned;
}

static double mean_percent(uint64_t now_us) {
    int64_t sum = 0;
    for (int i = 0; i < MINUTES; i++) sum += minute_us[i];
    const uint64_t age = now_us - started_us, minute = age % 60000000;
    const uint64_t span = age < UINT64_C(60000000) * MINUTES ? age : UINT64_C(60000000) * (MINUTES - 1) + minute;
    return span < 1000000 ? 0 : 100.0 * (double)sum / (double)span;
}

static int64_t megabytes(const vc_sample *s) {
    return (s->ram[VC_MENU_BAR] + s->ram[VC_WINDOWS] + s->ram[VC_ADAPTERS]) / 1000000;
}

/* What the app reads to slow itself down and to show it. */
static void publish(const vc_verdict *v, const vc_sample *s) {
    char temporary[1024], line[256];
    const int length = snprintf(line, sizeof line,
        "{\"menuBar\":\"%s\",\"windows\":\"%s\",\"adapters\":\"%s\",\"cpuPercent10m\":%.2f,\"ramMB\":%" PRId64 "}\n",
        word(v->action[VC_MENU_BAR]), word(v->action[VC_WINDOWS]), word(v->action[VC_ADAPTERS]),
        mean_percent(s->now_us), megabytes(s));
    snprintf(temporary, sizeof temporary, "%s.new", state_file);
    const int file = open(temporary, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, 0644);
    if (file < 0) return;
    const bool whole = write(file, line, (size_t)length) == length;
    close(file);
    if (whole) rename(temporary, state_file);
}

int main(int argc, char **argv) {
    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--seal") == 0) { printf("%016" PRIx64 "\n", vc_seal()); return 0; }
        else if (strcmp(argv[i], "--program") == 0 && i + 1 < argc) program = argv[++i];
        else if (strcmp(argv[i], "--state") == 0 && i + 1 < argc) state_file = argv[++i];
        else if (strcmp(argv[i], "--only-watch") == 0) only_watch = true;
        else if (strcmp(argv[i], "--any-parent") == 0) any_parent = true;
        else {
            fprintf(stderr, "usage: vitals-guard [--seal] [--only-watch] [--program PATH-SUFFIX] [--state FILE] [--any-parent]\n");
            return 2;
        }
    }
    struct sigaction on_leave = {.sa_handler = leave};
    sigaction(SIGTERM, &on_leave, NULL);
    sigaction(SIGINT, &on_leave, NULL);
    signal(SIGCHLD, SIG_IGN);   /* caffeinate needs no waiting for */

    started_us = vp_now_us();
    vc_budget budget = vc_budget_full(started_us);
    vc_verdict last = {0};
    uint64_t searched = 0;
    bool first = true;
    while (!leaving) {
        const uint64_t now = vp_now_us(), elapsed = now - budget.at_us;
        /* Every second while there is no menu bar, so that a new one is held from its start. */
        const bool search = first || member_count == 0 || now - searched >= 10000000;
        if (search) searched = now;
        const vc_sample used = look(now, first, search);
        const vc_verdict v = vc_judge(budget, used);
        budget = v.budget;
        choose(budget.paused[VC_WINDOWS], elapsed);
        hold(&v);
        const bool heavy = megabytes(&used) > VC_RAM_HARD_BYTES / 1000000;
        for (int g = 0; g < VC_MENU_BAR; g++) if (v.action[g] == VC_END) end_guest((vc_group)g, heavy);
        if (v.action[VC_MENU_BAR] == VC_END) restart_host();
        const bool minute = measure(now, &used);
        const bool changed = first || memcmp(v.action, last.action, sizeof v.action) != 0;
        if (minute || changed) publish(&v, &used);
        if (changed) {
            fprintf(stderr, "menu bar %s, windows %s, adapters %s, left %.2f s, %.2f s, %.2f s, %" PRId64 " MB\n",
                    word(v.action[VC_MENU_BAR]), word(v.action[VC_WINDOWS]), word(v.action[VC_ADAPTERS]),
                    (double)budget.left_us[VC_MENU_BAR] / 1e6, (double)budget.left_us[VC_WINDOWS] / 1e6,
                    (double)budget.left_us[VC_ADAPTERS] / 1e6, megabytes(&used));
        }
        last = v;
        first = false;
        const uint64_t nap = member_count == 0 ? 1000000 : v.check_in_us;
        const struct timespec pause = {.tv_sec = (time_t)(nap / 1000000), .tv_nsec = (long)(nap % 1000000) * 1000};
        nanosleep(&pause, NULL);
    }
    let_go();
    unlink(state_file);
    return 0;
}
