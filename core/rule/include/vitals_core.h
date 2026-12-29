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
 * menu bar. An empty menu bar also gets what the windows hold above half their purse. Over any time T all
 * of Vitals can use at most all sizes + all rates * T, plus what one look overlooks: 10.6 s + 3 % of 600 s
 * = 28.6 s. The rest of the promised 30 s is for that, and the guard looks again before all cores together
 * could use more than what is left of the 30 s. The sizes are for use, which comes in bursts: seconds of
 * scrolling and a menu that opens cost 6.9 s within a minute, at 2.1 % over ten minutes (2026-12-28).
 *
 * The menu bar is never held. It has the menu and every window, and one that stands still keeps the keyboard of the
 * whole Mac: on 2026-12-29 Alexander could not type in any app for that. An empty purse only makes it slow, so its
 * use can go beyond the promise for a while. What bounds it is the emergency below. */
typedef enum { VC_ADAPTERS = 0, VC_WINDOWS = 1, VC_MENU_BAR = 2, VC_GROUPS = 3 } vc_group;
#define VC_ADAPTERS_RATE_PPM INT64_C(8000)
#define VC_ADAPTERS_PURSE_US INT64_C(2400000)
#define VC_WINDOWS_RATE_PPM INT64_C(6000)
#define VC_WINDOWS_PURSE_US INT64_C(3000000)
#define VC_MENU_BAR_RATE_PPM INT64_C(16000)
#define VC_MENU_BAR_PURSE_US INT64_C(5200000)
/* A paused group continues once this much is saved. Small on purpose, so that even a throttled Vitals
 * moves every three seconds. */
#define VC_RESUME_US INT64_C(36000)
/* What an empty menu bar borrows from the windows, and the shortest wait between two looks at a guest. */
#define VC_SLICE_US INT64_C(24000)
#define VC_NAP_US INT64_C(20000)            /* the guard never looks more often than this */
/* All of Vitals used this much in ten minutes, twice the promise: that is no use any more but a program that runs
 * wild. The menu bar is ended with everything it started, and again each time launchd starts it, until the ten
 * minutes hold less. With those starts it comes to 13 % at most. One that has ended gives the keyboard back. */
#define VC_EMERGENCY_US INT64_C(60000000)
/* A window that goes on spending all it gets is ended after this time. One that only pays for what is over is not. */
#define VC_END_AFTER_US INT64_C(120000000)

#define VC_RAM_SOFT_BYTES INT64_C(400000000)
#define VC_RAM_HARD_BYTES INT64_C(500000000)

/* ---- The rule: guard ----------------------------------------------------------------------- */

typedef struct {
    int64_t left_us[VC_GROUPS];         /* what is in each purse; below zero is debt */
    int64_t turn_us[VC_GROUPS];         /* the level at which a running group pauses, a paused one goes on */
    uint64_t over_since_us[VC_GROUPS];  /* since when a group has not recovered; 0 while it is fine */
    int64_t over_left_us[VC_GROUPS];    /* and what was in its purse then */
    bool paused[VC_GROUPS];
    int64_t minute_us[VC_PROMISE_WINDOW_S / 60 + 1];  /* used by all, in the last minutes */
    uint64_t at_us;                     /* time of the last step */
} vc_budget;

typedef struct {
    uint64_t now_us;                    /* any clock that only moves forward */
    int64_t cpu_us[VC_GROUPS];          /* CPU time used since the last step */
    int64_t ram[VC_GROUPS];             /* bytes held now */
    int cores;                          /* how many can work at the same time; 0 if that is not known */
} vc_sample;

typedef enum {
    VC_RUN = 0,               /* within budget */
    VC_SLOW = 1,              /* less than half is left: the app refreshes less and says so */
    VC_PAUSE = 2,             /* empty: do not run until the purse has filled again; never the menu bar */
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
#define VC_SHARED_PURSE_US INT64_C(600000)
#define VC_ALARM_RATE_PPM INT64_C(1000)
#define VC_ALARM_PURSE_US INT64_C(200000)
#define VC_LIVE_RATE_PPM INT64_C(2000)
#define VC_LIVE_PURSE_US INT64_C(200000)
/* A live answer that costs no more than this comes at least every three seconds, whatever else runs. The
 * list of agents costs 0.6 ms. On the efficiency cores, where a hot Mac runs it, the same work took up to
 * six times the CPU time (the scans of Vitals: 11.3 % instead of 1.7 to 2.5 %, on the Mac on 2026-12-24). */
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
/* So long after a message or an answer an agent has to do something, also one that is idle and cold. */
#define VC_SPARE_US INT64_C(60000000)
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

typedef enum {
    VC_TOUCH_NEVER = 0,       /* nobody has asked vc_touch_of yet: nothing at all, not even on a click */
    VC_TOUCH_BY_HAND = 1,     /* Neon, and what is not known: only what Alexander does, see vc_may_touch */
    VC_TOUCH_FREELY = 2,
} vc_touch;

typedef struct {
    bool subagent;            /* started by another agent; it answers to that one */
    bool on_this_mac;         /* a process on this Mac that a signal can reach */
    bool listed;              /* any mail list names it, local or cloud, also when its time there has run out */
    vc_role role;             /* what the mail list says it is */
    bool asks_human;          /* it has an open "Human:" line, or that cannot be told right now */
    bool reachable;           /* Vitals has a way to wake it and to see its ack. Unknown is no */
    bool idle;                /* it waits for its next prompt. Unknown is no */
    bool cold;                /* its prompt cache has run out. Unknown is no */
    vc_touch touch;           /* from vc_touch_of */
    vc_touch below;           /* the least of what may be done to anybody it started, freely when it started
                                 nobody. An orchestrator among them counts as by hand. Unknown is never */
    bool listed_below;        /* one of those is on a mail list */
} vc_agent;

typedef enum { VC_PLATFORM_UNKNOWN = 0, VC_PLATFORM_CLAUDE = 1, VC_PLATFORM_NEON = 2 } vc_platform;

/* What may be done to a session. Touching is a message, waking it, compacting it, ending it. Alexander
 * looks after the Neon sessions (agy) without Vitals (2026-12-24). This comes before every other rule here. */
vc_touch vc_touch_of(vc_platform platform);

/* Everything that Vitals can do to a session, and on whose word. Mail that somebody writes to an address, a
 * worker's report to @orchestrator for one, is agent-mail's to deliver and is not asked here. */
typedef enum { VC_DEED_END = 0, VC_DEED_WAKE = 1, VC_DEED_COMPACT = 2, VC_DEED_MESSAGE = 3 } vc_deed;
typedef enum {
    VC_WORD_NONE = 0,         /* Vitals or an agent does it by itself */
    VC_WORD_FOR_MANY = 1,     /* Alexander's click on something for several sessions, as "Close N" or "All agents" */
    VC_WORD_FOR_ONE = 2,      /* Alexander's click for this session alone */
} vc_word;

/* Whether that may be done. A session that is touched by hand is never one of many, except for a message
 * that Alexander writes to all agents. */
bool vc_may_touch(vc_touch touch, vc_deed deed, vc_word word);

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
    VC_ROW_PROTECTED = 6,     /* never to be touched, and no address or role yet or no list to tell: its name
                                 without any button */
} vc_row;

vc_row vc_row_of(vc_agent agent, vc_mail_list lists, uint64_t now_us);

typedef enum {
    VC_DO_NOTHING = 0,
    VC_DO_TELL_SIGN_IN = 1,   /* "sign in as orchestrator-N or worker-N; if you cannot tell which, add a
                                 Human: line that explains the problem". Needs an ack or nack. */
    VC_DO_TELL_READ_MAIL = 2, /* "read your mail". Wakes it. Needs an ack or nack. */
    VC_DO_END_AGENT = 3,      /* end it and what it started. Said once in the life of a process, and never
                                 while it started somebody who is protected or on a mail list. */
} vc_due;

/* Kept per agent process: a new process starts with an empty one, also under the same number. */
typedef struct {
    int64_t waited_us;        /* the clock of this agent, see vc_sign_in_step */
    uint64_t at_us;           /* the last step */
    uint64_t told_us;         /* when the last message was due */
    vc_due told;              /* the last message */
    uint64_t over_us;         /* when it was to be ended first; 0 while it is not */
    int64_t spared_us;        /* so long idle and cold does not count yet: it was just told or answered something */
    bool immune;              /* it was on a list once. Stays so while the process lives */
    bool ended;
} vc_deadline;

/* What to show beside an agent. */
typedef enum {
    VC_CLOCK_IMMUNE = 0,      /* on a list, or not meant: a subagent, an agent elsewhere */
    VC_CLOCK_RUNS = 1,        /* `left_us` is the time it still has */
    VC_CLOCK_UNREACHABLE = 2, /* Vitals cannot talk to it. It is never ended for that */
    VC_CLOCK_ASKS_HUMAN = 3,  /* stands while its "Human:" line is open */
    VC_CLOCK_STANDS = 4,      /* stands because the lists cannot be read or the last message has not arrived */
    VC_CLOCK_COLD = 5,        /* idle and cold: ended as soon as the lists were read once more */
    VC_CLOCK_ENDED = 6,
    VC_CLOCK_PROTECTED = 7,   /* nothing happens to it by itself, see vc_touch */
    VC_CLOCK_SHELTERS = 8,    /* its time is over, but it started somebody who has to stay */
} vc_clock;

typedef struct {
    vc_deadline deadline;
    vc_due due;               /* to do now */
    vc_clock clock;
    int64_t left_us;          /* time left on its clock, to show beside the button */
} vc_sign_in;

/* The clock only runs while the lists are readable and fresh, no "Human:" line of the agent is open
 * and its last message has arrived. So a broken list, a lost message, sleep or a throttled Vitals
 * can end nobody, and after each message it has the full time. Before the end the lists have to be
 * read once more. `receipt` belongs to the message in `before.told`. An ack alone stops nothing. An agent
 * whose "Human:" line is closed has a full minute to act on the answer. One that is on no list, idle and
 * cold is ended without the four minutes, but not within a minute after a message or an answer reached it.
 * One that Vitals cannot reach is never ended, nor one that started somebody who is protected or on a list.
 * For one that is protected nothing is ever due, and its clock stands. All times come from one clock. */
vc_sign_in vc_sign_in_step(vc_deadline before, vc_agent agent, vc_mail_list lists, vc_receipt receipt, uint64_t now_us);

/* Whether an orchestrator may have `child` ended: only what it started itself. `started` means that the
 * process tree shows it; what is not known, as for an agent in tmux, was started by somebody else. Being
 * on a mail list protects from the clock above, not from this. Another orchestrator is never a child, and
 * a protected session is never ended, nor a child that started one. */
bool vc_may_end_child(vc_agent orchestrator, vc_agent child, bool started, vc_mail_list lists, uint64_t now_us);

/* ---- The seal ------------------------------------------------------------------------------ */

/* Digest of every sealed file, the value the build compared itself against. */
uint64_t vc_seal(void);

#ifdef __cplusplus
}
#endif
#endif
