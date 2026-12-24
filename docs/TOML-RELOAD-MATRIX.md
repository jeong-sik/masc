---
status: reference
---

# TOML Reload Matrix

This document separates TOML-backed configuration by load point and reload
contract.

The key distinction is:

- `startup-loaded TOML` is not hot-reloaded just because it lives in a config
  file.
- `running keeper declarative TOML` can be reconciled on the next supervisor
  sweep.

## Reload Classes

| Class | Meaning |
| --- | --- |
| `boot_static` | requires process restart |
| `sweep_dynamic` | applied on next supervisor sweep or explicit keeper reconfigure |
| `maintenance_dynamic` | reconciled by independent configuration maintenance at startup, cadence, and owned cleanup |
| `request_dynamic` | applied on next request/turn/model resolve |

## Matrix

| File | Purpose | Load point | Reload trigger | Reload class | Notes |
| --- | --- | --- | --- | --- | --- |
| `<base_path>/.masc/config/runtime.toml` | startup env seeding for `MASC_KEEPER_*` and WebSearch knobs | server bootstrap before env-backed consumers initialize | none | `boot_static` | values are recorded in a process-local boot override store; edits require restart |
| `<resolved-config-root>/keepers/*.toml` | declarative keeper profile defaults | keeper create/up, explicit keeper operations, supervisor reconcile | next supervisor sweep or next keeper create/up | `sweep_dynamic` | running keepers re-sync declarative fields; no standalone file watcher |
| `<resolved-config-root>/lane-addons/*.toml` | declarative observer installations | independent Lane configuration Pulse | startup, existing maintenance cadence, and owned worker cleanup | `maintenance_dynamic` | malformed declarations preserve their applied installations; complete removal detaches the owned worker and preserves history |
| `<resolved-config-root>/runtime.toml` | accounts, services, orders and jobs: which model answers, with which account | server bootstrap (`Runtime.init_default_*`); a committed write (CanAdmin): `POST /api/v1/runtime/models`, `POST /api/v1/runtime/models/accounts`, `POST /api/v1/runtime/config/raw`; `POST /api/v1/runtime/setup/resume` (CanAdmin) | process restart, a committed write, **Read again** on the Models screen, or the setup resume request | `boot_static` | a hand edit is not read by a running server until one of these (2026-11-06, #49298); **Read again** is a write of the current file with no changes; a committed write publishes the text it wrote; a text that does not load is not saved |
| `<resolved-config-root>/runtime.toml` `[fusion]` | fusion policy | `Patchbay_fusion_host` when a cable starts a deliberation (`Fusion_config_loader.load`) | next deliberation | `request_dynamic` | invalid TOML blocks the fusion policy load |
| `<resolved-config-root>/runtime.toml` `[keeper_readers]` | who reads an Operator Keeper besides an Admin session | each judgement of a read (`Runtime.operator_keeper_readers`) | next read after a committed write through the settings screen or the runtime.toml editor | `request_dynamic` | a value other than `"admins"` or `"everyone"` refuses the save |
| `<resolved-config-root>/candle.toml` | explicit Candle payout policy and portrait accessory prices | each Candle request (`Candle_config.load`) | next request | `request_dynamic` | no file means off; enabling requires the complete [payout policy](guides/candle-payout-policy.md), including nonempty grade amounts and matching criteria, explicit sharing/tie/deduction rounding policies and half_life; item prices in `shop.prices_milli` override explicit slot prices in `shop.slot_prices_milli`; items with neither price stay Unpriced; empty, incomplete, unreadable, malformed, unknown-key or overflowing policies disable Candle with a reason without stopping the server |
| `<base-path>/.masc/operator/places.toml` | the operator's named places that a dashboard device's position is judged against | each place save, delete and position report (`Operator_context_places_file`) | next request | `request_dynamic` | no file means no places; a file that does not parse, has an unknown key, misses a key, repeats a name or holds an out-of-range value is refused whole and never written over; a refusal names the entry and key but no value; written 0600 by the dashboard; kept outside the config root so a Keeper's Docker sandbox does not mount it ([RFC](rfc/RFC-a-keeper-reads-the-operator-situation-from-dashboard-devices.md)) |

## Current Behavior by File

### `runtime.toml`

- Loaded once at boot from
  [`Keeper_runtime_config.load_and_apply`](../lib/keeper_runtime/keeper_runtime_config.ml)
- Invoked during bootstrap in
  [`server_runtime_bootstrap.ml`](../lib/server/server_runtime_bootstrap.ml)
- Contract documented in
  [`keeper_runtime_config.mli`](../lib/keeper_runtime/keeper_runtime_config.mli)

Operational meaning:

- This file is a startup default injector, not a live runtime tuning plane.
- If live tuning is needed, the correct target is `Runtime_params`.

### `keepers/*.toml`

- Parsed by
  [`Keeper_types_profile.load_keeper_toml`](../lib/keeper/keeper_types_profile.ml)
- Resolved through
  [`Config_dir_resolver.keeper_toml_path_for_base_path`](../lib/config_dir_resolver/config_dir_resolver.ml)
- Reconciled for running keepers by
  [`ensure_keeper_meta`](../lib/keeper/keeper_runtime.ml)
  inside the supervisor sweep
  ([`keeper_runtime.ml`](../lib/keeper/keeper_runtime.ml))

Operational meaning:

- Declarative fields are not instant.
- They are applied on the next sweep for running keepers, or on the next
  `keeper_up`/create path for inactive keepers.

### `lane-addons/*.toml`

- Resolved through `Config_dir_resolver.resolve_for_base_path` and read by
  [`Lane_addon_config`](../lib/lane_addon/lane_addon_config.mli).
- [`Lane_addon_runtime.start_configuration_service`](../lib/lane_addon/lane_addon_runtime.mli)
  uses the existing maintenance cadence on an independent Pulse. It does not
  join a Keeper turn or supervisor sweep.
- Package manifest paths and snapshot-file paths resolve from the installation
  declaration's directory. Desired and applied revisions remain separate from
  observation phase and source coverage.
- Read errors do not authorize deletion. A readable but malformed file remains
  an explicit issue; absence from a complete inventory removes its installation.
- See the [installation guide and supported example](guides/lane-addon-toml.md)
  for updates, removal, and the boundary with subsequent composition features.

### `runtime.toml`

- TOML parsing lives in
  [`Runtime_toml`](../lib/runtime/runtime_toml.ml) (`parse_file` for the path,
  `parse_string` for text).
- Parsed TOML is materialized into the typed `Runtime_schema.config` by
  [`Runtime.materialize_runtime_config_text`](../lib/runtime/runtime.ml); the
  file path goes through `Runtime.load_list`.
- The calls of an order, first to last, are read through
  [`Runtime_lane.ordered_candidates`](../lib/runtime/runtime_lane.ml).
- The materialized config is held in memory (`Runtime.loaded_state_ref`).
  It is replaced at boot and when a write commits through
  the shared runtime config commit path. Changes made on the Models screen enter
  through `Runtime.edit_models`, comparing `expected_source_revision` with the file on
  disk under the config write lock. Full-source editor saves enter through
  `Runtime.save_config_text_if_current`, comparing `expected_source_path` and
  `expected_source_revision` under the config write lock before validating and committing.
  **Read again** on the Models screen sends the revision of the file on disk and no
  changes, which commits that file as it is. The setup resume request
  (`POST /api/v1/runtime/setup/resume`, sent by `masc setup` and `masc runtime-resume`)
  loads the file on disk too. A hand edit takes effect at one of these or at the next
  restart.
- `[[media_readers]]` follows that same publication path. Captured declaration
  lists remain unchanged after reload, and rejected writes do not publish a
  partial list. Loading these rows does not select or start an external reader;
  see [the declaration contract](RUNTIME-TOML-REFERENCE.md#10-media_readers--external-reader-declarations).
- `POST /api/v1/runtime/config/raw` requires `source_text`,
  `expected_source_revision` from the original GET's `source_revision`, and
  `expected_source_path` from that same GET's `path`.
  A missing or malformed revision or path returns 400. A changed path or source returns 409
  with `code: "revision_conflict"` and `current.source_path`, `source_text`, and
  `source_revision`; it does not write the file or publish runtime state.
  `/raw/preview` remains text-only and does not authorize a later overwrite.
  Source revisions are opaque to API clients; the server's source identity
  uses the existing domain-separated SHA-256 contract.

Operational meaning:

- If `runtime.toml` exists, it is the authoring SSOT and invalid edits fail
  closed instead of falling back to stale JSON.
- Path selection is still tied to cached config-root resolution.
- Changes to accounts, services, orders and jobs apply through a committed
  write, at **Read again**, at the setup resume request, or at restart; a plain
  file edit does not reach the next turn.
- A server that came up without the file, or on one it refuses, runs no Keepers.
  The first committed write starts them, on the Models screen or with
  `masc models connect` too. After a hand edit, choose **Read it now** on the Models
  screen, run `masc setup` or `masc runtime-resume` once, or restart the server.
- `[fusion]` is also read from this file by `Fusion_config_loader.load` when a
  Patchbay cable starts a deliberation. Fusion edits therefore take effect on
  the next deliberation, and invalid `[fusion]` config fails that deliberation
  closed.
- The orders a preset names in `panel` are the exact Fusion fan-out set.
- `[maintenance]` belongs to the Keeper runtime settings registry like the
  other registry tables: `jsonl_retention_days`, `pulse_interval_sec` and
  `repo_sync_interval_sec` are read once at server start, so an edit takes a
  restart, and a value the registry refuses fails the start. The prunes, the
  orphan hygiene sweep and the tool metrics hydration read the same retention
  window.

## Rules for New TOML Files

1. Name the file after its reload contract when possible.
2. If a TOML file only seeds env at startup, document it as `boot_static`.
3. If a TOML file is meant to affect running keepers, attach it to an explicit
   sweep/reconcile path.
4. Avoid the term `hot reload` unless the code has a concrete reload trigger.
