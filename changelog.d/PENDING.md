### Changed

- `keeper_surface_read` with `mode = "thread"` marks each Slack message with its writer's standing to the turn's principal (`writer`: `principal`, `linked_person`, `guest`, `stranger`, `bot` or `unknown`). Each Keeper turn fixes its principal when it opens, through the proved `principal_of`, and every tool call of the turn carries it. (#PENDING)
