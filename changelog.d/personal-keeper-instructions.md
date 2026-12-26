### Fixed

- Personal Keepers using Claude Code receive their saved instructions when
  you start or resume a conversation in the dashboard or with
  `masc_my_keeper_turn`. You can enter the instructions when creating a personal
  Keeper in the dashboard. The account server still refuses Codex turns here.

### Upgrade notes

- If a personal Keeper has a name but no definition, repeat `masc_my_keeper_create`
  with its original name, instructions and activation mode. A turn with a
  missing or unreadable definition stops before saving the message.
