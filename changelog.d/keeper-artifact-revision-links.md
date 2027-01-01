### Upgrade notes

- For Codex and ACP Keepers with the artifact tools, resolve pending tool
  approvals in the original conversation before upgrading. The new tool
  definitions change which conversations these clients can resume.
- Clients that supply optional fields automatically should omit `task_id`
  and `goal_id` to retain links. Explicit JSON `null` now clears a link
  when publishing through either Keeper tool.

### Fixed

- Keepers can remove an outdated Task or Goal link from the next revision
  of a report or shared draft. Omitted links carry forward. Reading a published
  report now returns the id and revision needed to update that version together.
