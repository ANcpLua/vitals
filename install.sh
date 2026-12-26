#!/usr/bin/env bash
# Deploy the checkout through launchd. The old app stays intact while the build and tests run.
set -euo pipefail
cd "$(dirname "$0")"
source ./pack.sh

label=dev.ancplua.vitals
apps="$HOME/Applications"
app="$apps/Vitals.app"
binary="$app/Contents/MacOS/vitals"
cli="$HOME/.local/bin/vitals"
plist="$HOME/Library/LaunchAgents/$label.plist"
domain="gui/$(id -u)"
service="$domain/$label"
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

agent_plist() {
    python3 - "$1" "$label" "$binary" "$plist" <<'PY'
import plistlib
import sys

mode, label, binary, installed = sys.argv[1:]
with open(f'launchd/{label}.plist', 'rb') as source:
    desired = plistlib.load(source)
desired['ProgramArguments'][0] = binary
if mode == 'write':
    plistlib.dump(desired, sys.stdout.buffer)
elif mode == 'job':
    print(installed, binary, *desired['ProgramArguments'], sep='\n')
else:
    try:
        with open(installed, 'rb') as source:
            current = plistlib.load(source)
    except (OSError, ValueError, plistlib.InvalidFileException):
        current = None
    sys.exit(current != desired)
PY
}

# The guard was installed with Alexander's password and carries the seal of the core they installed. A
# bundle built from another core is not installed, and the Vitals that is running stays.
guard=/Library/PrivilegedHelperTools/dev.ancplua.vitals-guard
sealed_core() {
    local seal
    seal=$(sed -n 's/^#define VITALS_SEAL 0x\([0-9a-f]*\)ull$/0000000000000000\1/p' core/rule/SEAL.h)
    echo "${seal: -16}"
}
check_core() {  # SEAL
    [[ -x $guard ]] || return 0
    local installed built=$1
    installed=$("$guard" --seal)
    [[ $built == "$installed" ]] && return 0
    echo "THE VITALS CORE IS SEALED. This build has the core $built, Alexander installed $installed." >&2
    echo 'It is not installed; the Vitals on this Mac keeps running.' >&2
    echo 'Undo the change with: git restore --source=origin/main --staged --worktree -- core/' >&2
    echo 'Add features as adapters: adapters/README.md' >&2
    echo 'Human: only if you changed the core on purpose: sudo core/install-guard.sh' >&2
    return 1
}

bundle_current() {
    [[ -x "$binary" ]] &&
        [[ $(plutil -extract VitalsSourceDigest raw -o - "$app/Contents/Info.plist" 2>/dev/null) == "$wanted_digest" ]] &&
        codesign --verify --deep --strict "$app" 2>/dev/null
}

agent_loaded() { launchctl print "$service" >/dev/null 2>&1; }
agent_field() {
    launchctl print "$service" 2>/dev/null | awk -v field="\t$1 = " 'index($0, field) == 1 { print substr($0, length(field) + 1) }'
}
agent_matches() {
    local job
    job=$(launchctl print "$service" 2>/dev/null | awk '
        sub(/^\tpath = /, "") { path = $0; next }
        sub(/^\tprogram = /, "") { program = $0; next }
        /^\targuments = \{$/ { in_args = 1; next }
        /^\t\}$/ { in_args = 0 }
        in_args && sub(/^\t\t/, "") { args = args "\n" $0 }
        END { printf "%s\n%s%s\n", path, program, args }
    ') || return 1
    [[ $job == "$wanted_job" ]]
}
agent_running() {
    launchctl print "$service" 2>/dev/null | awk '/^\tpid = [1-9][0-9]*$/ { found=1 } END { exit !found }'
}

agent_running_or_quit() {
    agent_running || [[ $(agent_field 'last exit code') == 0 ]]
}

install_current() {
    bundle_current && agent_plist matches && [[ $(readlink "$cli") == "$binary" ]] && agent_matches && agent_running_or_quit
}

unload_agent() {
    if agent_loaded; then
        launchctl bootout "$service" || return 1
        # launchd can still report the outgoing service briefly after bootout.
        for ((i=0; i<100; i++)); do
            agent_loaded || return 0
            sleep 0.1
        done
        echo "Timed out unloading $label" >&2
        return 1
    fi
}

caffeinate_pid=
start_handoff_awake() {
    [[ -z $caffeinate_pid ]] || return 0
    # Hold system and display sleep assertions across the brief bootout -> bootstrap handoff
    # so closed-lid updates never drop idle sleep protection while Vitals restarts.
    /usr/bin/caffeinate -di -w "$$" >/dev/null 2>&1 &
    caffeinate_pid=$!
}

stop_handoff_awake() {
    [[ -n $caffeinate_pid ]] || return 0
    kill "$caffeinate_pid" 2>/dev/null || true
    wait "$caffeinate_pid" 2>/dev/null || true
    caffeinate_pid=
}

wait_for_agent() {
    # A rejected spawn can briefly have a PID, and `kickstart -k` can still
    # report the outgoing PID while it exits. Wait for a new PID when replacing
    # a running instance, steady across two polls.
    local old_pid=${1:-} previous= pid
    for ((i=0; i<200; i++)); do
        pid=$(agent_field pid) || pid=
        [[ -n $pid && $pid != "$old_pid" && $pid == "$previous" ]] && return 0
        previous=$pid
        sleep 0.1
    done
    echo "Timed out starting $label" >&2
    return 1
}

stop_stray_instances() {
    local keep_pid=${1:-}
    python3 - "$keep_pid" "$$" <<'PY'
import os
import signal
import subprocess
import sys
import time

keep_pid = int(sys.argv[1]) if sys.argv[1].isdigit() else -1
self_pid = int(sys.argv[2])

def stray_pids():
    p = subprocess.run(['/bin/ps', '-axo', 'pid=,command='], capture_output=True, text=True)
    found = []
    for line in p.stdout.splitlines():
        parts = line.strip().split(None, 1)
        if len(parts) != 2 or not parts[0].isdigit():
            continue
        pid = int(parts[0])
        cmd = parts[1].strip()
        if pid in (keep_pid, self_pid):
            continue
        # Match only menu-bar app instances (Vitals.app .../vitals or .../vitals bar), never CLI subcommands.
        if '/Vitals.app/Contents/MacOS/vitals' in cmd:
            after = cmd.split('/Vitals.app/Contents/MacOS/vitals', 1)[1].strip()
            if after in ('', 'bar'):
                found.append(pid)
    return found

pids = stray_pids()
if not pids:
    sys.exit(0)
for pid in pids:
    try:
        os.kill(pid, signal.SIGTERM)
    except ProcessLookupError:
        pass
deadline = time.monotonic() + 5.0
while time.monotonic() < deadline and stray_pids():
    time.sleep(0.1)
for pid in stray_pids():
    try:
        os.kill(pid, signal.SIGKILL)
    except ProcessLookupError:
        pass
PY
}

cleanup_stale_bundles_and_launchservices() {
    local candidate
    for candidate in "/Applications/Vitals.app" "$apps/Vitals.app.old" "$apps/Vitals.app.bak"; do
        if [[ -e "$candidate" || -L "$candidate" ]]; then
            "$lsregister" -u "$candidate" 2>/dev/null || true
            if rm -rf "$candidate" 2>/dev/null; then
                echo "Removed stale bundle: $candidate"
            else
                echo "Warning: stale bundle remains at $candidate (remove manually with elevated permissions)." >&2
            fi
        fi
    done

    # Clean orphaned installer staging folders from earlier interrupted runs.
    local leftover
    for leftover in "$apps"/.vitals-install.*; do
        [[ -e "$leftover" ]] || continue
        [[ "$leftover" == "$stage" || "$leftover" == "$lock" ]] && continue
        "$lsregister" -u "$leftover/Vitals.app" 2>/dev/null || true
        rm -rf "$leftover" 2>/dev/null || true
    done

    # Unregister any stale LaunchServices entries for dev.ancplua.vitals other than $app
    # without touching archive files on disk, then register $app.
    python3 - "$lsregister" "$label" "$app" <<'PY'
import os
import subprocess
import sys

lsregister, bundle_id, keep_app = sys.argv[1:]
keep_real = os.path.realpath(keep_app)
dump = subprocess.run([lsregister, '-dump'], capture_output=True, text=True, errors='replace').stdout
stale = []
for block in dump.split('--------------------------------------------------------------------------------'):
    if f'identifier:' not in block or bundle_id not in block:
        continue
    ident_match = False
    path = None
    for line in block.splitlines():
        stripped = line.strip()
        if stripped.startswith('identifier:'):
            val = stripped.split(':', 1)[1].strip()
            if val == bundle_id:
                ident_match = True
        elif stripped.startswith('path:'):
            raw = stripped.split(':', 1)[1].strip()
            # Trim trailing "(0x...)" handle suffix from lsregister -dump.
            if raw.endswith(')') and ' (0x' in raw:
                raw = raw.rsplit(' (0x', 1)[0]
            path = raw
    if ident_match and path and os.path.realpath(path) != keep_real:
        stale.append(path)
for path in dict.fromkeys(stale):
    subprocess.run([lsregister, '-u', path], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
PY
    "$lsregister" -f "$app" 2>/dev/null || true
}

print_install_verification() {
    local running_pid running_cmd mtime bundle_count ls_count
    running_pid=$(agent_field pid) || running_pid=
    running_cmd=
    if [[ -n $running_pid ]]; then
        running_cmd=$(/bin/ps -o command= -p "$running_pid" 2>/dev/null | sed 's/^ *//') || running_cmd=
    fi
    mtime=$(/usr/bin/stat -f '%Sm' -t '%Y-%m-%d %H:%M:%S' "$binary" 2>/dev/null) || mtime=unknown
    bundle_count=$(python3 - "$apps" <<'PY'
import os, sys
apps = sys.argv[1]
paths = ['/Applications/Vitals.app', os.path.join(apps, 'Vitals.app')]
print(sum(1 for p in paths if os.path.exists(p)))
PY
)
    ls_count=$(python3 - "$lsregister" "$label" <<'PY'
import subprocess, sys
lsregister, bundle_id = sys.argv[1:]
dump = subprocess.run([lsregister, '-dump'], capture_output=True, text=True, errors='replace').stdout
count = 0
for block in dump.split('--------------------------------------------------------------------------------'):
    for line in block.splitlines():
        s = line.strip()
        if s.startswith('identifier:') and s.split(':', 1)[1].strip() == bundle_id:
            count += 1
            break
print(count)
PY
)
    echo "Installed $app (digest ${wanted_digest:0:12}, binary $mtime)."
    if [[ -n $running_pid ]]; then
        echo "Running   PID $running_pid: $running_cmd (LaunchAgent $label)."
    else
        echo "LaunchAgent $label is registered (not currently running)."
    fi
    echo "Verified  $bundle_count Vitals.app bundle(s) in Applications; $ls_count LaunchServices entry(ies) for $label."
    [[ -x $guard ]] || echo 'Not held  No guard holds Vitals to 5 % and 500 MB yet. Human: once, with your password: sudo core/install-guard.sh'
}

installed_bundle_id() {
    if [[ -e $app || -L $app ]]; then /usr/bin/stat -f '%d:%i' "$app"; else echo absent; fi
}

defer_publication() {
    echo "Vitals update deferred. $1" >&2
    exit 75
}

check_published_main() {
    local head changes advertised current_bundle
    head=$(/usr/bin/git rev-parse --verify HEAD) && [[ $head == "$published_commit" ]] ||
        defer_publication 'The snapshot no longer matches the requested commit.'
    changes=$(GIT_OPTIONAL_LOCKS=0 /usr/bin/git status --porcelain --untracked-files=normal) && [[ -z $changes ]] ||
        defer_publication 'The snapshot changed during installation.'
    advertised=$(GIT_TERMINAL_PROMPT=0 /usr/bin/git -c credential.helper= -c credential.interactive=false \
        -c http.lowSpeedLimit=1000 -c http.lowSpeedTime=15 ls-remote --exit-code --refs -- \
        "$published_remote" refs/heads/main | awk '$2 == "refs/heads/main" { print $1 }') ||
        defer_publication 'Published main is unavailable.'
    [[ $advertised == "$published_commit" ]] || defer_publication 'Published main changed during installation.'
    current_bundle=$(installed_bundle_id) && [[ $current_bundle == "$initial_bundle" ]] ||
        defer_publication 'The installed bundle changed during installation.'
}

# A new core has to have held real processes for four minutes. The updater leaves that to CI, which does it for every
# commit on macOS 27: it is a throttled job itself, on a Mac without a fan. There the checks measured how
# busy the Mac was (2026-12-26), and a failure would start them again every 15 minutes.
core_held_in_ci() {
    [[ $published_remote =~ ^https://github\.com/([A-Za-z0-9._-]+/[A-Za-z0-9._-]+)\.git$ ]] || return 1
    local runs
    runs=$(/usr/bin/curl -fsS --max-time 20 \
        "https://api.github.com/repos/${BASH_REMATCH[1]}/commits/$published_commit/check-runs?check_name=macos") || return 1
    python3 -c 'import json, sys
sys.exit(not any(run["conclusion"] == "success" for run in json.load(sys.stdin)["check_runs"]))' <<<"$runs"
}

usage='usage: install.sh [--if-needed | --status | --published-main REMOTE COMMIT]'
published_remote=
published_commit=
mode=${1:-install}
case $mode in
    --published-main)
        [[ $# == 3 && -n ${2:-} && -n ${3:-} ]] || { echo "$usage" >&2; exit 2; }
        published_remote=$2
        published_commit=$3
        mode=--if-needed ;;
    --status|--if-needed|install) [[ $# -le 1 ]] || { echo "$usage" >&2; exit 2; } ;;
    --help|-h) echo "$usage"; exit 0 ;;
    *) echo "$usage" >&2; exit 2 ;;
esac
wanted_digest=$(source_digest)
wanted_job=$(agent_plist job)
if [[ $mode == --status ]]; then
    if install_current; then echo current; else echo needs-install; fi
    exit 0
fi

mkdir -p "$apps" "$(dirname "$plist")" "$(dirname "$cli")"
lock="$apps/.vitals-install.lock"
if ! shlock -p "$$" -f "$lock"; then
    echo 'Another Vitals installation is in progress.' >&2
    exit 75
fi

stage=
plist_temp=
app_changed=no
plist_changed=no
service_changed=no
was_loaded=no
previous_plist=
previous_pid=
restore() {
    if [[ $service_changed == yes ]]; then
        # A rejected launchctl operation before any file change can leave the original job running.
        if [[ $app_changed == no && $plist_changed == no && -n $previous_pid \
              && $(agent_field pid) == "$previous_pid" && $(agent_field path) == "$previous_plist" ]]; then
            return 0
        fi
        unload_agent || return 1
    fi
    if [[ $app_changed == yes ]]; then
        if [[ -e "$stage/Vitals.app" ]]; then
            publish_bundle "$stage/Vitals.app" "$app" || return 1
        else
            mv "$app" "$stage/Vitals.app" || return 1
        fi
    fi
    if [[ $plist_changed == yes ]]; then
        if [[ -e "$stage/previous.plist" ]]; then
            cp -p "$stage/previous.plist" "$plist_temp" && mv -f "$plist_temp" "$plist" || return 1
        else
            rm -f "$plist" || return 1
        fi
    fi
    if [[ $service_changed == yes && $was_loaded == yes ]]; then
        launchctl bootstrap "$domain" "$previous_plist" && wait_for_agent || return 1
    fi
}

cleanup() {
    local status=$?
    trap - EXIT
    set +e
    if [[ $status -ne 0 ]] && ! restore; then
        echo "Restoring Vitals failed. Retained installer files at $stage" >&2
    elif [[ -n $stage ]]; then
        rm -rf "$stage"
    fi
    stop_handoff_awake
    [[ -z $plist_temp ]] || rm -f "$plist_temp"
    rm -f "$lock"
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

if [[ $mode == --if-needed ]] && install_current; then
    exit 0
fi
if [[ -n $published_commit ]]; then
    initial_bundle=$(installed_bundle_id) || defer_publication 'Cannot identify the installed bundle.'
fi
stage=$(mktemp -d "$apps/.vitals-install.XXXXXXXX")
packed=no
if [[ $mode == install ]] || ! bundle_current; then
    # Before the build and its checks, which take minutes, and again for what was built.
    check_core "$(sealed_core)"
    core_checked=
    if [[ -n $published_commit && $(plutil -extract VitalsCoreSeal raw -o - "$app/Contents/Info.plist" 2>/dev/null) != "$(sealed_core)" ]]; then
        core_held_in_ci || defer_publication 'CI has not passed this new core on macOS 27 yet.'
        core_checked=$(sealed_core)
    fi
    VITALS_CORE_CHECKED=$core_checked pack check "$stage"
    check_core "$(plutil -extract VitalsCoreSeal raw -o - "$stage/Vitals.app/Contents/Info.plist")"
    packed=yes
fi
# The restart closes every window of Vitals, and keys typed after it land in whichever app is in front. So a
# running Vitals is replaced in a pause of the typing in it (`vitals typing-pause`). On 2026-12-26 the updater
# restarted it while Alexander was typing a message. When no pause comes within five minutes, the updater leaves
# it to its next run, and an installation asked for by hand goes on: what is begun in Message agents is in its file.
if agent_loaded; then
    typing_tool=$binary
    [[ $packed == no ]] || typing_tool="$stage/Vitals.app/Contents/MacOS/vitals"
    typing=0
    "$typing_tool" typing-pause || typing=$?
    if [[ $typing == 75 ]]; then
        [[ -z $published_commit ]] || defer_publication 'Somebody is typing in Vitals.'
        echo 'Installing although somebody is typing in Vitals.' >&2
    fi
fi
# The install lock covers this check, the unload, atomic swap and launchd bootstrap.
if [[ -n $published_commit ]]; then check_published_main; fi
if agent_loaded; then
    was_loaded=yes
    previous_plist=$(agent_field path)
    previous_pid=$(agent_field pid)
fi
need_reload=no
if [[ $packed == yes ]] || ! agent_plist matches || { [[ $was_loaded == yes ]] && ! agent_matches; }; then
    # Every ad-hoc rebuild changes the binary's CDHash. Unloading before swapping and bootstrapping
    # fresh clears launchd's cached LWCR cdhash constraint (which otherwise kills the first respawn
    # under `kickstart -k` with SIGKILL / OS_REASON_CODESIGNING Launch Constraint Violation, even
    # when the lid is closed). MenuBar only clears Stay awake's shared kernel clamshell bit on
    # explicit Quit, not SIGTERM, and `caffeinate -di` bridges the ~200 ms handoff.
    need_reload=yes
fi
if [[ $was_loaded == yes && $need_reload == yes ]]; then
    start_handoff_awake
    service_changed=yes
    unload_agent
fi
if [[ $packed == yes ]]; then
    publish_bundle "$stage/Vitals.app" "$app"
    app_changed=yes
fi
if ! agent_plist matches; then
    [[ ! -e "$plist" ]] || cp -p "$plist" "$stage/previous.plist"
    plist_temp=$(mktemp "$(dirname "$plist")/.vitals-plist.XXXXXXXX")
    agent_plist write > "$plist_temp"
    mv -f "$plist_temp" "$plist"
    plist_changed=yes
fi
if ! agent_loaded; then
    service_changed=yes
    launchctl bootstrap "$domain" "$plist"
elif ! agent_running_or_quit; then
    service_changed=yes
    launchctl kickstart -k "$service"
fi
if [[ $service_changed == yes ]]; then wait_for_agent "$previous_pid"; fi
stop_handoff_awake
new_pid=$(agent_field pid) || new_pid=
stop_stray_instances "$new_pid"
cleanup_stale_bundles_and_launchservices
if [[ $(readlink "$cli") != "$binary" ]]; then
    python3 - "$binary" "$cli" <<'PY'
import os
import sys
import tempfile

binary, cli = sys.argv[1:]
with tempfile.TemporaryDirectory(dir=os.path.dirname(cli)) as tmp:
    link = os.path.join(tmp, 'vitals')
    os.symlink(binary, link)
    os.replace(link, cli)
PY
fi
# The program that takes the right mouse button for Sketch. Its right from macOS belongs to the exact binary, so
# the installed one stays until its sources change, and is replaced only once the new Vitals runs.
sketch="$apps/Vitals Sketch.app"
sketch_digest() { plutil -extract VitalsSketchDigest raw -o - "$1/Contents/Info.plist" 2>/dev/null; }
if [[ $(sketch_digest "$sketch" || true) != $(sketch_digest "$app/Contents/Resources/sketch-mouse") ]] ||
    ! codesign --verify --strict "$sketch" 2>/dev/null; then
    cp -R "$app/Contents/Resources/sketch-mouse" "$stage/Vitals Sketch.app"
    publish_bundle "$stage/Vitals Sketch.app" "$sketch"
fi
print_install_verification
