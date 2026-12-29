/* The rule. Pure functions only, see vitals_core.h. Sealed. */
#include "vitals_core.h"

#include <string.h>

static int64_t least(int64_t a, int64_t b) { return a < b ? a : b; }
static int64_t most(int64_t a, int64_t b) { return a > b ? a : b; }

/* Microseconds saved at `ppm` in `elapsed`. A purse is full long before the cap on `elapsed`
 * matters; the cap keeps the product inside 64 bits. Rounds down, so rounding never adds time. */
static int64_t saved(uint64_t elapsed_us, int64_t ppm) {
    const uint64_t cap = UINT64_C(1000000000000);
    return (int64_t)((elapsed_us < cap ? elapsed_us : cap) * (uint64_t)ppm / 1000000u);
}

static uint64_t since(uint64_t now_us, uint64_t then_us) { return now_us > then_us ? now_us - then_us : 0; }

/* Fill up to the size first, then pay. In this order a purse never holds more than its size. */
static int64_t refill(int64_t purse, int64_t size, int64_t ppm, uint64_t elapsed_us) {
    return least(size, purse + saved(elapsed_us, ppm));
}

/* Time until `purse` holds `wanted`, rounded up. */
static uint64_t until(int64_t purse, int64_t wanted, int64_t ppm) {
    if (purse >= wanted) return 0;
    const uint64_t missing = (uint64_t)(wanted - purse);
    const uint64_t cap = UINT64_C(1000000000000);
    return ((missing < cap ? missing : cap) * 1000000u + (uint64_t)ppm - 1) / (uint64_t)ppm;
}

static const int64_t group_rate[VC_GROUPS] = {VC_ADAPTERS_RATE_PPM, VC_WINDOWS_RATE_PPM, VC_MENU_BAR_RATE_PPM};
static const int64_t group_purse[VC_GROUPS] = {VC_ADAPTERS_PURSE_US, VC_WINDOWS_PURSE_US, VC_MENU_BAR_PURSE_US};

vc_budget vc_budget_full(uint64_t now_us) {
    vc_budget b = {.at_us = now_us};
    for (int g = 0; g < VC_GROUPS; g++) b.left_us[g] = group_purse[g];
    return b;
}

enum { MINUTES = VC_PROMISE_WINDOW_S / 60 + 1 };

/* Books `cost` into the minute it was found in and returns what is left until the emergency. */
static int64_t left_before_emergency(vc_budget *b, uint64_t before_us, int64_t cost) {
    const uint64_t last = before_us / 60000000u, now = b->at_us / 60000000u;
    for (uint64_t m = last + 1; m <= now && m <= last + MINUTES; m++) b->minute_us[m % MINUTES] = 0;
    b->minute_us[now % MINUTES] += cost;
    int64_t left = VC_EMERGENCY_US;
    for (int m = 0; m < MINUTES; m++) left -= b->minute_us[m];
    return left;
}

/* Pauses an empty group and lets it go on. Never the menu bar: whoever has the keyboard must not stand still. */
static void take_turns(vc_budget *b, int g) {
    const int64_t left = b->left_us[g];
    if (g == VC_MENU_BAR) return;
    if (!b->paused[g]) b->turn_us[g] = most(b->turn_us[g], least(0, left - VC_SLICE_US));
    if (b->paused[g] ? left < b->turn_us[g] : left > b->turn_us[g] + VC_SLICE_US / 16) return;
    b->turn_us[g] = b->paused[g] ? least(0, left - VC_SLICE_US) : VC_RESUME_US;
    b->paused[g] = !b->paused[g];
}

vc_verdict vc_judge(vc_budget b, vc_sample s) {
    const uint64_t elapsed = since(s.now_us, b.at_us), before = b.at_us;
    const int64_t cores = s.cores > 0 ? s.cores : 16;
    if (s.now_us > b.at_us) b.at_us = s.now_us;
    vc_verdict v = {.check_in_us = 1000000};
    int64_t flows_on = 0, owed = 0, used = 0, ram = 0, nap = (int64_t)v.check_in_us;
    for (int g = 0; g < VC_GROUPS; g++) ram += s.ram[g];

    for (int g = 0; g < VC_GROUPS; g++) {
        /* What no longer fits goes to the next group. Never back and never as debt, so what one
         * group does takes nothing from another. The one exception: a guest that is held and whose debt
         * still grows has helpers that get away, a new one each time. Whoever starts them pays, which is
         * the menu bar. */
        const int64_t filled = b.left_us[g] + saved(elapsed, group_rate[g]) + flows_on;
        const int64_t cost = most(0, s.cpu_us[g]);
        flows_on = most(0, filled - group_purse[g]);
        b.left_us[g] = filled - flows_on - cost;
        used += cost;
        /* The menu bar owes no more than its purse, so that it is not slow for half an hour after a busy minute. */
        if (g == VC_MENU_BAR) b.left_us[g] = most(b.left_us[g] - owed, -group_purse[g]);
        else if (b.left_us[g] < -group_purse[g]) {
            owed -= b.left_us[g] + group_purse[g];
            b.left_us[g] = -group_purse[g];
        }
    }

    /* An empty menu bar takes what the windows hold above half their purse. That slows no window, the sum of
     * all stays the same, and what comes in fills theirs again before anything flows on to the menu bar. */
    const int64_t lent = least(most(0, VC_SLICE_US - b.left_us[VC_MENU_BAR]), most(0, b.left_us[VC_WINDOWS] - VC_WINDOWS_PURSE_US / 2));
    b.left_us[VC_WINDOWS] -= lent;
    b.left_us[VC_MENU_BAR] += lent;

    for (int g = 0; g < VC_GROUPS; g++) {
        const int64_t cost = most(0, s.cpu_us[g]);
        take_turns(&b, g);
        const int64_t left = b.left_us[g];
        if (left >= group_purse[g] / 2) b.over_since_us[g] = 0;
        else if (b.over_since_us[g] == 0 ? b.paused[g] : left > b.over_left_us[g] + 2 * VC_RESUME_US) {
            b.over_since_us[g] = b.at_us;
            /* A pause ends with VC_RESUME_US in the purse, so that much is no recovery yet. */
            b.over_left_us[g] = left > -2 * VC_RESUME_US ? VC_RESUME_US : left;
        }

        v.action[g] = b.paused[g] ? VC_PAUSE
            : left < group_purse[g] / 2 || ram > VC_RAM_SOFT_BYTES ? VC_SLOW : VC_RUN;
        /* Only while it is paused: the guard ends one that is held, and in the short turns between nobody is. */
        if (b.paused[g] && b.over_since_us[g] != 0
            && since(b.at_us, b.over_since_us[g]) >= (uint64_t)VC_END_AFTER_US) {
            v.action[g] = VC_END;
            b.over_since_us[g] = 0;     /* the next one gets its own two minutes */
        }

        /* Look again after a second; sooner when a pause ends, when one core could empty the purse, or
         * when all of them could put the group as deep into debt as its purse is large. */
        if (g == VC_MENU_BAR) continue;     /* nothing but the emergency stops it */
        if (b.paused[g]) nap = least(nap, least(200000, (int64_t)until(left, b.turn_us[g], group_rate[g])));
        else if (cost > 0 || s.ram[g] > 0 || g != VC_ADAPTERS) nap = least(nap, most(left - b.turn_us[g], VC_SLICE_US));
        if (cost > 0 || !b.paused[g]) nap = least(nap, (left + group_purse[g]) / cores);
    }
    /* And before all cores together could reach the emergency. While it lasts a look each second is enough. */
    const int64_t left = left_before_emergency(&b, before, used);
    if (left > 0) nap = least(nap, left / cores);
    else v.action[VC_MENU_BAR] = VC_END;
    v.check_in_us = (uint64_t)most(nap, VC_NAP_US);

    /* Memory cannot be slowed, only given back: first by the largest guest, by the menu bar only
     * when ending guests cannot help. */
    if (ram > VC_RAM_HARD_BYTES) {
        if (s.ram[VC_MENU_BAR] > VC_RAM_HARD_BYTES || ram == s.ram[VC_MENU_BAR]) v.action[VC_MENU_BAR] = VC_END;
        else v.action[VC_WINDOWS] = VC_END;
    }
    v.budget = b;
    return v;
}

enum { RECENT_US = 10000000 };

int64_t vc_recent(int64_t before_us, uint64_t elapsed_us, int64_t used_us) {
    const int64_t gone = elapsed_us < RECENT_US ? (int64_t)elapsed_us : RECENT_US;
    return least(before_us, INT64_C(100000000000)) * (RECENT_US - gone) / RECENT_US + most(0, used_us);
}

void vc_hold(const int64_t *recent_us, bool *held, int count) {
    int64_t rest = 0;
    for (int i = 0; i < count; i++) rest += held[i] ? 0 : recent_us[i];
    while (rest > saved(RECENT_US, VC_WINDOWS_RATE_PPM / 2)) {
        int worst = -1;
        for (int i = 0; i < count; i++) {
            if (!held[i] && (worst < 0 || recent_us[i] > recent_us[worst])) worst = i;
        }
        held[worst] = true;
        rest -= recent_us[worst];
    }
}

/* ---- Adapters ---- */

static const int64_t lane_rate[VC_LANES] = {VC_SHARED_RATE_PPM, VC_ALARM_RATE_PPM, VC_LIVE_RATE_PPM};
static const int64_t lane_purse[VC_LANES] = {VC_SHARED_PURSE_US, VC_ALARM_PURSE_US, VC_LIVE_PURSE_US};

vc_lane vc_lane_of(const char *name) {
    if (strcmp(name, "disk-memory") == 0 || strcmp(name, "waiting-for-you") == 0) return VC_LANE_ALARM;
    return strcmp(name, "agents") == 0 ? VC_LANE_LIVE : VC_LANE_SHARED;
}

static int64_t own_size(int count) { return VC_SHARED_PURSE_US / (count > 0 ? count : 1); }

vc_purse vc_purse_full(int count, uint64_t now_us) {
    vc_purse p = {.at_us = now_us};
    for (int i = 0; i < count; i++) p.left_us[VC_LANE_SHARED] += p.own_us[i] = own_size(count);
    for (int l = VC_LANE_SHARED + 1; l < VC_LANES; l++) p.left_us[l] = lane_purse[l];
    return p;
}

/* What an answer will cost: what the last one did. Before the first, a guess that most stay below. */
static int64_t price(const vc_adapter *a) { return a->cost_us > 0 ? least(a->cost_us, VC_ANSWER_COST_US) : VC_FIRST_COST_US / 4; }

/* When the adapter wants to be asked again. */
static uint64_t due_at(const vc_adapter *a) {
    const uint64_t wished = a->woken || a->every_us < (uint64_t)VC_MIN_EVERY_US ? (uint64_t)VC_MIN_EVERY_US : a->every_us;
    const uint64_t every = a->strikes >= VC_MAX_STRIKES && wished < (uint64_t)VC_RETRY_US ? (uint64_t)VC_RETRY_US : wished;
    return a->asked_us == 0 ? 0 : a->asked_us + every;
}

/* An answer that costs more than a full part has to be saved for. One adapter at a time does so, whoever
 * has begun, else whoever was asked longest ago: so all purses together stay small and each has its turn. */
static int saver(const vc_purse *p, const vc_adapter *adapters, int count, uint64_t now_us) {
    int found = -1;
    for (int i = 0; i < count; i++) {
        if (price(&adapters[i]) <= own_size(count) || due_at(&adapters[i]) > now_us) continue;
        if (p->own_us[i] > own_size(count)) return i;
        if (found < 0 || adapters[i].asked_us < adapters[found].asked_us) found = i;
    }
    return found;
}

/* Equal parts for everybody whose purse is not full, until all is given out or all are full. */
static vc_purse share_out(vc_purse p, const vc_adapter *adapters, int count, int64_t income, uint64_t now_us) {
    const int saves = saver(&p, adapters, count, now_us);
    int64_t sizes[VC_MAX_ADAPTERS];
    for (int i = 0; i < count; i++) {
        sizes[i] = i == saves ? price(&adapters[i]) : own_size(count);
        const int64_t over = most(0, p.own_us[i] - sizes[i]);     /* saved for an answer that then cost less */
        p.own_us[i] -= over;
        p.left_us[VC_LANE_SHARED] -= over;
    }
    while (income > 0) {
        int open = 0;
        for (int i = 0; i < count; i++) open += p.own_us[i] < sizes[i];
        if (open == 0) break;
        const int64_t each = income / open;
        int64_t odd = income % open;
        for (int i = 0; i < count; i++) {
            if (p.own_us[i] >= sizes[i]) continue;
            const int64_t part = least(sizes[i] - p.own_us[i], each + (odd > 0));
            odd -= odd > 0;
            p.own_us[i] += part;
            p.left_us[VC_LANE_SHARED] += part;
            income -= part;
        }
    }
    return p;
}

/* Which purse pays. An alarm that costs more than the alarms' purse gives is no alarm any more: it
 * waits with the others, so a lane of its own is no way around the budget. */
static vc_lane pays(const vc_adapter *a, const vc_purse *p) {
    const int64_t left = p->left_us[a->lane];
    return left > 0 && left >= least(a->cost_us, lane_purse[a->lane]) ? a->lane : VC_LANE_SHARED;
}

int64_t vc_allowance(vc_adapter a) {
    return least(most(4 * least(a.cost_us, VC_ANSWER_COST_US), VC_FIRST_COST_US), VC_ANSWER_COST_US);
}

/* How long until the shared purse can pay for this one, out of its own part. */
static uint64_t until_paid(const vc_purse *p, const vc_adapter *a, int i, int count) {
    const uint64_t own = until(p->own_us[i], price(a), VC_SHARED_RATE_PPM);
    const uint64_t all = price(a) > own_size(count) ? 0 : until(p->left_us[VC_LANE_SHARED], VC_SHARED_FLOOR_US, VC_SHARED_RATE_PPM);
    /* A guess from the full income; the others may get part of it, so look again and not too often. */
    const uint64_t later = own > all ? own : all;
    return later > 0 && later < 50000 ? 50000 : later;
}

vc_turn vc_next(vc_purse p, const vc_adapter *adapters, int count, uint64_t now_us) {
    const uint64_t elapsed = since(now_us, p.at_us);
    p = share_out(p, adapters, count, saved(elapsed, VC_SHARED_RATE_PPM), now_us);
    for (int l = VC_LANE_SHARED + 1; l < VC_LANES; l++) p.left_us[l] = refill(p.left_us[l], lane_purse[l], lane_rate[l], elapsed);
    if (now_us > p.at_us) p.at_us = now_us;

    bool shared_busy = false;
    for (int i = 0; i < count; i++) shared_busy = shared_busy || (adapters[i].busy && adapters[i].lane == VC_LANE_SHARED);

    int chosen = -1;
    bool chosen_first = false;
    uint64_t chosen_late = 0, wait = UINT64_C(60000000);
    for (int i = 0; i < count; i++) {
        const vc_adapter *a = &adapters[i];
        if (a->busy || (shared_busy && a->lane == VC_LANE_SHARED)) continue;
        const uint64_t due = due_at(a);
        /* One with a lane of its own waits for whichever purse is ready sooner. */
        const bool first = pays(a, &p) != VC_LANE_SHARED;
        uint64_t broke = first ? 0 : until_paid(&p, a, i, count);
        if (!first && a->lane != VC_LANE_SHARED) {
            const uint64_t own = until(p.left_us[a->lane], least(most(a->cost_us, 1), lane_purse[a->lane]), lane_rate[a->lane]);
            if (own < broke) broke = own;
        }
        const uint64_t early = due > now_us ? due - now_us : 0;
        const uint64_t start = early > broke ? early : broke;
        if (start > 0) {
            if (start < wait) wait = start;
            continue;
        }
        /* Alarms and the live list first, then whoever has waited longest. */
        const uint64_t late = now_us - due;
        if (chosen < 0 || (first && !chosen_first) || (first == chosen_first && late > chosen_late)) {
            chosen = i;
            chosen_first = first;
            chosen_late = late;
        }
    }
    return (vc_turn){.purse = p, .index = chosen, .wait_us = chosen < 0 ? wait : 0};
}

vc_purse vc_pay(vc_purse p, const vc_adapter *adapters, int index, int64_t cost_us) {
    const vc_lane lane = pays(&adapters[index], &p);
    p.left_us[lane] -= most(0, cost_us);
    if (lane == VC_LANE_SHARED) p.own_us[index] -= most(0, cost_us);
    return p;
}

vc_adapter vc_answered(vc_adapter a, uint64_t asked_us, int64_t cost_us, bool ok) {
    a.asked_us = asked_us == 0 ? 1 : asked_us;
    a.cost_us = most(0, cost_us);
    a.strikes = ok ? 0 : a.strikes < VC_MAX_STRIKES ? a.strikes + 1 : VC_MAX_STRIKES;
    a.busy = false;
    return a;
}

/* ---- Agents ---- */

static bool fresh(vc_mail_list lists, uint64_t now_us) {
    return lists.readable && lists.read_us <= now_us && now_us - lists.read_us <= (uint64_t)VC_LIST_FRESH_US;
}

vc_touch vc_touch_of(vc_platform platform) { return platform == VC_PLATFORM_CLAUDE ? VC_TOUCH_FREELY : VC_TOUCH_BY_HAND; }

bool vc_may_touch(vc_touch touch, vc_deed deed, vc_word word) {
    if (touch == VC_TOUCH_FREELY) return true;
    return touch == VC_TOUCH_BY_HAND && (word == VC_WORD_FOR_ONE || (word == VC_WORD_FOR_MANY && deed == VC_DEED_MESSAGE));
}

vc_row vc_row_of(vc_agent a, vc_mail_list lists, uint64_t now_us) {
    if (a.subagent) return VC_ROW_SUBAGENT;
    const bool known = fresh(lists, now_us);
    /* Before the list: the last row that would be kept could be one with a button. */
    if (a.touch == VC_TOUCH_NEVER && (!known || !a.listed || a.role == VC_ROLE_NONE)) return VC_ROW_PROTECTED;
    if (!known) return VC_ROW_UNKNOWN;
    if (!a.listed) return VC_ROW_WAKE;
    return a.role == VC_ROLE_ORCHESTRATOR ? VC_ROW_ORCHESTRATOR : a.role == VC_ROLE_WORKER ? VC_ROW_WORKER : VC_ROW_CHOOSE;
}

vc_sign_in vc_sign_in_step(vc_deadline d, vc_agent a, vc_mail_list lists, vc_receipt receipt, uint64_t now_us) {
    const uint64_t gap = d.at_us == 0 ? 0 : since(now_us, d.at_us);
    if (now_us > d.at_us) d.at_us = now_us;
    /* Being on a list counts even when that list is old: it can only save an agent. */
    if (a.listed) d.immune = true;
    vc_sign_in s = {.deadline = d, .left_us = most(0, VC_END_AGENT_US - d.waited_us)};
    if (a.touch != VC_TOUCH_FREELY) { s.clock = VC_CLOCK_PROTECTED; return s; }
    if (d.immune || a.subagent || !a.on_this_mac) return s;
    s.clock = d.ended ? VC_CLOCK_ENDED : !a.reachable ? VC_CLOCK_UNREACHABLE : a.asks_human ? VC_CLOCK_ASKS_HUMAN : VC_CLOCK_STANDS;
    if (d.ended || !a.reachable) return s;
    if (a.asks_human) {
        /* It did as it was told. When the answer comes, it has the last minute to act on it. */
        s.deadline.waited_us = least(d.waited_us, VC_TELL_READ_MAIL_US);
        s.deadline.over_us = 0;
        s.deadline.spared_us = VC_SPARE_US;
        s.left_us = VC_END_AGENT_US - s.deadline.waited_us;
        return s;
    }
    if (!fresh(lists, now_us)) return s;

    if (d.told != VC_DO_NOTHING && receipt == VC_NOT_DELIVERED) {
        if (since(d.at_us, d.told_us) < (uint64_t)VC_SEND_AGAIN_US) return s;
        d.told_us = d.at_us;
        s.deadline = d;
        s.due = d.told;
        return s;
    }

    /* A gap longer than a list stays fresh was sleep or a pause and does not count. */
    if (gap <= (uint64_t)VC_LIST_FRESH_US) {
        d.waited_us += (int64_t)gap;
        d.spared_us = most(0, d.spared_us - (int64_t)gap);
    }
    const bool shelters = a.below != VC_TOUCH_FREELY || a.listed_below;
    const bool shortcut = a.idle && a.cold && !shelters, cold = shortcut && d.spared_us == 0;
    s.clock = cold ? VC_CLOCK_COLD : VC_CLOCK_RUNS;
    s.left_us = most(0, VC_END_AGENT_US - d.waited_us);
    if (shortcut) s.left_us = least(s.left_us, d.spared_us);
    if (cold || (d.told == VC_DO_TELL_READ_MAIL && d.waited_us >= VC_END_AGENT_US)) {
        if (shelters) { d.over_us = 0; s.clock = VC_CLOCK_SHELTERS; }
        else if (d.over_us == 0) d.over_us = d.at_us;
        else if (lists.read_us > d.over_us) { s.due = VC_DO_END_AGENT; s.clock = VC_CLOCK_ENDED; d.ended = true; }
    } else {
        d.over_us = 0;
        if (d.told == VC_DO_NOTHING && d.waited_us >= VC_TELL_SIGN_IN_US) s.due = VC_DO_TELL_SIGN_IN;
        else if (d.told == VC_DO_TELL_SIGN_IN && d.waited_us >= VC_TELL_READ_MAIL_US) s.due = VC_DO_TELL_READ_MAIL;
        if (s.due != VC_DO_NOTHING) { d.told = s.due; d.told_us = d.at_us; d.spared_us = VC_SPARE_US; }
    }
    s.deadline = d;
    return s;
}

bool vc_may_end_child(vc_agent orchestrator, vc_agent child, bool started, vc_mail_list lists, uint64_t now_us) {
    return started && fresh(lists, now_us)
        && orchestrator.listed && orchestrator.role == VC_ROLE_ORCHESTRATOR && !orchestrator.subagent && orchestrator.on_this_mac
        && child.touch == VC_TOUCH_FREELY && child.below == VC_TOUCH_FREELY && child.role != VC_ROLE_ORCHESTRATOR && child.on_this_mac;
}
