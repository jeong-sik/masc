# Package input and display contracts

## Primary navigation category

A package may declare one top-level `ui_category` in its `lane.toml`:

```toml
ui_category = "memory_judgment"
```

The closed values are `memory_judgment`, `browser`, `external_communications`,
`voice_media`, `execution_environment` and `analysis`. Omission means unclassified.
Unknown values, padded strings, other types and duplicate declarations are errors;
they are never guessed from package IDs, titles, tool names or model routes.
Packages with several roles select one primary category and keep their original
contributions, capabilities and outputs independently.

Category is navigation metadata. It grants no capability, execution, credential,
Required-service exemption or permission to switch a service Off. Browser engines
and transports remain details of a browser service; exact-output model routes
remain bindings of individual named outputs. They are not sibling package roles.

Catalog and preview responses contain the current manifest's optional category.
Inspect's `configuration.declarations[].ui_category` describes the last valid
declaration reading. Its worker-input revision excludes only this new category,
so editing it preserves the same live incarnation, tool owner and original
request authority. Each worker's `package.ui_category` remains its immutable
original declaration, including in retained history. Current-installation views
use the matching current declaration's category; unreadable or unresolved
declarations must not borrow an old worker's category. Missing category fields
are omitted from JSON, while an explicitly invalid value is refused.
The common Lane inventory also carries the category separately on valid
declarations and on original instances; its typed TUI decoder preserves both.
An invalid, absent or unobserved declaration stays in that original state,
even when its previous worker has a category.

### Dashboard menu and instance address

The Dashboard reads the category to build navigation groups. Under
Lanes → Add-ons the top bar lists every declaration, grouped by `ui_category`
in the order above, with unclassified packages in a trailing `기타` group. An
entry is marked `●` when its declaration has a live `instance_id` and `○` when
it has none. Each entry is a link to that installation's address:

```
#/lanes/addons/<installation_id>
```

`<installation_id>` is the declaration `id` (the `lane.toml` `[installation]`
id), not the worker `instance_id`, so the address survives a restart that
re-creates the worker. The Add-ons tab resolves the address through
`configuration.declarations[]`. An attached instance opens in the current list.
When retained records exist, use `현재` and `지난 기록` to switch lists. A direct
link follows its instance as it moves between those lists. After a detach
the declaration keeps `instance_id: null`; the address then reaches the worker's
retained record through its `addon_id`, and a re-attach selects the new worker.
A declaration that is absent shows an address-missing notice instead of silently
opening the first instance. A category is still display metadata only: the menu
grants nothing, and authority, attach/detach and live state remain on the
Add-ons tab. The Runtime → Model Lanes subtab (model failover and Exact Output)
is distinct from these Add-on entries.

The installation that holds the active Music Studio Lane also opens the studio
at `#/lanes/addons/<installation_id>/studio`. The Music API answers operators
only, so this address needs the admin role. The Add-ons tab's
`Music Studio 열기` button and the attachment `Music에서 열기` buttons build it
from the installation that holds the lane.

### Browser workers and task spaces

The top bar lists declarations. The rack also shows workers running without a
declaration of their own. Opening another named browser Space can add a worker
to the same run. Select the Space by name and number in the rack. The worker
details show its instance ID. A running worker may have no commands in flight.
The observation time tells you when the worker reported its state. The command
history gives the last result per actor and has no per-command timestamps.

**Open Tabs 읽기** requests the selected shared connection's tabs. The server
also reads the active page when one exists. **탭 상세 보기** shows the titles and
URLs from that read. **연결 새로고침** checks connections without rereading tabs.
The dashboard matches the worker's current observation to the shared inventory
by connection ID and Space ID. A temporary read failure leaves the previous
result visible with a warning. A confirmed disconnect clears it.

## Input and reading contracts

An optional `[interface]` table in `lane.toml` declares JSON text in
`binding_schema` and `presentation`. The binding schema uses the same enforceable
JSON Schema subset as Lane actions. It must describe an object, including the
package's `sources` connections. Both declaration saves and direct attach validate
the binding before starting a worker. Unsupported schema keywords are errors.

```toml
[interface]
presentation = '''{
  "description": "Compare retained project observations",
  "readings": [
    {"lane_id":"quality", "path":["missing"], "label":"Missing records",
     "unit":"records", "format":"number"}
  ]
}'''
```

Reading paths address fields in a row, in declared display order. `lane_id` is
package-local; the host resolves it within the owning instance. The same order
places the lanes: the TUI Results view opens on the lane the first reading
names, and Left/Right move in the order readings first name lanes. Lanes no
reading names follow, by name. Reordering readings therefore changes which lane
Results opens on. Supported formats
are `text`, `number`, `boolean`, and `json`. Missing or wrongly typed values are
shown as unavailable, never zero or success. Original fields and evidence remain
available in technical detail. Display metadata grants no action authority.

`presentation.actions` declares row actions. Each entry is
`{"lane_id", "label", "fixed", "from_row"}` and offers one lane action on the
rows of `lane_id`: `fixed` members carry the package's values, `from_row` maps
members to paths in the row's fields, and the operator fills the members left.
The filled action goes through the same `lane_act` validation and authority, so
a row action is a shorter way to write an action, not a new permission. At load
a row action must read at least one member from the row, may not name a member
in both `fixed` and `from_row`, keeps its label unique within its lane, and
needs `world.actions.tool`. Like a reading's lane, `lane_id` is matched against
rows and not against `world.outputs`. Once the worker advertises its action
schema, the host judges each row action and publishes the verdicts in order as
the instance's `row_actions`. The action must be one closed object, or an object
`oneOf` of closed objects of which exactly one declares every fixed and row
member and accepts every fixed value. Those object nodes carry no keyword other
than their structure, `title` and `description`. A package without row actions
keeps its declaration revision.

`presentation.screen` declares the package's screen as `{"lane": "<lane id>"}`.
The rows of that lane are its lines: `fields.line` is the line's place from 1,
`fields.text` the line, and `fields.ink` one of `white`, `grey`, `cyan`,
`yellow`, `green`, `red`, `magenta`, `blue`, or null for the default. The
Dashboard draws it under the selected attached instance's controls, the way it
draws a machine's screen, and reads it again while it is open. The lines and
their order are the package's own: nothing is drawn for it. A package without
a screen keeps its declaration revision.

For that screen the Dashboard calls `/api/v1/lane-addons/slice` with the exact
`instance_id` and `latest=true`. The host reads only that binding's committed
observation and returns its `instance_id` and `observation_seq` explicitly. In
this mode `complete` follows the retained query receipt for that exact range,
not runtime status, another binding, or worker-source availability; source
coverage remains diagnostic. A fault in the target binding itself makes it
incomplete. The identity fields appear only for a selected visible binding:
an absent, unauthorized, or run-mismatched target has `complete=false` without
them. Sequence 0 is a complete empty screen before the first commit. Without
`latest`, the slice keeps its historical range and coverage behavior.

The Dashboard renders declared readings under the selected attached instance
(Lanes → Add-ons), scoped to the exact owning instance, with up to five rows
per lane and the total when there are more. The package description appears
above them. An instance that advertises an action schema gets an input form
built from its `action` member, with a raw JSON editor for shapes the form does
not cover. Retained records are listed apart from attached instances and offer
no observe, detach or action. A number `0` and boolean `false` are real
readings; missing or incorrectly typed values are explicitly unavailable.
Integer number readings outside JavaScript’s exact range are also unavailable
rather than displayed as rounded counts.
Multiline text is escaped as text.

The common package JSON includes both contracts. A display-only package can omit
`binding_schema`; a package without display metadata uses the generic row view.
The shipped `dos-world`, `value-difference` and `output-statistics` packages
declare one, so their checked-in declarations are validated by
`test_lane_addon_config` and a guided installer can build their bindings from
the schema instead of a hand-written TOML file.
The current contract does not claim that an image is installed or that a source
has supplied complete observations. Those remain separate installation and
coverage states.

`interface.refresh_policy` optionally declares `every_hint` (the default) or
`source_changes`. The latter opts a package into suppression of equal automatic
file captures; it never suppresses explicit observation requests. See
[source refresh semantics](lane-addon-refresh.md) for source interests and the
limits of this policy.
