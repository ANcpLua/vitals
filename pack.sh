#!/usr/bin/env bash
# Build into an isolated SwiftPM scratch directory. Only an explicit destination keeps the app.
set -euo pipefail

source_digest() {
    python3 - <<'PY'
import hashlib
from pathlib import Path
inputs = [Path(name) for name in ('Package.swift', 'Package.resolved', 'Info.plist', 'PrivacyInfo.xcprivacy', 'pack.sh')]
inputs.extend(path for folder in ('Sources', 'core', 'adapters', 'sketch-mouse', 'pictures') for path in Path(folder).rglob('*')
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

    local stage app products digest seal installed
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
    # As early: a button whose name docs/architecture.yml does not list, or the other way round.
    [[ $checks != yes ]] || python3 -I scripts/test_catalog.py
    [[ $checks != yes ]] || python3 -I scripts/test_nothing_is_held.py
    digest=$(source_digest)
    core/build.sh "$stage/core"
    # Keep release compilation within the shared Mac's memory budget.
    swift build --jobs "${VITALS_BUILD_JOBS:-2}" --scratch-path "$stage/swift" -c release
    products=$(swift build --scratch-path "$stage/swift" -c release --show-bin-path)
    mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
    cp "$products/vitals" "$app/Contents/MacOS/vitals"
    cp -R "$products/vitals_VitalsKernel.bundle" "$app/Contents/Resources/"
    cp PrivacyInfo.xcprivacy "$app/Contents/Resources/"
    cp -R pictures/canaries "$app/Contents/Resources/canaries"
    cp "$stage/core/vitals-host" "$app/Contents/MacOS/vitals-host"
    adapters/build.sh "$app/Contents/Resources/adapters"
    # Carried along under a name that is no app's, so that LaunchServices does not list a second one.
    sketch-mouse/build.sh "$stage"
    cp -R "$stage/Vitals Sketch.app" "$app/Contents/Resources/sketch-mouse"
    plutil -insert VitalsSourceDigest -string "$digest" -o "$app/Contents/Info.plist" Info.plist
    seal=$("$stage/core/vitals-guard" --seal)
    plutil -insert VitalsCoreSeal -string "$seal" "$app/Contents/Info.plist"
    if [[ $(source_digest) != "$digest" ]]; then
        echo 'Vitals build inputs changed during compilation. Run the build again.' >&2
        return 1
    fi
    codesign --force --sign - "$app/Contents/MacOS/vitals-host"
    # Ad hoc on purpose. Every program of this user can sign with codesign-local, so it could pass for Vitals and
    # use any right that macOS gave a Vitals signed that way.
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
        "$stage/core/check"
        # These two run real processes for four minutes, on a Mac without a fan. A core that is installed has passed
        # them. CI itself always runs them.
        installed=$(plutil -extract VitalsCoreSeal raw -o - "$HOME/Applications/Vitals.app/Contents/Info.plist" 2>/dev/null || true)
        if [[ -z ${CI:-} && $seal == "$installed" ]]; then
            echo "ok    the core $seal is installed, so it has passed the seal and enforcement checks before"
        else
            python3 -I core/test/seal_test.py
            python3 -I core/test/enforce.py "$stage/core/vitals-guard" "$stage/core/vitals-host" "$stage/core/spin" --seconds 25
        fi
        # The selftest compares the folder with the gallery's list, this the app with the folder.
        diff -r pictures/canaries "$app/Contents/Resources/canaries"
        python3 -I adapters/check.py --host "$stage/core/vitals-host" "$app/Contents/Resources/adapters"
        # One of the examples is slow on purpose. How soon it gets an answer out depends on what else the Mac does.
        [[ -z ${CI:-} ]] || python3 -I adapters/check.py --host "$stage/core/vitals-host" examples/adapters
        python3 scripts/test_agents_adapter.py "$app/Contents/Resources/adapters"
        python3 scripts/test_owners_adapter.py "$app/Contents/Resources/adapters"
        python3 scripts/test_credential_health.py
        python3 scripts/test_example_registry.py
        python3 scripts/test_file_keys.py "$app/Contents/MacOS/vitals"
        python3 scripts/test_health_workflows.py
        python3 scripts/test_checklist.py "$app/Contents/MacOS/vitals"
        python3 scripts/test_dotfiles.py "$app/Contents/MacOS/vitals"
        "$products/selftest"
        "$products/claude-selftest"
        "$products/mcp-selftest"
        "$app/Contents/MacOS/vitals" snapshot >/dev/null
        "$app/Contents/MacOS/vitals" numbers-selftest
        # What install.sh asks before it swaps the app, here on a mark that no key has moved.
        "$app/Contents/MacOS/vitals" typing-pause "$stage/no-key"
        # The packed app, its host and its adapters together, called through a link as in ~/.local/bin. Then
        # adapters from outside of it.
        ln -s "$app/Contents/MacOS/vitals" "$stage/vitals"
        "$stage/vitals" adapters
        codesign --verify --deep --strict "$app"    # still, after its adapters have run
        [[ -z ${CI:-} ]] || "$app/Contents/MacOS/vitals" adapters examples/adapters
        # The AppKit checks run from the build products: outside a bundle a process stays out of
        # the Dock, while the packed app shows there for half a second each time it starts.
        "$products/vitals" activation-selftest
        "$products/vitals" keys-menu-selftest
        # These open windows, and the clipboard and mail panels take the keyboard for seconds, 4.1 at a time on
        # 2026-12-29. So they run in CI, and on a Mac that somebody types on only when asked for.
        if [[ -n ${CI:-} || ${VITALS_WINDOW_CHECKS:-} == yes ]]; then
            "$products/vitals" clipboard-panel-selftest
            "$products/vitals" checklist-menu-selftest
            "$products/vitals" menu-overflow-selftest
            "$products/vitals" locked-menu-selftest
        else
            echo 'left out  the checks that open windows: CI runs them, VITALS_WINDOW_CHECKS=yes runs them here'
        fi
        "$app/Contents/MacOS/vitals" checklist-events-selftest
        "$app/Contents/MacOS/vitals" agent-roster-selftest
    fi
    if [[ -n $output ]]; then
        publish_bundle "$app" "$output/Vitals.app"
        echo "Built $output/Vitals.app"
    fi
)

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    pack "$@"
fi
