# DOS machine worker

This package owns a DOS machine in a separate stdio MCP worker. Its
`masc_dos_*` tools expose the machine; `lane_observe` publishes owned screen
context. A model calls them through `masc_machine_*`, with `machine` set to `dos`. Screen calls return PNG image blocks and structured observations,
and so do step, press, click and type calls asked with `include_frame`.
The declared `skills` directory supplies DOS play instructions.

The host uses private `lane_call`, controller snapshot and conditional release
ports. It checks credentials, holder departure and handoff targets under its
credential transaction; the worker rechecks the admitted holder before effects.
Only a directed handoff's Board mention is relayed after credential admission
ends. DOS MCP tool calls expose their existing success/failure outcomes through
Patchbay. Boot faults remain visible in the result's `boot.status` and the
worker's activity feed. These ports assume
host-owned stdio and do not authenticate a public worker endpoint.

MCP, Keeper, HTTP input, PNG/pad and invite-controller routes use the attached
worker. General spectators consume retained worker observations. Host activity
policy controls new execution. Keeper retirement conditionally releases the
named holder without executing a game move.

The Dockerfile expects a Linux `masc-dos-addon-worker` executable at the root of
its build context, produced from `bin/masc_dos_addon_worker.exe`. The image uses
`/state` as its persistent workspace and `/addon` as its read-only package.
See [state and media provisioning](../../docs/guides/machine-addon-state.md) for
programs, guest saves, checkpoints, pad layouts and replacement behavior.

Native amd64/arm64 image verification includes stdio execution, PNG output and
checkpoint restoration in a replacement worker using synthetic state; the
[state guide](../../docs/guides/machine-addon-state.md) records the exact source
and run. Actual games and installed-host reconciliation remain separate checks.

[lane.host.toml](lane.host.toml) runs the same worker as a host process, without
an image: `masc-dos-addon-worker` and `masc-native-addon-launcher`, the ones installed
beside masc when the declaration names the package.
The host replaces its `{state_dir}` argument with a private directory below
the Lane store and the worker's `--base-path` is that directory. It keeps the
package ID, so the dashboard finds the machine as before. It has no container
isolation, and its declaration needs the operator's `operator_authority = true`.
A unit case in `test/test_lane_addon_config.ml` fails unless the two manifests
differ only in execution, the worker command and the container limits. See
[Run a machine as a host process](../../docs/guides/machine-addon-state.md#run-a-machine-as-a-host-process).
