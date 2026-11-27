# Working on Vitals

Vitals is a native macOS menu-bar app and CLI. For product behavior, start with the
[README](README.md). The public checkout contains source and synthetic examples.
Keep personal registry entries, clipboard contents, transcripts and checklist data on the Mac.

| Task | Start here |
| --- | --- |
| Start or resume multi-step work | [Progress checklist skill](skills/vitals-checklist/SKILL.md) |
| Find or register a credential | [Credential registry skill](skills/vitals-keys/SKILL.md) |
| Install on a new Mac, restore a registry or configure provider checks | [Setup and recovery](docs/agent-setup.md) |
| Change shell tools, agent settings, skill discovery or machine deployment | `~/.local/share/chezmoi/home/dot_claude/CLAUDE.md` in the dotfiles source |

## Code

[Package.swift](Package.swift) defines the modules and dependencies. Keep decisions that
can be tested with sample data in `VitalsCore`, macOS readers and persistence in
`VitalsKernel`, and Claude session/transcript and MCP behavior in their own modules.
The app target wires these into the AppKit menu, panels and CLI. Start at
[MenuBar.swift](Sources/vitals/MenuBar.swift) for menu composition or
[main.swift](Sources/vitals/main.swift) for command routing. Prefer a submenu or
panel for a new feature so the top-level menu stays quick to scan.

Keep changes to registry fields or provider checks aligned with the
[schema](schema/keys.schema.json), [example](examples/keys.example.json) and setup guide.
External credential workflows check out Vitals at a pinned commit. Preserve published
history so those checkouts keep working.

## Verify and ship

Run `./pack.sh check` for the release build, bundle checks and selftests.
The [CI workflow](.github/workflows/ci.yml) uses the same check on macOS.
Selftests are plain executables so Command Line Tools suffice. Use
`./pack.sh DIRECTORY` when you need to keep a signed app for inspection.
Run session or placement previews into a temporary directory. Session previews
include local data in `live.png`.

Use `vitals burn` for repeated transcript checks. Each `vitals claude` invocation
spends a usage-endpoint request that the menu and Claude Code also need.

For runtime or installer changes, install the verified checkout with `./install.sh`
and exercise the changed surface. With a closed lid, let the installer restart
Vitals. **Quit Vitals** releases the lid-sleep override immediately.
For docs-only changes, verify paths, commands and examples against source.
Record user-visible changes under their date in [CHANGELOG.md](CHANGELOG.md), commit with a short
subject, push to `main` and wait for CI. Stage just the files that belong to the
change when agents share a checkout. Use plain text without emoji or em dashes in
user-facing copy.
