/* Who works on this Mac: the rows of agent-mail's list, and the Claude Code sessions that are not on it.
 *
 * Reads agent-mail's database itself, read-only, because one run of `agent-mail list` costs 0.14 s of CPU
 * time (measured on the Mac, 2026-12-24) and this answers each change of the list. In C because Python
 * needed more than a second for its first start on macOS, and whoever costs that much is not asked again
 * for minutes. SQLite reads the JSON files too. Nothing is read again while nothing has changed. The rows
 * are described in adapters/README.md. */
#include <dirent.h>
#include <errno.h>
#include <signal.h>
#include <sqlite3.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/time.h>

#ifdef __APPLE__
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

static void detach(const char *name, stamp *known) {
    char sql[64];
    snprintf(sql, sizeof sql, "DETACH %s", name);
    sqlite3_exec(db, sql, NULL, NULL, NULL);    /* fails when there was none */
    memset(known, 0, sizeof *known);
}

/* Somebody else's database under `name`, read-only, opened again when the file is another one. */
static bool attach(const char *path, const char *name, stamp *known) {
    const stamp now = stamp_of(path);
    if (now.there && same_file(now, *known)) return true;
    detach(name, known);
    if (!now.there) return false;
    char sql[256];
    snprintf(sql, sizeof sql, "ATTACH 'file://' || replace(replace(replace(?1, '%%', '%%25'), '?', '%%3f'), '#', '%%23') "
                              "|| '?mode=ro' AS %s", name);
    sqlite3_stmt *statement = NULL;
    bool good = sqlite3_prepare_v2(db, sql, -1, &statement, NULL) == SQLITE_OK;
    if (good) {
        sqlite3_bind_text(statement, 1, path, -1, SQLITE_STATIC);
        good = sqlite3_step(statement) == SQLITE_DONE;
    }
    sqlite3_finalize(statement);
    if (good) *known = now;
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

/* Fills `live` with the Claude Code sessions that are running. True when they are not the same as last time.
 * Claude Code's own processes, parked and spare ones and cloud sessions do not count (ClaudeSessionParser). */
static bool sessions_changed(void) {
    static sqlite3_stmt *known, *keep, *forget, *each, *clear, *add;
    static char *before;
    static int turn;
    if (!known) {
        must(sqlite3_exec(db, "CREATE TABLE files(name TEXT PRIMARY KEY, stamp TEXT, session TEXT, pid INTEGER, turn INTEGER);"
                              "CREATE TABLE live(session TEXT PRIMARY KEY, pid INTEGER);"
                              "CREATE TABLE parents(child TEXT PRIMARY KEY, parent TEXT);", NULL, NULL, NULL));
        known = prepared("UPDATE files SET turn = ?3 WHERE name = ?1 AND stamp = ?2");
        keep = prepared("REPLACE INTO files SELECT ?1, ?2, iif(counts, session, NULL), pid, ?3 FROM (SELECT "
                        "lower(json_extract(?4, '$.sessionId')) AS session, json_extract(?4, '$.pid') AS pid, "
                        "json_type(?4, '$.sessionId') IS 'text' AND json_type(?4, '$.pid') IS 'integer' "
                        "AND coalesce(json_extract(?4, '$.kind'), 'interactive') IN ('interactive', 'bg', 'local') "
                        "AND json_extract(?4, '$.parkedJobId') IS NULL AND json_type(?4, '$.spare') IS NOT 'true' "
                        "AND json_extract(?4, '$.entrypoint') IS NOT 'cloud' AS counts)");
        forget = prepared("DELETE FROM files WHERE turn <> ?1");
        each = prepared("SELECT session, pid FROM files WHERE session IS NOT NULL ORDER BY session, name");
        clear = prepared("DELETE FROM live");
        add = prepared("REPLACE INTO live VALUES(?1, ?2)");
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
        if (pid <= 0 || pid > INT32_MAX || (kill((pid_t)pid, 0) != 0 && errno == ESRCH)) continue;
        sqlite3_str_appendf(text, "%s\t%lld\n", sqlite3_column_text(each, 0), pid);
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
    for (const char *line = now; line && *line;) {
        const char *tab = strchr(line, '\t'), *end = strchr(line, '\n');
        if (!tab || !end) break;
        sqlite3_bind_text(add, 1, line, (int)(tab - line), SQLITE_STATIC);
        sqlite3_bind_int64(add, 2, strtoll(tab + 1, NULL, 10));
        run(add);
        line = end + 1;
    }
    return true;
}

/* A column, or something in its place in a database from before it. */
static const char *column(const char *name, const char *otherwise) {
    char sql[128];
    sqlite3_int64 there = 0;
    snprintf(sql, sizeof sql, "SELECT count(*) FROM pragma_table_info('peers', 'mail') WHERE name = '%s'", name);
    return number(sql, &there) && there ? name : otherwise;
}

static const char *const LISTING =
    "WITH every AS (SELECT id, active, until, %s AS oneshot, %s AS signed_out, "
    "    substr(id, 1, instr(id || ':', ':') - 1) AS harness, substr(id, instr(id || ':', ':') + 1) AS session, "
    "    '@' || ltrim(replace(replace(replace(replace(coalesce(nullif(%s, ''), name), "
    "      ' ', ''), char(9), ''), char(10), ''), char(13), ''), '@') AS address FROM mail.peers), "
    "shown AS (SELECT every.*, live.pid AS pid, parents.parent AS parent, until > ?1 AS current FROM every "
    "    LEFT JOIN live ON harness = 'claude' AND live.session = lower(every.session) "
    "    LEFT JOIN parents ON harness = 'agy' AND child = lower(every.session) "
    "  WHERE harness <> 'human' AND (pid IS NOT NULL "
    "    OR (until > ?1 AND NOT coalesce(signed_out, 0) AND NOT coalesce(oneshot, 0)))), "
    /* The chat that `@orchestrator` stands for. */
    "leader AS (SELECT lower(ltrim(json_extract(iif(json_valid(?2), ?2, '{}'), '$.address'), '@')) AS address), "
    "agents AS ("
    "  SELECT 'main' AS kind, address, NULL AS parent, harness, session, active AND current AS working, pid, "
    "    CASE WHEN lower(substr(address, 2)) = (SELECT address FROM leader) THEN 'orchestrator' "
    "      WHEN rtrim(lower(substr(address, 2)), '0123456789') IN ('orchestrator', 'worker') "
    "      THEN rtrim(lower(substr(address, 2)), '0123456789') END AS role FROM shown WHERE parent IS NULL "
    "  UNION ALL SELECT 'subagent', NULL, coalesce((SELECT address FROM every WHERE lower(id) = 'agy:' || shown.parent), "
    "    '@agy-' || substr(shown.parent, 1, 8)), harness, session, active AND current, pid, NULL FROM shown WHERE parent IS NOT NULL "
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
    "  (SELECT min(until) FROM shown WHERE until > ?1) FROM counts";

/* The whole answer, and when the next row lapses without anybody writing to the database. */
static char *listing(double now, double *lapse) {
    static stamp agy;
    sqlite3_exec(db, "DELETE FROM parents", NULL, NULL, NULL);
    /* agy conversations that another one started. Such a child registers its own inbox. */
    if (attach(agy_file, "agy", &agy)
        && sqlite3_exec(db, "INSERT OR IGNORE INTO parents SELECT lower(conversation_id), lower(parent_conversation_id) "
                            "FROM agy.conversation_summaries WHERE parent_conversation_id <> '' AND lower(conversation_id) IN "
                            "(SELECT lower(substr(id, 5)) FROM mail.peers WHERE id LIKE 'agy:%')", NULL, NULL, NULL) != SQLITE_OK) {
        detach("agy", &agy);
    }
    char *sql = sqlite3_mprintf(LISTING, column("oneshot", "0"), column("signed_out", "0"), column("address", "''"));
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

    char question[64], *answer = NULL;
    stamp mail, leader;
    memset(&mail, 0, sizeof mail);
    memset(&leader, 0, sizeof leader);
    sqlite3_int64 version = -1;
    double lapse = 0;
    while (fgets(question, sizeof question, stdin)) {
        struct timeval time;
        gettimeofday(&time, NULL);
        const double now = (double)time.tv_sec + (double)time.tv_usec / 1e6;
        const stamp before = mail, chosen = stamp_of(leader_file);
        sqlite3_int64 current = -1;
        const bool moved = sessions_changed();
        bool good = attach(mail_file, "mail", &mail) && number("PRAGMA mail.data_version", &current);
        if (good && (!answer || moved || now >= lapse || current != version || !same_file(before, mail) || !same(leader, chosen))) {
            sqlite3_free(answer);
            answer = listing(now, &lapse);
            version = current;
            leader = chosen;
            good = answer != NULL;
        }
        if (!good) {
            detach("mail", &mail);
            sqlite3_free(answer);
            answer = NULL;
        }
        puts(answer ? answer : "{\"text\":\"The mail list cannot be read\",\"state\":\"look\",\"readable\":false,\"agents\":[]}");
        if (fflush(stdout) != 0) break;
    }
    return 0;
}
