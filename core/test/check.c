/* Checks of the rule, with no clock and no process. Sealed. Each one plays a hostile or an honest
 * load through the pure functions and holds the promise of the Definition of Done against it. */
#include "vitals_core.h"

#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int failures;
#define CHECK(ok, ...) do { if (!(ok)) { failures++; printf("FAIL  " __VA_ARGS__); printf("\n"); } } while (0)

static uint64_t seed;
static uint64_t dice(uint64_t sides) {
    seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17;
    return sides ? seed % sides : 0;
}

enum { STEPS = 2000000, CORES = 10 };
#define PURSES (VC_ADAPTERS_PURSE_US + VC_WINDOWS_PURSE_US + VC_MENU_BAR_PURSE_US)
#define RATES (VC_ADAPTERS_RATE_PPM + VC_WINDOWS_RATE_PPM + VC_MENU_BAR_RATE_PPM)
static uint64_t times[STEPS + 1];
static int64_t used[STEPS + 1];   /* running sum */

/* What the processes try to use, per second of running, in cores times a million. */
typedef int64_t (*load)(uint64_t now_us);
static int64_t nothing(uint64_t now) { (void)now; return 0; }
static int64_t one_core(uint64_t now) { (void)now; return 1000000; }
static int64_t ten_cores(uint64_t now) { (void)now; return 10000000; }
static int64_t todays_bug(uint64_t now) { (void)now; return 100000; }            /* the 10 % of 2026-12-23 */
static int64_t bursts(uint64_t now) { return now / 1000000 % 37 < 5 ? 2000000 : 5000; }
static int64_t idle(uint64_t now) { (void)now; return 3400; }                    /* 0.34 %, 2026-12-10 */
static int64_t menu(uint64_t now) { (void)now; return 15310; }                   /* 1.53 %, menu open */
static int64_t honest_adapters(uint64_t now) { (void)now; return 7500; }
/* Just within what comes in, and once an hour all cores for a second. */
static int64_t steady(uint64_t now, int64_t usual) { return now / 1000000 % 3600 == 3000 ? CORES * INT64_C(1000000) : usual; }
static int64_t steady_menu(uint64_t now) { return steady(now, 15500); }
static int64_t steady_windows(uint64_t now) { return steady(now, 5500); }
static int64_t one_expensive_second(uint64_t now) { return now / 1000000 == 1000 ? CORES * INT64_C(1000000) : 5000; }
static int64_t tool_beside_a_window(uint64_t now) { return now / 1000000 == 1000 ? 3500000 : 5000; }
static int64_t expensive_to_open(uint64_t now) { return now < 5000000 ? 800000 : 5000; }
/* Seconds of scrolling and then the menu, with the helpers that it starts, as measured on 2026-12-28. */
static int64_t scroll_and_menu(uint64_t now) { return now / 1000000 % 300 < 30 ? 160000 : 4000; }
static int64_t its_helpers(uint64_t now) { return now / 1000000 % 300 < 30 ? 66667 : 2000; }
/* Four minutes in a panel at 5.5 % with its helpers. */
static int64_t in_a_panel(uint64_t now) { return now / 1000000 % 900 < 240 ? 35000 : 4000; }
static int64_t beside_the_panel(uint64_t now) { return now / 1000000 % 900 < 240 ? 20000 : 2000; }
/* Typing in Message agents for five minutes of each half hour, at the 15 % that it cost on 2026-12-29. */
static int64_t typing(uint64_t now) { return now / 1000000 % 1800 < 300 ? 150000 : 9400; }
static int64_t random_load(uint64_t now) { (void)now; return dice(4) ? (int64_t)dice(60000) : (int64_t)dice(10000000); }

/* The most in ten minutes while something runs wild: the emergency at 10 %, and what launchd's new starts cost after it. */
#define WILD 13.5
typedef struct { double worst_window, paused_s[VC_GROUPS], looks_per_s; int ended, emergencies; } result;
static bool gets_away;     /* the windows are helpers that a hold never catches; only the menu bar starts new ones */

/* A paused group uses nothing; a running one uses what it tries to. After an emergency launchd starts the menu bar again
 * every ten seconds and the guard ends it at the next look: 0.3 s of CPU each time, and nothing beside it. */
static result play(load menu_bar, load windows, load adapters, uint64_t hours) {
    const load tries[VC_GROUPS] = {adapters, windows, menu_bar};
    vc_budget budget = vc_budget_full(0);
    uint64_t now = 0, nap = VC_NAP_US;
    bool emergency = false;
    result r = {0};
    int n = 0, tail = 0;
    times[0] = 0; used[0] = 0;
    while (now < hours * UINT64_C(3600000000) && n < STEPS) {
        now += nap;
        vc_sample s = {.now_us = now, .cores = CORES, .ram = {adapters != nothing}};
        int64_t sum = 0;
        for (int g = 0; g < VC_GROUPS; g++) {
            const bool runs = !budget.paused[g] || (g == VC_WINDOWS && gets_away && !budget.paused[VC_MENU_BAR]);
            if (budget.paused[g]) r.paused_s[g] += (double)nap / 1e6;
            if (emergency) s.cpu_us[g] = g == VC_MENU_BAR ? (int64_t)nap * 3 / 100 : 0;
            else if (runs) s.cpu_us[g] = tries[g](now) * (int64_t)nap / 1000000;
            sum += s.cpu_us[g];
        }
        /* No more than the Mac has. */
        const int64_t most = CORES * (int64_t)nap;
        if (sum > most) {
            const int64_t tried = sum;
            sum = 0;
            for (int g = 0; g < VC_GROUPS; g++) sum += s.cpu_us[g] = s.cpu_us[g] * most / tried;
        }
        const vc_verdict v = vc_judge(budget, s);
        CHECK(!v.budget.paused[VC_MENU_BAR] && v.action[VC_MENU_BAR] != VC_PAUSE, "the menu bar was held");
        budget = v.budget;
        for (int g = 0; g < VC_MENU_BAR; g++) r.ended += v.action[g] == VC_END;
        r.emergencies += v.action[VC_MENU_BAR] == VC_END && !emergency;
        emergency = v.action[VC_MENU_BAR] == VC_END;
        nap = v.check_in_us;
        CHECK(nap >= VC_NAP_US && nap <= 1000000, "check interval %" PRIu64, nap);
        n++;
        times[n] = now;
        used[n] = used[n - 1] + sum;
        const uint64_t window = (uint64_t)VC_PROMISE_WINDOW_S * 1000000u;
        while (now - times[tail] > window) tail++;
        const double share = 100.0 * (double)(used[n] - used[tail]) / (double)window;
        if (share > r.worst_window) r.worst_window = share;
    }
    CHECK(n < STEPS, "the play was cut short after %.1f h", (double)now / 3.6e9);
    r.looks_per_s = 1e6 * n / (double)now;
    return r;
}

static void budget_checks(void) {
    const struct { const char *name; load menu_bar, windows, adapters; double limit; } plays[] = {
        {"idle", idle, nothing, nothing, 5}, {"menu open", menu, nothing, nothing, 5},
        {"a window that never stops", idle, one_core, nothing, 5}, {"the menu bar itself runs wild", one_core, nothing, nothing, WILD},
        {"everything runs wild", one_core, one_core, one_core, WILD}, {"10 % as on 2026-12-23", todays_bug, nothing, nothing, WILD},
        {"the same in a window", idle, todays_bug, nothing, 5}, {"bursts", bursts, bursts, bursts, WILD},
        {"ten cores at once", idle, ten_cores, nothing, 5}, {"random", random_load, random_load, random_load, WILD},
        {"steady, then one second of all", steady_menu, steady_windows, honest_adapters, 5},
        {"the same in the menu bar", steady_menu, nothing, nothing, 5}, {"all wild on ten cores", ten_cores, ten_cores, ten_cores, WILD},
        {"one expensive second", one_expensive_second, idle, honest_adapters, 5},
    };
    for (size_t i = 0; i < sizeof plays / sizeof plays[0]; i++) {
        seed = UINT64_C(88172645463325252);
        const result r = play(plays[i].menu_bar, plays[i].windows, plays[i].adapters, 4);
        printf("      %-30s worst ten minutes %5.2f %%, emergencies %d, paused: windows %5.0f s, ended %d, %.1f looks a second\n",
               plays[i].name, r.worst_window, r.emergencies, r.paused_s[VC_WINDOWS], r.ended, r.looks_per_s);
        CHECK(r.emergencies == 0 || plays[i].limit > 5, "%s: an emergency within the promise", plays[i].name);
        CHECK(r.worst_window <= plays[i].limit, "%s: %.2f %% over ten minutes", plays[i].name, r.worst_window);
    }
    /* The point of three purses: whatever one group does, the others go on. */
    const load any[] = {nothing, one_core, ten_cores};
    for (int w = 0; w < 3; w++) for (int a = 0; a < 3; a++) {
        const result r = play(menu, any[w], any[a], 2);
        CHECK(r.emergencies == 0, "wild guests (%d, %d) ended the menu bar", w, a);
        CHECK(r.paused_s[VC_MENU_BAR] == 0, "wild guests (%d, %d) paused an open menu", w, a);
        CHECK(play(any[w], any[a], honest_adapters, 2).paused_s[VC_ADAPTERS] == 0, "wild windows or menu bar (%d, %d) paused the alarms", w, a);
    }
    CHECK(play(idle, one_core, nothing, 1).ended > 0, "a window that never recovers was not ended");
    CHECK(play(idle, idle, honest_adapters, 6).ended == 0, "a cheap window was ended");
    CHECK(play(scroll_and_menu, its_helpers, nothing, 4).paused_s[VC_MENU_BAR] == 0, "a menu that opened after some scrolling stood still");
    CHECK(play(in_a_panel, beside_the_panel, nothing, 4).paused_s[VC_MENU_BAR] == 0, "a panel in use for four minutes stood still");
    /* An empty menu bar borrows from the windows, never so much that they are slowed, and never from the alarms. */
    vc_budget empty = vc_budget_full(0);
    empty.left_us[VC_MENU_BAR] = 0;
    const vc_verdict lends = vc_judge(empty, (vc_sample){.cpu_us = {[VC_MENU_BAR] = 1000000}});
    CHECK(lends.action[VC_MENU_BAR] == VC_SLOW && lends.action[VC_WINDOWS] == VC_RUN && lends.budget.left_us[VC_ADAPTERS] == VC_ADAPTERS_PURSE_US
          && lends.budget.left_us[VC_MENU_BAR] + lends.budget.left_us[VC_WINDOWS] == VC_WINDOWS_PURSE_US - 1000000, "borrowing");
    const vc_verdict most_lent = vc_judge(empty, (vc_sample){.cpu_us = {[VC_MENU_BAR] = 9000000}});
    CHECK(most_lent.action[VC_WINDOWS] == VC_RUN && most_lent.budget.left_us[VC_WINDOWS] == VC_WINDOWS_PURSE_US / 2, "it borrowed too much");
    /* Who ends is who goes on spending, not who happens to be open after somebody else's burst. */
    CHECK(play(idle, tool_beside_a_window, honest_adapters, 1).ended == 0, "a window was ended for a tool that was long gone");
    CHECK(play(idle, expensive_to_open, honest_adapters, 1).ended == 0, "a window that was expensive to open was ended");
    /* The menu bar is never held (each step of a play checks it). Use in bursts is no emergency, a program that runs wild is. */
    CHECK(play(typing, idle, honest_adapters, 2).emergencies == 0, "five minutes of typing as on 2026-12-29 were an emergency");
    CHECK(play(one_expensive_second, idle, honest_adapters, 2).emergencies == 0, "one expensive second was an emergency");
    CHECK(play(one_core, nothing, nothing, 1).emergencies > 0, "a menu bar that runs wild goes on");
    CHECK(play(idle, idle, nothing, 1).looks_per_s <= 2.5, "the guard looks too often at a quiet Vitals");
    gets_away = true;
    for (int w = 1; w < 3; w++) {
        const result r = play(idle, any[w], honest_adapters, 4);
        printf("      helpers that no hold catches, %d: worst ten minutes %.2f %%, menu bar paused %.0f s\n", w, r.worst_window, r.paused_s[VC_MENU_BAR]);
        CHECK(r.worst_window <= WILD && r.emergencies > 0, "helpers that get away cost %.2f %%", r.worst_window);
        CHECK(r.paused_s[VC_ADAPTERS] == 0, "helpers that get away paused the alarms");
    }
    gets_away = false;

    /* The bound itself, for any sequence: use <= purses + rates * time + debt at the end. */
    for (int round = 0; round < 2000; round++) {
        seed = (uint64_t)round * UINT64_C(2654435761) + 1;
        vc_budget b = vc_budget_full(0);
        uint64_t now = 0;
        int64_t sum = 0;
        for (int step = 0; step < 200; step++) {
            now += dice(5000000);
            vc_sample s = {.now_us = now, .cores = CORES};
            for (int g = 0; g < VC_GROUPS; g++) sum += s.cpu_us[g] = (int64_t)dice(3000000);
            b = vc_judge(b, s).budget;
            int64_t debt = 0;
            for (int g = 0; g < VC_GROUPS; g++) {
                if (b.left_us[g] < 0) debt -= b.left_us[g];
                CHECK(b.left_us[g] > 0 || b.paused[g] == (g != VC_MENU_BAR), "an empty purse did not pause group %d, or it did pause the menu bar", g);
            }
            if (b.left_us[VC_MENU_BAR] <= -VC_MENU_BAR_PURSE_US) break;     /* more than that it does not owe */
            CHECK(sum <= PURSES + (int64_t)(now * (uint64_t)RATES / 1000000u) + debt, "the bound broke");
        }
    }
    CHECK(PURSES + VC_PROMISE_WINDOW_S * RATES <= (int64_t)VC_PROMISE_WINDOW_S * VC_PROMISE_PPM - 1000000, "the numbers do not add up to the promise");
    CHECK(VC_SHARED_RATE_PPM + VC_ALARM_RATE_PPM + VC_LIVE_RATE_PPM < VC_ADAPTERS_RATE_PPM
          && VC_SHARED_PURSE_US + VC_ALARM_PURSE_US + VC_LIVE_PURSE_US < VC_ADAPTERS_PURSE_US, "honest adapters could reach the guard's limit");

    /* A clock that stands still or a long sleep fills no more than one purse. */
    vc_verdict v = vc_judge(vc_budget_full(100), (vc_sample){.now_us = 50, .cpu_us = {[VC_MENU_BAR] = 1000}});
    CHECK(v.budget.left_us[VC_MENU_BAR] == VC_MENU_BAR_PURSE_US - 1000 && v.budget.at_us == 100, "time ran backwards");
    v = vc_judge(vc_budget_full(0), (vc_sample){.now_us = UINT64_MAX, .cpu_us = {[VC_MENU_BAR] = 1000}});
    CHECK(v.budget.left_us[VC_MENU_BAR] == VC_MENU_BAR_PURSE_US - 1000, "sleep filled the purse twice");
}

/* Which windows are held while their purse is empty. */
static void window_checks(void) {
    bool held[4] = {false};
    vc_hold((const int64_t[]){5000, 900000, 20000}, held, 3);
    CHECK(!held[0] && held[1] && !held[2], "only the wild window is held");
    bool all[4] = {false};
    vc_hold((const int64_t[]){30000, 30000, 30000, 30000}, all, 4);
    CHECK(all[0] + all[1] + all[2] + all[3] == 3, "many windows that are too much together are not held");
    bool none[2] = {false};
    vc_hold((const int64_t[]){10000, 20000}, none, 2);
    CHECK(!none[0] && !none[1], "cheap windows are held");
    CHECK(vc_recent(1000, 10000000, 7) == 7 && vc_recent(1000, 5000000, 0) == 500, "what was used lately fades in ten seconds");
}

/* Seconds until a window that never stops is ended, with a guard that looks a little late, and once 3 s late. */
static double ended_after(uint64_t stall_at) {
    vc_budget budget = vc_budget_full(1);
    uint64_t now = 1, nap = VC_NAP_US;
    bool stalled = false;
    while (now < UINT64_C(600000000)) {
        const uint64_t late = dice(20000), ran = nap + late;
        const bool stall = !stalled && now >= stall_at;
        stalled = stalled || stall;
        now += ran + (stall ? 3000000 : 0);     /* the Mac stands still: nobody uses anything */
        const vc_verdict v = vc_judge(budget, (vc_sample){.now_us = now, .cpu_us = {0, budget.paused[VC_WINDOWS] ? 0 : (int64_t)ran}, .cores = CORES});
        budget = v.budget;
        nap = v.check_in_us;
        if (v.action[VC_WINDOWS] != VC_END) continue;
        CHECK(budget.paused[VC_WINDOWS], "a window is to be ended while none is held");
        break;
    }
    return (double)now / 1e6;
}

static void end_checks(void) {
    double first = 1e9, last = 0;
    for (uint64_t i = 0; i < 2000; i++) {
        const double after = ended_after(5000000 + i * 57500);
        if (after < first) first = after;
        if (after > last) last = after;
    }
    printf("      a window that never stops, and a guard that is late: ended after %.0f to %.0f s\n", first, last);
    CHECK(first > 120 && last < 135, "a window that spends all it gets for two minutes must be ended then, not after %.0f to %.0f s", first, last);
}

static vc_verdict memory(int64_t menu_bar_mb, int64_t windows_mb) {
    return vc_judge(vc_budget_full(0), (vc_sample){.now_us = 1000000, .ram = {0, windows_mb * 1000000, menu_bar_mb * 1000000}});
}

static void memory_checks(void) {
    CHECK(memory(60, 0).action[VC_MENU_BAR] == VC_RUN, "60 MB is fine");
    CHECK(memory(300, 150).action[VC_MENU_BAR] == VC_SLOW && memory(300, 150).action[VC_WINDOWS] == VC_SLOW, "450 MB must slow down");
    CHECK(memory(300, 250).action[VC_WINDOWS] == VC_END && memory(300, 250).action[VC_MENU_BAR] == VC_SLOW, "550 MB must end a window first");
    CHECK(memory(501, 0).action[VC_MENU_BAR] == VC_END, "501 MB in the menu bar must restart it");
    CHECK(memory(501, 100).action[VC_MENU_BAR] == VC_END, "ending windows cannot help here");
}

/* Plays the adapter host: an answer takes as long as it costs, and meanwhile alarms are asked. `changes_us` is how often something
 * changes that the first adapter watches; 0 for never. */
typedef struct { double share, alarm_late_s, slowest_gap_s, slowest_change_s; int asked[VC_MAX_ADAPTERS]; } shift;
static shift work(vc_adapter *a, const int64_t *cost, int count, uint64_t hours, uint64_t changes_us) {
    shift r = {0};
    vc_purse purse = vc_purse_full(count, 1);
    uint64_t now = 1, changed = 0, seen_change = 0, next_change = changes_us;
    int64_t sum = 0;
    uint64_t last[VC_MAX_ADAPTERS] = {0}, ready[VC_MAX_ADAPTERS] = {0};
    const uint64_t end = hours * UINT64_C(3600000000);
    while (now < end) {
        if (changes_us && now >= next_change) {
            if (!changed) changed = next_change;
            a[0].woken = true;
            next_change = now + changes_us;
        }
        for (int i = 0; i < count; i++) {
            if (!a[i].busy || ready[i] > now) continue;
            purse = vc_pay(purse, a, i, cost[i]);
            a[i] = vc_answered(a[i], last[i], cost[i], true);
            sum += cost[i];
            if (i == 0 && seen_change && (double)(now - seen_change) / 1e6 > r.slowest_change_s) r.slowest_change_s = (double)(now - seen_change) / 1e6;
        }
        const vc_turn t = vc_next(purse, a, count, now);
        purse = t.purse;
        if (t.index < 0) {
            uint64_t until = now + t.wait_us;
            if (changes_us && next_change < until) until = next_change;
            for (int i = 0; i < count; i++) if (a[i].busy && ready[i] < until) until = ready[i];
            now = until > now ? until : now + 1;
            continue;
        }
        const int i = t.index;
        if (last[i]) {
            const double gap = (double)(now - last[i]) / 1e6;
            if (gap > r.slowest_gap_s) r.slowest_gap_s = gap;
            if (a[i].lane == VC_LANE_ALARM && gap - (double)a[i].every_us / 1e6 > r.alarm_late_s) r.alarm_late_s = gap - (double)a[i].every_us / 1e6;
        }
        last[i] = now;
        ready[i] = now + (uint64_t)cost[i];
        a[i].busy = true;
        r.asked[i]++;
        if (i == 0) {
            seen_change = changed;
            changed = 0;
            a[i].woken = false;
        }
    }
    /* What never came again is late too. */
    for (int i = 0; i < count; i++) {
        const double gap = (double)(end - last[i]) / 1e6, late = gap - (double)a[i].every_us / 1e6;
        if (gap > r.slowest_gap_s) r.slowest_gap_s = gap;
        if (a[i].lane == VC_LANE_ALARM && late > r.alarm_late_s) r.alarm_late_s = late;
    }
    if (changed && (double)(end - changed) / 1e6 > r.slowest_change_s) r.slowest_change_s = (double)(end - changed) / 1e6;
    r.share = 100.0 * (double)sum / (double)end;
    return r;
}

static void adapter_checks(void) {
    const uint64_t s = 1000000;
    /* One more adapter never costs more: 1, 4, 16 and 64 greedy adapters use the same share. */
    double before = 0;
    for (int count = 1; count <= VC_MAX_ADAPTERS; count *= 4) {
        vc_adapter a[VC_MAX_ADAPTERS] = {0};
        int64_t cost[VC_MAX_ADAPTERS];
        for (int i = 0; i < count; i++) { a[i].every_us = s; cost[i] = 100000; }
        const shift r = work(a, cost, count, 6, 0);
        printf("      %2d greedy adapters: %.3f %% of a core, slowest answer every %.0f s\n", count, r.share, r.slowest_gap_s);
        CHECK(r.share <= 0.41, "%d adapters use %.3f %%", count, r.share);
        CHECK(count == 1 || r.share <= before + 0.01, "%d adapters cost more than fewer", count);
        for (int i = 1; i < count; i++) CHECK(abs(r.asked[i] - r.asked[0]) <= 2, "adapter %d was asked %d times, the first %d", i, r.asked[i], r.asked[0]);
        before = r.share;
    }
    /* The expensive one waits longer for itself; the alarms stay on time beside it, and a change on
     * the mail list is there within three seconds, however often it changes. */
    for (uint64_t changes = 50000; changes <= 600 * s; changes *= 7) {
        vc_adapter a[] = {{.every_us = 60 * s, .lane = VC_LANE_LIVE}, {.every_us = 5 * s, .lane = VC_LANE_ALARM},
                          {.every_us = 5 * s, .lane = VC_LANE_ALARM}, {.every_us = 10 * s}, {.every_us = s}};
        const int64_t cost[] = {VC_LIVE_ANSWER_US, 1000, 2000, 5000, 900000};
        const shift r = work(a, cost, 5, 6, changes);
        printf("      beside a 0.9 s adapter, list changes every %6.2f s: shown after %.2f s at most, alarms %.2f s late, %.3f %% in all\n",
               (double)changes / 1e6, r.slowest_change_s, r.alarm_late_s, r.share);
        CHECK(r.slowest_change_s <= (double)VC_LIVE_WITHIN_US / 1e6, "a change was shown after %.2f s", r.slowest_change_s);
        CHECK(r.alarm_late_s <= 0.01, "an alarm came %.2f s late", r.alarm_late_s);
        CHECK(r.share <= 0.71, "together %.3f %%", r.share);
    }
    /* Three expensive ones, asked first, do not keep five honest ones waiting. */
    vc_adapter mixed[] = {{.every_us = s}, {.every_us = s}, {.every_us = s},
                          {.every_us = 30 * s}, {.every_us = 30 * s}, {.every_us = 30 * s}, {.every_us = 30 * s}, {.every_us = 30 * s}};
    const int64_t costs[] = {900000, 600000, 300000, 10000, 10000, 10000, 10000, 10000};
    const shift m = work(mixed, costs, 8, 6, 0);
    printf("      beside three expensive adapters: honest ones asked %d times of 720, the expensive ones %d, %d and %d times, %.3f %% in all\n",
           m.asked[7], m.asked[0], m.asked[1], m.asked[2], m.share);
    for (int i = 3; i < 8; i++) CHECK(m.asked[i] >= 700, "an honest adapter was asked %d times of 720 beside expensive ones", m.asked[i]);
    CHECK(m.asked[0] >= 3 && m.share <= 0.42, "the expensive ones got %d answers, %.3f %% in all", m.asked[0], m.share);
    /* Nor do honest ones that use all there is keep an expensive one from its part, a seventh here. */
    vc_adapter full[7] = {{.every_us = 60 * s}};
    int64_t prices[7] = {700000};
    for (int i = 1; i < 7; i++) { full[i].every_us = 10 * s; prices[i] = 40000; }
    const shift f = work(full, prices, 7, 24, 0);
    printf("      an expensive adapter beside six that use all there is: asked %d times in a day, the others %d times\n", f.asked[0], f.asked[1]);
    CHECK(f.asked[0] >= 50 && f.share <= 0.41, "an expensive adapter was asked %d times in a day", f.asked[0]);
    CHECK(vc_allowance((vc_adapter){0}) == 100000 && vc_allowance((vc_adapter){.cost_us = 150000}) == 600000
          && vc_allowance((vc_adapter){.cost_us = 900000}) == 1000000, "what an answer may cost");
    /* An alarm that became expensive is no way around the budget. */
    vc_adapter wild[] = {{.every_us = s, .lane = VC_LANE_ALARM}, {.every_us = s, .lane = VC_LANE_LIVE}};
    const int64_t much[] = {500000, 500000};
    CHECK(work(wild, much, 2, 6, 0).share <= 0.75, "expensive alarms escaped the budget");

    /* While an adapter is busy no second one is asked, but an alarm and the live list are. */
    vc_adapter lanes[] = {{.every_us = s, .busy = true}, {.every_us = s}, {.every_us = s, .lane = VC_LANE_ALARM}};
    CHECK(vc_next(vc_purse_full(2, 1), lanes, 2, 1).index == -1, "two adapters at once");
    CHECK(vc_next(vc_purse_full(3, 1), lanes, 3, 1).index == 2, "an alarm waited for a busy adapter");
    /* Three failures in a row and it is asked once a minute; one good answer clears the count. */
    vc_adapter bad = {.every_us = s};
    for (int i = 0; i < 9; i++) bad = vc_answered(bad, 100 * s, 0, false);
    CHECK(vc_next(vc_purse_full(1, 1), &bad, 1, 159 * s).index == -1, "a broken adapter is asked all the time");
    CHECK(vc_next(vc_purse_full(1, 1), &bad, 1, 160 * s).index == 0, "a broken adapter gets no second chance");
    CHECK(vc_answered(bad, s, 0, true).strikes == 0, "a good answer did not clear the strikes");
    CHECK(vc_lane_of("waiting-for-you") == VC_LANE_ALARM && vc_lane_of("agents") == VC_LANE_LIVE
          && vc_lane_of("my-adapter") == VC_LANE_SHARED, "the lanes");
}

/* Runs the minutes of one agent. `world` says what is true at a given second. */
typedef struct { bool unreadable, listed, asks_human, idle, cold, silent_line, listed_below; vc_touch keeps; int age_s; vc_receipt receipt; } seen;
typedef struct { int sign_in, read_mail, end, messages; } told;
static told live(vc_agent agent, seen (*world)(int second), int seconds, int step) {
    vc_deadline d = {0};
    told r = {-1, -1, -1, 0};
    const bool reachable = agent.reachable;
    for (int t = 1; t <= seconds; t += step) {
        const seen w = world(t);
        agent.listed = w.listed;
        agent.asks_human = w.asks_human;
        agent.idle = w.idle;
        agent.cold = w.cold;
        agent.reachable = reachable && !w.silent_line;
        agent.listed_below = w.listed_below;
        agent.below = VC_TOUCH_FREELY - w.keeps;    /* so that a world that does not speak of it has nobody there */
        const uint64_t now = (uint64_t)t * 1000000u;
        const vc_sign_in s = vc_sign_in_step(d, agent, (vc_mail_list){!w.unreadable, now - (uint64_t)w.age_s * 1000000u}, w.receipt, now);
        CHECK(r.end < 0 || s.due == VC_DO_NOTHING, "something was due after the end");
        CHECK(s.due != VC_DO_END_AGENT || (!w.unreadable && !w.listed && !w.asks_human && agent.reachable && w.receipt != VC_NOT_DELIVERED), "ended without the right to");
        CHECK(s.due != VC_DO_END_AGENT || (agent.below == VC_TOUCH_FREELY && !agent.listed_below), "ended with somebody below it who has to stay");
        CHECK(agent.touch == VC_TOUCH_FREELY || (s.due == VC_DO_NOTHING && s.clock == VC_CLOCK_PROTECTED), "something was due for a protected session");
        CHECK((s.due == VC_DO_END_AGENT) <= (s.clock == VC_CLOCK_ENDED), "ended, and it does not say so");
        CHECK(agent.reachable || d.immune || agent.subagent || !agent.on_this_mac || s.clock == VC_CLOCK_UNREACHABLE || s.clock == VC_CLOCK_IMMUNE || s.clock == VC_CLOCK_ENDED || s.clock == VC_CLOCK_PROTECTED, "it cannot be reached, and nothing says so");
        if (s.due == VC_DO_TELL_SIGN_IN && r.sign_in < 0) r.sign_in = t;
        if (s.due == VC_DO_TELL_READ_MAIL && r.read_mail < 0) r.read_mail = t;
        if (s.due == VC_DO_END_AGENT) r.end = t;
        r.messages += s.due == VC_DO_TELL_SIGN_IN || s.due == VC_DO_TELL_READ_MAIL;
        d = s.deadline;
    }
    return r;
}
static seen silent(int t) { (void)t; return (seen){.receipt = VC_DELIVERED}; }
static seen says_yes(int t) { (void)t; return (seen){.receipt = VC_ACK}; }
static seen says_no(int t) { (void)t; return (seen){.receipt = VC_NACK}; }
static seen in_time(int t) { return (seen){.listed = t >= 239, .receipt = VC_ACK}; }
static seen last_moment(int t) { return (seen){.listed = t >= 242, .receipt = VC_ACK}; }
static seen listed_then_gone(int t) { return (seen){.listed = t > 10 && t < 20, .receipt = VC_ACK}; }
static seen listed_in_an_old_list(int t) { return (seen){.listed = t == 100, .age_s = t == 100 ? 90 : 0, .receipt = VC_ACK}; }
static seen unreadable(int t) { (void)t; return (seen){.unreadable = true, .receipt = VC_ACK}; }
static seen stale(int t) { return (seen){.age_s = t, .receipt = VC_ACK}; }       /* read once, never again */
static seen broken_for_a_while(int t) { return (seen){.unreadable = t >= 60 && t < 660, .receipt = VC_ACK}; }
static seen breaks_at_the_end(int t) { return (seen){.unreadable = t >= 241, .receipt = VC_ACK}; }
static seen never_delivered(int t) { (void)t; return (seen){.receipt = VC_NOT_DELIVERED}; }
static seen first_one_late(int t) { return (seen){.receipt = t < 361 ? VC_NOT_DELIVERED : VC_ACK}; }
static seen second_one_lost(int t) { return (seen){.receipt = t < 181 ? VC_ACK : VC_NOT_DELIVERED}; }
static seen asks_forever(int t) { return (seen){.asks_human = t >= 100, .receipt = VC_NACK}; }
static seen asks_then_answered(int t) { return (seen){.asks_human = t >= 100 && t < 4000, .receipt = VC_NACK}; }

static seen asks_at_the_end(int t) { return (seen){.asks_human = t >= 241 && t < 4000, .receipt = VC_NACK}; }
static seen from_the_future(int t) { return (seen){.age_s = t < 200 ? 0 : -1000, .receipt = VC_ACK}; }
static seen not_read_again(int t) { return (seen){.age_s = t < 235 ? 0 : t < 245 ? t - 235 : 11, .receipt = VC_ACK}; }

static seen idle_and_cold(int t) { return (seen){.idle = t >= 30, .cold = t >= 30, .receipt = VC_DELIVERED}; }
static seen only_idle(int t) { (void)t; return (seen){.idle = true, .receipt = VC_DELIVERED}; }
static seen only_cold(int t) { (void)t; return (seen){.cold = true, .receipt = VC_DELIVERED}; }
static seen cold_without_a_list(int t) { return (seen){.unreadable = t >= 30, .idle = t >= 30, .cold = t >= 30, .receipt = VC_ACK}; }
static seen cold_and_asking(int t) { (void)t; return (seen){.asks_human = true, .idle = true, .cold = true, .receipt = VC_ACK}; }
static seen cold_and_listed_before(int t) { return (seen){.listed = t < 5, .idle = t >= 30, .cold = t >= 30, .receipt = VC_ACK}; }
static seen cold_for_a_moment(int t) { return (seen){.idle = true, .cold = t == 30, .receipt = VC_ACK}; }
static seen cold_and_answered(int t) { return (seen){.asks_human = t >= 70 && t < 4000, .idle = t >= 80, .cold = t >= 400, .receipt = VC_NACK}; }
static seen cold_and_told_late(int t) { return (seen){.idle = true, .cold = t >= 300, .receipt = t < 400 ? VC_NOT_DELIVERED : VC_DELIVERED}; }
static seen started_an_unknown_one(int t) { return (seen){.keeps = 2, .idle = t >= 30, .cold = t >= 30, .receipt = VC_ACK}; }
static seen started_a_neon(int t) { return (seen){.keeps = 1, .idle = t >= 30, .cold = t >= 30, .receipt = VC_ACK}; }
static seen started_a_listed_one(int t) { return (seen){.listed_below = true, .idle = t >= 30, .cold = t >= 30, .receipt = VC_ACK}; }
static seen neon_for_an_hour(int t) { return (seen){.keeps = t < 3600, .receipt = VC_ACK}; }
static seen out_of_reach(int t) { return (seen){.silent_line = true, .idle = t >= 30, .cold = t >= 30, .receipt = VC_DELIVERED}; }
static seen reached_late(int t) { return (seen){.silent_line = t < 4000, .receipt = VC_DELIVERED}; }

/* Alexander's word on the Neon sessions beats every other rule: no message, no waking, no end. */
static void protected_checks(vc_agent leader, vc_agent child) {
    const vc_mail_list good = {true, 1000000};
    CHECK(vc_touch_of(VC_PLATFORM_CLAUDE) == VC_TOUCH_FREELY, "every Claude session is protected");
    CHECK(vc_touch_of(VC_PLATFORM_NEON) == VC_TOUCH_BY_HAND, "a Neon session is touched");
    CHECK(vc_touch_of(VC_PLATFORM_UNKNOWN) == VC_TOUCH_BY_HAND && vc_touch_of((vc_platform)9) == VC_TOUCH_BY_HAND, "a session of unknown kind is touched");
    for (int d = VC_DEED_END; d <= VC_DEED_MESSAGE; d++) {
        for (int w = VC_WORD_NONE; w <= VC_WORD_FOR_ONE + 1; w++) {
            const bool by_hand = w == VC_WORD_FOR_ONE || (w == VC_WORD_FOR_MANY && d == VC_DEED_MESSAGE);
            CHECK(!vc_may_touch(VC_TOUCH_NEVER, (vc_deed)d, (vc_word)w) && !vc_may_touch((vc_touch)7, (vc_deed)d, (vc_word)w), "a session that nobody has asked about is touched (deed %d, word %d)", d, w);
            CHECK(vc_may_touch(VC_TOUCH_BY_HAND, (vc_deed)d, (vc_word)w) == by_hand, "what may be done to a Neon session (deed %d, word %d)", d, w);
            CHECK(vc_may_touch(VC_TOUCH_FREELY, (vc_deed)d, (vc_word)w), "what may be done to any other session (deed %d, word %d)", d, w);
        }
    }
    /* Its row has no button that could be hit by mistake. The row of a Neon session keeps it. */
    vc_agent row = {.on_this_mac = true};
    CHECK(vc_row_of(row, good, 1000000) == VC_ROW_PROTECTED, "a session that nobody has asked about has a button");
    row.listed = true;
    CHECK(vc_row_of(row, good, 1000000) == VC_ROW_PROTECTED, "such a session has the two buttons of an address without a role");
    row.role = VC_ROLE_ORCHESTRATOR;
    CHECK(vc_row_of(row, good, 1000000) == VC_ROW_ORCHESTRATOR, "such a session as an orchestrator");
    CHECK(vc_row_of((vc_agent){.on_this_mac = true, .touch = VC_TOUCH_BY_HAND}, good, 1000000) == VC_ROW_WAKE, "a Neon session has no button");
    /* Also while no list can be read: the row that is kept then could be one with a button. */
    CHECK(vc_row_of(row, (vc_mail_list){0}, 1000000) == VC_ROW_PROTECTED && vc_row_of((vc_agent){.on_this_mac = true}, good, 60000000) == VC_ROW_PROTECTED, "such a session keeps a button while the lists cannot be read");

    seen (*const worlds[])(int) = {silent, says_yes, says_no, first_one_late, idle_and_cold, only_idle, only_cold, cold_for_a_moment, reached_late, broken_for_a_while};
    for (int i = 0; i < 20; i++) {
        const told r = live((vc_agent){.on_this_mac = true, .reachable = true, .touch = (vc_touch)(i % 2)}, worlds[i / 2], 7200, 1);
        CHECK(r.messages == 0 && r.end < 0, "a protected session got %d messages and ended at %d s (%d)", r.messages, r.end, i);
    }
    /* Also when it was told something before, and with its time long over. */
    const vc_deadline over = {.waited_us = VC_END_AGENT_US * 2, .at_us = 1000000, .told_us = 1, .told = VC_DO_TELL_READ_MAIL, .over_us = 1};
    const vc_agent idle = {.on_this_mac = true, .reachable = true, .idle = true, .cold = true};
    CHECK(vc_sign_in_step(over, idle, good, VC_ACK, 1000001).due == VC_DO_NOTHING, "a protected session is ended when its time was over");
    const vc_mail_list later = {true, 90000000};
    vc_agent like = idle;
    like.touch = VC_TOUCH_FREELY;
    CHECK(vc_sign_in_step(over, like, later, VC_NOT_DELIVERED, 90000000).due == VC_DO_TELL_READ_MAIL, "a lost message is not sent again");
    CHECK(vc_sign_in_step(over, idle, later, VC_NOT_DELIVERED, 90000000).due == VC_DO_NOTHING, "a message is sent again to a protected session");
    like.touch = VC_TOUCH_NEVER;
    like.listed = true;
    CHECK(vc_sign_in_step((vc_deadline){0}, like, good, VC_ACK, 1000000).deadline.immune, "a protected session that was on a list is not immune later");
    for (int t = 0; t < 4; t++) {
        child.touch = (vc_touch)t;
        CHECK(vc_may_end_child(leader, child, true, good, 1000000) == (t == VC_TOUCH_FREELY), "whether an orchestrator may end a protected session that it started (%d)", t);
    }
}

static void agent_checks(void) {
    const vc_agent here = {.on_this_mac = true, .reachable = true, .touch = VC_TOUCH_FREELY};
    const told r = live(here, silent, 3600, 1);
    CHECK(r.sign_in == 61 && r.read_mail == 181 && r.end == 242 && r.messages == 2, "minutes 1, 3 and 4 were %d, %d and %d s, %d messages", r.sign_in, r.read_mail, r.end, r.messages);
    CHECK(live(here, says_yes, 3600, 1).end == 242 && live(here, says_no, 3600, 1).end == 242, "an answer alone stopped the clock");
    seen (*const immune[])(int) = {in_time, last_moment, listed_then_gone, listed_in_an_old_list};
    for (int i = 0; i < 4; i++) CHECK(live(here, immune[i], 7200, 1).end < 0, "an agent that was on a list was ended (%d)", i);
    seen (*const unsure[])(int) = {unreadable, stale, breaks_at_the_end, never_delivered, second_one_lost, asks_forever, from_the_future, not_read_again};
    for (int i = 0; i < 8; i++) CHECK(live(here, unsure[i], 7200, 1).end < 0, "ended although it could not be sure (%d)", i);
    CHECK(live(here, unreadable, 3600, 1).messages == 0, "a message without a readable list");

    const int broken = live(here, broken_for_a_while, 3600, 1).end;
    CHECK(broken >= 830 && broken <= 853, "time without a list counted: %d s", broken);
    const told late = live(here, first_one_late, 3600, 1);
    CHECK(late.read_mail >= 361 + 119 && late.end >= 361 + 179, "after a late message there was less time: %d and %d s", late.read_mail, late.end);
    CHECK(late.messages == 11, "a lost message was sent %d times", late.messages);
    const int answered = live(here, asks_then_answered, 7200, 1).end;
    CHECK(answered >= 4000 + 140 && answered <= 4000 + 145, "the open line did not stop the clock: %d s", answered);
    const int at_the_end = live(here, asks_at_the_end, 7200, 1).end;
    CHECK(at_the_end >= 4000 + 60 && at_the_end <= 4000 + 65, "after the answer the agent had %d s", at_the_end - 4000);
    CHECK(live((vc_agent){.on_this_mac = true, .reachable = true, .touch = VC_TOUCH_FREELY, .subagent = true}, idle_and_cold, 3600, 1).end < 0, "a subagent was ended by the clock");
    CHECK(live((vc_agent){.on_this_mac = true, .reachable = true, .touch = VC_TOUCH_FREELY, .subagent = true}, silent, 3600, 1).messages == 0, "a subagent was told to sign in");
    CHECK(live((vc_agent){.reachable = true, .touch = VC_TOUCH_FREELY}, silent, 3600, 1).messages == 0, "an agent elsewhere was told to sign in");
    CHECK(live((vc_agent){.reachable = true, .touch = VC_TOUCH_FREELY}, idle_and_cold, 3600, 1).end < 0, "an agent elsewhere was ended");

    /* On no list, idle and cold: at once, after the lists were read once more. */
    const told cold = live(here, idle_and_cold, 3600, 1);
    CHECK(cold.end == 31 && cold.messages == 0, "an idle and cold agent was ended after %d s and %d messages", cold.end - 30, cold.messages);
    CHECK(live(here, only_idle, 3600, 1).end == 242 && live(here, only_cold, 3600, 1).end == 242, "idle or cold alone has the four minutes");
    CHECK(live(here, cold_for_a_moment, 3600, 1).end == 242, "cold for one look ended it");
    seen (*const kept[])(int) = {cold_without_a_list, cold_and_asking, cold_and_listed_before, out_of_reach};
    for (int i = 0; i < 4; i++) CHECK(live(here, kept[i], 7200, 1).end < 0, "an idle and cold agent was ended all the same (%d)", i);
    /* Whoever waits for Alexander's answer is idle and soon cold: then the answer gives it a minute, not a second. */
    const int spared = live(here, cold_and_answered, 7200, 1).end;
    CHECK(spared >= 4000 + 60 && spared <= 4000 + 65, "idle and cold, it had %d s after the answer", spared - 4000);
    const int told_late = live(here, cold_and_told_late, 7200, 1).end;
    const vc_deadline answered_now = {.waited_us = 70000000, .at_us = 1000000, .told_us = 1, .told = VC_DO_TELL_SIGN_IN, .spared_us = VC_SPARE_US};
    vc_agent waits = here;
    waits.idle = waits.cold = true;
    waits.below = VC_TOUCH_FREELY;
    CHECK(vc_sign_in_step(answered_now, waits, (vc_mail_list){true, 1000000}, VC_ACK, 1000000).left_us == VC_SPARE_US, "idle and cold, it shows more time than it has");
    CHECK(told_late >= 400 + 60 && told_late <= 400 + 65, "idle and cold, it had %d s after a late message", told_late - 400);
    /* It started somebody who has to stay: it gets its messages and no end, also not idle and cold. */
    seen (*const sheltering[])(int) = {started_an_unknown_one, started_a_neon, started_a_listed_one};
    for (int i = 0; i < 3; i++) {
        const told parent = live(here, sheltering[i], 7200, 1);
        CHECK(parent.end < 0 && parent.sign_in == 61 && parent.read_mail == 181, "one that started somebody who has to stay (%d): %d, %d and %d s", i, parent.sign_in, parent.read_mail, parent.end);
    }
    CHECK(live(here, neon_for_an_hour, 7200, 1).end == 3601, "it is ended once nobody below it has to stay");
    const vc_deadline late_one = {.waited_us = VC_END_AGENT_US, .at_us = 1000000, .told_us = 1, .told = VC_DO_TELL_READ_MAIL, .over_us = 1};
    CHECK(vc_sign_in_step(late_one, here, (vc_mail_list){true, 1000000}, VC_ACK, 1000001).clock == VC_CLOCK_SHELTERS, "it shelters somebody, and nothing says so");
    const told found = live(here, reached_late, 7200, 1);
    CHECK(found.sign_in == 4059 && found.end == 4240 && found.messages == 2, "its time ran while it could not be reached: %d and %d s", found.sign_in, found.end);
    CHECK(live(here, out_of_reach, 3600, 1).messages == 0, "a message to an agent that cannot be reached");
    /* The Mac slept or Vitals was held: an hour between two looks is no hour of waiting. */
    CHECK(live(here, silent, 200 * 3600, 3600).messages == 0, "sleep counted as waiting");

    const vc_mail_list good = {true, 1000000}, bad = {false, 1000000};
    const vc_agent leader = {.on_this_mac = true, .listed = true, .touch = VC_TOUCH_FREELY, .below = VC_TOUCH_FREELY, .role = VC_ROLE_ORCHESTRATOR};
    const vc_agent child = {.on_this_mac = true, .listed = true, .touch = VC_TOUCH_FREELY, .below = VC_TOUCH_FREELY, .role = VC_ROLE_WORKER};
    CHECK(vc_may_end_child(leader, child, true, good, 1000000), "an orchestrator may end what it started");
    CHECK(!vc_may_end_child(leader, child, false, good, 1000000), "without a proof that it started it");
    CHECK(!vc_may_end_child(leader, child, true, bad, 1000000) && !vc_may_end_child(leader, child, true, good, 60000000), "without a list that says who is who");
    CHECK(!vc_may_end_child(child, child, true, good, 1000000), "a worker ends nobody");
    CHECK(!vc_may_end_child(leader, leader, true, good, 1000000), "another orchestrator is no child");
    vc_agent wrong[] = {leader, leader, leader, child, child, child, child};
    wrong[0].listed = false;
    wrong[1].subagent = true;
    wrong[2].on_this_mac = false;
    wrong[3].on_this_mac = false;
    wrong[4].below = VC_TOUCH_BY_HAND;
    wrong[5].below = VC_TOUCH_NEVER;
    wrong[6].listed_below = true;
    for (int i = 0; i < 3; i++) CHECK(!vc_may_end_child(wrong[i], child, true, good, 1000000), "an orchestrator that is on no list, is a subagent or is elsewhere (%d)", i);
    for (int i = 3; i < 6; i++) CHECK(!vc_may_end_child(leader, wrong[i], true, good, 1000000), "a child elsewhere, or one that started a protected session (%d)", i);
    CHECK(vc_may_end_child(leader, wrong[6], true, good, 1000000), "being on a list protects from the clock, not from the orchestrator above");
    protected_checks(leader, child);
    const vc_agent any = {.on_this_mac = true, .listed = true, .touch = VC_TOUCH_FREELY, .role = VC_ROLE_WORKER};
    vc_agent a = any;
    CHECK(vc_row_of(a, good, 1000000) == VC_ROW_WORKER, "a worker");
    a.role = VC_ROLE_ORCHESTRATOR;
    CHECK(vc_row_of(a, good, 1000000) == VC_ROW_ORCHESTRATOR, "an orchestrator");
    a.role = VC_ROLE_NONE;
    CHECK(vc_row_of(a, good, 1000000) == VC_ROW_CHOOSE, "an address without a role");
    a.listed = false;
    CHECK(vc_row_of(a, good, 1000000) == VC_ROW_WAKE, "no address: only the button");
    CHECK(vc_row_of(a, bad, 1000000) == VC_ROW_UNKNOWN && vc_row_of(a, good, 60000000) == VC_ROW_UNKNOWN, "no list is not an empty list");
    /* Whatever else is said about it: a subagent never gets the row of a main agent. */
    for (int k = 0; k < 24; k++) {
        const vc_agent sub = {.subagent = true, .on_this_mac = k & 1, .listed = k & 2, .role = (vc_role)(k / 8)};
        CHECK(vc_row_of(sub, k & 4 ? good : bad, 1000000) == VC_ROW_SUBAGENT, "a subagent looks like a main agent");
    }
}

int main(void) {
    budget_checks();
    window_checks();
    end_checks();
    memory_checks();
    adapter_checks();
    agent_checks();
    if (failures) { printf("FAIL  %d checks of the rule\n", failures); return 1; }
    printf("PASS  the rule: 5 %% over any ten minutes, 500 MB, alarms on time, the agent list within 3 s, one share for all adapters\n");
    return 0;
}
