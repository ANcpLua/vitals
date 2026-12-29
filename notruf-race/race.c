/* Which way wakes several waiting processes first? 1000 rounds, the same message, invented data.
 *
 * One sender, RECEIVERS processes per way, all asleep until the message comes. In each round every way sends once,
 * in an order that rotates, so all meet the same conditions. What counts is the time until the LAST receiver has
 * read and checked the message. First comes whether everything arrived, then the time.
 *
 * It loads the machine on purpose, so it runs only where CI=true. */
#include <errno.h>
#include <fcntl.h>
#include <mach/mach_time.h>
#include <notify.h>
#include <os/os_sync_wait_on_address.h>
#include <signal.h>
#include <sqlite3.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/event.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/sysctl.h>
#include <sys/wait.h>
#include <unistd.h>

enum { ROUNDS = 1000, RECEIVERS = 8, FUTEX = 0, KQUEUE, SOCKET, NOTIFY, SIGNAL, FAST, SQLITE = FAST, WAYS };
static const char *const names[WAYS] = {
    "shared memory + futex", "file + kqueue", "unix socket", "file + notify", "shared memory + signal",
    "SQLite, asked every 2 s (as agent-mail does)"};

typedef struct { uint32_t round; uint8_t body[252]; } message;
typedef struct {
    _Alignas(128) _Atomic uint64_t futex;
    _Alignas(128) _Atomic uint64_t signalled;
    _Atomic uint32_t ready, started[WAYS], wrong;
    message by_futex[ROUNDS], by_signal[ROUNDS];
    uint64_t sent[WAYS][ROUNDS];
    _Atomic uint64_t got[WAYS][ROUNDS][RECEIVERS];
} board;

static board *b;
static char folder[] = "/tmp/notruf-race.XXXXXX";
static char files[WAYS][128], topic[64];
static pid_t children[256];
static int child_count, sockets[RECEIVERS][2], out[WAYS], signal_first;

static void die(const char *what) {
    perror(what);
    for (int i = 0; i < child_count; i++) kill(children[i], SIGKILL);
    exit(1);
}

static message make(int round) {
    message m = {.round = (uint32_t)round};
    memset(m.body, round & 0xff, sizeof m.body);
    return m;
}

static void got(int way, int me, const message *m) {
    const uint64_t now = mach_absolute_time();
    bool right = m->round < ROUNDS;
    for (size_t i = 0; right && i < sizeof m->body; i++) right = m->body[i] == (m->round & 0xff);
    if (!right) { atomic_fetch_add(&b->wrong, 1); return; }
    uint64_t none = 0;
    atomic_compare_exchange_strong(&b->got[way][m->round][me], &none, now);
}

static void here(int way) { atomic_fetch_add(&b->started[way], 1); atomic_fetch_add(&b->ready, 1); }

static void drain(int way, int me, int file, off_t *at) {
    message m;
    while (pread(file, &m, sizeof m, *at) == sizeof m) { got(way, me, &m); *at += sizeof m; }
}

static sqlite3 *database(void) {
    sqlite3 *db;
    if (sqlite3_open(files[SQLITE], &db) != SQLITE_OK) die("sqlite");
    sqlite3_busy_timeout(db, 5000);
    if (sqlite3_exec(db, "PRAGMA journal_mode=WAL; CREATE TABLE IF NOT EXISTS mail(n INTEGER PRIMARY KEY, body BLOB)",
                     0, 0, 0) != SQLITE_OK) die("sqlite setup");
    return db;
}

static void receive(int way, int me) {
    off_t at = 0;
    uint64_t seen = 0;
    const int file = way == KQUEUE || way == NOTIFY ? open(files[way], O_RDONLY) : -1;
    if (way == FUTEX) {
        here(way);
        for (;;) {
            const uint64_t there = atomic_load_explicit(&b->futex, memory_order_acquire);
            while (seen < there) got(way, me, &b->by_futex[seen++]);
            os_sync_wait_on_address(&b->futex, seen, sizeof seen, OS_SYNC_WAIT_ON_ADDRESS_SHARED);
        }
    } else if (way == KQUEUE) {
        const int queue = kqueue();
        struct kevent change, event;
        EV_SET(&change, file, EVFILT_VNODE, EV_ADD | EV_CLEAR, NOTE_WRITE | NOTE_EXTEND, 0, 0);
        if (kevent(queue, &change, 1, 0, 0, 0) < 0) _exit(1);
        here(way);
        for (;;) { drain(way, me, file, &at); kevent(queue, 0, 0, &event, 1, 0); }
    } else if (way == SOCKET) {
        message m;
        here(way);
        for (;;) if (recv(sockets[me][1], &m, sizeof m, 0) == sizeof m) got(way, me, &m);
    } else if (way == NOTIFY) {
        int pipe_end, token, which;
        if (notify_register_file_descriptor(topic, &pipe_end, 0, &token) != NOTIFY_STATUS_OK) _exit(1);
        here(way);
        for (;;) { drain(way, me, file, &at); (void)!read(pipe_end, &which, sizeof which); }
    } else if (way == SIGNAL) {
        sigset_t set;
        int which;
        sigemptyset(&set);
        sigaddset(&set, SIGUSR2);
        here(way);
        for (;;) {
            const uint64_t there = atomic_load_explicit(&b->signalled, memory_order_acquire);
            while (seen < there) got(way, me, &b->by_signal[seen++]);
            sigwait(&set, &which);
        }
    } else {
        sqlite3 *db = database();
        sqlite3_stmt *ask;
        if (sqlite3_prepare_v2(db, "SELECT n, body FROM mail WHERE n > ? ORDER BY n", -1, &ask, 0) != SQLITE_OK) _exit(1);
        usleep((useconds_t)(2000000 / RECEIVERS * me));
        here(way);
        for (;;) {
            sqlite3_bind_int64(ask, 1, (sqlite3_int64)seen);
            while (sqlite3_step(ask) == SQLITE_ROW) {
                message m;
                seen = (uint64_t)sqlite3_column_int64(ask, 0);
                if (sqlite3_column_bytes(ask, 1) == sizeof m) {
                    memcpy(&m, sqlite3_column_blob(ask, 1), sizeof m);
                    got(way, me, &m);
                }
            }
            sqlite3_reset(ask);
            usleep(2000000);
        }
    }
}

static void send_one(int way, int round, sqlite3_stmt *insert) {
    const message m = make(round);
    b->sent[way][round] = mach_absolute_time();
    switch (way) {
    case FUTEX:
        b->by_futex[round] = m;
        atomic_store_explicit(&b->futex, (uint64_t)round + 1, memory_order_release);
        os_sync_wake_by_address_all(&b->futex, sizeof(uint64_t), OS_SYNC_WAKE_BY_ADDRESS_SHARED);
        break;
    case KQUEUE:
    case NOTIFY:
        if (write(out[way], &m, sizeof m) != sizeof m) die("write");
        if (way == NOTIFY) notify_post(topic);
        break;
    case SOCKET:
        for (int i = 0; i < RECEIVERS; i++) if (send(sockets[i][0], &m, sizeof m, 0) != sizeof m) die("send");
        break;
    case SIGNAL:
        b->by_signal[round] = m;
        atomic_store_explicit(&b->signalled, (uint64_t)round + 1, memory_order_release);
        for (int i = 0; i < RECEIVERS; i++) kill(children[signal_first + i], SIGUSR2);
        break;
    default:
        sqlite3_bind_int64(insert, 1, round + 1);
        sqlite3_bind_blob(insert, 2, &m, sizeof m, SQLITE_TRANSIENT);
        if (sqlite3_step(insert) != SQLITE_DONE) die("insert");
        sqlite3_reset(insert);
    }
}

static bool complete(int way, int round) {
    for (int i = 0; i < RECEIVERS; i++) if (!atomic_load(&b->got[way][round][i])) return false;
    return true;
}

static double last_us(int way, int round, double tick_us) {
    uint64_t last = 0;
    for (int i = 0; i < RECEIVERS; i++) {
        const uint64_t one = atomic_load(&b->got[way][round][i]);
        if (!one) return 1e18;
        if (one > last) last = one;
    }
    return (double)(last - b->sent[way][round]) * tick_us;
}

static int ascending(const void *x, const void *y) {
    const double a = *(const double *)x, c = *(const double *)y;
    return (a > c) - (a < c);
}

static void burn(bool disk) {
    volatile uint64_t x = 1;
    static char block[1 << 20];
    char path[160];
    snprintf(path, sizeof path, "%s/load", folder);
    const int file = disk ? open(path, O_RDWR | O_CREAT, 0600) : -1;
    for (off_t at = 0;; at = (at + (off_t)sizeof block) % (64 << 20)) {
        if (disk) { pwrite(file, block, sizeof block, at); if (at == 0) fsync(file); }
        else for (int i = 0; i < 1000000; i++) x = x * 31 + 7;
    }
}

/* By name, because a receiver of notify needs a program of its own: libnotify does not work after a bare fork. */
static void share(bool create) {
    char name[32];
    snprintf(name, sizeof name, "/race.%s", strrchr(folder, '.') + 1);
    const int file = shm_open(name, create ? O_RDWR | O_CREAT | O_EXCL : O_RDWR, 0600);
    if (file < 0 || (create && ftruncate(file, sizeof *b))) die("shm_open");
    b = mmap(0, sizeof *b, PROT_READ | PROT_WRITE, MAP_SHARED, file, 0);
    if (b == MAP_FAILED) die("mmap");
    close(file);
}

static void unshare(void) {
    char name[32];
    snprintf(name, sizeof name, "/race.%s", strrchr(folder, '.') + 1);
    shm_unlink(name);
}

int main(int count, char **arguments) {
    if (count == 5 && !strcmp(arguments[1], "notified")) {
        strlcpy(folder, arguments[2], sizeof folder);
        strlcpy(topic, arguments[3], sizeof topic);
        snprintf(files[NOTIFY], sizeof files[NOTIFY], "%s/%d", folder, NOTIFY);
        share(false);
        receive(NOTIFY, atoi(arguments[4]));
    }
    const char *ci = getenv("CI");
    if (!ci || strcmp(ci, "true")) { fprintf(stderr, "race: only in CI, it loads the machine\n"); return 2; }
    const bool loaded = count > 1 && !strcmp(arguments[1], "load");
    if (!mkdtemp(folder)) die("mkdtemp");
    snprintf(topic, sizeof topic, "dev.ancplua.notruf-race.%d", getpid());
    for (int way = 0; way < WAYS; way++) snprintf(files[way], sizeof files[way], "%s/%d", folder, way);
    share(true);
    out[KQUEUE] = open(files[KQUEUE], O_WRONLY | O_CREAT | O_APPEND, 0600);
    out[NOTIFY] = open(files[NOTIFY], O_WRONLY | O_CREAT | O_APPEND, 0600);
    for (int i = 0; i < RECEIVERS; i++) if (socketpair(AF_UNIX, SOCK_DGRAM, 0, sockets[i])) die("socketpair");
    sigset_t set;
    sigemptyset(&set);
    sigaddset(&set, SIGUSR2);
    sigprocmask(SIG_BLOCK, &set, 0);
    sqlite3_close(database());

    for (int way = 0; way < WAYS; way++) {
        if (way == SIGNAL) signal_first = child_count;
        for (int i = 0; i < RECEIVERS; i++) {
            const pid_t child = fork();
            if (child < 0) die("fork");
            if (!child && way == NOTIFY) {
                char me[8];
                snprintf(me, sizeof me, "%d", i);
                execl(arguments[0], arguments[0], "notified", folder, topic, me, (char *)0);
                _exit(1);
            }
            if (!child) { receive(way, i); _exit(0); }
            children[child_count++] = child;
        }
    }
    for (int waited = 0; atomic_load(&b->ready) < WAYS * RECEIVERS; waited++) {
        if (waited > 1500) {
            for (int way = 0; way < WAYS; way++) fprintf(stderr, "%s: %u started\n", names[way], atomic_load(&b->started[way]));
            unshare();
            die("receivers did not start");
        }
        usleep(10000);
    }
    unshare();
    if (count > 1 && !strcmp(arguments[1], "start")) {
        for (int i = 0; i < child_count; i++) kill(children[i], SIGKILL);
        puts("all started");
        return 0;
    }
    int cores = 0;
    size_t size = sizeof cores;
    sysctlbyname("hw.ncpu", &cores, &size, 0, 0);
    if (loaded) for (int i = 0; i <= 2 * cores; i++) {
        const pid_t child = fork();
        if (child < 0) die("fork");
        if (!child) burn(i == 0);
        children[child_count++] = child;
    }
    usleep(500000);

    for (int round = 0; round < ROUNDS; round++)
        for (int step = 0; step < FAST; step++) {
            const int way = (round + step) % FAST;
            send_one(way, round, 0);
            for (int waited = 0; waited < 5000 && !complete(way, round); waited++) usleep(100);
            usleep(500);    /* so that everybody sleeps again */
        }
    sqlite3 *db = database();
    sqlite3_stmt *insert;
    if (sqlite3_prepare_v2(db, "INSERT INTO mail VALUES(?,?)", -1, &insert, 0) != SQLITE_OK) die("prepare");
    for (int round = 0; round < ROUNDS; round++) { send_one(SQLITE, round, insert); usleep(97000); }
    sleep(5);

    mach_timebase_info_data_t base;
    mach_timebase_info(&base);
    const double tick_us = (double)base.numer / base.denom / 1000;
    static double times[WAYS][ROUNDS];
    int won[WAYS] = {0};
    for (int way = 0; way < WAYS; way++)
        for (int round = 0; round < ROUNDS; round++) times[way][round] = last_us(way, round, tick_us);
    for (int round = 0; round < ROUNDS; round++) {
        int best = 0;
        for (int way = 1; way < WAYS; way++) if (times[way][round] < times[best][round]) best = way;
        won[best]++;
    }
    printf("### %s, %d cores, %d rounds, %d receivers\n\n", loaded ? "Under load" : "At rest", cores, ROUNDS, RECEIVERS);
    printf("Time until the last receiver has the message, in microseconds.\n\n");
    printf("| Way | Arrived | First in | Median | 99 %% | Slowest |\n| --- | ---: | ---: | ---: | ---: | ---: |\n");
    for (int way = 0; way < WAYS; way++) {
        int arrived = 0;
        for (int round = 0; round < ROUNDS; round++)
            for (int i = 0; i < RECEIVERS; i++) arrived += atomic_load(&b->got[way][round][i]) != 0;
        qsort(times[way], ROUNDS, sizeof(double), ascending);
        printf("| %s | %d of %d | %d | %.0f | %.0f | ", names[way], arrived, ROUNDS * RECEIVERS, won[way],
               times[way][ROUNDS / 2], times[way][ROUNDS * 99 / 100]);
        if (times[way][ROUNDS - 1] > 1e17) printf("missing |\n"); else printf("%.0f |\n", times[way][ROUNDS - 1]);
    }
    printf("\nDamaged messages: %u\n\n", atomic_load(&b->wrong));
    for (int i = 0; i < child_count; i++) kill(children[i], SIGKILL);
    while (wait(0) > 0) {}
    return 0;
}
