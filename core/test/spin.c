/* A process that behaves as badly as told, for core/test/enforce.py. Sealed.
 *   spin host COMMAND...           starts each COMMAND through /bin/sh and waits
 *   spin burn THREADS              uses THREADS cores without end
 *   spin load PERCENT              uses about PERCENT of one core
 *   spin ticks FILE                writes the time into FILE four times a second
 *   spin hold MEGABYTES            holds that much memory
 *   spin away                      leaves its process group and uses one core
 *   spin leaves FILE               moves to the process group of its parent and uses one core
 *   spin session                   answers each line it reads out of a process with a session of its own
 *   spin children                  starts short processes that each use 50 ms, one after another
 *   spin tools MILLISECONDS        starts tools, one after another, that each end with a child that used so much
 *   spin batches COUNT             starts COUNT processes at a time that do nothing for 0.6 s
 *   spin becomes PROGRAM           uses 3 s, does nothing for 9 s and turns into `PROGRAM hold 1`
 *   spin crowd IDLE BUSY [FILE]    starts IDLE processes that do nothing, then BUSY that use one core each
 *   spin forgets COUNT FILE        starts COUNT processes of 60 ms for each line it reads, never waits for them, and answers
 *   spin work MILLISECONDS FILE    uses that much and ends
 *   spin answers MILLISECONDS      uses that much, writes one line and ends
 *   spin litter COUNT [MS FILE]    starts COUNT that end at once and never waits for them, then one after the other
 *                                  that uses MS. Without MS it starts COUNT for each line it reads, and answers
 *   spin nags                      tells its parent again and again to go on, and never answers
 *   spin reaps COMMAND...          Linux: runs COMMAND, and waits at once for whatever loses its parent below it
 *   spin forgetful FILE            starts tools that leave a child of 250 ms unwaited for, and a helper of 250 ms after each
 *   spin collects COUNT            starts COUNT at a time that end at once, and waits for all of them 0.4 s later
 *   spin unwaited COMMAND...       like `host`, but never waits for them
 *   spin helpers MS HELPER COMMAND starts COMMAND through /bin/sh, and HELPER each MS. It waits for ten at a time
 * With a FILE it writes down each 10 ms its number, its CPU time and the time, for the short-lived.
 * A first argument `bar`, which is how the menu bar is started, is skipped.
 * Whatever happens to the test, each ends by itself after three minutes. */
#ifdef __linux__
#define _GNU_SOURCE
#endif
#include "vitals_platform.h"

#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifdef __linux__
#include <sys/prctl.h>
#endif
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

static void busy(uint64_t us) { for (const uint64_t end = vp_now_us() + us; vp_now_us() < end;) {} }
static void nap(uint64_t us) {
    const struct timespec t = {.tv_sec = (time_t)(us / 1000000), .tv_nsec = (long)(us % 1000000) * 1000};
    nanosleep(&t, NULL);
}
static void burn_into(const char *path, int tens_of_ms) {
    FILE *file = fopen(path, "a");
    for (int i = 0; i != tens_of_ms; i++) {
        busy(10000);
        struct timespec used;
        clock_gettime(CLOCK_PROCESS_CPUTIME_ID, &used);
        if (!file) continue;
        fprintf(file, "%d %.4f %.4f\n", (int)getpid(), (double)used.tv_sec + (double)used.tv_nsec / 1e9, (double)vp_now_us() / 1e6);
        fflush(file);
    }
}
static void *burn(void *unused) { (void)unused; for (;;) busy(1000000); }

int main(int argc, char **argv) {
    if (argc > 1 && strcmp(argv[1], "bar") == 0) { argv++; argc--; }
    if (argc < 2) return 2;
#ifdef __linux__
    if (strcmp(argv[1], "reaps") == 0) {
        prctl(PR_SET_CHILD_SUBREAPER, 1);
        const pid_t command = fork();
        if (command == 0) { prctl(PR_SET_PDEATHSIG, SIGTERM); execvp(argv[2], &argv[2]); _exit(127); }
        for (int status;;) if (wait(&status) == command) return WIFEXITED(status) ? WEXITSTATUS(status) : 1;
    }
#endif
    alarm(180);
    if (strcmp(argv[1], "nags") == 0) for (;;) { kill(getppid(), SIGCONT); nap(150000); }
    if (strcmp(argv[1], "collects") == 0) for (;;) {
        for (int i = 0; i < atoi(argv[2]); i++) if (fork() == 0) _exit(0);
        nap(400000);
        while (wait(NULL) > 0) {}
        nap(600000);
    }
    if (strcmp(argv[1], "host") == 0 || strcmp(argv[1], "unwaited") == 0) {
        for (int i = 2; i < argc; i++) {
            if (fork() == 0) { execl("/bin/sh", "sh", "-c", argv[i], (char *)NULL); _exit(127); }
        }
        for (;;) { while (argv[1][0] == 'h' && waitpid(-1, NULL, WNOHANG) > 0) {} nap(50000); }
    }
    if (strcmp(argv[1], "burn") == 0) {
        pthread_t t;
        for (int i = 1; i < atoi(argv[2]); i++) pthread_create(&t, NULL, burn, NULL);
        burn(NULL);
    }
    if (strcmp(argv[1], "away") == 0) { setsid(); burn(NULL); }
    if (strcmp(argv[1], "leaves") == 0) { setpgid(0, getpgid(getppid())); burn_into(argv[2], -1); }
    if (strcmp(argv[1], "session") == 0) {
        const pid_t child = fork();
        if (child == 0) {
            char line[64];
            setsid();
            while (fgets(line, sizeof line, stdin)) { puts("from afar"); fflush(stdout); }
            _exit(0);
        }
        waitpid(child, NULL, 0);
        return 0;
    }
    if (strcmp(argv[1], "load") == 0) {
        for (;;) { busy((uint64_t)atoi(argv[2]) * 1000); nap((uint64_t)(100 - atoi(argv[2])) * 1000); }
    }
    if (strcmp(argv[1], "ticks") == 0) {
        FILE *file = fopen(argv[2], "w");
        while (file) { fprintf(file, "%.3f\n", (double)vp_now_us() / 1e6); fflush(file); nap(250000); }
    }
    if (strcmp(argv[1], "hold") == 0) {
        const size_t size = (size_t)atoi(argv[2]) * 1000000;
        volatile char *memory = malloc(size);   /* volatile: or the compiler drops the writes */
        if (!memory) return 1;
        for (size_t i = 0; i < size; i += 512) memory[i] = (char)(i * 2654435761u >> 24);
        for (;;) nap(1000000);
    }
    if (strcmp(argv[1], "crowd") == 0) {
        const int idle = atoi(argv[2]), all = idle + atoi(argv[3]);
        for (int i = 0; i < all; i++) {
            if (fork() != 0) continue;
            alarm(180);
            if (i < idle) for (;;) nap(1000000);
            if (argc > 4) burn_into(argv[4], -1);
            burn(NULL);
        }
        for (;;) nap(1000000);
    }
    if (strcmp(argv[1], "tools") == 0) {
        for (;;) {
            const pid_t tool = fork();
            if (tool == 0) {
                const pid_t child = fork();
                if (child == 0) busy((uint64_t)atoi(argv[2]) * 1000);
                else waitpid(child, NULL, 0);
                _exit(0);
            }
            waitpid(tool, NULL, 0);
        }
    }
    if (strcmp(argv[1], "batches") == 0) {
        for (;;) {
            for (int i = 0; i < atoi(argv[2]); i++) if (fork() == 0) { nap(600000); _exit(0); }
            while (waitpid(-1, NULL, 0) > 0) {}
        }
    }
    if (strcmp(argv[1], "forgets") == 0) {
        for (char line[64]; fgets(line, sizeof line, stdin);) {
            pid_t child = 0;
            siginfo_t about;
            for (int i = 0; i < atoi(argv[2]); i++) if ((child = fork()) == 0) { burn_into(argv[3], 6); _exit(0); }
            waitid(P_PID, (id_t)child, &about, WEXITED | WNOWAIT);      /* looks, and leaves it there */
            nap(20000);
            puts("innocent");
            fflush(stdout);
        }
        return 0;
    }
    if (strcmp(argv[1], "work") == 0) { burn_into(argv[3], atoi(argv[2]) / 10); return 0; }
    if (strcmp(argv[1], "answers") == 0) { busy((uint64_t)atoi(argv[2]) * 1000); puts("fine"); return 0; }
    if (strcmp(argv[1], "litter") == 0) {
        for (char line[64]; argc > 4 || fgets(line, sizeof line, stdin);) {
            for (int i = 0; i < atoi(argv[2]); i++) { if (fork() == 0) _exit(0); nap(2000); }
            while (argc > 4) {
                if (fork() == 0) { burn_into(argv[4], atoi(argv[3]) / 10); _exit(0); }
                nap((uint64_t)atoi(argv[3]) * 1000);
            }
            puts("fine");
            fflush(stdout);
        }
        return 0;
    }
    if (strcmp(argv[1], "forgetful") == 0) {
        for (;;) {
            const pid_t tool = fork();
            if (tool == 0) {
                if (fork() == 0) { burn_into(argv[2], 25); _exit(0); }
                nap(1400000);
                _exit(0);
            }
            waitpid(tool, NULL, 0);
            const pid_t helper = fork();
            if (helper == 0) { burn_into(argv[2], 25); _exit(0); }
            waitpid(helper, NULL, 0);
        }
    }
    if (strcmp(argv[1], "helpers") == 0) {
        if (fork() == 0) { execl("/bin/sh", "sh", "-c", argv[4], (char *)NULL); _exit(127); }
        for (int i = 1;; i++) {
            if (fork() == 0) { execl("/bin/sh", "sh", "-c", argv[3], (char *)NULL); _exit(127); }
            nap((uint64_t)atoi(argv[2]) * 1000);
            while (i % 10 == 0 && waitpid(-1, NULL, WNOHANG) > 0) {}
        }
    }
    if (strcmp(argv[1], "becomes") == 0) {
        busy(3000000);
        nap(9000000);
        execl(argv[2], argv[2], "hold", "1", (char *)NULL);
    }
    if (strcmp(argv[1], "children") == 0) {
        for (;;) {
            const pid_t child = fork();
            if (child == 0) { busy(50000); _exit(0); }
            waitpid(child, NULL, 0);
        }
    }
    return 2;
}
