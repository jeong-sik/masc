### Changed

- The Slack app template lets operators choose extra access for each Keeper.
  Private channel and group DM history start off. The dashboard lists optional
  features separately from missing required scopes. At startup the gateway
  requests only the channel and user group lists the bot token can read.
  Existing Slack installations keep their permissions.
