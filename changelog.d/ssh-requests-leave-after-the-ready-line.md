### Changed

- A request for an SSH endpoint leaves this server only after the endpoint
  printed a ready line. When the connection fails, is refused or never gets
  that far, the command did not run, and `Execute` says so with
  `request_not_sent`. Some of these used to be answered as `unknown`, which
  told the Keeper to look for effects that could not be there.
- `keeper_lane_status` shows a request that never left this server as
  `not_sent`, on SSH endpoints and in microVMs. It used to show it as
  `transport_failed`, together with requests that may have run.
- The time a command gets on an SSH endpoint now starts when the endpoint is
  ready. Waiting for that has its own limit: one minute, or the endpoint's
  `connect_timeout_sec` plus five seconds where that is longer. A GitHub
  request sent from the endpoint and a check run's cleanup have one deadline
  for everything, and leave `connect_timeout_sec` plus five seconds for it.

### Upgrade notes

- An approval to read a media file over SSH that is still waiting when the
  server is upgraded has to be asked for again, because the command it was
  given for has changed.
