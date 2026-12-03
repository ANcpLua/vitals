# Working on Vitals

Vitals is a native macOS menu-bar app and CLI. For product behavior, start with the
[README](README.md). This checkout is public, so use synthetic fixtures and keep personal
registry entries, clipboard contents, transcripts and checklist data on the Mac.

| Task | Start here |
| --- | --- |
| Start or resume multi-step work | [Progress checklist skill](skills/vitals-checklist/SKILL.md) |
| Find or register a credential | [Credential registry skill](skills/vitals-keys/SKILL.md) |
| Install on a new Mac, restore a registry or configure provider checks | [Setup and recovery](docs/agent-setup.md) |
| Change shell tools, agent settings, skill discovery or machine deployment | `~/.local/share/chezmoi/home/.chezmoitemplates/mac.md` in the dotfiles source, which renders `~/.claude/CLAUDE.md` and `~/.gemini/GEMINI.md` |

## Code

[Package.swift](Package.swift) defines the modules and dependencies. Keep decisions in
`VitalsCore` so they can be tested with sample data. `VitalsKernel` owns macOS readers
and persistence. Claude session/transcript and MCP behavior have their own modules.
The app target wires these into the AppKit menu, panels and CLI. Start at
[MenuBar.swift](Sources/vitals/MenuBar.swift) for menu composition or
[main.swift](Sources/vitals/main.swift) for command routing. Prefer a submenu or
panel for a new feature so the top-level menu stays quick to scan.

Keep changes to registry fields or provider checks aligned with the
[schema](schema/keys.schema.json), [example](examples/keys.example.json) and setup guide.
External credential workflows check out Vitals at a pinned commit. Preserve published
history so those checkouts keep working.

## Verify and ship

The [public CI workflow](.github/workflows/ci.yml) runs `./pack.sh check` on macOS for
each pushed revision. Use that command for a local release check. For a runtime or
installer change, `./install.sh` runs the same full gate before installing the signed
bundle. Exercise the changed surface through the installed app. For docs-only changes,
verify the paths, commands and examples against source.

Selftests are executables so Command Line Tools suffice. Use `./pack.sh DIRECTORY`
when you need to keep a signed app for inspection.
Run session or placement previews into a temporary directory. Session previews
include local data in `live.png`.

Use `vitals burn` for repeated transcript checks. Each `vitals claude` invocation
spends a usage-endpoint request that the menu and Claude Code also need.

Use the [installation procedure](docs/agent-setup.md#install-on-a-new-mac) to restart
with the lid closed and retain the sleep assertion. Record user-visible changes by date
in [CHANGELOG.md](CHANGELOG.md) so the deployed behavior can be traced to its release.
Use short commit subjects and plain text without emoji or em dashes for consistent release
copy. Stage your files by name in a shared checkout, push to `main`, and check the CI
result for that commit.
