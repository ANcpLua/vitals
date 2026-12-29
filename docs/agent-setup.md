# Set up or recover credential monitoring

## Install on a new Mac

Vitals requires macOS 27 or later and Swift 6. If `xcode-select -p` or `xcrun swift --version` fails, install the Command Line Tools with `xcode-select --install`. The credential helpers use the standard library in `/usr/bin/python3`. Use the existing checkout or clone Vitals on a new Mac.

```bash
mkdir -p ~/RiderProjects
git clone https://github.com/ANcpLua/vitals.git ~/RiderProjects/vitals
cd ~/RiderProjects/vitals
```

On a Mac managed by the dotfiles, `chezmoi apply` sets up automatic updates from published main and links the skills for agents. The update schedule and status command are in `~/.local/share/chezmoi/README.md`. An update installs a commit once CI has passed it, and runs no tests on the Mac, only the build's checks of the seal and the signature (since 2026-12-29).

For a direct install or reinstall, run `./install.sh` from the checkout. It builds `~/Applications/Vitals.app`, runs the local checks, links the CLI at `~/.local/bin/vitals` and restarts the LaunchAgent. The checks it leaves to CI are in the [Definition of Done](definition-of-done.md#checks). Use the installer to restart with the lid closed and Stay awake active, since quitting clears the sleep override.

The restart closes every window of Vitals, so both ways wait for a pause in the typing: the app is replaced once no key has gone to one of its windows for 30 seconds (`vitals typing-pause`, since 2026-12-26). When somebody types on for five minutes, the automatic update leaves it to its next run 15 minutes later, and `./install.sh` goes on. **Progress checklists** and **Message agents** come back after the restart if they were open, the latter with the text begun in it, and with the keyboard if it had it, text stood in it and no key went down anywhere on the Mac for 30 seconds.

Verify the installed CLI and the LaunchAgent.

```bash
~/.local/bin/vitals snapshot
launchctl print "gui/$(id -u)/dev.ancplua.vitals"
```

Then let the guard hold Vitals to its budget of 5 % of one CPU core and 500 MB ([Definition of Done](definition-of-done.md)). This needs your password once, and again only after you changed the core yourself. To see first what it would do, run `core/build.sh /tmp/vitals-core` and `/tmp/vitals-core/vitals-guard --only-watch --state /tmp/vitals-core/state`, which touches nothing.

```bash
sudo core/install-guard.sh
cat /var/run/vitals-guard.state
```

To take it out again, open **Guard** on page 2 of the menu and press **Remove the guard…**, or run
`sudo core/install-guard.sh --remove`.

The snapshot should exit successfully and launchd should report `state = running`. The commands below assume `~/.local/bin` is on `PATH`.

To let **Message agents…** prove that a message is yours, run `vitals human-key` once. It makes a signing key in this Mac's Secure Enclave and prints the public half. Put that text into `src/skills/agent-messaging/human_key.pem` of the dotfiles, commit it and run `chezmoi apply`. The key can't leave the Mac, so a new Mac needs its own, and so does this one if `~/Library/Application Support/Vitals/human-key` is lost: the next `vitals human-key` then makes a new key. Until the file matches, agents read signed mail as unconfirmed.

## Recover the registry

`~/.config/vitals/keys.json` records credential locations and check configuration. Vitals saves a validated, owner-only recovery copy alongside it as `keys.last-good.json`. Keep both on the Mac and include the directory and credential sources in your backups. A Git checkout restores the code and schema.

| What you find | How to proceed |
| --- | --- |
| The registry has the expected entries | Run `vitals keys` to load it and update the recovery copy. |
| The registry is missing or corrupt and the recovery copy is valid | Run `vitals keys restore`. It preserves a damaged original as `keys.damaged-<uuid>.json`. |
| A valid registry unexpectedly contains no entries | Preserve both files in a private location before opening the menu or running `vitals keys`. A successful load can replace the recovery copy with the empty list. If the recovery copy contains the intended entries, move the empty `keys.json` aside and run `vitals keys restore`. |
| The registry and recovery copy are missing or unusable | Preserve damaged files and restore from a Mac backup. If none is available, move damaged copies aside and run `vitals keys init`. Keep the Claude Code entry if used here, replace the example entry and register the remaining credentials. |

Install a build that supports a new registry field before adding it. Versions through the November 15, 2026 build re-encoded the registry when stamping presence and could drop unfamiliar fields. The current writer updates the timestamps in the original JSON and preserves other fields.

## Restore local credentials

Restore the values from Keychain, a protected file backup or the provider's login or token-creation flow. Keep credential files owner-only (`0600`) and keep values out of command arguments, logs, chat, Git and the registry. GitHub Actions exposes secret names and update times through its API. Recover the value from its original source if a local copy is needed.

Use `vitals keys set anthropic-agents-token` to enter the local Anthropic agent key.
The terminal hides the input. Vitals atomically publishes the file at
`~/.config/vitals/anthropic-agents-token` with mode `0600` and registers its path.
Future rotations reuse the entry, including an existing entry with a different
display name that points to the same file. Entering an empty value or cancelling
the prompt leaves the previous key available.

Local agents read the shared [credential skill](../skills/vitals-keys/SKILL.md).
For a requested Anthropic API job it selects `anthropic-agents-token` by convention
and runs `vitals keys path anthropic-agents-token` to get the current absolute
path. The worker reads the file or binds its contents to `ANTHROPIC_API_KEY` in
its own process. This takes effect on the next lookup.

Use a simple filename for other file keys. On first registration,
`vitals keys set weather-token --variable WEATHER_API_KEY` also records the
intended environment variable in the note. Protected standard input is supported.
To register a private file you already saved, use its existing value, for example
`vitals keys set weather-token < "$HOME/.config/vitals/weather-token"`.

Configure each entry's `localCheck` for the provider and the actual location on this Mac. The filenames below are conventions. Paths in the entry select the files the check reads.

| Provider | What to restore and configure | Evidence of authentication |
| --- | --- | --- |
| Claude Code (`claude`) | Sign in through Claude Code. It maintains the `Claude Code-credentials` Keychain item. Set `localCheck.provider` to `claude` to show usage evidence on the entry. | The menu reuses the existing Claude usage poll. |
| Chrome Web Store (`chrome`) | Point `clientFile` at `~/.config/vitals/cws-client.json` with `client_id` and `client_secret` at the root or under `installed` or `web`. Point `refreshFile` at `~/.config/vitals/cws-refresh-token.txt`, containing the refresh token. | The local OAuth exchange confirms Web Store scope. Supply publisher and item IDs to check access to a specific item. |
| Microsoft Edge (`edge`) | Set `envFile` to `~/.config/vitals/store-secrets.env` with `EDGE_API_KEY` and `EDGE_CLIENT_ID`. Put `EDGE_PRODUCT_ID` and a real previous `EDGE_OPERATION_ID` for that product in `options`. | A successful read of the publishing operation proves access. For an absent ID or HTTP 404, recover a known successful operation ID from the publishing workflow and retest. |
| Firefox AMO (`amo`) | For a file entry, `envFile` supplies nonempty `AMO_JWT_ISSUER` and `AMO_JWT_SECRET`. For a Keychain entry, set `keychainService` to its service, usually `AMO API (addons.mozilla.org)`. Its account is the issuer and its password is the secret. | A signed profile request succeeds for each configured source. Check both entries if you keep both copies. |
| Hosted MCP with Auth0 (`auth0`) | Two Keychain items under the same account hold the refresh token and client ID. Set `AUTH0_DOMAIN`, `MCP_URL`, `MCP_REFRESH_SERVICE`, `MCP_CLIENT_ID_SERVICE` and `MCP_KEYCHAIN_ACCOUNT` in `options`. Use the tenant hostname and the HTTPS MCP endpoint. | With complete routing options, Vitals exchanges the token, saves any rotated refresh token to the named Keychain item, then makes an authenticated `server/discover` request. Set `MCP_PROTOCOL_VERSION` if the server requires a different revision. |

In an `envFile`, use literal assignments such as `NAME=value` or `export NAME='value'`. The helper parses quoted strings and comments without evaluating shell expressions.

## Install remote checks

For public repositories monitored through GitHub Actions, install `gh` and `actionlint`. Run `gh auth status --hostname github.com` and, if needed, `gh auth login --hostname github.com`. Monitoring uses this login to read repository secret metadata and Actions results. Installing a workflow also requires permission to write the workflow file. Use local checks for private repositories to avoid consuming paid runner minutes.

Each entry's `remoteChecks` names a `repository` (`owner/repo`), `workflow`, `job` and `secrets`. Use `credential-health.yml` for generated workflows. Vitals can read evidence from another named workflow that follows the same job and step conventions. Put secret names in `secrets` and non-secret literal values in `variables`. The generator merges entries for the same repository and job, ignoring case in repository names. Conflicting values, missing required inputs and reserved names prevent generation.

| Job | Inputs and evidence |
| --- | --- |
| `railway` | Use a project token in `RAILWAY_TOKEN`. Set `RAILWAY_PROJECT_ID` and `RAILWAY_ENVIRONMENT_ID` to the expected scope, confirmed against Railway. A scope mismatch identifies the wrong project or environment. Check account login and billing separately when diagnosing failures. |
| `github` | `RELEASE_TOKEN` needs push permission in the target repository. |
| `chrome` | Set `CWS_CLIENT_ID`, `CWS_CLIENT_SECRET` and `CWS_REFRESH_TOKEN`. Include `CWS_PUBLISHER_ID` to check the item identified by `stores.chrome.id`. Without the publisher ID, success confirms OAuth scope only. |
| `amo` | `AMO_JWT_ISSUER` and `AMO_JWT_SECRET` authenticate a profile request. |
| `edge` | Set `EDGE_API_KEY`, `EDGE_CLIENT_ID` and a previous successful `EDGE_OPERATION_ID` for `stores.edge.id`. |

Every generated store job reads the target repository's root `store.config.json`, including AMO. Verify the Chrome and Edge IDs there for their respective jobs. The workflow supplies `CHECK_REPOSITORY`, `CWS_ITEM_ID` and `EDGE_PRODUCT_ID`. Leave those names out of the registry job inputs.

Use `gh secret list --repo OWNER/REPO` to check names. Set a missing or replacement value with the secure prompt or protected stdin of `gh secret set SECRET_NAME --repo OWNER/REPO`.

From the Vitals checkout, select a tested commit already pushed to GitHub. The generator requires its full 40-character SHA. If that commit is the current HEAD, validate all workflows with the following command.

```bash
vitals_ref=$(git rev-parse HEAD)
/usr/bin/python3 scripts/install_health_workflows.py --ref "$vitals_ref"
```

Review the registry's target repositories, jobs and inputs before applying. The installer replaces any hand edits to the generated file, skips identical files and prints each new commit URL. Commits use the GitHub account's handle and no-reply address. To read a different registry, pass `--registry PATH`.

```bash
/usr/bin/python3 scripts/install_health_workflows.py --ref "$vitals_ref" --apply
```

The workflows run every six hours, when their file changes, and on manual dispatch. To verify immediately, run `gh workflow run credential-health.yml --repo OWNER/REPO` and inspect the new run. Each expected job should finish successfully with a successful **Credential accepted** step. If checkout fails because the pinned Vitals commit is unavailable, regenerate the workflows with a published, tested SHA.

## Verify results

Run `vitals keys` to check presence, GitHub metadata and remote evidence. **API keys** shows changes to the registry the next time the menu or the window opens. On an unchanged registry the window reuses checks for ten minutes, and the menu for an hour or, while Vitals is slowed down, for longer. **Check again** fetches fresh metadata and results. Hover a row for its individual results, timestamps and workflow link.

Run `vitals keys check` or choose **Test local credentials** to test the configured local credentials. Vitals stores those results in the disposable `~/.config/vitals/key-health.json` cache. Local results go stale after 24 hours or when the check configuration or tracked file metadata changes. Retest explicitly after replacing a Keychain value. Remote evidence stays in memory and comes from the latest eligible default-branch run. A run older than 24 hours or started before a monitored secret changed is stale. Claude's authentication evidence comes from the menu's normal usage poll.

Finish by checking the installed app, the expected registry entries and recovery copy, and a current result for each configured source. Report any missing prerequisite, rejected credential, stale run or unavailable provider by entry so the next person knows what still needs attention.
