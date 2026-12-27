### Upgrade notes

- A GraphQL query that asks for one of these fails as a whole: `DashboardGatePendingApproval.continuationChannel`, `KeeperEfficiencyMonth.fleet`, `McpClient.source`, or `totalInputTokens`, `totalOutputTokens` and `p50LatencyMs` of `KeeperCostRow`. For the totals of the month, add up `keepers`. The others have no replacement.

### Removed

- GraphQL no longer has the fields named above, nor the eleven types only they led to. No screen of the dashboard or the TUI read them any more.
