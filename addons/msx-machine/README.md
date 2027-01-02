# MSX machine worker

This package owns an MSX machine in a separate stdio MCP worker. Its
`masc_msx_*` tools expose input, checkpoints, inventory and PNG screens;
`lane_observe` publishes screen context without advancing emulation. A model calls
them through `masc_machine_*`, with `machine` set to `msx`. The host
passes admitted caller identity through the private `lane_call` port and relays
machine announcements after the call leaves its authority boundary.

MSX play and observation instructions live in the declared `skills` directory.
They read the returned PNG and its frame metadata. Host activity policy controls
new execution; HTTP tick and input routes invoke the worker. Lane spectators
consume retained worker observations rather than a host emulator.

The Dockerfile expects a Linux `masc-msx-addon-worker` executable at the root of
its build context, produced from `bin/masc_msx_addon_worker.exe`. The image uses
`/state` as its persistent workspace and `/addon` as its read-only package.
See [state and media provisioning](../../docs/guides/machine-addon-state.md) for
installation, BIOS/media paths, checkpoint restore and state identity.

Native amd64/arm64 image verification includes stdio execution, PNG output and
checkpoint restoration in a replacement worker using synthetic state; the
[state guide](../../docs/guides/machine-addon-state.md) records the exact source
and run. Actual games and installed-host reconciliation remain separate checks.
Public MCP version negotiation belongs to the host; the private worker
negotiates the version supported by its installed SDK.


Guest floppy writes remain in the machine until checkpointed or exported.
`masc_machine_export_disk` publishes the currently mounted disk to a new `.dsk` in
`carts/`, refusing existing names and preserving source images. Export a game's
data floppy after its save finishes, before swapping it out, to load that save
after a fresh boot independently of an emulator checkpoint. See the
[local play guide](../../scripts/machines/README.md) for the receipt and path
ownership boundary.

[lane.host.toml](lane.host.toml) runs the same worker as a host process, without
an image: `masc-msx-addon-worker` and `masc-native-addon-launcher`, the ones installed
beside masc when the declaration names the package.
The host replaces its `{state_dir}` argument with a private directory below
the Lane store and the worker's `--base-path` is that directory. It keeps the
package ID, so the dashboard finds the machine as before. It has no container
isolation, and its declaration needs the operator's `operator_authority = true`.
A unit case in `test/test_lane_addon_config.ml` fails unless the two manifests
differ only in execution, the worker command and the container limits. See
[Run a machine as a host process](../../docs/guides/machine-addon-state.md#run-a-machine-as-a-host-process).
