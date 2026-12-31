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
and transports remain details of a browser service; the models that answer a
named output are set for that output alone. They are not sibling package roles.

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
Use the history view to inspect earlier runs. A retained worker belongs
to the installation only when its recorded owner and revision match.
Several installations may share a package ID. The installation address
stays the same when a worker restarts from the same declaration.
A declaration that is absent shows an address-missing notice instead of silently
opening the first instance. A category is still display metadata only: the menu
grants nothing, and authority, attach/detach and live state remain on the
Add-ons tab. The Models screen (accounts, orders and the models of each job)
is distinct from these Add-on entries.

The installation that holds the active Music Studio Lane also opens the studio
at `#/lanes/addons/<installation_id>/studio`. The Music API answers operators
only, so this address needs the admin role. The Add-ons tab's
`Music Studio 열기` button and the attachment `Music에서 열기` buttons build it
from the installation that holds the lane.

### Preview and inspection

`GET /api/v1/lane-addons/package-preview?manifest_path=…` returns an
`impact` object alongside the package. The port names are relative until an
installation supplies a run and an ID. A manual attach does not create a
declaration, an installation menu entry or a set of addressable patch jacks.

`GET /api/v1/lane-addons?include_retained=false` returns the current
inventory. Omit the parameter to include retained runs. Choose an installation
and read `GET /api/v1/lane-addons/impact?installation_id=…`. Match the
returned `installation_id`, `source_revision` and `desired_revision` against
the selected declaration. Use `application` in the inventory to check whether
the worker is running.

Each item has a `kind`, a `name`, a nullable `detail` and an `effect`.

| Effect | Meaning on removal |
| --- | --- |
| `provided` | The installation stops offering this feature. |
| `dependent` | A patch, schedule, subscription or another installation keeps a reference. |
| `retained` | The record or storage has its own lifetime. |

A saved cable can be inactive. A subscription does not prove delivery.
For an operator, a record input shows its configured source ID and kind.
Repository IDs, path filters and record contents stay out of this response.
Other readers cannot see record grants.
An incomplete or restricted read sets `complete` to false. Read the links
again after editing them. The declaration revision covers the declaration
file only. Other stores may change independently.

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

## A question workshop

An installation can offer the question workflow in its own Add-on detail.
The dashboard recognises closed action variants and versioned value rows.
It checks the selected instance and incarnation before sending anything.
The three-field `ask` variant remains supported for existing workers.

| What a person can do | How the worker supports it |
|---|---|
| Choose an audience and a goal or delegate the choices | Add an optional `brief` property to `ask` and publish one `fields.catalog` with schema `masc.lane.workshop.brief.v1`. The revision binds the choices to the lists that the person saw. |
| Inspect automation | List `outlets` on the catalogue with each output's `port` and `label`. **연결과 설정 → 연결 확인** traces saved cables from this installation and run. The last signal is for a cable. Check the individual run for delivery. |
| Read a reference | Set `library.reader` to `masc.lane.workshop.reference.v1`. Resolve an exact key on the worker's public index and return plain text over `workshop_reference_v1`. |
| List the pages of one's own space | Publish one `fields.shelf` with schema `masc.lane.workshop.shelf.v1`, described below. **내 페이지** appears while the worker publishes it. |
| Pick an approach before production | In propose mode expose both options with a `plan_id` pointing to a single `approach` question with choices `recommended` and `alternative`. A decision applies only to its own card. The question also works with submission off when `dry` is true and the service and upload are both disabled. |
| Ask for new approaches after writing feedback | Offer the private replan capability on the paused proposal. A person reviews the text and the cost separately. Reopening an existing pair stays free. |
| Review a finished page | Associate its `ask_id` and preview revision with the run. Keep a publication question separate from the plan. Display the current checks and submission receipt independently of past findings. |
| Compare readings and request a change | Give the run a journal pointer and explicitly allowed controls. `workshop_journal_v1` reads one revision. `workshop_followup_v1` checks the observed sequence again before doing work. |

When a worker offers both the planning brief and the follow-up controls, the workshop reserves
`plans`, `open`, `again`, `suggest_revision`, `stop`, `card`, `poll` and `workshop_followup_v1`.
The generic action form omits these commands. Use another name for an unrelated action.

The private reads use the authenticated operator endpoint and require an administrator in the same origin.
They are loaded on demand. Keep the first reader's answers, handoff details and image bytes out of shared observation rows.

### The pages of one's own space

`fields.shelf` is `{schema, space, items}`. `space` is the name that the dashboard shows beside the list, such as `@studio`.
It is the space of the account that the worker uses, whoever is signed in to MASC. The worker decides what belongs to it.

| Field of an item | Value |
|---|---|
| `title`, `published` | Required. `published` says whether everyone can open the page. |
| `key` | Required for a published page. The link comes from the entry of `library` with the same key. |
| `run` | Required for a page that is not published. The dashboard opens the record of the work while `masc.lane.workshop.v1` rows still have that run. |
| `work` | Required for a page that is not published: `making`, `waiting` (for this person's answer), `paused`, `stopped`, or `sent` (submitted, and not in the public index). On a published page it tells of a new version. |
| `headline`, `asked` | Optional text: where the work stands, and what the page was asked for as when its title differs. |
| `revised`, `worked_at` | Optional `YYYY-MM-DD`, and seconds since 1970. The later of the two days orders the list. |

A key or a run appears once. The dashboard shows the whole list or none of it: an unknown `work` or an item without a
required field makes it unreadable, and the person is told so. An optional field that has no value can be left out or `null`.

### A written response to a proposal

Writing closes the card. An installation can offer replanning on a `planning` run with an unselected pair,
an unchanged catalogue, `written_reply: "save_and_pause"`, `opinion_saved: true`, and `show_plans` in the controls.
While the decision is paused, omit the card IDs and advertise
`replan: {schema: "masc.lane.workshop.replan.v1", sequence, scope: "external_review_planning"}`.
The sequence must match the controls. Keep the actual feedback private.

All three operations use the same authenticated operator port and current instance.

1. Opening the editor calls `workshop_journal_v1` with `operation: "plan_opinion"`, `run` and `expected_seq`.
   Return the saved `opinion` with the journal schema, run and sequence. This is a read.
2. Only an explicit planning decision calls `workshop_replan_v1` with `operation: "request"`, `run`, `expected_seq`,
   `request_id`, edited `note` and `confirm: "external_review_planning"`. Check the sequence and record the request
   ID with its effect. The response carries the replan schema, run, expected sequence, request ID and `stage: "brief"`.
   Return new proposals to the human for a separate production choice.
3. If delivery is uncertain, read the same tool with `operation: "receipt"` and only the three identifiers.
   The lookup cannot launch work. Missing evidence leaves the outcome uncertain. Both reads should declare the
   `reads_only` observation effect.

### Revising a finished page

Only a revision or resume requests new production. A fresh confirmation describes its model and submission scope.
If the submission setting changes, the dashboard keeps the worker's other actions available, including stop.
A newer observation invalidates the confirmation. The operator can reopen an unsent revision and review its text again.
The editor combines a suggestion with separate reader notes. Picking a source already used in that draft returns
focus to the draft. Clearing the field makes those sources available again.
If the host reports that a request failed before taking effect, the operator can reopen its submitted text,
edit it and give fresh consent. A missing or uncertain reply only allows looking up the original request ID.
Opening a question for a retained result does not select publication.

For a corresponding implementation see the [dashboard contract](../../dashboard/src/workspaces/runtime/addon-workshop-contract.ts)
and [workflow tests](../../dashboard/src/workspaces/runtime/addon-workshop-studio.test.ts).

## Input and reading contracts

An optional `[interface]` table in `lane.toml` declares JSON text in
`binding_schema` and `presentation`. The binding schema uses the same enforceable
JSON Schema subset as Lane actions. It must describe an object, including the
package's `sources` connections. Both declaration saves and direct attach validate
the binding before starting a worker. Unsupported schema keywords are errors.

In a binding, a direct string property can also declare
`"format": "iana-time-zone"`. The host must be able to load that zone from
its own zone files. For example, `"timezone": {"type": "string", "format":
"iana-time-zone"}` accepts `Asia/Seoul`. Use `required` to make the property
mandatory. Formats on nested fields, action arguments and model outputs
are unsupported.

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
are `text`, `number`, `boolean`, `json` and `url`. Missing or wrongly typed values are
shown as unavailable, never zero or success. Original fields and evidence remain
available in technical detail. Display metadata grants no action authority.

Dashboard controls displaying these readings follow the viewer's theme.
Use the [shared components and inherited CSS properties](../../dashboard/CSS-ARCHITECTURE.md#styling-a-plug-in)
when adding a dashboard view. A page served by a worker owns its styles.
The dashboard does not forward the viewer's palette to that page.

Use `url` only for a public page that the worker serves or links to.
For example, the camera worker reports its current loopback address.

```json
{"lane_id":"camera/status","path":["preview_url"],"label":"Preview","format":"url"}
```

The host reads the selected worker's committed row. The address must use
HTTPS or HTTP on 127.0.0.1. Leave out credentials, queries and fragments.
The host never fetches the page. A remote dashboard shows a loopback
address as text. The operator opens it on the computer running the worker.
Webhook deliveries use the installation's webhook configuration separately.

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

The Dashboard renders declared readings under the selected attached instance
(Lanes → Add-ons), scoped to the exact owning instance, with up to five rows
per lane and the total when there are more. The package description appears
above them. An instance that advertises an action schema gets an input form
built from its `action` member, with a raw JSON editor for shapes the form does
not cover. The form's words are the schema's own: `title` names an alternative,
a member or a choice, and `description` is the help under it. A member that
offers a few named values is a `oneOf` of `{"type", "const", "title"}`. A name
the schema leaves out is shown as the wire name, so a package words its form
without a change to the Dashboard. Above that form, the rows of a lane with row actions are listed with
one button per action. The button opens a form that shows the values taken from
the row, asks for the members left, and sends. A row that lacks a value, or
carries `null` or a wrong shape there, keeps the button, disabled, with the
reason. A value the member's schema refuses is refused on send, with the reason
in the form. A form whose row no longer offers the same values is not sent.
Retained records are listed apart from attached instances and offer
no observe, detach or action. A number `0` and boolean `false` are real
readings; missing or incorrectly typed values are explicitly unavailable.
Integer number readings outside JavaScript’s exact range are also unavailable
rather than displayed as rounded counts.

### A stored file as an argument

An exported tool can take a file that masc keeps: a long tool result, a finished
download or an attachment. The package marks that argument in the tool's
`inputSchema` with `x-io.github.jeong-sik/masc.stored-file`. The Keeper sends the
sha256 or the attachment id, and the worker gets the bytes in the `files` of
`lane_call`. In the items of a list the mark takes several files with one call.
The mark, its limit and what is refused are in the
[installation guide](lane-addon-toml.md#인자로-저장된-파일-받기).

### Operator study sessions

A package that implements the [operator quiz](operator-quiz.md) protocol can
opt in with `presentation.study`. Omit it for ordinary questions. Those still
appear in the operator's Inbox. The host checks the six distinct, nonblank
package-local lane names at load time. The package supplies the data and
actions described below. See the [manifest](../../addons/operator-quiz/lane.toml)
and a [graded observation](../../test/fixtures/operator_quiz/grading/observation.json).

The installation supplies `binding.timezone` (an IANA time zone) and the
`lane_act` action `{"kind":"compose","questions":3,"mode":"mixed","initial_window_hours":24}`.
Use positive integers for the question count and optional first read window.
The modes are `mixed` (default), `quick` (single choice), `explain` (written)
and `review` (repeat missed items without a window). A confirmed start returns
`session_id`. An empty review returns `{"review":"empty"}`. Send only the
prompts and choices in the operator Ask. Publish answers after submission.

| Study key | Fields read from each row |
| --- | --- |
| `questions_lane` | `session_id`, `ask_id`, `question_id`, `verdict`, `grading` and the feedback fields below |
| `review_lane` | `latest` verdict and the same feedback fields for the last attempt that counted |
| `sessions_lane` | `session_id`, `opened_at`, `score`, `counts` (including `awaiting_judgment`, `skipped` and `void`), `failure` (null or an object with `kind`) |
| `measures_lane` | One row with `score`, `participation` and `recovery` |
| `scorecard_lane` | `days` (null for all time), `anchor_local_date`, `score` and `skipped` |
| `topics_lane` | `topic`, `open_debt`, `misses` and `attempts` |

Feedback includes `item_id`, `topic`, `question` (prompt and choices with
`choice_id` and `label`), `response`, `key`, `judgments`, `sources` and an
optional `explanation`. Responses have kind `chose` with `choice_ids`,
`wrote` with `text` or `skipped`. Keys have kind `choices` with `choice_ids`
or `rubric` with `points`. Sources include `source_id`, `kind`, `pin` and
`quote`. Each judgment has a `request_id` and `rationale`. Use the same
request ID on the answer and its review. The final verdict can be `correct`,
`incorrect`, `skipped`, `void` or `awaiting_judgment`. A grading state is
null, `waiting` with optional delivery details, or `failed` with a failure
kind. Scores and ratios are `{"n":2,"d":5}` pairs. A zero denominator means
the ratio is unavailable. Clients read the worker's scores and verdicts.

Resolve a question by `(declaration_id, ask_id)`. Its reader must be able to
read both the current installation and the original question. Only the operator
can read questions with no recorded audience, questions of removed installations
and questions from installations with record grants. Only an operator session
with `CanAdmin` may submit answers or look up individual receipts. The host sends
that session `study.instance_id` and the lane names when one live worker serves
the installation. If its declaration still offers a study but no single worker
can serve it, the list gives the reason in `study.state`. A disabled installation
says `disabled`. An enabled one says `waiting_for_worker`. Neither includes a
worker address. A client can still open the quiz and record answers. The
individual receipt returns `study: null` until a worker can supply the results.
Check the current installation before showing that worker's rows.
Multiline text is escaped as text.

For an ordinary question the list can include the serving package's `addon_id`.
Only an operator sees `answer_instance_id`, and only after one ready worker
has committed an observation. It identifies the current worker. The answer
still uses `declaration_id` and `ask_id`, so a restart preserves the question.

In one Dashboard tab a workshop revision and an answer to the same question
share the submission state. An explicit refusal lets the operator answer or
reopen the revision text. A revision still being sent, queued or running
keeps the question locked. If its outcome is unknown, the next sequence
of that run releases the answer and keeps the request ID and text for
lookup. Looking it up never repeats the revision or locks the answer again.
A replacement worker releases the old request
when a fresh read started after that request shows the same question with
a new `answer_instance_id`. A failed read or a missing address cannot do so.

The common package JSON includes both contracts. A display-only package can omit
`binding_schema`; a package without display metadata uses the generic row view.
The shipped `dos-world` package declares one, so its checked-in declaration is
validated by `test_lane_addon_config` and a guided installer can build its
binding from the schema instead of a hand-written TOML file.
The current contract does not claim that an image is installed or that a source
has supplied complete observations. Those remain separate installation and
coverage states.

`interface.refresh_policy` optionally declares `every_hint` (the default) or
`source_changes`. With `source_changes`, the host can skip an automatic
observation when the captured inputs match the last successful commit.
The binding must have at least one source and use only `snapshot_file`
or `lane_output` sources. Explicit observations still run. See
[source refresh semantics](lane-addon-refresh.md) for how captures are compared.
