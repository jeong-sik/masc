### Changed

- Usage and Cost & Cache are one screen, Usage & Cost. Cost, model requests and the prompt cache hit rate each have a chart with the total beside its name, followed by the tokens of each model and each Keeper. The old addresses open it.
- The Keeper list on that screen counts tokens, cost, cache hit rate, turns and latency over the same last 24 hours. It used to mix the last day with the current month.
- The estimate of how many Keepers a week's quota can carry and the chart that averaged every account's limits are gone. An account's past use stays in its panel on the Limits screen, always for 14 days.
- Tools > Calls gives the number of calls and failures once, beside the chart. A period without a call says so in one line.

### Fixed

- The 24-hour cost on Pulse leaves out only the hours without a reported cost. One answer without a cost used to drop that model's whole day.
- Clearing the search box in Settings keeps the cursor in it on a page opened from a link to one section.
- The Sandboxes screen no longer says that no Keeper uses a sandbox when a Keeper's settings could not be read.
- The Limits summary of a provider names the reason of the accounts that cannot be used, without 「available」 for those that can.
