---
name: vitals-keys
description: Find or register a credential location in Vitals when a key, token, license or platform secret is created, moved, renamed, replaced, missing or exposed.
---

Run `vitals keys` to find the entry and its consumers. Edit the local registry at
the path printed in the output. Put the credential value in its existing vault,
Keychain, owner-only file or platform secret store. Pasted values can persist in
chat transcripts.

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
