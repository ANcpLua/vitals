/* Who works on this Mac: the rows of agent-mail's list, and the Claude Code sessions that are not on it.
 *
 * Reads agent-mail's database itself, read-only, because one run of `agent-mail list` costs 0.14 s of CPU
 * time (measured on the Mac, 2026-12-24) and this answers each change of the list. In C because Python
 * needed more than a second for its first start on macOS, and whoever costs that much is not asked again
 * for minutes. SQLite reads the JSON files too. Nothing is read again while nothing has changed. The rows
 * are described in adapters/README.md. */
#ifdef __linux__
#define _GNU_SOURCE
#endif
#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <signal.h>
#include <sqlite3.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <time.h>
#include <unistd.h>

#ifdef __APPLE__
#include <libproc.h>
#define NANOSECONDS(info) (info).st_mtimespec.tv_nsec
#else
#define NANOSECONDS(info) (info).st_mtim.tv_nsec
#endif
enum { PATH_BYTES = 2048, FILE_BYTES = 1 << 20 };

static sqlite3 *db;
static char mail_file[PATH_BYTES], agy_file[PATH_BYTES], sessions[PATH_BYTES], leader_file[PATH_BYTES];
static char content[FILE_BYTES + 1];

typedef struct { bool there; dev_t device; ino_t inode; long long size, seconds; long nanoseconds; } stamp;

static stamp stamp_of(const char *path) {
    struct stat info;
    stamp s;
    memset(&s, 0, sizeof s);
    if (stat(path, &info) != 0) return s;
    s.there = true;
    s.device = info.st_dev;
    s.inode = info.st_ino;
    s.size = info.st_size;
    s.seconds = info.st_mtime;
    s.nanoseconds = NANOSECONDS(info);
    return s;
}

static bool same_file(stamp a, stamp b) { return a.there == b.there && a.device == b.device && a.inode == b.inode; }
static bool same(stamp a, stamp b) {
    return same_file(a, b) && a.size == b.size && a.seconds == b.seconds && a.nanoseconds == b.nanoseconds;
}

static void must(int result) {
    if (result == SQLITE_OK) return;
    fprintf(stderr, "agents: %s\n", sqlite3_errmsg(db));
    exit(1);
}

static sqlite3_stmt *prepared(const char *sql) {
    sqlite3_stmt *statement = NULL;
    must(sqlite3_prepare_v3(db, sql, -1, SQLITE_PREPARE_PERSISTENT, &statement, NULL));
    return statement;
}

/* The file as text, or "" when it cannot be read or is too large to be meant. */
static const char *read_whole(const char *path) {
    FILE *file = fopen(path, "r");
    size_t length = 0;
    if (file) {
        length = fread(content, 1, sizeof content, file);
        fclose(file);
    }
    content[length == sizeof content ? 0 : length] = 0;
    return content;
}

/* Somebody else's database, attached under a name. */
typedef struct {
    const char *path, *name;
    stamp file;
    bool frozen;        /* opened as a file that nobody writes, so a change of the file means opening it again */
    int turn;           /* how often it was opened */
} other;

static void detach(other *o) {
    char sql[64];
    snprintf(sql, sizeof sql, "DETACH %s", o->name);
    sqlite3_exec(db, sql, NULL, NULL, NULL);    /* fails when there was none */
    memset(&o->file, 0, sizeof o->file);
}

static bool attach_as(other *o, const char *mode) {
    char sql[256];
    snprintf(sql, sizeof sql, "ATTACH 'file://' || replace(replace(replace(?1, '%%', '%%25'), '?', '%%3f'), '#', '%%23') "
                              "|| '?%s' AS %s", mode, o->name);
    sqlite3_stmt *statement = NULL;
    bool good = sqlite3_prepare_v2(db, sql, -1, &statement, NULL) == SQLITE_OK;
    if (good) {
        sqlite3_bind_text(statement, 1, o->path, -1, SQLITE_STATIC);
        good = sqlite3_step(statement) == SQLITE_DONE;
    }
    sqlite3_finalize(statement);
    snprintf(sql, sizeof sql, "SELECT count(*) FROM %s.sqlite_schema", o->name);
    if (good && sqlite3_exec(db, sql, NULL, NULL, NULL) == SQLITE_OK) return true;
    detach(o);
    return false;
}

/* Opened again when the file is another one. Read-only, except where SQLite on macOS refuses that: a
 * database whose last writer has left has no -shm file. Then it is read as it lies there or, with
 * something in the -wal file, opened like any of its writers does, and still only read. */
static bool attach(other *o) {
    char log[PATH_BYTES + 8];
    snprintf(log, sizeof log, "%s-wal", o->path);
    const stamp now = stamp_of(o->path), written = stamp_of(log);
    if (now.there && (o->frozen ? same(now, o->file) && written.size == 0 : same_file(now, o->file))) return true;
    detach(o);
    if (!now.there) return false;
    o->turn++;
    o->frozen = false;
    bool good = attach_as(o, "mode=ro");
    if (!good && written.size > 0) good = attach_as(o, "mode=rw");
    else if (!good) good = o->frozen = attach_as(o, "mode=ro&immutable=1");
    if (good) o->file = now;
    return good;
}

/* A number out of `sql`; false when it cannot be had. */
static bool number(const char *sql, sqlite3_int64 *value) {
    sqlite3_stmt *statement = NULL;
    const bool good = sqlite3_prepare_v2(db, sql, -1, &statement, NULL) == SQLITE_OK && sqlite3_step(statement) == SQLITE_ROW;
    if (good) *value = sqlite3_column_int64(statement, 0);
    sqlite3_finalize(statement);
    return good;
}

static void run(sqlite3_stmt *statement) {
    sqlite3_step(statement);    /* what fails here is a file that is half written: read again next time */
    sqlite3_reset(statement);
}

/* When a process started, in seconds since 1970, or 0. */
static long long started_at(pid_t pid) {
#ifdef __APPLE__
    struct proc_bsdinfo info;
    return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof info) == sizeof info ? (long long)info.pbi_start_tvsec : 0;
#else
    char path[64];
    long long booted = 0, ticks = 0;
    const char *line = strstr(read_whole("/proc/stat"), "\nbtime ");
    if (line) booted = strtoll(line + 7, NULL, 10);
    snprintf(path, sizeof path, "/proc/%d/stat", (int)pid);
    const char *rest = strrchr(read_whole(path), ')');
    for (int field = 2; rest && field < 22; field++) rest = strchr(rest + 1, ' ');
    if (rest) ticks = strtoll(rest, NULL, 10);
    return booted && ticks ? booted + ticks / sysconf(_SC_CLK_TCK) : 0;
#endif
}

/* Whether the session's process still runs and is not another one that was given its number: the file of
 * a session that crashed stays (ClaudeSessionStore.isCurrent). `started` is written in UTC. */
static bool is_running(pid_t pid, long long updated_ms, const char *started, long long now) {
    if (kill(pid, 0) != 0 && errno == ESRCH) return false;
    if (now * 1000 - updated_ms < 86400000) return true;
    struct tm at;
    memset(&at, 0, sizeof at);
    if (!started || !strptime(started, "%a %b %d %H:%M:%S %Y", &at)) return false;
    const long long apart = (long long)timegm(&at) - started_at(pid);
    return apart >= -2 && apart <= 2;
}

/* The address agent-mail gives a chat whose name is `name`, or its original one where that cannot be an
 * address (fold and messaging_address in mail_addressing.py). agent-mail writes it down when the chat works
 * the next time; an idle chat that was renamed has it only in the session file until then. A name with
 * letters outside ASCII is left to agent-mail: NULL. */
static void address_for(sqlite3_context *context, int count, sqlite3_value **values) {
    (void)count;
    const unsigned char *name = sqlite3_value_text(values[0]), *original = sqlite3_value_text(values[1]);
    if (!name || !original) return;
    char out[65] = "@";
    size_t length = 0;
    bool plain = true, gap = false;
    for (const unsigned char *c = name; *c; c++) {
        if (*c >= 0x80) return;
        plain = plain && (isalnum(*c) || *c == '_' || *c == '-' || isspace(*c) || iscntrl(*c));
    }
    for (const unsigned char *c = name; *c && length < 64; c++) {
        if (iscntrl(*c) && !isspace(*c)) continue;
        const bool good = isalnum(*c) || *c == '_' || *c == '-';
        if (!good || (!plain && *c == '-')) { gap = true; continue; }
        if (gap && length > 0) out[length++] = '-';
        gap = false;
        if (length < 64) out[length++] = (char)*c;
    }
    while (length > 0 && out[length - 1] == '-' && (!plain || length == 64)) length--;
    out[length] = 0;
    static const char *const never[] = {"human", "all", "orchestrator"}, *const given[] = {"claude-", "neon-", "helium-"};
    bool taken = length == 0 || strncasecmp(out, "app-", 4) == 0 || strncasecmp(out, "cloud-", 6) == 0;
    for (int i = 0; i < 3; i++) {
        taken = taken || strcasecmp(out, never[i]) == 0;
        if (strncasecmp(out, given[i], strlen(given[i])) != 0 || length < 11 || out[length - 11] != '-') continue;
        taken = taken || strspn(out + length - 10, "0123456789abcdefABCDEF") == 10;
    }
    sqlite3_result_text(context, taken ? (const char *)original : out, -1, SQLITE_TRANSIENT);
}

/* Fills `live` with the Claude Code sessions that are running. True when they are not the same as last time.
 * Claude Code's own processes, parked and spare ones and cloud sessions do not count (ClaudeSessionParser). */
static bool sessions_changed(long long moment) {
    static sqlite3_stmt *known, *keep, *forget, *each, *runs, *clear, *fill;
    static char *before;
    static int turn;
    if (!known) {
        must(sqlite3_exec(db, "CREATE TABLE files(name TEXT PRIMARY KEY, stamp TEXT, session TEXT, pid INTEGER, turn INTEGER, "
                              "  updated INTEGER, started TEXT, called TEXT, runs INTEGER);"
                              "CREATE TABLE live(session TEXT PRIMARY KEY, pid INTEGER, called TEXT);"
                              "CREATE TABLE parents(child TEXT PRIMARY KEY, parent TEXT);", NULL, NULL, NULL));
        known = prepared("UPDATE files SET turn = ?3 WHERE name = ?1 AND stamp = ?2");
        keep = prepared("REPLACE INTO files SELECT ?1, ?2, iif(counts, session, NULL), pid, ?3, updated, started, "
                        "iif(called IS 'text', json_extract(?4, '$.name'), NULL), 0 FROM (SELECT "
                        "lower(json_extract(?4, '$.sessionId')) AS session, json_extract(?4, '$.pid') AS pid, "
                        "coalesce(json_extract(?4, '$.updatedAt'), json_extract(?4, '$.startedAt')) AS updated, "
                        "json_extract(?4, '$.procStart') AS started, json_type(?4, '$.name') AS called, "
                        "json_type(?4, '$.sessionId') IS 'text' AND json_type(?4, '$.pid') IS 'integer' "
                        "AND coalesce(json_extract(?4, '$.kind'), 'interactive') IN ('interactive', 'bg', 'local') "
                        "AND json_extract(?4, '$.parkedJobId') IS NULL AND json_type(?4, '$.spare') IS NOT 'true' "
                        "AND json_extract(?4, '$.entrypoint') IS NOT 'cloud' AS counts)");
        forget = prepared("DELETE FROM files WHERE turn <> ?1");
        each = prepared("SELECT session, pid, updated, started, called, name FROM files WHERE session IS NOT NULL "
                        "ORDER BY session, updated, name");
        runs = prepared("UPDATE files SET runs = ?2 WHERE name = ?1 AND runs <> ?2");
        clear = prepared("DELETE FROM live");
        /* A resumed session can leave an older file behind: the one written last counts. */
        fill = prepared("REPLACE INTO live SELECT session, pid, nullif(called, '') FROM files WHERE runs AND session IS NOT NULL "
                        "ORDER BY updated, name");
    }
    turn++;
    DIR *directory = opendir(sessions);
    for (struct dirent *entry; directory && (entry = readdir(directory));) {
        const size_t length = strlen(entry->d_name);
        if (length < 6 || strcmp(entry->d_name + length - 5, ".json") != 0) continue;
        char path[PATH_BYTES + 260], text[96];
        snprintf(path, sizeof path, "%s/%s", sessions, entry->d_name);
        const stamp s = stamp_of(path);
        if (!s.there) continue;
        snprintf(text, sizeof text, "%llu %lld %lld.%ld", (unsigned long long)s.inode, s.size, s.seconds, s.nanoseconds);
        sqlite3_bind_text(known, 1, entry->d_name, -1, SQLITE_STATIC);
        sqlite3_bind_text(known, 2, text, -1, SQLITE_STATIC);
        sqlite3_bind_int(known, 3, turn);
        run(known);
        if (sqlite3_changes(db) > 0) continue;
        sqlite3_bind_text(keep, 1, entry->d_name, -1, SQLITE_STATIC);
        sqlite3_bind_text(keep, 2, text, -1, SQLITE_STATIC);
        sqlite3_bind_int(keep, 3, turn);
        sqlite3_bind_text(keep, 4, read_whole(path), -1, SQLITE_STATIC);
        run(keep);
    }
    if (directory) closedir(directory);
    sqlite3_bind_int(forget, 1, turn);
    run(forget);

    sqlite3_str *text = sqlite3_str_new(db);
    while (sqlite3_step(each) == SQLITE_ROW) {
        const sqlite3_int64 pid = sqlite3_column_int64(each, 1);
        const bool there = pid > 0 && pid <= INT32_MAX
            && is_running((pid_t)pid, sqlite3_column_int64(each, 2), (const char *)sqlite3_column_text(each, 3), moment);
        sqlite3_str_appendf(text, "%s %lld %d %Q\n", sqlite3_column_text(each, 0), pid, there, sqlite3_column_text(each, 4));
        sqlite3_bind_text(runs, 1, (const char *)sqlite3_column_text(each, 5), -1, SQLITE_TRANSIENT);
        sqlite3_bind_int(runs, 2, there);
        run(runs);
    }
    sqlite3_reset(each);
    char *now = sqlite3_str_finish(text);
    if (!now) now = sqlite3_mprintf("");
    if (before && now && strcmp(before, now) == 0) {
        sqlite3_free(now);
        return false;
    }
    sqlite3_free(before);
    before = now;
    run(clear);
    run(fill);
    return true;
}

/* A column, or something in its place in a database from before it. */
static const char *column(const char *name, const char *otherwise) {
    char sql[128];
    sqlite3_int64 there = 0;
    snprintf(sql, sizeof sql, "SELECT count(*) FROM pragma_table_info('peers', 'mail') WHERE name = '%s'", name);
    return number(sql, &there) && there ? name : otherwise;
}

/* A row is there while its lease lasts. A hosted chat keeps its inbox for a week, so there the last call
 * counts: for two hours it is listed, as in the menu, and for ten minutes it is working, as for agent-mail. */
enum { HOSTED_LISTED_S = 7200, HOSTED_WORKING_S = 600 };
static const char *const LISTING =
    "WITH called AS (SELECT id, %s AS given, %s AS chosen, %s AS duty FROM mail.peers), "
    "every AS (SELECT peers.id AS id, live.pid AS pid, %s AS oneshot, %s AS signed_out, name AS original, %s AS ref, given, duty, "
    "    substr(peers.id, 1, instr(peers.id || ':', ':') - 1) AS harness, substr(peers.id, instr(peers.id || ':', ':') + 1) AS session, "
    "    CASE WHEN peers.id LIKE 'cloud:%%' THEN min(until, %s + %d) ELSE until END AS until, "
    "    CASE WHEN peers.id LIKE 'cloud:%%' THEN %s + %d > ?1 ELSE active AND until > ?1 END AS working, "
    /* When it stops working without anybody writing to the database. */
    "    CASE WHEN peers.id LIKE 'cloud:%%' THEN %s + %d ELSE until END AS rests, "
    "    coalesce(nullif(%s, ''), address_for(live.called, name), nullif(%s, ''), name) AS own, "
    "    '@' || ltrim(replace(replace(replace(replace(coalesce(called.chosen, given, nullif(%s, ''), address_for(live.called, name), "
    "      nullif(%s, ''), name), "
    "      ' ', ''), char(9), ''), char(10), ''), char(13), ''), '@') AS address "
    "  FROM mail.peers JOIN called ON called.id = peers.id "
    "  LEFT JOIN live ON peers.id LIKE 'claude:%%' AND live.session = lower(substr(peers.id, 8))), "
    "shown AS (SELECT every.*, parents.parent AS parent FROM every "
    "    LEFT JOIN parents ON harness = 'agy' AND child = lower(every.session) "
    "  WHERE harness <> 'human' AND (pid IS NOT NULL "
    "    OR (until > ?1 AND NOT coalesce(signed_out, 0) AND NOT coalesce(oneshot, 0)))), "
    /* The chat that `@orchestrator` stands for: its address or its original one, perhaps with a [ref]. */
    "chosen AS (SELECT lower(ltrim(trim(json_extract(iif(json_valid(?2), ?2, '{}'), '$.address')), '@')) AS said), "
    "leader AS (SELECT CASE WHEN said LIKE '%% [%%]' THEN rtrim(substr(said, 1, instr(said, ' ['))) ELSE said END AS name, "
    "    CASE WHEN said LIKE '%% [%%]' THEN rtrim(substr(said, instr(said, ' [') + 2), ']') ELSE '' END AS ref FROM chosen), "
    "agents AS ("
    "  SELECT 'main' AS kind, address, NULL AS parent, harness, session, working, pid, "
    /* `@localWorker-46` still names the agent that has become `@localOrchestrator-46`. */
    "    CASE WHEN EXISTS(SELECT 1 FROM leader WHERE (leader.name IN (lower(substr(address, 2)), lower(own), lower(original)) "
    "          OR replace(replace(leader.name, 'localorchestrator-', 'local-'), 'localworker-', 'local-') "
    "           = replace(replace(lower(given), 'localorchestrator-', 'local-'), 'localworker-', 'local-')) "
    "        AND (substr(lower(coalesce(shown.ref, '')), 1, length(leader.ref)) = leader.ref "
    /* Without a ref of Claude Code's own the ref is a digest of the id; it only matters where two have one name. */
    "          OR NOT EXISTS(SELECT 1 FROM shown AS twin WHERE twin.id <> shown.id AND twin.address = shown.address COLLATE NOCASE))) "
    "      THEN 'orchestrator' "
    "      WHEN duty IS NOT NULL THEN duty "
    "      WHEN rtrim(rtrim(lower(substr(address, 2)), '0123456789'), '-') IN ('orchestrator', 'worker') "
    "      THEN rtrim(rtrim(lower(substr(address, 2)), '0123456789'), '-') END AS role FROM shown WHERE parent IS NULL "
    "  UNION ALL SELECT 'subagent', NULL, coalesce((SELECT address FROM every WHERE lower(id) = 'agy:' || shown.parent), "
    "    '@agy-' || substr(shown.parent, 1, 8)), harness, session, working, pid, NULL FROM shown WHERE parent IS NOT NULL "
    "  UNION ALL SELECT 'main', NULL, NULL, 'claude', session, NULL, pid, NULL FROM live "
    "    WHERE 'claude:' || session NOT IN (SELECT lower(id) FROM every)), "
    /* json_patch leaves out what is null. */
    "lines AS (SELECT kind, address, json_patch('{}', json_object('kind', kind, 'address', address, 'parent', parent, "
    "    'role', role, 'harness', harness, 'session', session, 'pid', pid, "
    "    'working', json(CASE working WHEN 1 THEN 'true' WHEN 0 THEN 'false' ELSE 'null' END))) AS line "
    "  FROM agents ORDER BY kind, coalesce(address, parent, ''), session), "
    "counts AS (SELECT count(*) AS main, count(*) - count(address) AS asleep FROM lines WHERE kind = 'main') "
    "SELECT json_object('text', main || ' agents' || iif(asleep, ', ' || asleep || ' without an address', ''), "
    "    'state', iif(asleep, 'look', 'fine'), 'badge', main, 'readable', json('true'), "
    "    'agents', (SELECT json_group_array(json(line)) FROM lines)), "
    "  (SELECT min(at) FROM (SELECT until AS at FROM shown UNION ALL SELECT rests FROM shown) WHERE at > ?1) FROM counts";

/* agy conversations that another one started. Such a child registers its own inbox. While agy's database
 * cannot be read the last known ones hold, so that no subagent turns into a main agent. */
static bool read_parents(other *agy) {
    if (attach(agy) && sqlite3_exec(db, "BEGIN; DELETE FROM parents; INSERT OR IGNORE INTO parents "
            "SELECT lower(conversation_id), lower(parent_conversation_id) FROM agy.conversation_summaries "
            "WHERE parent_conversation_id <> '' AND lower(conversation_id) IN "
            "(SELECT lower(substr(id, 5)) FROM mail.peers WHERE id LIKE 'agy:%'); COMMIT", NULL, NULL, NULL) == SQLITE_OK) return true;
    sqlite3_exec(db, "ROLLBACK", NULL, NULL, NULL);
    detach(agy);
    return false;
}

/* agent-mail numbers every chat since 2026-12-24 (mail_names.py: spell, by_id). The number is the chat, and the role
 * before it only says what it does: `localWorker-47`, or `localOrchestrator-46` for every other one. A hosted chat has
 * its number from the relay, as `cloud-07`. The chat that no rule touches has no number: the held row 0 of `names` says
 * which session it is, under whatever name (until 2026-12-26 the name `cordinator` was asked for as well). */
#define NUMBERED(what) "(SELECT " what " FROM mail.names WHERE names.id = peers.id AND held = 1 AND n > 0 " \
    "AND NOT EXISTS(SELECT 1 FROM mail.names AS kept WHERE kept.id = peers.id AND kept.n = 0 AND kept.held = 1) " \
    "ORDER BY since, n LIMIT 1)"

/* Since 2026-12-31 the name a person gave a chat stands in the number's place: Claude Code's sessions with `chosen`, and
 * agy's, which gives none itself. Not when it looks like a number or reaches another inbox too (chosen_name in
 * mail_peers.py). The same rule stands in MailQueueStore.swift and owners/run; scripts/test_agents_adapter.py compares. */
#define CHOSEN \
    "(id LIKE 'agy:%' OR chosen) AND lower(address) NOT IN ('', lower(name), 'cordinator') " \
    "AND rtrim(lower(address), '0123456789') NOT IN ('local-', 'localworker-', 'localorchestrator-') " \
    "AND NOT EXISTS(SELECT 1 FROM peers AS other LEFT JOIN aliases ON aliases.id = other.id AND aliases.kind = 'name' " \
    "WHERE other.id <> peers.id AND other.cleared_at = 0 AND (other.label = peers.address " \
    "OR lower(peers.address) IN (lower(other.name), lower(other.address), lower(aliases.address))))"

/* The whole answer, and when the next row lapses without anybody writing to the database. */
static char *listing(double now, double *lapse) {
    const char *const called = column("last_call", "until"), *const address = column("address", "''"),
        *const hosted = column("hosted_address", "''");
    sqlite3_int64 names = 0;
    number("SELECT count(*) FROM pragma_table_info('names', 'mail') WHERE name IN ('n', 'id', 'role', 'since', 'held')", &names);
    const bool numbered = names == 5 && *address == 'a';
    char *sql = sqlite3_mprintf(LISTING,
                                numbered ? NUMBERED("'local' || iif(role = 'Worker', role, 'Orchestrator') || printf('-%02d', n)") : "NULL",
                                *column("chosen", "") ? "iif(" CHOSEN ", address, NULL)" : "NULL",
                                numbered ? NUMBERED("iif(role = 'Worker', 'worker', 'orchestrator')") : "NULL", column("oneshot", "0"), column("signed_out", "0"), column("ref", "''"),
                                called, HOSTED_LISTED_S, called, HOSTED_WORKING_S, called, HOSTED_WORKING_S,
                                hosted, address, hosted, address);
    sqlite3_stmt *statement = NULL;
    char *answer = NULL;
    if (sql && sqlite3_prepare_v2(db, sql, -1, &statement, NULL) == SQLITE_OK) {
        sqlite3_bind_double(statement, 1, now);
        sqlite3_bind_text(statement, 2, read_whole(leader_file), -1, SQLITE_STATIC);
        if (sqlite3_step(statement) == SQLITE_ROW && sqlite3_column_type(statement, 0) == SQLITE_TEXT) {
            answer = sqlite3_mprintf("%s", sqlite3_column_text(statement, 0));
            *lapse = sqlite3_column_type(statement, 1) == SQLITE_NULL ? 1e300 : sqlite3_column_double(statement, 1);
        }
    }
    if (!answer) fprintf(stderr, "agents: %s\n", sqlite3_errmsg(db));
    sqlite3_finalize(statement);
    sqlite3_free(sql);
    return answer;
}

int main(void) {
    const char *home = getenv("HOME"), *given = getenv("AGENT_MAIL_STATE");
    if (!home) return 1;
    char state[PATH_BYTES - 32];
    if (given && *given) snprintf(state, sizeof state, "%s", given);
    else snprintf(state, sizeof state, "%s/.local/state/agent-mail", home);
    snprintf(mail_file, sizeof mail_file, "%s/mail.sqlite", state);
    snprintf(leader_file, sizeof leader_file, "%s/orchestrator.json", state);
    snprintf(sessions, sizeof sessions, "%s/.claude/sessions", home);
    snprintf(agy_file, sizeof agy_file, "%s/.gemini/antigravity-cli/conversation_summaries.db", home);
    must(sqlite3_open_v2(":memory:", &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_URI, NULL));
    sqlite3_busy_timeout(db, 200);
    must(sqlite3_create_function(db, "address_for", 2, SQLITE_UTF8 | SQLITE_DETERMINISTIC, NULL, address_for, NULL, NULL));

    char question[64], *answer = NULL, agy_log[PATH_BYTES + 8];
    snprintf(agy_log, sizeof agy_log, "%s-wal", agy_file);
    other mail = {.path = mail_file, .name = "mail"}, agy = {.path = agy_file, .name = "agy"};
    stamp leader, summaries, summaries_log;
    memset(&leader, 0, sizeof leader);
    memset(&summaries, 0, sizeof summaries);
    memset(&summaries_log, 0, sizeof summaries_log);
    sqlite3_int64 version = -1;
    double lapse = 0;
    while (fgets(question, sizeof question, stdin)) {
        struct timeval time;
        gettimeofday(&time, NULL);
        const double now = (double)time.tv_sec + (double)time.tv_usec / 1e6;
        const stamp chosen = stamp_of(leader_file), children = stamp_of(agy_file), children_log = stamp_of(agy_log);
        const int turn = mail.turn;
        sqlite3_int64 current = -1;
        const bool moved = sessions_changed(time.tv_sec);
        bool good = attach(&mail) && number("PRAGMA mail.data_version", &current);
        const bool changed = !answer || moved || now >= lapse || current != version || turn != mail.turn || !same(leader, chosen);
        if (good && (changed || !same(summaries, children) || !same(summaries_log, children_log))) {
            /* Also after it could not be read: then the stamps stay the old ones, and the next question tries again. */
            if (read_parents(&agy) || !children.there) {
                summaries = children;
                summaries_log = children_log;
            }
            sqlite3_free(answer);
            answer = listing(now, &lapse);
            version = current;
            leader = chosen;
            good = answer != NULL;
        }
        if (!good) {
            detach(&mail);
            sqlite3_free(answer);
            answer = NULL;
        }
        puts(answer ? answer : "{\"text\":\"The mail list cannot be read\",\"state\":\"look\",\"readable\":false,\"agents\":[]}");
        if (fflush(stdout) != 0) break;
    }
    return 0;
}
