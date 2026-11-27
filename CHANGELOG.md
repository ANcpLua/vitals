# Vitals changes

## 2026-11-27

- The LaunchAgent owns startup. Disk and memory alarms report the measured condition directly.
- The menu controller and CLI delegate to feature-specific components.
- Progress checklists accept edits from the menu and shell. Agents can watch for human edits, and each list retains its latest 128 changes.
- The Dotfiles row shows whether deployment, Brewfile dependencies and the checkout's upstream all match. Its submenu shows the individual results.
- The installer tests and signs the new app before restarting the LaunchAgent. A Mac managed by the dotfiles follows published main automatically and links both harnesses to the same skills.
- Opening installed Vitals starts its registered menu. Background checks respect Quit until an update is needed, and open-lid installs refresh the registered app signature.
- Claude session rows separate turn status from usage and cache details. Unchanged transcript tails are reused between scans.
- The Claude menu shows six sessions initially. A button beneath them reveals the title, turn status and details for every remaining session.
- Clipboard search reuses row data, and image processing and history writes run off the main thread.
- The blue antenna circle at the upper right of the menu opens Placement. The panel shows current and best upload rates alongside ping and grade.
- Credential checks retain their original evidence timestamps and handle outdated or damaged local test cache entries.

[Earlier changes](https://github.com/ANcpLua/vitals/blob/024f23d/CHANGELOG.md) · [Commit history](https://github.com/ANcpLua/vitals/commits/main/)
