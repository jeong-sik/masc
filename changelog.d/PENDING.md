### Changed

- `keeper_surface_read` with `mode = "thread"` gives each Slack message its writer's workspace (`team_id`): the message's `user_team`, else `team`, else what `users.info` names, asked once per writer. A bot's message and a writer whose workspace stays unknown carry none. The turn path and the thread read now share one workspace rule. (#PENDING)
