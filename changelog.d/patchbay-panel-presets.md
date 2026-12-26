### Changed

- Open Fusion · trio, quorum or council in Patchbay to edit the model orders, instructions and wiring together. Each saved patch uses its own seats and receives its own answers, even if another patch uses the same panel name.

### Upgrade notes

- Finish pending panel deliveries on the running version before switching. Check `phase.state` in `.masc/patchbay/fusion-receipts/*.json`. A value of `emitted` means the signal was sent. The new version cannot replay a `gate_denied` signal from a disabled or unknown global preset.
- Before deploying, save a copy of your panel instructions and model choices. Remove the `[fusion]` table and its nested tables from `runtime.toml`. Deployment preflight rejects unrecognized tables. Recreate panels in Patchbay and review the input and recipient before enabling each patch. If you rename an order, update the seats that name it.
