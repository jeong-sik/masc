# Select a package's named output through TOML

A package can publish named outputs as part of its existing `lane.toml`. Each
port selects exact package-local Lane IDs from the latest completed output:

```toml
[world.outputs.frames]
lanes = ["msx/frame"]

[world.outputs.state]
lanes = ["msx/state"]
```

An installation in the same run selects the public port by name:

```toml
[[binding.sources]]
source_id = "observed-frames"
kind = "lane_output"
installation_id = "msx-producer"
selection = "latest_completed"
output_id = "frames"
```

The host matches `instance_id + "/" + local_lane_id` exactly. Similar names,
longer paths and rows from other instances are not part of that selection. Port
and Lane names must be non-blank; duplicate ports, duplicate Lane IDs, empty
Lane lists, unknown port settings and conflicting selections are rejected.
The `lanes` list describes membership, so its order is canonicalized: reordering
the same Lane IDs does not replace the producer. This differs from ordered
package settings such as command arguments and ordinary binding arrays.

Packages whose output Lane IDs depend on their inputs can publish a whole-output
port explicitly. The webhook package uses this form:

```toml
[world.outputs.received]
all_lanes = true
```

`lanes` and `all_lanes = true` are mutually exclusive. Omitting `output_id` from
a source still requests the whole latest completed output. Supplying an unknown
name makes that source unavailable; it never falls back to the whole output.
A known port with zero matching rows supplies an empty completed output, which
is distinct from unavailable input.

The producer capture includes its applied port declarations, actual instance,
configuration and package revisions, run and completed sequence together. The
source's `producer` coordinates retain `output_id` (`null` for a whole-output
request), `output_selection`, and `coverage_scope = "whole_producer"`. The
source observation ID keeps identifying the original completed output. The
binding's source ID and retained selection distinguish views of that output.

The evidence blob freezes those coordinates and the selected rows with their
original IDs, clocks, actors and evidence references. A later mapping edit
changes the semantic configuration revision even if the package author's
revision string stays unchanged. Previous blobs continue describing the old
selection.

Coverage remains conservative: the selected output carries **all producer
coverage**, including failures in inputs used by other ports. Selecting a port
does not prove independent completeness for that port, synchronize clocks, or
turn row counts into elapsed frames or game progress. The generic Dashboard
lists the applied public ports and their selections without package-specific
components.

A patch cable drawn from `addon:<run_id>/<installation_id>.out.<output_id>`
rings only when an observation changes the rows that port selects. Rows are
compared in order and by every field except `observed_at`, which says when a
row was looked at and may differ on every observation of a world that did not
change. A row value that does change on every observation, such as a timestamp
or a counter in `fields`, rings the port on every observation; to ring on one
state, keep that state in a Lane of its own and declare a port for that Lane.

An installation that is attached again, a server restart included, runs as a
new instance. Its first observation is compared with the last one the
installation made before, so a port whose rows are the same does not ring.
When there is no earlier observation or it cannot be read, each port that
selects rows rings once. So does a port that is new in the package, or that
selects other Lanes than it did in the earlier observation. A port that selects
no rows in the first observation does not ring then and rings when rows come. An
installation that reads the output of another one can start before it, and such
a port rings once after a restart although its rows end up the same.

A ring is sent once. One that was lost when the server stopped is not sent
again, and the port rings the next time its rows change.

The shipped DOS world publishes `guest` (`dos/guest`). For the DOS
installation in `addons/dos-world/install.toml`, a consumer installation uses
the same `run_id = "dos-demo"` and this source:

```toml
[[binding.sources]]
source_id = "dos-guest"
kind = "lane_output"
installation_id = "dos-demo"
selection = "latest_completed"
output_id = "guest"
```

The `count-rows` declaration in the [first Add-on guide](lane-addon-first.md)
is a complete installation example. The existing worker packet and row wire
formats are unchanged; the host selects rows before passing observations to the
consumer. Package scripts, Skills and worker ownership continue using their
existing contracts.
