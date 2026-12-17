### Changed

- `keeper_surface_read` marks each user row of the local transcript with `writer`, next to `speaker_authority`: where the row's writer stands to the turn's principal. A Slack row keeps its writer's workspace (`sender_workspace_id`) when it is written and is judged in its own channel; a row written before keeps none and reads as `unknown`, as do dashboard and agent session rows. (#PENDING)
