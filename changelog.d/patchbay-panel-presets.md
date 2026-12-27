### Changed

- Open Fusion · trio, quorum or council in Patchbay to edit the model orders, instructions and wiring together. Each saved patch uses its own seats and receives its own answers, even if another patch uses the same panel name.

### Upgrade notes

- Finish pending panel deliveries on the running version before switching. Check `phase.state` in `.masc/patchbay/fusion-receipts/*.json`. The sender has finished when the state is `emitted`. The new version cannot replay a `gate_denied` signal from a disabled or unknown global preset.
- Before deploying, back up `runtime.toml` and the affected panel patches in `.masc/config/patches/`. Remove the entire top-level `fusion` table from `runtime.toml`, including all subtables. Deployment preflight rejects unrecognized tables. Rebuild saved patches that reference a global preset or lack `instructions` on a model seat. Keep the patch id and panel name for pending results. Review each input and recipient before enabling the patch. If you rename an order, update the seats that name it.
- Update the dashboard and TUI with the server. GraphQL reads panel settings on `PatchbayUtility.modelSeat`. Queries that still request `ModelOrder.fusionSeats` fail validation.
- To roll back, restore only the `fusion` table and its subtables from the backup into the current `runtime.toml`. Restore the old panel patches and move any new ones outside the patches directory before starting the previous server. Its parser rejects the `instructions` field on model seats.
