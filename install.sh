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

can_reload_signature() {
    /usr/sbin/ioreg -r -c IOPMrootDomain -d 1 | awk '
        /<class IOPMrootDomain,/ { root = 1 }
        /"AppleClamshellState" = Yes/ { closed = 1 }
        END { exit !(root && !closed) }
    '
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

wait_for_agent() {
    # A rejected spawn can briefly have a PID. Allow launchd its automatic retry.
    local previous= pid
    for ((i=0; i<200; i++)); do
        pid=$(agent_field pid) || pid=
        [[ -n $pid && $pid == "$previous" ]] && return 0
        previous=$pid
        sleep 0.1
    done
    echo "Timed out starting $label" >&2
    return 1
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
reload_signature=no
was_loaded=no
previous_plist=
previous_pid=
restore() {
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
    if [[ $service_changed == yes ]]; then
        # A rejected launchctl operation can leave the original job running.
        if [[ -n $previous_pid && $(agent_field pid) == "$previous_pid" && $(agent_field path) == "$previous_plist" ]]; then
            return 0
        fi
        if [[ $previous_plist == "$plist" && $plist_changed == no && $reload_signature == no ]] && agent_matches; then
            launchctl kickstart -k "$service" && wait_for_agent || return 1
        else
            unload_agent || return 1
            if [[ $was_loaded == yes ]]; then
                launchctl bootstrap "$domain" "$previous_plist" && wait_for_agent || return 1
            fi
        fi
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
    pack check "$stage"
    packed=yes
fi
# The install lock covers this check, the atomic swap and launchd handoff.
if [[ -n $published_commit ]]; then check_published_main; fi
if [[ $packed == yes ]]; then
    publish_bundle "$stage/Vitals.app" "$app"
    app_changed=yes
fi
if agent_loaded; then
    was_loaded=yes
    previous_plist=$(agent_field path)
    previous_pid=$(agent_field pid)
fi
if [[ $app_changed == yes ]] && can_reload_signature; then
    # A loaded job can still carry the previous ad-hoc binary's cdhash requirement.
    reload_signature=yes
fi
if ! agent_plist matches; then
    [[ ! -e "$plist" ]] || cp -p "$plist" "$stage/previous.plist"
    plist_temp=$(mktemp "$(dirname "$plist")/.vitals-plist.XXXXXXXX")
    agent_plist write > "$plist_temp"
    mv -f "$plist_temp" "$plist"
    plist_changed=yes
fi
if [[ $was_loaded == yes ]] && { [[ $plist_changed == yes || $reload_signature == yes ]] || ! agent_matches; }; then
    service_changed=yes
    unload_agent
fi
if ! agent_loaded; then
    service_changed=yes
    launchctl bootstrap "$domain" "$plist"
elif [[ $app_changed == yes ]] || ! agent_running_or_quit; then
    service_changed=yes
    # A launchd restart leaves the shared clamshell override armed during the handoff.
    launchctl kickstart -k "$service"
fi
if [[ $service_changed == yes ]]; then wait_for_agent; fi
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
echo "Installed $app. LaunchAgent $label is registered."
