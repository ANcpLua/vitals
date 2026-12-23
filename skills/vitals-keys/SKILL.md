---
name: vitals-keys
description: >-
  Use when finding, loading, storing, rotating or auditing a local API key or
  provider credential through Vitals on this Mac: vitals keys, vitals keys path,
  vitals keys set, ANTHROPIC_API_KEY for Anthropic agent workers or live API
  tests, Google/Gemini or other provider credentials, setting --variable ENV,
  checking suspected key exposure or leaks, or updating the registry when a key
  is created, moved, renamed, replaced or missing. For multi-step task progress
  and Human: lines use vitals-checklist.
---

# Vitals credential registry

Manage and resolve local provider credentials through `vitals keys` without exposing
secret values in chat, command arguments, or tool output.

## Resolve a credential for an API job

- For a requested local Anthropic API job, resolve the agent key yourself unless the task
  already designates another credential or workspace: `vitals keys` shows which Anthropic
  key is current for agent jobs, and `vitals keys path <name>` prints its file path. On
  2026-12-12 that was `anthropic-ref-optimize` (`anthropic-agents-token` expired on
  2026-12-10).
- Read the returned file directly in the API client, or bind its contents to
  `ANTHROPIC_API_KEY` for that worker process only. Resolve it again when starting a new
  client after a rotation.
- For another provider, run `vitals keys` to match the task to the registered consumer
  and scope.

## Spending grants and practical testing

Registered API keys exist for practical testing: an agent can test a plugin and its
skills, messaging acknowledgements and rejections, or a new feature in a real session
within minutes instead of a mock, often for less than flaky end-to-end tests cost.

The keys draw on credit grants, and spend limits set in each provider's console stop a
key before real money is spent. Use the key a task needs without weighing its cost or
asking about it, and leave cost out of plans and reports unless the task asks for it.
Still avoid waste, because Alexander does not see what runs on a key: keep a long run's
prompt cache warm and repeat no run without a reason.

## Store, update, and rotate keys

`vitals keys set NAME` stores a file key into an owner-only (`0600`) file and registers
its path on first use. It reads the value from a hidden terminal prompt (where Alexander
types it) or from standard input (where an agent pipes a value it already holds without
printing it). Pass `--variable ENV` to record the environment-variable binding for a new
entry. Keep secret values out of chat, command arguments, and tool output.

- **Vault, Keychain, or platform secret:** edit its location note in the registry printed
  by `vitals keys`.
- **Changes and rotations:** update the existing entry so consumers share one location
  note. When rotating a file-backed key, replace the value at the registered path so
  every consumer reads the replacement.
- **New entries:** pick the matching storage kind from
  `~/RiderProjects/vitals/examples/keys.example.json` and check optional fields in
  `~/RiderProjects/vitals/schema/keys.schema.json`.
- **Naming and metadata:** name the credential so another agent can find it. If code
  reads it as an environment variable, start the note with its spelling (e.g.,
  `Use as EXAMPLE_API_KEY.`). List every other consumer, service, and environment using
  the same value, and set `url` to the provider's management page for revocation.
- **Variable renames:** update deployment settings, workflows, example environments
  (using placeholders), and the registry note together.

## Exposure and verification

- **Suspected exposure:** establish who could access the value where it appeared. Public
  disclosure requires rotation because anyone could have copied it; a sighting confined
  to a private file, repository, or chat with the intended audience leaves the working
  credential in use.
- **Verify after edits:** run `vitals keys` again to inspect the edited entry. A
  reference can show `unchecked` for local presence and still carry evidence from its
  remote job.
- **Live checks and recovery:** for a live provider test, registry recovery, or workflow
  evidence, follow `~/RiderProjects/vitals/docs/agent-setup.md` (live tests contact the
  provider and can renew a stored credential).
