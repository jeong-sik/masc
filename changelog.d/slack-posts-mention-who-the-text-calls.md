### Fixed

- A Keeper's `keeper_surface_post` to Slack now mentions the people its text calls with `<@ID>`. Before, only ids in `mention_user_ids` became mentions: a `<@ID>` in the text went out as plain text while the Keeper heard `posted`. An id that is neither a participant nor a member of the channel stops the post and is named in the refusal. A person the text calls is no longer named again on the line above it.
