---
name: vitals-keys
description: Find or register a credential location in Vitals when a key, token, license or platform secret is created, moved, renamed, replaced, missing or exposed.
---

Run `vitals keys` to find the entry and its consumers. The local registry at
`~/.config/vitals/keys.json` contains locations and check configuration.
Keep credential values in their existing vault, Keychain, owner-only file or
platform secret store. Keep the registry itself outside the public checkout.

When registering or changing a credential, update its existing entry or add
one if it is new. Choose the matching storage kind in the
[registry example](../../examples/keys.example.json). Use the
[schema](../../schema/keys.schema.json) for optional fields.

- Name the credential so another agent can find it. If code consumes it as an
  environment variable, start the note with its spelling, e.g. `Use as EXAMPLE_API_KEY.`
- List the other places that use the same value, including the service and
  environment for a platform reference. Set `url` to the provider's management page.
- When the consuming code renames a variable, update its deployment settings,
  workflow, example environment and registry note together. Use placeholders in examples.

For suspected exposure, establish where the value appeared. Public disclosure
calls for rotation. Keep a working credential in use when the sighting was
confined to a private file, repository or chat.

Run `vitals keys` again to check the edited entry. A reference can show
`unchecked` for local presence and still have evidence from its remote job.
For an explicitly requested provider test, registry recovery, or setting up
workflow evidence, use the [credential setup guide](../../docs/agent-setup.md).
