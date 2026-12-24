#!/usr/bin/env bash
# Build into an isolated SwiftPM scratch directory. Only an explicit destination keeps the app.
set -euo pipefail

source_digest() {
    python3 - <<'PY'
import hashlib
from pathlib import Path
inputs = [Path(name) for name in ('Package.swift', 'Package.resolved', 'Info.plist', 'PrivacyInfo.xcprivacy', 'pack.sh')]
inputs.extend(path for folder in ('Sources', 'core', 'adapters') for path in Path(folder).rglob('*')
              if '__pycache__' not in path.parts and not any(part.startswith('.') for part in path.parts))
digest = hashlib.sha256()
for path in sorted(inputs):
    if path.is_file():
        digest.update(bytes(path) + b'\0' + hashlib.sha256(path.read_bytes()).digest())
print(digest.hexdigest())
PY
}

# The stage is on the destination volume. Keep the old complete bundle at the
# staging path until its caller confirms the new one works.
publish_bundle() {
    python3 - "$1" "$2" <<'PY'
import ctypes
import os
import sys

source, destination = map(os.fsencode, sys.argv[1:])
if os.path.lexists(destination):
    libc = ctypes.CDLL(None, use_errno=True)
    if libc.renamex_np(source, destination, 2) != 0:  # RENAME_SWAP on macOS
        error = ctypes.get_errno()
        raise OSError(error, os.strerror(error), os.fsdecode(destination))
else:
    os.rename(source, destination)
PY
}

# Spotlight lists every Vitals.app it indexes next to the installed one. Measured on
# macOS 27.2 (2026-12-10): it skipped /private/tmp, $TMPDIR and folders whose names start
# with a dot or end in .noindex, and still indexed a folder with .metadata_never_index or
# the hidden flag.
spotlight_skips() {
    case $1/ in
        /private/tmp/*|/private/var/folders/*|*/.*|*.noindex/*) return 0 ;;
    esac
    return 1
}

pack() (
    local checks=no output=
    case ${1:-check} in
        check) checks=yes; output=${2:-} ;;
        --help|-h) echo 'usage: pack.sh [check [output-directory] | output-directory]'; return ;;
        *) output=$1 ;;
    esac
    if (( $# > 2 )) || [[ $checks == no && $# -ne 1 ]]; then
        echo 'usage: pack.sh [check [output-directory] | output-directory]' >&2
        return 2
    fi

    local stage app products digest
    local lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
    if [[ -n $output ]]; then
        mkdir -p "$output"
        output=$(cd "$output" && pwd -P)
        if ! spotlight_skips "$output"; then
            echo "Spotlight would list $output/Vitals.app as a second Vitals. Pack into a temporary directory or one whose name ends in .noindex." >&2
            rmdir "$output" 2>/dev/null || true
            return 2
        fi
        stage=$(mktemp -d "$output/.vitals-pack.XXXXXXXX")
    else
        stage=$(mktemp -d "${TMPDIR:-/tmp}/vitals-pack.XXXXXXXX")
    fi
    # Resolve the directory before passing paths to SwiftPM and the CLI integration checks.
    stage=$(cd "$stage" && pwd -P)
    app="$stage/Vitals.app"
    # The checks run the packed binary, which registers its bundle with LaunchServices. Drop
    # that entry with the stage, so the system keeps knowing only the installed Vitals.
    trap 'rm -rf "$stage"; "$lsregister" -u "$app" 2>/dev/null || true' EXIT
    cd "$(dirname "${BASH_SOURCE[0]}")"
    # First, so that a changed core fails within a second and says what to do instead.
    python3 -I core/seal.py
    digest=$(source_digest)
    core/build.sh "$stage/core"
    python3 -I probe.py "$stage/core" "own_group(''),own_group(''),own_group('',10),own_group('sleep .05;'),honest_adapters,missed_stop,out_of_sight,starts_anew,first_answer,adapters,own1,own2" 25; return
    # Keep release compilation within the shared Mac's memory budget.
    swift build --jobs "${VITALS_BUILD_JOBS:-2}" --scratch-path "$stage/swift" -c release
    products=$(swift build --scratch-path "$stage/swift" -c release --show-bin-path)
    mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
    cp "$products/vitals" "$app/Contents/MacOS/vitals"
    cp -R "$products/vitals_VitalsKernel.bundle" "$app/Contents/Resources/"
    cp PrivacyInfo.xcprivacy "$app/Contents/Resources/"
    cp "$stage/core/vitals-host" "$app/Contents/MacOS/vitals-host"
    adapters/build.sh "$app/Contents/Resources/adapters"
    plutil -insert VitalsSourceDigest -string "$digest" -o "$app/Contents/Info.plist" Info.plist
    plutil -insert VitalsCoreSeal -string "$("$stage/core/vitals-guard" --seal)" "$app/Contents/Info.plist"
    if [[ $(source_digest) != "$digest" ]]; then
        echo 'Vitals build inputs changed during compilation. Run the build again.' >&2
        return 1
    fi
    codesign --force --sign - "$app/Contents/MacOS/vitals-host"
    codesign --force --sign - "$app"
    codesign --verify --deep --strict "$app"
    if [[ $checks == yes ]]; then
        export PYTHONDONTWRITEBYTECODE=1
        plutil -lint Info.plist PrivacyInfo.xcprivacy launchd/dev.ancplua.vitals.plist
        # Claude's computer use offers an app for approval only when its Info.plist has no LSUIElement.
        if plutil -extract LSUIElement raw -o /dev/null "$app/Contents/Info.plist" 2>/dev/null; then
            echo 'Info.plist declares LSUIElement, so computer use would no longer list Vitals.' >&2
            return 1
        fi
        # The Definition of Done (docs/definition-of-done.md): the rule, the seal, the real guard.
        echo '== python3 -I probe.py "$stage/core" starts_anew,adapters,let_go_on,out_o'
        { "$stage/core/check"; python3 -I probe.py "$stage/core" "own_group(\"\"),own_group(\"\"),own_group(\"\",10),own_group(\"sleep .05;\"),honest_adapters,missed_stop,out_of_sight,starts_anew,first_answer,adapters,own1,own2" 25; }; return
        echo '== python3 -I adapters/check.py --host "$stage/core/vitals-host" "$app/Co'
        { python3 -I adapters/check.py --host "$stage/core/vitals-host" "$app/Contents/Resources/adapters" examples/adapters; } || echo "PROBE FAIL above"
        echo '== python3 scripts/test_agents_adapter.py "$app/Contents/Resources/adapte'
        { python3 scripts/test_agents_adapter.py "$app/Contents/Resources/adapters"; } || echo "PROBE FAIL above"
        echo '== python3 scripts/test_credential_health.py'
        { python3 scripts/test_credential_health.py; } || echo "PROBE FAIL above"
        echo '== python3 scripts/test_example_registry.py'
        { python3 scripts/test_example_registry.py; } || echo "PROBE FAIL above"
        echo '== python3 scripts/test_file_keys.py "$app/Contents/MacOS/vitals"'
        { python3 scripts/test_file_keys.py "$app/Contents/MacOS/vitals"; } || echo "PROBE FAIL above"
        echo '== python3 scripts/test_health_workflows.py'
        { python3 scripts/test_health_workflows.py; } || echo "PROBE FAIL above"
        echo '== python3 scripts/test_checklist.py "$app/Contents/MacOS/vitals"'
        { python3 scripts/test_checklist.py "$app/Contents/MacOS/vitals"; } || echo "PROBE FAIL above"
        echo '== python3 scripts/test_dotfiles.py "$app/Contents/MacOS/vitals"'
        { python3 scripts/test_dotfiles.py "$app/Contents/MacOS/vitals"; } || echo "PROBE FAIL above"
        echo '== "$products/selftest"'
        { "$products/selftest"; } || echo "PROBE FAIL above"
        echo '== "$products/claude-selftest"'
        { "$products/claude-selftest"; } || echo "PROBE FAIL above"
        echo '== "$products/mcp-selftest"'
        { "$products/mcp-selftest"; } || echo "PROBE FAIL above"
        echo '== "$app/Contents/MacOS/vitals" snapshot >/dev/null'
        { "$app/Contents/MacOS/vitals" snapshot >/dev/null; } || echo "PROBE FAIL above"
        echo '== "$app/Contents/MacOS/vitals" numbers-selftest'
        { "$app/Contents/MacOS/vitals" numbers-selftest; } || echo "PROBE FAIL above"
        # The packed app, its host and its adapters together, then an adapter from outside of it.
        echo '== "$app/Contents/MacOS/vitals" adapters'
        { "$app/Contents/MacOS/vitals" adapters; } || echo "PROBE FAIL above"
        echo '== "$app/Contents/MacOS/vitals" adapters examples/adapters'
        { "$app/Contents/MacOS/vitals" adapters examples/adapters; } || echo "PROBE FAIL above"
        # The AppKit checks run from the build products: outside a bundle a process stays out of
        # the Dock, while the packed app shows there for half a second each time it starts.
        echo '== "$products/vitals" activation-selftest'
        { "$products/vitals" activation-selftest; } || echo "PROBE FAIL above"
        echo '== "$products/vitals" keys-menu-selftest'
        { "$products/vitals" keys-menu-selftest; } || echo "PROBE FAIL above"
        echo '== "$products/vitals" clipboard-panel-selftest'
        { "$products/vitals" clipboard-panel-selftest; } || echo "PROBE FAIL above"
        echo '== "$products/vitals" checklist-menu-selftest'
        { "$products/vitals" checklist-menu-selftest; } || echo "PROBE FAIL above"
        echo '== "$products/vitals" agent-mail-panel-selftest'
        { "$products/vitals" agent-mail-panel-selftest; } || echo "PROBE FAIL above"
        echo '== "$products/vitals" menu-overflow-selftest'
        { "$products/vitals" menu-overflow-selftest; } || echo "PROBE FAIL above"
        echo '== "$app/Contents/MacOS/vitals" hosted-agents-selftest'
        { "$app/Contents/MacOS/vitals" hosted-agents-selftest; } || echo "PROBE FAIL above"
    fi
    if [[ -n $output ]]; then
        publish_bundle "$app" "$output/Vitals.app"
        echo "Built $output/Vitals.app"
    fi
)

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    pack "$@"
fi
