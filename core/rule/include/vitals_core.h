/* The sealed core of Vitals: what it may cost, and who runs next.
 *
 * Every function here is pure. Same input, same result: no clock, no file, no process, no global.
 * The guard (core/guard) and the adapter host (core/host) read the world, ask these functions,
 * and do what they answer. Nothing else in Vitals decides about cost.
 *
 * Sealed: a changed byte in core/ stops the build (core/rule/seal.cpp). New features are adapters,
 * see adapters/README.md. The limits come from docs/definition-of-done.md. */
#ifndef VITALS_CORE_H
#define VITALS_CORE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* ---- The promise ------------------------------------------------------------------------- */

enum {
    /* Definition of Done: at most 5 % of one core as a mean over any ten minutes, 500 MB. */
    VC_PROMISE_PPM = 50000,
    VC_PROMISE_WINDOW_S = 600,
    VC_PROMISE_RAM_MB = 500,
};

/* CPU time is a purse. It fills at a fixed rate up to a fixed size, and running empties it. Three
 * groups have one each, so none can use up what another needs: the menu bar process, the adapter
 * host with its adapters (alarms and the agent list come through it), and everything else the menu
 * bar starts, which is windows and tools. What a group leaves unused flows on: adapters, windows,
 * menu bar. Over any time T all of Vitals can use at most all sizes + all rates * T, plus what one
 * check overlooks: 5.6 s + 3.9 % of 600 s = 29 s, which leaves 1 s of the promised 30 s for that. */
typedef enum { VC_ADAPTERS = 0, VC_WINDOWS = 1, VC_MENU_BAR = 2, VC_GROUPS = 3 } vc_group;
#define VC_ADAPTERS_RATE_PPM INT64_C(8000)
#define VC_ADAPTERS_PURSE_US INT64_C(2000000)
#define VC_WINDOWS_RATE_PPM INT64_C(13000)
#define VC_WINDOWS_PURSE_US INT64_C(1600000)
#define VC_MENU_BAR_RATE_PPM INT64_C(18000)
#define VC_MENU_BAR_PURSE_US INT64_C(2000000)
/* A paused group continues once this much is saved. Small on purpose: a group without debt then
 * pauses for less than three seconds at a time, so even a throttled Vitals moves that often. */
#define VC_RESUME_US INT64_C(36000)
/* A window that never recovers is ended after this time. The menu bar is never ended for CPU. */
#define VC_END_AFTER_US INT64_C(120000000)

#define VC_RAM_SOFT_BYTES INT64_C(400000000)
#define VC_RAM_HARD_BYTES INT64_C(500000000)

/* ---- The rule: guard ----------------------------------------------------------------------- */

typedef struct {
    int64_t left_us[VC_GROUPS];         /* what is in each purse; below zero is debt */
    uint64_t over_since_us[VC_GROUPS];  /* since when a group has not recovered; 0 while it is fine */
    bool paused[VC_GROUPS];
    uint64_t at_us;                     /* time of the last step */
} vc_budget;

typedef struct {
    uint64_t now_us;                    /* any clock that only moves forward */
    int64_t cpu_us[VC_GROUPS];          /* CPU time used since the last step */
    int64_t ram[VC_GROUPS];             /* bytes held now */
} vc_sample;

typedef enum {
    VC_RUN = 0,               /* within budget */
    VC_SLOW = 1,              /* less than half is left: the app refreshes less and says so */
    VC_PAUSE = 2,             /* empty: do not run until the purse has filled again */
    VC_END = 3,               /* end the most expensive one; for the menu bar: restart it */
} vc_action;

typedef struct {
    vc_budget budget;
    vc_action action[VC_GROUPS];
    uint64_t check_in_us;     /* when to look again */
} vc_verdict;

vc_budget vc_budget_full(uint64_t now_us);
vc_verdict vc_judge(vc_budget before, vc_sample sample);

/* An empty purse of the windows does not stop all of them. The most expensive are held first, until
 * what the rest used lately fits into half of what comes in. So a cheap window stays live beside
 * one that runs wild. `recent_us` is what vc_recent keeps for each window. */
int64_t vc_recent(int64_t before_us, uint64_t elapsed_us, int64_t used_us);
void vc_hold(const int64_t *recent_us, bool *held, int count);

/* ---- The rule: adapter host --------------------------------------------------------------- */

/* All adapters together get one share. One more adapter means each is asked less often, never that
 * Vitals costs more. Each has an equal part of it, and what one does not need goes to those that
 * can use it, so an expensive adapter waits for itself and the others do not wait for it. Two kinds
 * have a small share besides that no other adapter can touch: alarms, and the live list of agents,
 * which has to show a change within three seconds. */
typedef enum { VC_LANE_SHARED = 0, VC_LANE_ALARM = 1, VC_LANE_LIVE = 2, VC_LANES = 3 } vc_lane;
#define VC_SHARED_RATE_PPM INT64_C(4000)
#define VC_SHARED_PURSE_US INT64_C(1000000)
#define VC_ALARM_RATE_PPM INT64_C(1000)
#define VC_ALARM_PURSE_US INT64_C(200000)
#define VC_LIVE_RATE_PPM INT64_C(2000)
#define VC_LIVE_PURSE_US INT64_C(200000)
/* A live answer that costs no more than this comes at least every three seconds, whatever else runs. */
#define VC_LIVE_ANSWER_US INT64_C(5000)
#define VC_LIVE_WITHIN_US INT64_C(3000000)
/* One answer may take this long, and cost this much CPU time, before the adapter is ended. What it
 * may cost grows with what the last one did (vc_allowance): so nobody can be surprised by more than
 * a little, and one that needs more is asked again at once with more room. */
#define VC_FIRST_COST_US INT64_C(100000)
#define VC_ANSWER_COST_US INT64_C(1000000)
/* How far cheap adapters may go on while an expensive one has emptied the shared purse. */
#define VC_SHARED_FLOOR_US INT64_C(-300000)
#define VC_ANSWER_US INT64_C(5000000)
/* Between two questions an adapter stands still. The host looks after this long whether it does, and
 * ends one that used more than this. */
#define VC_LOOK_AGAIN_US INT64_C(100000)
#define VC_STILL_US INT64_C(20000)
/* An adapter that failed this often in a row is asked once a minute until it answers again. */
#define VC_RETRY_US INT64_C(60000000)
enum { VC_MAX_STRIKES = 3, VC_MAX_ADAPTERS = 64 };
#define VC_MIN_EVERY_US INT64_C(1000000)
/* All adapters together may hold this much memory; above it the largest one is ended. */
#define VC_ADAPTERS_RAM_BYTES INT64_C(100000000)

typedef struct {
    uint64_t every_us;        /* how often the adapter would like to be asked */
    uint64_t asked_us;        /* when it was last asked, 0 for never */
    int64_t cost_us;          /* what its last answer cost */
    int strikes;              /* answers in a row that failed or came too late */
    bool busy;                /* asked and not yet answered */
    bool woken;               /* something it watches has changed: ask as soon as the budget allows */
    vc_lane lane;             /* from vc_lane_of */
} vc_adapter;

typedef struct {
    int64_t left_us[VC_LANES];            /* the one of the shared lane is the sum of `own_us` */
    int64_t own_us[VC_MAX_ADAPTERS];      /* each adapter's part of the shared purse */
    uint64_t at_us;
} vc_purse;

typedef struct {
    vc_purse purse;
    int index;                /* the adapter to ask now, or -1 */
    uint64_t wait_us;         /* with -1: how long to sleep */
} vc_turn;

/* Which adapters are alarms or live is part of the seal, not something they say about themselves. */
vc_lane vc_lane_of(const char *name);

vc_purse vc_purse_full(int count, uint64_t now_us);
/* Who is asked now. One adapter answers at a time; alarms and the live list do not wait for it. */
vc_turn vc_next(vc_purse purse, const vc_adapter *adapters, int count, uint64_t now_us);
int64_t vc_allowance(vc_adapter adapter);
/* Books one answer: takes its cost from the purse and returns the adapter as it is afterwards. */
vc_purse vc_pay(vc_purse purse, const vc_adapter *adapters, int index, int64_t cost_us);
vc_adapter vc_answered(vc_adapter adapter, uint64_t asked_us, int64_t cost_us, bool ok);

/* ---- The rule: agents ----------------------------------------------------------------------- */

/* Alexander, 2026-12-24: every agent that lives on the Mac puts itself on the mail list. After one
 * minute it is told to, after three it is told to read its mail, after four it is ended with
 * everything it started. Whoever is on any mail list, local or cloud, is immune. These functions
 * only say what is due. Somebody else does it, and tells them what became of it. */
#define VC_TELL_SIGN_IN_US INT64_C(60000000)
#define VC_TELL_READ_MAIL_US INT64_C(180000000)
#define VC_END_AGENT_US INT64_C(240000000)
/* A message that did not arrive is sent again after this time. */
#define VC_SEND_AGAIN_US INT64_C(30000000)
/* Lists read longer ago than this say nothing about now. */
#define VC_LIST_FRESH_US INT64_C(10000000)

typedef enum { VC_ROLE_NONE = 0, VC_ROLE_ORCHESTRATOR = 1, VC_ROLE_WORKER = 2 } vc_role;

/* What became of the last message to an agent. */
typedef enum {
    VC_NOT_DELIVERED = 0,     /* not sent, on its way, or lost */
    VC_DELIVERED = 1,         /* it reached the session, which has not answered */
    VC_ACK = 2,
    VC_NACK = 3,              /* answered that it cannot: a "Human:" line should follow */
} vc_receipt;

typedef struct {
    bool subagent;            /* started by another agent; it answers to that one */
    bool on_this_mac;         /* a process on this Mac that a signal can reach */
    bool listed;              /* any mail list names it, local or cloud */
    vc_role role;             /* what the mail list says it is */
    bool asks_human;          /* it has an open "Human:" line, or that cannot be told right now */
} vc_agent;

typedef struct {
    bool readable;            /* the last attempt to read all mail lists succeeded */
    uint64_t read_us;         /* when that attempt began */
} vc_mail_list;

typedef enum {
    VC_ROW_UNKNOWN = 0,       /* the lists cannot be read: keep the last row and say so */
    VC_ROW_WAKE = 1,          /* no address yet: nothing but the button that wakes it */
    VC_ROW_CHOOSE = 2,        /* has an address, but is neither orchestrator nor worker yet */
    VC_ROW_ORCHESTRATOR = 3,
    VC_ROW_WORKER = 4,
    VC_ROW_SUBAGENT = 5,      /* under its main agent, never a row of its own */
} vc_row;

vc_row vc_row_of(vc_agent agent, vc_mail_list lists, uint64_t now_us);

typedef enum {
    VC_DO_NOTHING = 0,
    VC_DO_TELL_SIGN_IN = 1,   /* "sign in as orchestratorN or workerN; if you cannot tell which, add a
                                 Human: line that explains the problem". Needs an ack or nack. */
    VC_DO_TELL_READ_MAIL = 2, /* "read your mail". Wakes it. Needs an ack or nack. */
    VC_DO_END_AGENT = 3,      /* end it and what it started. Said once in the life of a process. */
} vc_due;

/* Kept per agent process: a new process starts with an empty one, also under the same number. */
typedef struct {
    int64_t waited_us;        /* the clock of this agent, see vc_sign_in_step */
    uint64_t at_us;           /* the last step */
    uint64_t told_us;         /* when the last message was due */
    vc_due told;              /* the last message */
    uint64_t over_us;         /* when the time was up; 0 before */
    bool immune;              /* it was on a list once. Stays so while the process lives */
    bool ended;
} vc_deadline;

typedef struct {
    vc_deadline deadline;
    vc_due due;               /* to do now */
    int64_t left_us;          /* time left on its clock, to show beside the button */
} vc_sign_in;

/* The clock only runs while the lists are readable and fresh, no "Human:" line of the agent is open
 * and its last message has arrived. So a broken list, a lost message, sleep or a throttled Vitals
 * can end nobody, and after each message it has the full time. Before the end the lists have to be
 * read once more. `receipt` belongs to the message in `before.told`. An ack alone stops nothing. */
vc_sign_in vc_sign_in_step(vc_deadline before, vc_agent agent, vc_mail_list lists, vc_receipt receipt, uint64_t now_us);

/* ---- The seal ------------------------------------------------------------------------------ */

/* Digest of every sealed file, the value the build compared itself against. */
uint64_t vc_seal(void);

#ifdef __cplusplus
}
#endif
#endif
