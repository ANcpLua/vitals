#!/bin/bash
# Installs the guard so that it belongs to the system: root owns it and starts it, and no agent
# running as Alexander can change or stop it. Sealed. One step for Alexander, with their password:
#
#   sudo core/install-guard.sh            install or replace
#   sudo core/install-guard.sh --remove   take it out again
set -euo pipefail
label=dev.ancplua.vitals-guard
tool=/Library/PrivilegedHelperTools/$label
plist=/Library/LaunchDaemons/$label.plist
core=$(cd "$(dirname "$0")" && pwd -P)

if (( EUID != 0 )); then
    echo "This needs your password: sudo $0 ${1:-}" >&2
    exit 1
fi
if [[ ${1:-} == --remove ]]; then
    launchctl bootout "system/$label" 2>/dev/null || true
    rm -f "$plist" "$tool" /var/run/vitals-guard.state
    echo 'The guard is gone. Nothing limits Vitals from outside now.'
    exit 0
fi

# Build as root from a private copy, so that nobody can swap a file between the check and the build.
stage=$(mktemp -d /var/root/vitals-guard.XXXXXXXX)
trap 'rm -rf "$stage"' EXIT
cp -R "$core" "$stage/core"
chown -R root:wheel "$stage"
chmod -R go-w "$stage"
CC=/usr/bin/clang CXX=/usr/bin/clang++ PATH=/usr/bin:/bin:/usr/sbin:/sbin "$stage/core/build.sh" "$stage/out"

launchctl bootout "system/$label" 2>/dev/null || true
install -d -o root -g wheel -m 755 /Library/PrivilegedHelperTools
install -o root -g wheel -m 755 "$stage/out/vitals-guard" "$tool"
codesign --force --sign - "$tool"
install -o root -g wheel -m 644 "$stage/core/$label.plist" "$plist"
launchctl bootstrap system "$plist"
sleep 2
echo "Installed with seal $("$tool" --seal). What it sees: /var/run/vitals-guard.state"
cat /var/run/vitals-guard.state
