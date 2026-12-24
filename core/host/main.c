/* vitals-host: runs the adapters, the one way to add something to Vitals. Sealed.
 *
 *   vitals-host DIRECTORY
 *
 * DIRECTORY/<name>/run is any program that writes one line per question. DIRECTORY/<name>/every
 * holds a number of seconds. DIRECTORY/<name>/watch, if there is one, holds paths, one per line:
 * a change to any of them asks at once instead of waiting for the next turn. The host asks by writing
 * "now" and a newline to its input, passes the answer on as "<name> TAB <line>", and stops the adapter
 * (SIGSTOP) until the next question: an adapter cannot work between questions, because it is not
 * running, and one that finds a way is ended. When a question is due is decided by core/rule from what
 * the last answer cost. A program that answers once and exits is started again for the next question.
 * The host ends with its input, so with the app. */
#ifdef __linux__
#define _GNU_SOURCE
#endif
#include "vitals_core.h"
#include "vitals_platform.h"

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

extern char **environ;
/* Ended ones that the adapter has not waited for take up no place, but they are not free either. */
enum { ANSWER_BYTES = 65536, MAX_WATCHED = 8, MAX_PROCESSES = 32, MAX_ENDED = 64 };

typedef struct {
    char name[64];
    char program[1024];
    pid_t pid;                /* 0 while it does not run; also its process group, unless it left that */
    int in, out;
    uint64_t asked_us;
    int answers;              /* since it was started */
    int64_t total_us;         /* CPU time of it and all it started, as of the last look */
    int64_t lost_us;          /* what of that is found nowhere any more: a program that ends after its parent */
    int64_t before_us;        /* total_us after its last answer, so work in between is paid too */
    uint64_t look_us;         /* when to look whether it really stands still; 0 when it does */
    int64_t excused_us;       /* what it used after its answer because the stop had missed a program */
    int64_t looks_us;         /* what looking at it has cost since its last answer. It pays that itself */
    char *watched[MAX_WATCHED];
    bool armed[MAX_WATCHED];
    size_t length;
    char answer[ANSWER_BYTES];
} process;

static process *processes[VC_MAX_ADAPTERS];
static vc_adapter adapters[VC_MAX_ADAPTERS];
static int count;
static vc_purse purse;
static int watcher;
static volatile sig_atomic_t leaving, continued;

static void leave(int number) { (void)number; leaving = 1; }
/* The guard paused all of us and lets us go on: stop again whoever has not been asked. */
static void go_on(int number) { (void)number; continued = 1; }

static bool plain_name(const char *name) {
    const size_t length = strlen(name);
    return length > 0 && length < sizeof processes[0]->name
        && strspn(name, "abcdefghijklmnopqrstuvwxyz0123456789-") == length;
}

static int by_name(const void *a, const void *b) {
    return strcmp((*(process *const *)a)->name, (*(process *const *)b)->name);
}

/* The first line of a file, without its newline. */
static bool read_line(FILE *file, char *line, int size) {
    if (!fgets(line, size, file)) return false;
    line[strcspn(line, "\r\n")] = 0;
    return true;
}

static void read_watched(process *p, const char *path) {
    FILE *file = fopen(path, "r");
    if (!file) return;
    char line[1024], whole[2048];
    for (int k = 0; k < MAX_WATCHED && read_line(file, line, sizeof line);) {
        const char *home = getenv("HOME");
        if (line[0] == '~' && line[1] == '/' && home) snprintf(whole, sizeof whole, "%s%s", home, line + 1);
        else snprintf(whole, sizeof whole, "%s", line);
        if (whole[0] == '/') p->watched[k++] = strdup(whole);
    }
    fclose(file);
}

/* Before the question, so that a change during the answer asks once more. */
static void arm(int i) {
    process *p = processes[i];
    for (int k = 0; k < MAX_WATCHED && p->watched[k]; k++) {
        if (!p->armed[k]) vp_watch(watcher, p->watched[k], i * MAX_WATCHED + k);
        p->armed[k] = true;
    }
    adapters[i].woken = false;
}

static void wake(void) {
    for (int who; (who = vp_changed(watcher)) >= 0;) {
        if (who / MAX_WATCHED >= count) continue;
        processes[who / MAX_WATCHED]->armed[who % MAX_WATCHED] = false;
        adapters[who / MAX_WATCHED].woken = true;
    }
}

static void discover(const char *directory) {
    DIR *dir = opendir(directory);
    if (!dir) { perror(directory); exit(1); }
    for (struct dirent *e; (e = readdir(dir));) {
        if (!plain_name(e->d_name)) continue;
        process *p = calloc(1, sizeof *p);
        if (!p) exit(1);
        snprintf(p->name, sizeof p->name, "%s", e->d_name);
        snprintf(p->program, sizeof p->program, "%s/%s/run", directory, e->d_name);
        if (access(p->program, X_OK) != 0 || count == VC_MAX_ADAPTERS) { free(p); continue; }
        processes[count++] = p;
    }
    closedir(dir);
    qsort(processes, (size_t)count, sizeof processes[0], by_name);
    for (int i = 0; i < count; i++) {
        char path[1100], number[32] = "";
        snprintf(path, sizeof path, "%s/%s/every", directory, processes[i]->name);
        FILE *file = fopen(path, "r");
        if (file) { if (!read_line(file, number, sizeof number)) number[0] = 0; fclose(file); }
        snprintf(path, sizeof path, "%s/%s/watch", directory, processes[i]->name);
        read_watched(processes[i], path);
        const long seconds = strtol(number, NULL, 10);
        adapters[i] = (vc_adapter){
            .every_us = (uint64_t)(seconds >= 1 && seconds <= 86400 ? seconds : 60) * 1000000u,
            .lane = vc_lane_of(processes[i]->name),
        };
    }
}

static bool start(process *p) {
    int in[2], out[2];
    if (pipe(in) != 0) return false;
    if (pipe(out) != 0) { close(in[0]); close(in[1]); return false; }
    fcntl(in[1], F_SETFD, FD_CLOEXEC);
    fcntl(out[0], F_SETFD, FD_CLOEXEC);
    fcntl(out[0], F_SETFL, O_NONBLOCK);
    fcntl(in[1], F_SETFL, O_NONBLOCK);
    posix_spawn_file_actions_t files;
    posix_spawnattr_t attributes;
    posix_spawn_file_actions_init(&files);
    posix_spawn_file_actions_adddup2(&files, in[0], STDIN_FILENO);
    posix_spawn_file_actions_adddup2(&files, out[1], STDOUT_FILENO);
    if (in[0] > 2) posix_spawn_file_actions_addclose(&files, in[0]);
    if (out[1] > 2) posix_spawn_file_actions_addclose(&files, out[1]);
    posix_spawnattr_init(&attributes);
    posix_spawnattr_setpgroup(&attributes, 0);
    sigset_t defaults;
    sigemptyset(&defaults);
    sigaddset(&defaults, SIGPIPE);
    posix_spawnattr_setsigdefault(&attributes, &defaults);
    posix_spawnattr_setflags(&attributes, POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF);
    char *const arguments[] = {p->program, NULL};
    const int failed = posix_spawn(&p->pid, p->program, &files, &attributes, arguments, environ);
    posix_spawn_file_actions_destroy(&files);
    posix_spawnattr_destroy(&attributes);
    close(in[0]);
    close(out[1]);
    if (failed) { close(in[1]); close(out[0]); p->pid = 0; return false; }
    p->in = in[1];
    p->out = out[0];
    return true;
}

typedef struct { int64_t cpu_us, ram; int processes, ended; bool gone; } cost;

/* Adds up a process and everything below it, also more than an adapter may have: it pays for all of them. Those
 * that have ended and that nobody has waited for have cost CPU time as well. */
static void add(cost *sum, pid_t pid) {
    static pid_t added[VP_MAX_PIDS];
    vp_usage use;
    const int all = sum->processes + sum->ended;
    for (int i = 0; i < all; i++) if (added[i] == pid) return;
    if (all == VP_MAX_PIDS || !vp_read(pid, &use)) return;
    added[all] = pid;
    sum->cpu_us += use.cpu_us + use.reaped_us;
    sum->ram += use.ram;
    if (use.ended) { sum->ended++; return; }
    sum->processes++;
    int n;
    pid_t *children = vp_children(pid, &n);
    for (int i = 0; i < n; i++) add(sum, children[i]);
    free(children);
}

static bool too_many(const cost *all) { return all->processes > MAX_PROCESSES || all->ended > MAX_ENDED; }

/* An adapter with what it started. A program whose parent has ended is not below it any more, but still in its
 * process group, as with `work &` in a script that ends at once. */
static cost add_up(const process *p) {
    cost sum = {0};
    vp_usage use;
    sum.gone = !vp_read(p->pid, &use) || use.ended;
    add(&sum, p->pid);
    int n;
    pid_t *group = vp_group(p->pid, &n);
    for (int i = 0; i < n; i++) add(&sum, group[i]);
    free(group);
    return sum;
}

/* The same with what is found nowhere any more. When a program ends after its parent, as in `cat <(work)`, its time is
 * in no other's: the sum is less than before, and what is missing is kept. The second look is for a program whose
 * parent waited for it just between the looks at the two. */
static cost cost_of(process *p) {
    if (!p->pid) return (cost){0};
    cost sum = add_up(p);
    if (sum.cpu_us + p->lost_us < p->total_us) sum = add_up(p);
    if (sum.cpu_us + p->lost_us < p->total_us) p->lost_us = p->total_us - sum.cpu_us;
    p->total_us = sum.cpu_us += p->lost_us;
    return sum;
}

/* An adapter with its process group. What it started can have left that, so vp_signal_below as well. */
static void signal_group(pid_t pid, int number) {
    kill(pid, number);      /* on its own too: it can have moved to another group itself */
    kill(-pid, number);
}

/* The same for everything else of it: below it, and below the others of its group. One that has lost its parent is
 * only found in the group, and what that has started can have a group of its own, as `timeout` in a script does.
 * Returns whether there is anybody. */
static bool signal_others(pid_t pid, int number) {
    int others = vp_signal_below(pid, number), n;
    pid_t *group = vp_group(pid, &n);
    for (int i = 0; i < n; i++) if (group[i] != pid) others += 1 + vp_signal_below(group[i], number);
    free(group);
    return others > 0;
}

/* Stops an adapter with all of it, and says whether there is more than itself. A program that is just being started
 * can be missed (seen on macOS 27 on 2026-12-24: one then used 2 s of CPU). Whoever starts it stands still by then, so
 * a second time a little later finds it. */
static bool stop_all(pid_t pid) {
    signal_group(pid, SIGSTOP);
    if (!signal_others(pid, SIGSTOP)) return false;
    vp_nap(5000);
    signal_others(pid, SIGSTOP);
    return true;
}

/* Between two questions. One that has started others is looked at again all the same. */
static void stop(process *p, uint64_t again_us) { p->look_us = stop_all(p->pid) ? vp_now_us() + again_us : 0; }

static int64_t used_by(struct rusage use) {
    return (int64_t)(use.ru_utime.tv_sec + use.ru_stime.tv_sec) * 1000000 + use.ru_utime.tv_usec + use.ru_stime.tv_usec;
}

/* Ends an adapter and returns all CPU time it used in its life. The system may need a while for that; the
 * other adapters do not wait longer than a fifth of a second for it. */
static int64_t end(process *p) {
    if (!p->pid) return 0;
    struct rusage use = {0};
    int status;
    stop_all(p->pid);
    const int64_t seen = cost_of(p).cpu_us;     /* a killed child that nobody waits for is missing in `use` */
    signal_others(p->pid, SIGKILL);
    signal_group(p->pid, SIGKILL);
    for (int i = 0; i < 100 && wait4(p->pid, &status, WNOHANG, &use) == 0; i++) nanosleep(&(struct timespec){.tv_nsec = 2000000}, NULL);
    close(p->in);
    close(p->out);
    const int64_t total = used_by(use) + p->lost_us > seen ? used_by(use) + p->lost_us : seen;
    p->pid = 0;
    p->answers = 0;
    p->look_us = 0;
    p->total_us = p->lost_us = 0;
    return total;
}

static void say(const char *name, const char *line) {
    if (printf("%s\t%s\n", name, line) < 0 || fflush(stdout) != 0) leaving = 1;
}

/* What this program itself has used since the last call. */
static int64_t own_time(void) {
    static int64_t before;
    struct rusage use = {0};
    getrusage(RUSAGE_SELF, &use);
    const int64_t now = used_by(use), used = now - before;
    before = now;
    return used;
}

/* What asking cost this program since the last answer. Whoever is asked pays that too. */
static int64_t asking_us;
static int64_t asking(void) {
    const int64_t used = asking_us + own_time();
    asking_us = 0;
    return used;
}

/* A look at one that has not answered yet, or at all of them. Else the alarm, which answers most often,
 * would pay for a slow one with many processes. */
static cost look_at(process *p) {
    asking_us += own_time();
    const cost all = cost_of(p);
    p->looks_us += own_time();
    return all;
}

static int64_t since(const process *p, int64_t total) { return total > p->before_us ? total - p->before_us : 0; }

enum { FIRST_LOOK_US = 20000 };
static uint64_t least(uint64_t a, uint64_t b) { return a < b ? a : b; }

typedef enum { ANSWERED, FAILED, NEEDS_MORE } outcome;

/* It stops first and is added up then. Else a helper it waits for in between is missing in the sum, and later looks
 * like work between two questions. */
static void settle(int i, outcome what, bool ended) {
    process *p = processes[i];
    if (!ended) stop(p, VC_LOOK_AGAIN_US);
    const cost all = ended ? (cost){0} : cost_of(p);
    if (too_many(&all)) {
        say(p->name, "!costly");
        what = FAILED;
        ended = true;
    }
    /* It has answered and exited already. Or it does not wait for its helpers: a new one starts without the old. */
    if (all.gone || all.ended > MAX_ENDED / 2) ended = true;
    const int64_t total = ended ? end(p) : all.cpu_us;
    const int64_t used = since(p, total) + p->looks_us + asking();
    p->looks_us = 0;
    purse = vc_pay(purse, adapters, i, used);
    adapters[i] = vc_answered(adapters[i], p->asked_us, used, what == ANSWERED);
    if (what == NEEDS_MORE) adapters[i].woken = true;
    p->excused_us = -1;
    p->length = 0;
    p->before_us = ended ? 0 : total;
    if (adapters[i].strikes >= VC_MAX_STRIKES) say(p->name, "!failing");
}

static void ask(int i, uint64_t now) {
    process *p = processes[i];
    p->asked_us = now;
    p->look_us = 0;
    p->length = 0;
    arm(i);
    if (!p->pid && !start(p)) {
        adapters[i] = vc_answered(adapters[i], now, 0, false);
        if (adapters[i].strikes >= VC_MAX_STRIKES) say(p->name, "!failing");
        return;
    }
    adapters[i].busy = true;
    signal_others(p->pid, SIGCONT);
    signal_group(p->pid, SIGCONT);
    if (write(p->in, "now\n", 4) < 0 && errno != EPIPE) settle(i, FAILED, true);
}

/* It has answered and exited, as a script without a loop does. A new one gets the question, and as much room as the
 * last answer really needed. */
static void ask_a_new_one(int i) {
    process *p = processes[i];
    const int64_t late = since(p, end(p));
    purse = vc_pay(purse, adapters, i, late);
    adapters[i].cost_us += late;
    p->before_us = 0;
    ask(i, p->asked_us);
}

/* One line is one answer. What an adapter writes beyond it is dropped with the next question. */
static void hear(int i) {
    process *p = processes[i];
    const ssize_t got = read(p->out, p->answer + p->length, ANSWER_BYTES - 1 - p->length);
    if (got < 0) { if (errno != EAGAIN && errno != EINTR) settle(i, FAILED, true); return; }
    p->length += (size_t)got;
    char *end_of_line = memchr(p->answer, '\n', p->length);
    if (end_of_line) {
        *end_of_line = 0;
        char *tab = p->answer;
        while ((tab = strpbrk(tab, "\t\r"))) *tab++ = ' ';
        say(p->name, p->answer);
        p->answers++;
        settle(i, ANSWERED, false);
    } else if (got == 0 && p->length == 0 && p->answers > 0) {
        ask_a_new_one(i);
    } else if (got == 0 || p->length == ANSWER_BYTES - 1) {
        settle(i, FAILED, true);
    }
}

/* Between two questions nothing of an adapter may run. What it used all the same it pays, and it
 * is ended. Only the first look excuses it: a program that was just being started when it answered may have been
 * missed, and is stopped now. The looks get rarer, up to ten seconds after the answer. */
static void look_again(int i, uint64_t now) {
    process *p = processes[i];
    const cost all = look_at(p);
    if (p->excused_us < 0) { p->excused_us = since(p, all.cpu_us); if (p->excused_us > VC_STILL_US) fprintf(stderr, "      %s: excused %.3f s, %d processes\n", p->name, (double)p->excused_us / 1e6, all.processes); }
    if (all.cpu_us - p->before_us - p->excused_us <= VC_STILL_US && !too_many(&all)) {
        const uint64_t since_answer = now - p->asked_us;
        stop(p, since_answer * 3);
        if (since_answer > 3000000) p->look_us = 0;
        return;
    }
    say(p->name, "!costly");
    const int64_t used = since(p, end(p));
    purse = vc_pay(purse, adapters, i, used + asking());
    adapters[i] = vc_answered(adapters[i], p->asked_us, used, false);
    p->before_us = 0;
}

static void hold_memory(uint64_t now) {
    static uint64_t looked;
    if (now - looked < 5000000) return;
    looked = now;
    int64_t total = 0, most = 0;
    int largest = -1;
    for (int i = 0; i < count; i++) {
        const int64_t ram = look_at(processes[i]).ram;
        total += ram;
        if (ram > most) { most = ram; largest = i; }
    }
    if (total <= VC_ADAPTERS_RAM_BYTES || largest < 0) return;
    process *p = processes[largest];
    say(p->name, "!memory");
    if (adapters[largest].busy) { settle(largest, FAILED, true); return; }
    end(p);
    p->before_us = 0;
    adapters[largest] = vc_answered(adapters[largest], now, adapters[largest].cost_us, false);
}

int main(int argc, char **argv) {
    if (argc != 2) { fprintf(stderr, "usage: vitals-host ADAPTER-DIRECTORY\n"); return 2; }
    struct sigaction on_leave = {.sa_handler = leave};
    sigaction(SIGTERM, &on_leave, NULL);
    sigaction(SIGINT, &on_leave, NULL);
    struct sigaction on_continue = {.sa_handler = go_on};
    sigaction(SIGCONT, &on_continue, NULL);
    signal(SIGPIPE, SIG_IGN);
    watcher = vp_watcher();
    discover(argv[1]);
    purse = vc_purse_full(count, vp_now_us());

    uint64_t before = vp_now_us();
    while (!leaving) {
        const uint64_t now = vp_now_us(), gap = now - before;
        uint64_t wait = 60000000;
        before = now;
        if (continued) {
            continued = 0;
            for (int i = 0; i < count; i++) {
                /* The pause was not its fault. While somebody is busy the next pass comes within 0.1 s, so a
                 * short gap was no pause: anybody can send this signal, an adapter as well. */
                if (adapters[i].busy) processes[i]->asked_us += gap > 200000 ? gap : 0;
                else if (processes[i]->pid) stop(processes[i], VC_LOOK_AGAIN_US);
            }
        }
        for (int i = 0; i < count; i++) {
            if (!adapters[i].busy && processes[i]->look_us != 0 && now >= processes[i]->look_us) look_again(i, now);
            if (processes[i]->look_us != 0) {
                const uint64_t left = processes[i]->look_us > now ? processes[i]->look_us - now : 0;
                if (left < wait) wait = left;
            }
            if (!adapters[i].busy) continue;
            /* Too late or too expensive ends it. Most answers are here long before the first look. */
            const uint64_t taken = now - processes[i]->asked_us;
            const bool late = taken >= (uint64_t)VC_ANSWER_US;
            const int64_t allowance = vc_allowance(adapters[i]);
            const cost all = taken >= FIRST_LOOK_US ? look_at(processes[i]) : (cost){0};
            const int64_t left = allowance - since(processes[i], all.cpu_us);
            const bool crowd = too_many(&all), costly = crowd || left < 0;
            uint64_t next = FIRST_LOOK_US;
            if (costly && !crowd && allowance < VC_ANSWER_COST_US) settle(i, NEEDS_MORE, true);
            else if (late || costly) { say(processes[i]->name, costly ? "!costly" : "!late"); settle(i, FAILED, true); }
            /* It has exited, and something it left behind holds its output open, so the end of that never comes. */
            else if (all.gone && processes[i]->answers > 0 && processes[i]->length == 0) ask_a_new_one(i);
            /* Looks get rarer the longer it takes. They come sooner while little is left, because one core cannot use
             * that up before: a later look would let it cost more, and it would wait half a minute longer for its
             * next turn. A program that ends after its parent is only known from a look at it, so an adapter that
             * has had one is looked at as often as at first. */
            else if (left > FIRST_LOOK_US && taken > FIRST_LOOK_US && processes[i]->lost_us == 0) next = least(least((uint64_t)left, taken), 100000);
            if (next < wait) wait = next;
        }
        for (;;) {
            const vc_turn turn = vc_next(purse, adapters, count, now);
            purse = turn.purse;
            if (turn.index < 0) { if (turn.wait_us < wait) wait = turn.wait_us; break; }
            ask(turn.index, now);
            if (adapters[turn.index].busy && FIRST_LOOK_US < wait) wait = FIRST_LOOK_US;
        }
        struct pollfd files[VC_MAX_ADAPTERS + 2];
        int who[VC_MAX_ADAPTERS + 2], n = 2;
        files[0] = (struct pollfd){.fd = STDIN_FILENO, .events = POLLIN};
        files[1] = (struct pollfd){.fd = watcher, .events = POLLIN};
        for (int i = 0; i < count; i++) {
            if (!adapters[i].busy) continue;
            who[n] = i;
            files[n++] = (struct pollfd){.fd = processes[i]->out, .events = POLLIN};
        }
        if (n > 2 && wait > 100000) wait = 100000;
        const int ready = poll(files, (nfds_t)n, (int)(wait / 1000) + 1);
        if (ready < 0) continue;
        if (files[0].revents) {
            char ignored[256];
            if (read(STDIN_FILENO, ignored, sizeof ignored) <= 0) break;
        }
        if (files[1].revents) wake();
        bool answered = false;
        for (int k = 2; k < n; k++) {
            if (files[k].revents) { hear(who[k]); answered = true; }
        }
        if (answered) hold_memory(now);
    }
    for (int i = 0; i < count; i++) end(processes[i]);
    return 0;
}
