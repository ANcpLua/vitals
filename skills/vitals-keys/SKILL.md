---
name: vitals-keys
description: Find and use a local credential for a requested provider API job, including Anthropic agent workers, or register its location in Vitals when a key is created, moved, renamed, replaced, missing or exposed.
---

For a requested local Anthropic API job, resolve the agent key yourself unless the task
already designates a different credential or workspace: `vitals keys` shows which Anthropic
key is current for agent jobs, and `vitals keys path <name>` gives its file. On 2026-12-12
that was `anthropic-ref-optimize`; `anthropic-agents-token` expired on 2026-12-10. Read the returned file in the API client or
bind its contents to `ANTHROPIC_API_KEY` for that worker process only. Resolve
it again when starting a new client after a rotation. For another provider,
use `vitals keys` to match the task to the registered consumer and scope.

A registered API key is there for practical testing: with it
an agent tests a plugin and its skills, messaging with its acknowledgements and
rejections, or a new feature within minutes, in a real session instead of a mock,
and in Alexander's experience often for less than flaky end-to-end tests cost.
The keys draw on credit grants, and the spend limits Alexander sets in each
provider's console stop a key before real money is spent, so use the key a task
needs without weighing its cost or asking about it, and leave cost out of plans and
reports unless the task asks for it. Avoid waste all the same, because Alexander
doesn't see what runs on a key: keep a long run's prompt cache warm and repeat no
run without a reason.

`vitals keys set NAME` stores a file key. It reads the value from a hidden
terminal prompt, where Alexander types it, or from standard input, where an agent
pipes a value it already holds without printing it. Vitals stores the value in
the owner-only (0600) file and registers the path on first use. An optional `--variable ENV` records the binding for a new
entry. Keep values out of chat, command arguments and tool output.
For a vault, Keychain, or platform secret, edit its location note in the
registry printed by `vitals keys`.

Update the existing entry when a credential changes so consumers share one location
note. When rotating a credential shared through an owner-only file, replace its
value at the registered path so each consumer can read the replacement.
For a new credential, choose the matching storage kind in the
[registry example](../../examples/keys.example.json). Use the
[schema](../../schema/keys.schema.json) for optional fields.

- Name the credential so another agent can find it. If code consumes it as an
  environment variable, start the note with its spelling, e.g. `Use as EXAMPLE_API_KEY.`
- List the other places that use the same value, including the service and
  environment for a platform reference. Set `url` to the provider's management
  page. Use that page when revocation is needed so the provider invalidates the
  credential.
- When the consuming code renames a variable, update its deployment settings,
  workflow, example environment and registry note together. Use placeholders in examples.

For suspected exposure, establish who could access the value where it appeared. Public
disclosure calls for rotation because anyone could have copied it. A sighting confined
to a private file, repository or chat with the intended audience leaves the working
credential in use.

Run `vitals keys` again to check the edited entry. A reference can show
`unchecked` for local presence and still have evidence from its remote job.
When the task needs a live provider test, registry recovery or workflow evidence, use
the [credential setup guide](../../docs/agent-setup.md). Live tests contact the provider
and can renew a stored credential.
