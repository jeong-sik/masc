### Fixed

- Enforced per-Keeper `Keeper_access` read visibility (`reads_keeper`) across `Query.dashboardGate` (`approvalQueue`, `recentResolved`, `approvalRules`), `Query.keeperCosts`, `Query.keeperEfficiency`, `Query.keeperGatewaySpend`, and `Query.gateToolEvents`. Admins no longer see another person's unshared Person Keepers in `Query.dashboardGate`, and aggregate totals (`fleet`, `daysCovered`, `daysWithRows`, queue `depth` and wait percentiles) are computed only over Keepers the caller may read.
- Restricted `Query.gateConnectors` and `GET /api/v1/gate/connector/status` to `CanAdmin` (matching sibling `Query.gateConnectorNames` and `Query.gateSlackAppChannels`), and gated Dashboard and TUI connector status/binding reads behind admin access so non-admin Workers no longer trigger forbidden connector queries.
- Redacted raw `GateApprovalQueueUnavailable.operatorDetail` storage errors and withheld unattributed tool-rejection events on `Query.gateToolEvents` from callers without `CanAdmin`.

### Upgrade notes

- `Query.gateConnectors` and `GET /api/v1/gate/connector/status` now require an active `CanAdmin` session. Non-admin Workers and PATs receive `FORBIDDEN` / HTTP 403 on those endpoints; personal Keeper external activity remains available to non-admin members on the Settings Connectors page.
