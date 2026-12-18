# Let one Keeper handle independent events

[한국어 운영 안내서](KEEPER-FORKS.ko.md) · [Example configuration](../examples/keeper-forks.toml) · [Radio invitations](../../addons/radio/README.md#short-exchanges-between-hosts-and-guests)

A Keeper can draft a reply to an invitation while its current turn is still
working on a Task. The Keeper keeps one Owner, one conversation history
and one checkpoint writer. A fork gets a private input and a single model
request. The parent reads its result through the existing durable intake
queue. An invited guest can also give one decision to the station that
issued the invitation.

## Choose the boundary

Suppose a presenter is comparing two arrangements. The parent has already
collected the listening notes. It asks for two independent interpretations,
then continues checking the credits. A question from a different programme
can arrive while the credits are being checked.

| Time | Parent | First slot | Second slot |
| --- | --- | --- | --- |
| 1 | Submit A and B, then check the credits | Draft A | Draft B |
| 2 | Keep checking the credits | Continue A | Return B and take invitation C |
| 3 | Read B | Return A | Prepare the guest decision |
| 4 | Read A | Free | Return C with the station receipt |
| 5 | Read C | Free | Free |

This is one possible history. Completion order is observable even if the
parent stays busy until all three results arrive. The parent picks its next
work under the usual urgency and fairness rules. New information about the
credits stays in the parent. It does not silently change the material given
to A, B or C.

For private work, pass a nonempty `subject` and `context` to `keeper_fork`.
The parent chooses the relevant material. Another call with the same
`resource` waits behind the first call on that key. **Ordering does not
create a data dependency.** If B needs A's conclusion, submit B after
reading A and include that conclusion explicitly. Use a parent turn that
has fork tools. An unaddressed completion by itself does not establish a
new reply route. Share the source and
date of factual claims in the snapshot. A fork cannot fetch new evidence.

Use `keeper_fork_status` with no fields for overall slot usage and the
private proposals visible in this conversation. For a single such proposal
supply its `fork_id`. Its `started_at` is the last claim time.
`keeper_fork_cancel` takes the same ID. They cannot look up or cancel an individual invitation. They belong
to an authorized Keeper turn. A new tool call creates new work. Replaying
the original tool invocation retains the original basis. A different input
under the same identity is a conflict. The parent continues working after
admission. Completion arrives as a stimulus.

## Configure a pilot

Use the workspace configuration directory, `<base-path>/.masc/config`. Merge
the desired entries into `keeper-forks.toml`.
Keep the CLI and the engine on the same configuration root.

Replace the example ID with `keeper_id` from
`masc inspect-forks --base-path /path/to/workspace --keeper music-sensei`.
If it is null, first verify that this Keeper has started in this workspace.
Recreating a Keeper under the same name requires enrolling its new ID.
When upgrading, add `keeper_id` to **every** entry, including paused Keepers, before replacing the file. A missing ID makes the entire file `unreadable` and pauses new forks.
`unbound` means the configured slots cannot be used by this identity.
When reactive turns are disabled, new invitations stay on the ordinary path.

```toml
[keepers.music-sensei]
keeper_id = "keeper-5e9ad70d-e2ca-4ac8-b0e6-f2727dfc4d11"
slots = 1

[keepers.music-sensei.panels]
radio = ["panel-music-sensei", "return-music-sensei"]
```

- The file is optional. A missing entry grants no starts. The engine checks
  at startup and on maintenance. A turn captures its tool surface once.
  An already admitted ordinary wake stays on its original path.
- Each slot is additional to the parent's turn. The count is per Keeper
  and includes stopping and dispatching work. Reducing capacity does not
  kill existing requests. Zero pauses new starts and retains status and
  cancellation for private proposals. Revalidation can refuse pending
  actions after a configuration change. Drain confirmed work and inspect
  holds before changing versions or removing an entry.
- Omit `panels` for private proposals only. Within `panels`, each key names
  one installation. Values are the exact installed guest output IDs.
  Check the installer output because some names are shortened and hashed.
  The installer creates `return-*` only with `--steer`. Omit that output
  if absent. Only an authenticated, single-event webhook with a `now` or
  `steer` wake can fork. Batched events, `at_tick` and `carry` stay on the
  ordinary path. A shared cue never grants an invitation.
- Only active registered operator Keepers are eligible. Mixed destinations
  and unroutable reply addresses cannot start a private branch. The current
  lifetime and original conversation control who may read and cancel it.
- Use a runtime lane with a candidate supporting `Native_none` and an
  isolated session. Agent Core, Claude Code and eligible ACP candidates can
  run these requests. The adapter excludes ACP drivers that keep sessions
  in the server home and Codex App Server candidates that cannot enforce
  this tool posture. It uses the Keeper's assigned lane and account rules,
  including eligible fallback candidates. Enrollment does not guarantee an
  available account, model capacity, or that a given model will follow the
  decision format. A Keeper without any eligible candidate keeps status
  and cancellation for existing proposals. The engine excludes new starts
  from its tool surface and rechecks the route when capturing new work.

An operator administrator can change one Keeper's entry without editing
the file. `GET /api/v1/keepers/<name>/forks/settings` returns the entry,
the file's `sha256` and the `workspace` it was read in. It also lists
`rooms`: the Slack channels and the Discord channels or threads where people
spoke to the Keeper, newest first, read from its chat operations. A room
carries its workspace or server ID and any name a connector saw. One-to-one
direct messages never fork, so they are not listed. A Slack group DM or App
Home message is stored like a channel, so it can be listed, but it never
forks. `POST` to the same path with
`{"expected_workspace": <workspace>, "expected_sha256": "<sha256>", "settings": {"slots": 1, "slack": {}, "discord": {}, "panels": {}}}`
replaces the entry, and `"settings": null` removes it. The server fills
`keeper_id` with the Keeper's current ID, so a save also rebinds an
`unbound` entry. A save is refused when it was read in another workspace,
when the file changed after the read, or when the file does not parse. The
server rewrites the whole file from its entries, so comments are lost, and a
hand edit that lands while the save is writing is lost too. When the save
changes the file, the previous file is copied to
`<base-path>/.masc/config/snapshots/keeper-forks-<time>-<sha>.toml`, where
`<sha>` is the first 12 hex digits of the previous file's `sha256`. The
route serves operator Keepers only: the entry of a deleted or personal
Keeper is removed by editing the file.

**Pausing forks leaves the station running.** New invitations may reach
the ordinary queue while paused. A previously claimed invitation stays
claimed and may run on resume if still valid. To withdraw an open question,
the host or invited guest can call `radio_panel_withdraw` with its original
`ask_id`. Among participating Keepers, only the invited guest can retract an
accepted answer. The station operator has separate authority.
Check the station response and playout log. Already aired words remain part
of the broadcast.

## Answer in Slack and Discord

A Keeper that is busy with a long turn can answer a short message in a Slack
thread or a Discord channel at the same time. List the channels for each
workspace. The key is the Slack team ID or the Discord guild ID, and the
values are channel IDs. Both tables are optional.

```toml
[keepers.music-sensei.slack]
T0123456789 = ["C0123456789"]

[keepers.music-sensei.discord]
"123456789012345678" = ["234567890123456789"]
```

- A fork starts only while the Keeper is busy: a turn runs or another
  message waits in its queue. An idle Keeper answers in its own turn, as
  before. A message whose room already has a message waiting for the
  Keeper's turn waits behind it.
- Forks of one room answer one at a time, in order. The next one starts
  after the earlier answer is in the chat history. If an earlier message of
  the room went back to the Keeper's turn, the next one goes back too, so
  the answers keep their order.
- The fork reads the earlier messages of the same thread or channel from
  the Keeper's recent chat history. It answers once, without tools, from
  that conversation and the Keeper's instructions.
- A message that needs a tool, a file or something the fork does not know
  goes back to the Keeper's own turn, which answers it once. The same
  happens when the model's answer is not in the expected format, does not
  fit in one message (12,000 characters on Slack, 2,000 on Discord), or
  when access changed before the post.
- The answer goes to the original Slack thread, or as a reply to the
  original Discord message, from the bot that ordinary replies use. It is
  posted at most once. When masc cannot tell whether the post arrived, the
  chat history records the reply as unconfirmed and masc does not post
  again. The room then goes on, so a late answer may appear after the next
  one.
- Direct messages, messages with files and messages that carry a viewing
  context stay on the ordinary path.

## What crosses the boundary

| Stage | Authority and durable observation |
| --- | --- |
| Private submission | The logical identity includes the original Keeper, lifetime, turn and tool call. The intake fence protects the admission. |
| Invitation | The authenticated event belongs to the original recipient, installation and output. The event is claimed under the ordinary intake lock, before any remote read. A replay remains claimed through restart. |
| Snapshot | An addressed `radio_inbox` read binds one open question and its revision. Reads on a station resolve keys in ticket order. A successful capture freezes that question. |
| Reservation | A transaction replays the journal and reserves available capacity in admission order among eligible resource heads. Overlapping writes to a conversation require the same installation, channel and thread to be free. |
| Model | A disposable workspace receives persona guidance and the explicit material. There is no parent transcript, open checkpoint, tool set or recursive fork authority. The adapter rechecks ownership, route, policy and the exact reservation before dispatch and retries. |
| Station decision | The worker verifies the original guest, event, question and revision. The host validates a closed decision shape. After recording intent it checks authority again inside the worker dispatch boundary. Only the original station can confirm the outcome. |
| Join | The parent receives a reference with a fork ID, receipt and destination. The original owner and trace must match. The result includes the subject, original task reference when known, settlement sequence, provenance and outcome. |

A fork checks permission again when a client or provider has waited.
For a guest this includes a fresh station read of the same event and
question revision. A temporary station outage returns the slot and waits
for a station or maintenance signal. A withdrawal after the last successful
check can race a model send. The station checks again before committing
the reply. Claude
Code checks before spawn with its system guidance and again after encoding
the user message. ACP checks at the writer lock for a new session and for
the prompt. Agent Core checks at the HTTP POST boundary, including token
count and cache creation. If the provider needs a shared account claim,
the worker rechecks after recovering previous settlements and before
starting the claim. The claim itself can take time. After that handoff,
a successful grant commits the send. Each check compares the effective
candidate bindings for the original Keeper. Changing a binding under the
same lane name invalidates the walk. The first refusal closes this model walk, including retries on another
candidate. A fresh reservation can start a new walk. None of these checks
recall material already released to a client or provider.

The station uses its ordinary approval and voice pipeline. A recorded
question can reach its guest before it airs. A model can
accept with its own words and explicit consent, or decline with a reason.
The host supplies the address and required review flag. The model cannot
choose a different addressee, permit further sharing, add a second speaker
or approve a script. The station can reject a question changed or withdrawn
during synthesis. A confirmed draft at the desk, a recording and an on-air
appearance are separate observations. Check the station's playout history
before counting an appearance.

For a thought, the Keeper compares its registered identity, lifetime,
parent turn and observed task at capture and readback. An assigned task
includes its saved content and linked Goal records. An observed absence of
a task is distinct from an unreadable assignment. Finishing a model turn
or using another tool does not by itself change these facts. Station
receipts continue to compare the parent's execution progress.

The current event always carries its own result. When a previous proposal
exists from the same parent and exact reply route, the next event can
also carry that one proposal in settlement order. A missing or changed
basis, including a legacy thought digest, leaves an opaque historical
reference. If a typed capacity refusal permits reprojection, the earlier
answer can give way to its reference. An unreadable prior is marked
`unavailable`. It cannot substitute an older value or suppress a valid
current receipt. The preceding answer never embeds another predecessor.

Use `keeper_fork_status` with the full `fork_id` and `include_proposal: true`
to inspect an earlier settled thought on its original route in the same
lifetime. The returned proposal is explicitly historical. An ordinary
status read returns metadata. A `current` label only describes matching
evidence. Verify facts, actions and Goal completion independently. The
visible answer can still quote supplied material, so select only information
appropriate for the destination.

## Recovery and liveness

The root server switch owns the only supervisor under the existing
workspace lease. Its children finish before ownership is released. A
notification requests discovery and grants no authority. The server
records the original claim even when a station is starting. It can
revisit a held destination after a new lifetime starts without delivering
the old answer to that new lifetime.

| Durable phase | Recovery or progress |
| --- | --- |
| `awaiting_snapshot` | Only an opaque event address has been captured. Reading the question uses no model slot. |
| `waiting` | Wait for an active lifetime, free key and slot. A station read can defer admission. A reserved slot can also settle a rejected check without a model call. |
| `running` | Only pure computation has been authorized. Once the old writer has exited, its reservation can return to waiting. Provider work may be repeated and billed. |
| `stopping` | Hold capacity and the key until writer exit. A late model result cannot undo the stop. |
| `dispatching` | Intent is durable. A lost writer produces an uncertain outcome. Recovery cannot send the action again. |
| `ready` | The immutable result can be handed to its original parent. A failed or lost confirmation leaves it eligible for delivery. |
| `joined` | The parent queue has durably accepted this identity and the journal has recorded that acknowledgement. A turn may still be pending. |

Admission tickets and settlement sequences come from the journal. Numbers
can have gaps. The supervisor hands off the earliest ready result first.
It does not wait for an unfinished sibling. The queue preserves the exact
identity after consumption, including through outbox retirement. A lost
reply can be re-established from that evidence. A late reply can still be
used after an unrelated revision change if the acknowledgement transaction
re-reads the same ticket, input and receipt. A conflicting identity fails
closed. The journal and the queue have separate commit points.

An uncertain station call holds only that conversation until an
authoritative read proves it can no longer accept the original action.
Closing the destination releases the hold and preserves uncertainty. A
missing reply, transport error or elapsed time supplies no such evidence.
A call already sent cannot be recalled.

A paused or replaced Owner invalidates an old check. After a successfully
checked question loses the last slot, one later read can reserve a chance
to revalidate while other slots remain usable. Its allowance covers the
previous elapsed check in whole 100 ms intervals and never decreases for
that waiting revision. Expiry releases only the preference. An unavailable
station can defer the read until a new signal. A refused or indeterminate
preflight and a changed question can instead settle as failures without
calling a model. A claimed event is never retried as an ordinary wake.
A transient journal read failure
can reopen the ticket once after a committed pre-effect recovery between
maintenance pulses. These rules neither cancel work on a timer nor guarantee
a broadcast deadline.

## Inspect and evaluate

```sh
masc inspect-forks --base-path /path/to/workspace --keeper music-sensei --limit 20
```

This is a local read-only view. `enrollment` describes the file.
`journal` describes the workspace store. Neither proves the current server
has started an eligible provider. `outstanding` covers every lifetime for
this Keeper, even on a short page. Held destinations and pending handoffs
can overlap. Rows are newest admissions first. Pass the decimal string
`next_before` to `--before` until the cursor is null. Treat tickets and
sequences as integers when comparing them.

The times in `masc.keeper-forks.v1` are Unix seconds. Admission to first
claim includes preparation and queueing. Last claim to settlement can
include recovery, voice generation and station dispatch. Handoff ends
when the producer records parent acceptance. Negative or missing intervals
are null. Claim counts include reacquisition after recovery. Only the
retained draft has reported token data. Null means unavailable and zero
means a reported zero. Exclude neither missing costs nor failed attempts
silently when evaluating efficiency.

Keep `.masc/keeper-forks.sqlite3`, its SQLite sidecars and the original
parent queue receipts private and consistent when backing up a workspace.
The journal includes prompts and replies. The inspector omits them.
Deleting either side can destroy replay evidence. Do not use an older
binary that cannot decode pending fork completions.

Compare matched channel, guest, model lane and review requirements.
Distinguish overlap with a pre-existing parent turn. Record creation,
receipt, first execution, editorial decision, confirmed recording and
actual playout separately. Report late, missing, withdrawn and rejected
work. Check parent task acceptance per elapsed hour and per attributable
token alongside invitation latency. Increasing slots can increase token
usage and contention. Stop raising capacity when the extra work stops
improving the outcomes.

The optional `test/bench_keeper_fork.exe` takes a request count, simulated
model latency in milliseconds, repetition count, submission spacing in
milliseconds and optionally `varied`. Zero spacing preloads a burst. Positive
spacing uses the live runner and a fixed schedule. The varied fixture uses
one long request (double the specified latency) then two short ones (half).
Compare slots within one pattern. Each triplet rotates the order of the
one, two and four slot runs. Every run uses a new temporary workspace.

Wait starts at submission and ends on entry to the worker after reservation
and revalidation. `queue_ms` integrates this depth. Each p95 is the nearest
rank within the batch. The claim call and scheduled submission have separate
clocks. Timing ends at the last committed parent queue entry. The benchmark
then checks the journal acknowledgement, reopens both stores, verifies the
parent's intake order, replays every input and checks for extra work.
`runner_io_calls` counts only operations through the runner's I/O hook up
to that last parent entry. This measures simulated worker latency, SQLite
and intake. A real model, parent turn and playout need separate measurement.

### Exercise the station and parent queue together

With the compiled timeline test, run this from the source root.

```sh
python3 -B addons/tests/keeper_fork_station.py _build/default/test/test_keeper_fork_timeline.exe
```

The same Keeper has two slots. The test holds its first private proposal
until a panel result is readable in the parent queue. It checks the
invitation body, model input, MCP calls, recording, review, refusal,
withdrawal before and after preflight, missing or denied consent and a lost station acknowledgement. It then
reopens both stores and verifies the two results in reverse ticket order.
For accepted answers it advances the test station from music through the
host's question to the guest's actual segment. A lost acknowledgement
remains uncertain even if that segment plays.

The host identity and delivery are supplied by the fixture. The test
uses a temporary station with a simulated clock, model and voice. It
does not start a live Keeper, send a webhook or test audible output.

## Why these choices

- [Concurrent Revisions](https://www.microsoft.com/en-us/research/project/concurrent-revisions/)
  motivates isolated state and an explicit join rule. Here the join appends
  one immutable result. There is no merge of mutable provider sessions.
- [Context Folding](https://proceedings.mlr.press/v306/sun26x.html)
  shows how a subtask can have its own working context and return a condensed
  result. MASC supplies selected evidence and preserves the original basis
  for the parent to reassess.
- [Towards a Science of Scaling Agent Systems](https://arxiv.org/abs/2512.08296)
  reports very different outcomes for decomposable and sequential work.
  The shared-resource case in the benchmark is a control for that distinction.
- [When, Which, and What to Fork](https://arxiv.org/abs/2611.35172)
  studies admission and checkpoint selection for replicas of one task.
  Here each admission names a distinct event. Results from that study
  do not predict this workload's speedup.
- [Claude Code](https://code.claude.com/docs/en/sub-agents),
  [Codex](https://developers.openai.com/codex/subagents) and
  [OpenClaw](https://docs.openclaw.ai/tools/subagents/operations)
  illustrate context isolation, parallel execution and lifecycle management.
  [Anthropic's research system](https://www.anthropic.com/research/multi-agent-research-system)
  also documents the cost of parallel exploration. Measure accepted results
  and costs before changing model or capacity.

See the [Rocq laws](../../proofs/README.md#keeper-fork),
[queue composition](../../proofs/keeper_fork/Composition.v) and
[verification guide](ROCQ-VERIFICATION.md). The proofs rely on correct
identity comparisons, durable observations and single-writer ownership.
They do not verify the filesystem, SQLite, model behavior, real-world
consent, the availability of an external station or the audio a listener heard.
