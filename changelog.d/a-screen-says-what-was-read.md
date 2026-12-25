### Upgrade notes

- Install the new TUI together with the server. The Harness tab of an older TUI asks for fields that the server no longer has, so it shows an error. When a person's own Keeper changes, an older TUI and a dashboard page opened before the update say once that the builds differ: restart that TUI, reload that page.
- `Query.harnessHealth` lost some fields: `evaluatorStatus`, `staleAt` and `fallbackRatio` of `overview`, `gateDistribution`, `fallbackCount` and `recentFallbackReasons` of `calibration`, and `gate` and `fallbackReason` of a verdict. The types `HarnessRailStatus` and `HarnessGateCount` are gone. A query that names one of these is refused as a whole. The dashboard asks for none of them.
- `masc_keeper_proactive_outcome_total` counts under other values of `outcome`. `noop` is now `silent`. `tool_called` is now `tool_use`, `mixed_response`, or `text_response` for a turn that only answered. Change the graphs and alerts that name the old values. Numbers recorded before the update keep them.
- The dashboard draws a chart only when it has a `title` and every series has a `label` and a number for every value. A type, when one is named, must be `line`, `bar`, `area` or `pie`. Labels must be text or numbers, and `yMax` a number. Any other chart is shown as its source, also in conversations written before the update.
- After you go back to an older version, its Harness tab counts the verdicts written by this one as lines it cannot read.

### Fixed

- The Harness tab of the TUI no longer calls the evaluator `healthy` while every review fails.
- A chart with a missing value is shown as its source. The dashboard drew the later values under the wrong labels, and the terminal drew a zero in the gap.
- The TUI no longer shows 0, "none" or a green line for a list it has not read or could not read. The title has no number, and the list says that it is being read or why the read failed.
- A command chosen in the TUI's palette no longer replaces the message you are writing. `/attach` and `/page` chosen there are put into the composer to be finished. Before, nothing happened.
- The TUI no longer takes a service switch or a login that the server could not read for "off" or "unattached". It says why, and sends nothing.
- The Work tab of a Keeper in the TUI reads the Board list itself, keeps the Keeper's posts whatever is searched on the Board screen, and scrolls to its last row.
- A picture that a Keeper's model made is shown once in the TUI's conversation, with its caption and size.
- The dashboard no longer offers to start or resume a Keeper that is still stopping or restarting. The server refused it.
- The list of a person's own Keepers follows a change made in another window or over MCP at once.
- A turn that only answered, or did nothing, is no longer recorded as a turn that used a tool. `masc_keeper_status`, `masc_agent_timeline` and the Keeper's logs in the TUI name the right kind for new turns.

### Changed

- The Harness tab says when the last verdict was given. The evaluator's status, the fallback ratio and the reasons of fallbacks are gone.
- On Slack and Discord, a chart that names its type as `chartType` is drawn as that type and no longer always as a line, and labels may be numbers, such as years.
