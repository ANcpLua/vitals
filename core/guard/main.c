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

enum { MAX_MENU_BARS = 16, MAX_COMMANDS = 24, MAX_ROOTS = MAX_MENU_BARS + MAX_COMMANDS };
/* More processes than this are ended as they come. Looking after thousands would cost more than Vitals may,
 * and one that nobody looks after could use a whole core. */
static const int most_of[VC_GROUPS] = {[VC_ADAPTERS] = 256, [VC_WINDOWS] = 48, [VC_MENU_BAR] = MAX_MENU_BARS};
enum { MAX_MEMBERS = 2 * (256 + 48 + MAX_MENU_BARS) };    /* those of this look, and those that have just ended */

typedef struct {
    pid_t pid, parent;
    uint64_t started;
    vc_group group;
    pid_t top;          /* the child of the menu bar it belongs to; itself for the menu bar */
    pid_t root;         /* the menu bar */
    bool stopped;       /* by us */
    int went_on;        /* looks in a row in which it had worked although it was stopped */
    bool seen;
    bool ended;         /* and nobody has waited for it yet: it only counts for what it has used */
    bool on_top;        /* one of too many, and ended for that */
    int64_t own_us;     /* CPU time at the last look: its own, and that of its ended children */
    int64_t reaped_us;
    int64_t now_reaped_us;
    int64_t credit_us;  /* of ended children that were charged while they lived, */
    uint64_t credit_at; /* and since when: a child that nobody waits for is never charged again */
    int64_t episode_us; /* used since its group was last fine: who is the expensive one */
    int64_t ram;
    int64_t step_us;    /* only for a top: what it used with all below it since the last look, */
    int64_t recent_us;  /* lately (vc_recent), */
    bool held;          /* and whether it is held while the windows' purse is empty */
} member;

static member members[MAX_MEMBERS];
static int member_count, count_of[VC_GROUPS];   /* seen in this look */
static const char *program = "/Vitals.app/Contents/MacOS/vitals";
static const char *adapter_host = "vitals-host";   /* next to the program */
static const char *state_file = "/var/run/vitals-guard.state";
static bool only_watch;
static bool any_parent;     /* tests: the watched program is not a child of launchd there */
static volatile sig_atomic_t leaving;

static void leave(int number) { (void)number; leaving = 1; }

/* A process number can be given out again, so look before every signal. */
static bool alive(pid_t pid, uint64_t started) {
    vp_usage use;
    return vp_read(pid, &use) && !use.ended && use.started == started;
}

static void tell(const member *m, int number) {
    if (!only_watch && alive(m->pid, m->started)) kill(m->pid, number);
}

/* Ends a process with everything below it. A child that is left behind would work on where nobody sees it. */
static void end_tree(pid_t pid, uint64_t started) {
    if (only_watch || !alive(pid, started)) return;
    kill(pid, SIGSTOP);
    vp_signal_below(pid, SIGKILL);
    kill(pid, SIGKILL);
}

/* Parents stop first and continue last: the adapter host stops its adapters again when it goes on,
 * so it has to be the last to hear of it. A parent always comes before its children here. Who is held is
 * told so in every look, because any program of Alexander's can let it go on. */
static void set_stopped(int i, bool stop) {
    if (stop || members[i].stopped) tell(&members[i], stop ? SIGSTOP : SIGCONT);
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
    return !use->ended && (any_parent || use->parent == 1) && runs(pid, program);
}

/* The app runs without an argument or with "bar". Every other use of the program is a command, as in
 * `vitals burn`. One whose shell has ended is a child of launchd too, and counts as a tool. */
static bool is_command(pid_t pid) {
    char argument[64];
    return vp_argument(pid, argument, sizeof argument) && argument[0] && strcmp(argument, "bar") != 0;
}

/* The adapter host is the program of that name in the same folder as the menu bar's. */
static bool is_adapter_host(pid_t pid) {
    char path[4096];
    const char *slash = strrchr(program, '/');
    const int folder = slash ? (int)(slash - program) : 0;
    snprintf(path, sizeof path, "%.*s/%s", folder, program, adapter_host);
    return runs(pid, path);
}

static void one_too_many(pid_t pid, uint64_t started, int most, uint64_t now_us) {
    static uint64_t said;
    if (said == 0 || now_us - said >= 60000000) {
        fprintf(stderr, "%s %d: more than %d processes\n", only_watch ? "would end" : "ended", (int)pid, most);
        said = now_us;
    }
    end_tree(pid, started);
}

/* What comes on top of the processes a group may have is ended, the newest first. */
static void end_the_crowd(uint64_t now_us) {
    for (int g = 0; g < VC_GROUPS; g++) {
        for (int over = count_of[g] - most_of[g]; over > 0; over--) {
            member *newest = NULL;
            for (int i = 0; i < member_count; i++) {
                member *m = &members[i];
                if (m->seen && !m->ended && !m->on_top && m->group == (vc_group)g && (!newest || m->started >= newest->started)) newest = m;
            }
            if (!newest) break;
            newest->on_top = true;
            one_too_many(newest->pid, newest->started, most_of[g], now_us);
        }
    }
}

/* Notes one process. It is charged from its start, but not for hours that are long over: a menu bar that
 * runs when the guard starts, or a command that has lost its shell. Those are older than `since_us`. `top`
 * is 0 for a menu bar. */
static bool note(pid_t pid, const vp_usage *use, pid_t top, pid_t root, uint64_t since_us, vc_sample *sum) {
    member *m = find(pid, use->started);
    if (m && m->seen) return false;
    /* Asked every time: a process that was only just started may still run its shell. */
    const member *head = top == 0 || top == pid ? NULL : current(top);
    const vc_group group = top == 0 ? VC_MENU_BAR : head ? head->group : is_adapter_host(pid) ? VC_ADAPTERS : VC_WINDOWS;
    if (!m) {
        if (member_count == MAX_MEMBERS) {
            if (!use->ended) one_too_many(pid, use->started, most_of[group], sum->now_us);
            return false;
        }
        m = &members[member_count++];
        *m = (member){.pid = pid, .started = use->started, .top = top == 0 ? pid : top, .root = root};
        if (use->started_us < since_us) {
            m->own_us = use->cpu_us;
            m->reaped_us = use->reaped_us;
            tell(m, SIGCONT);   /* a guard that ended abruptly may have left it paused */
        }
    }
    if (!use->ended) count_of[group]++;
    m->group = group;
    m->ended = use->ended;
    m->step_us = use->cpu_us > m->own_us ? use->cpu_us - m->own_us : 0;
    m->went_on = m->stopped && !only_watch && m->step_us > VC_STILL_US / 20 ? m->went_on + 1 : 0;
    m->own_us += m->step_us;
    m->episode_us += m->step_us;
    m->now_reaped_us = use->reaped_us;
    m->parent = use->parent;
    m->ram = use->ram;
    m->seen = true;
    sum->cpu_us[m->group] += m->step_us;
    sum->ram[m->group] += use->ram;
    return true;
}

/* A parent is read before its children. So the time of a child that has ended is in its parent's only when
 * the child is not found any more. */
static void walk(pid_t pid, pid_t top, pid_t root, uint64_t since_us, vc_sample *sum) {
    vp_usage use;
    if (!vp_read(pid, &use) || !note(pid, &use, top, root, since_us, sum)) return;
    int count;
    pid_t *children = vp_children(pid, &count);
    for (int i = 0; i < count; i++) {
        if (children[i] != pid && children[i] > 1) walk(children[i], top == 0 ? children[i] : top, root, since_us, sum);
    }
    free(children);
}

/* Whatever a menu bar leaves behind when it ends is still Vitals, and so is a menu bar that turned into
 * another program: measured and held as before, until it ends as well. */
static void walk_the_rest(uint64_t since_us, vc_sample *sum) {
    for (int i = 0; i < member_count; i++) {
        member *m = &members[i];
        if (m->seen || current(m->root) || !alive(m->pid, m->started)) continue;
        m->root = m->top = m->pid;
        walk(m->pid, m->group == VC_MENU_BAR ? 0 : m->pid, m->pid, since_us, sum);
    }
}

/* The time of ended children shows up in their parent. What was charged while they lived is not
 * charged again; the rest, and children too short to be seen, is charged to that parent. One that has
 * ended together with its own children passes theirs on, so from the last to the first. */
static void settle(vc_sample *sum) {
    for (int i = member_count - 1; i >= 0; i--) {
        const member *gone = &members[i];
        if (gone->seen) continue;
        if (alive(gone->pid, gone->started)) {
            /* Its menu bar is still there, too: it left by itself, as a program does that goes to work in the
             * background, and is let go on. */
            if (gone->stopped) tell(gone, SIGCONT);
            continue;
        }
        for (int k = 0; k < member_count; k++) {
            if (k == i || members[k].pid != gone->parent) continue;
            if (members[k].credit_us == 0) members[k].credit_at = sum->now_us;
            members[k].credit_us += gone->own_us + gone->reaped_us + gone->credit_us;
            break;
        }
    }
    int kept = 0;
    for (int i = 0; i < member_count; i++) if (members[i].seen) members[kept++] = members[i];
    member_count = kept;
    for (int i = 0; i < member_count; i++) {
        member *m = &members[i];
        if (sum->now_us - m->credit_at > 60000000) m->credit_us = 0;
        if (m->now_reaped_us <= m->reaped_us) continue;
        const int64_t reaped = m->now_reaped_us - m->reaped_us;
        const int64_t known = reaped < m->credit_us ? reaped : m->credit_us;
        m->reaped_us = m->now_reaped_us;
        m->credit_us -= known;
        m->step_us += reaped - known;
        m->episode_us += reaped - known;
        sum->cpu_us[m->group] += reaped - known;
    }
}

static struct { pid_t pid; bool command; } roots[MAX_ROOTS];
static int root_count;

static bool is_root(pid_t pid) {
    for (int i = 0; i < root_count; i++) if (roots[i].pid == pid) return true;
    return false;
}

static bool is_young(const vp_usage *use, uint64_t now_us) { return now_us < use->started_us + 3000000; }

/* Finds the menu bar. The installed one is a child of launchd, so only those are looked at, and of them only
 * the new ones, or all with `again`: a process can have become the menu bar later. One that is just being started
 * may still run the program that starts it, or have no arguments yet, so the first three seconds it counts as new.
 * Commands that wait for something can pile up, so they never take the place of a menu bar. */
static void search(bool again, uint64_t now_us) {
    static pid_t pids[VP_MAX_PIDS], before[VP_MAX_PIDS];
    static bool known[1 << 22], is_new[VP_MAX_PIDS];   /* `known` by process number, only touched where one is */
    static int count;
    const int count_before = count;
    memcpy(before, pids, sizeof pids);
    pid_t *children = any_parent ? NULL : vp_children(1, &count);
    if (any_parent) count = vp_all(pids);
    else if (children) memcpy(pids, children, (size_t)count * sizeof *pids);
    free(children);
    for (int i = 0; i < count; i++) is_new[i] = again || !known[pids[i] & 0x3fffff];
    for (int i = 0; i < count_before; i++) known[before[i] & 0x3fffff] = false;
    for (int i = 0; i < count; i++) known[pids[i] & 0x3fffff] = true;

    static const int most[2] = {MAX_MENU_BARS, MAX_COMMANDS};
    int kept = 0, have[2] = {0};
    vp_usage use;
    for (int i = 0; i < root_count; i++) {
        if (!vp_read(roots[i].pid, &use) || !is_menu_bar(roots[i].pid, &use)) continue;
        roots[kept] = roots[i];
        if (again || is_young(&use, now_us)) roots[kept].command = is_command(roots[kept].pid);
        have[roots[kept++].command]++;
    }
    root_count = kept;
    for (int i = 0; i < count; i++) {
        const pid_t pid = pids[i];
        if (!is_new[i] || pid <= 1 || pid == getpid() || is_root(pid) || !vp_read(pid, &use)) continue;
        if (is_young(&use, now_us)) known[pid & 0x3fffff] = false;
        if (!is_menu_bar(pid, &use)) continue;
        const bool command = is_command(pid);
        if (root_count == MAX_ROOTS || have[command] >= most[command]) {
            one_too_many(pid, use.started, most[command], now_us);
            continue;
        }
        have[command]++;
        roots[root_count].pid = pid;
        roots[root_count++].command = command;
    }
}

static vc_sample look(uint64_t now_us, bool first_look) {
    static uint64_t before_us;
    /* A new process below Vitals is found in the next look, and a new menu bar within ten seconds (search). */
    const uint64_t since_us = first_look ? now_us : before_us > 11000000 ? before_us - 11000000 : 0;
    before_us = now_us;
    vc_sample sum = {.now_us = now_us, .cores = (int)sysconf(_SC_NPROCESSORS_ONLN)};
    vp_usage use;
    for (int i = 0; i < member_count; i++) members[i].seen = false;
    for (int g = 0; g < VC_GROUPS; g++) count_of[g] = 0;
    for (int i = 0; i < root_count; i++) {
        const pid_t pid = roots[i].pid;
        if (vp_read(pid, &use) && is_menu_bar(pid, &use)) walk(pid, roots[i].command ? pid : 0, pid, since_us, &sum);
    }
    walk_the_rest(since_us, &sum);
    end_the_crowd(now_us);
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
        if (m->group != VC_WINDOWS || m->top != m->pid || m->ended) continue;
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

static void end_guest(member *m, const char *why) {
    fprintf(stderr, "%s guest %d%s: %.1f s CPU, %.0f MB\n", only_watch ? "would end" : "ended", (int)m->pid, why,
            (double)m->episode_us / 1e6, (double)m->ram / 1e6);
    end_tree(m->pid, m->started);
    m->stopped = false;
}

/* The most expensive process of a group, or for memory the largest that is not the menu bar. A window
 * that was let go on beside an expensive one is not ended for it. */
static void end_worst(vc_group group, bool for_memory) {
    member *worst = NULL;
    for (int i = 0; i < member_count; i++) {
        member *m = &members[i];
        if (m->ended || m->group == VC_MENU_BAR || (!for_memory && m->group != group)) continue;
        const member *top = current(m->top);
        if (!for_memory && group == VC_WINDOWS && top && !top->held) continue;
        if (!worst || (for_memory ? m->ram > worst->ram : m->episode_us > worst->episode_us)) worst = m;
    }
    if (worst) end_guest(worst, "");
}

/* A guest that works although it is held, again and again, has somebody who lets it go on. Standing still is
 * all the guard asks of it, so there is nothing else left than to end it. */
static void end_restless(void) {
    for (int i = 0; i < member_count; i++) {
        if (!members[i].ended && members[i].group != VC_MENU_BAR && members[i].went_on >= 3) {
            end_guest(&members[i], ", which went on although it was held");
            members[i].went_on = 0;
        }
    }
}

/* Ends the menu bar with everything it started, and launchd starts it again. Vitals keeps the Mac awake with its lid closed, so hold that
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
        end_tree(members[i].pid, members[i].started);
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
    uint64_t searched = 0, searched_all = 0;
    bool first = true;
    while (!leaving) {
        const uint64_t now = vp_now_us(), elapsed = now - budget.at_us;
        /* Every second, so that a new menu bar is held from its start. */
        if (first || now - searched >= 990000) {
            const bool again = first || now - searched_all >= 10000000;
            search(again, now);
            searched = now;
            if (again) searched_all = now;
        }
        const vc_sample used = look(now, first);
        const vc_verdict v = vc_judge(budget, used);
        budget = v.budget;
        choose(budget.paused[VC_WINDOWS], elapsed);
        hold(&v);
        end_restless();
        const bool heavy = megabytes(&used) > VC_RAM_HARD_BYTES / 1000000;
        for (int g = 0; g < VC_MENU_BAR; g++) if (v.action[g] == VC_END) end_worst((vc_group)g, heavy);
        if (v.action[VC_MENU_BAR] == VC_END) restart_host();
        const bool minute = measure(now, &used);
        const bool changed = first || memcmp(v.action, last.action, sizeof v.action) != 0;
        if (minute || changed) publish(&v, &used);
        /* A held group goes on and stops again many times a second. */
        static uint64_t said[4][4][4];
        uint64_t *at = &said[v.action[VC_MENU_BAR]][v.action[VC_WINDOWS]][v.action[VC_ADAPTERS]];
        if (changed && (*at == 0 || now - *at >= 60000000)) {
            *at = now;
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
