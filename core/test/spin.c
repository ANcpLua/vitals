/* A process that behaves as badly as told, for core/test/enforce.py. Sealed.
 *   spin host COMMAND...           starts each COMMAND through /bin/sh and waits
 *   spin burn THREADS              uses THREADS cores without end
 *   spin load PERCENT              uses about PERCENT of one core
 *   spin ticks FILE                writes the time into FILE four times a second
 *   spin hold MEGABYTES            holds that much memory
 *   spin away                      leaves its process group and uses one core
 *   spin children                  starts short processes that each use 50 ms, one after another */
#ifdef __linux__
#define _GNU_SOURCE
#endif
#include "vitals_platform.h"

#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

static void busy(uint64_t us) { for (const uint64_t end = vp_now_us() + us; vp_now_us() < end;) {} }
static void nap(uint64_t us) {
    const struct timespec t = {.tv_sec = (time_t)(us / 1000000), .tv_nsec = (long)(us % 1000000) * 1000};
    nanosleep(&t, NULL);
}
static void *burn(void *unused) { (void)unused; for (;;) busy(1000000); }

int main(int argc, char **argv) {
    if (argc < 2) return 2;
    if (strcmp(argv[1], "host") == 0) {
        for (int i = 2; i < argc; i++) {
            if (fork() == 0) { execl("/bin/sh", "sh", "-c", argv[i], (char *)NULL); _exit(127); }
        }
        for (;;) { while (waitpid(-1, NULL, WNOHANG) > 0) {} nap(50000); }
    }
    if (strcmp(argv[1], "burn") == 0) {
        pthread_t t;
        for (int i = 1; i < atoi(argv[2]); i++) pthread_create(&t, NULL, burn, NULL);
        burn(NULL);
    }
    if (strcmp(argv[1], "away") == 0) { setsid(); burn(NULL); }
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
    if (strcmp(argv[1], "children") == 0) {
        for (;;) {
            const pid_t child = fork();
            if (child == 0) { busy(50000); _exit(0); }
            waitpid(child, NULL, 0);
        }
    }
    return 2;
}
