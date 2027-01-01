# Let one Keeper handle independent events

[Radio invitations](../../addons/radio/README.md#short-exchanges-between-hosts-and-guests)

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

| Time | Parent | First request | Second request |
| --- | --- | --- | --- |
| 1 | Submit A and B, then check the credits | Draft A | Draft B |
| 2 | Keep checking the credits | Continue A | Return B and take invitation C |
| 3 | Read B | Return A | Prepare the guest decision |
| 4 | Read A | None | Return C with the station receipt |
| 5 | Read C | None | None |

This is one possible history on a model route that runs two requests at
a time. Completion order is observable even if the
parent stays busy until all three results arrive. The parent picks its next
work under the usual urgency and fairness rules. New information about the
credits stays in the parent. It does not silently change the material given
to A, B or C.

For private work, pass a nonempty `subject` and `context` to `keeper_fork`.
The parent chooses the relevant material. Another call with the same
`resource` waits behind the first call on that key. **Ordering does not
create a data dependency.** If B needs A's conclusion, submit B after
reading A and include that conclusion explicitly. Any turn of a Keeper that
can fork may start one. A turn that answers several conversations, or none,
has no reply address: the result of its fork comes back to the Keeper alone,
so name the conversation in `subject`. Share the source and
date of factual claims in the snapshot. A fork cannot fetch new evidence.

Use `keeper_fork_status` with no fields to read `occupied` and `pending`.
`occupied` counts this Keeper's forks that are running, stopping or
dispatching. `pending` lists the private proposals visible in this
conversation. For a single such proposal
supply its `fork_id`. Its `started_at` is the last claim time.
`keeper_fork_cancel` takes the same ID. They cannot look up or cancel an
individual invitation. All three tools appear only while the workspace fork
scheduler runs. What woke the turn does not matter. `keeper_fork` also
needs an operator Keeper that can fork. `keeper_fork_status` and
`keeper_fork_cancel` need only an operator Keeper, so forks started before
a model change stay reachable. A new tool call creates new work. Replaying
the original tool invocation retains the original basis. A different input
under the same identity is a conflict. The parent continues working after
admission. Completion arrives as a stimulus.

## Who can fork and when

A Keeper can fork when it is an active operator Keeper and the order it
uses has a step on an account that is on. A person Keeper never
forks. One check answers this for both the tool list and every new start.

- HTTP services and official clients can both run a fork. A client gets none of
  its own tools and keeps no session of the fork. Codex needs codex-cli 0.179.0
  or later: with an older one the fork goes on to the next step. A fork calls
  the steps of the Keeper's order in turn, under the same account rules. Being
  able to fork does not guarantee an available account, model capacity, or that
  a given model will follow the decision format.
- A channel reply (Slack, Discord) or a radio panel invitation forks only
  while the Keeper is busy: its own turn is running or an operation is
  queued. An idle Keeper answers in its ordinary turn or ordinary intake,
  as before.
- A channel or station fork also needs the Keeper's own identity (its
  Keeper ID) and the reactive gate turned on. Without either, the message
  goes to the ordinary turn. Nothing is refused for this reason.
- Any channel the Keeper answers in can fork. A station declares the
  [guest for each private line](lane-webhooks.md#declare-a-panel-invitation).
  The Keeper must also own the receipt and the station must confirm the
  question. Renaming an output cannot confer a guest's rights.
- Only an authenticated, single-event webhook with a `now` or `steer` wake
  can fork. Batched events, `at_tick` and `carry` stay on the ordinary
  path. A shared cue never grants an invitation.
- A turn whose reply address cannot be used is refused with `unresolved fork
  destination`. A fork started in a turn without one conversation is private,
  and only such a turn can read or cancel it. A fork that belongs to a
  conversation is read and cancelled in that conversation, under the current
  lifetime.
- The fork supervisor starts when a fork journal already exists, or when
  some operator Keeper can fork. A workspace without either gets no
  journal. The engine checks at startup and on maintenance. A turn
  captures its tool surface once. An already admitted ordinary wake stays
  on its original path.

### How many run at once

The runner does not count forks per Keeper. A fork's model request goes
through the Keeper's runtime, and that runtime's limit decides how many
run at once.

- HTTP accounts wait in the provider admission queue. The process
  keeps one queue per endpoint and credential. See
  [provider admission](provider-admission-fairness.md).
- Official clients (Claude Code, Codex, ACP) take the same account seats
  (`max-concurrent`) that MASC's own jobs take. A fork waits for a seat with
  those jobs and only as long as a Keeper turn waits for its call
  slot.
- Forks in the same room, conversation or ordering key run one at a time.

### Stop new forks

To stop one Keeper from starting forks, add the start tool to its deny
list in the Keeper TOML:

```toml
[tools]
deny = ["keeper_fork"]
```

Its model no longer sees `keeper_fork`, so it starts no thought forks.
Channel and station work still branches while that Keeper is busy.

`[reactive] enabled = false` in `runtime.toml` is a server-wide switch. It
stops reactive turns for every Keeper, and with them every new channel and
station fork. Private thought forks still start, and finished results are
still delivered.

Pausing a Keeper stops every new fork of that Keeper, and the runner also
stops delivering its finished results. The same holds while the Keeper's
lifecycle is changing. Finished results wait in the journal and are
delivered after the Keeper is active again. Drain confirmed work and
inspect holds before changing versions.

**Stopping forks leaves the station running.** New invitations may reach
the ordinary queue while forks are stopped. A claimed invitation that has
not started stays claimed. It runs after resume only if it is still valid.
To withdraw an open question,
the host or invited guest can call `radio_panel_withdraw` with its original
`ask_id`. Among participating Keepers, only the invited guest can retract an
accepted answer. The station operator has separate authority.
Check the station response and playout log. Already aired words remain part
of the broadcast.

## Answer in Slack and Discord

A Keeper that is busy with a long turn can answer a short message in a Slack
thread or a Discord channel at the same time. Any channel the Keeper
answers in can fork.

The operation ID is a lookup key. Only the native connector can offer
a new dialogue or acknowledge an existing fork. A caller presenting
the same ID through ordinary chat cannot claim that fork. The Owner
checks both stores before creating new work. If the fork journal exists
but cannot be read, every Keeper in that workspace refuses new chat
operations, including dashboard messages and delegations. A refused
request has no place in the queue. Retry it with the same ID after
recovery. Already accepted turns keep their place. A caller with the
same input can read back an ordinary turn, and queued channel turns
automatically become eligible again when the room can be checked.

If a new chat returns `store_fenced`, check the Keeper log for
`keeper-forks.sqlite3`. The journal is shared by the workspace. Verify
that `.masc/keeper-forks.sqlite3` is the original regular file, has one
link, belongs to the server user and is private to that user (mode
`0600`). Permission repairs on the same file take effect on the next
read. For damaged data, preserve the journal, its SQLite sidecars and
the parent receipts together for recovery. Deleting the journal loses
the proof that a reply was sent. The running supervisor pins the device
and inode. If recovery replaces the file, restart the server after
restoring consistent data so the supervisor opens the restored journal.

- A fork starts only while the Keeper is busy: its own turn runs or an
  operation waits in its queue. An idle Keeper answers in its own turn, as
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
| Reservation | A transaction replays the journal and reserves every prepared fork whose resource is free, in admission order. Overlapping writes to a conversation require the same installation, channel and thread to be free. |
| Model | A disposable workspace receives persona guidance and the explicit material. There is no parent transcript, open checkpoint, tool set or recursive fork authority. The adapter rechecks ownership, route and the exact reservation before dispatch and retries. |
| Station decision | The worker verifies the original guest, event, question and revision. The host validates a closed decision shape. After recording intent it checks authority again inside the worker dispatch boundary. Only the original station can confirm the outcome. |
| Join | The parent receives a reference with a fork ID, receipt and destination. The original owner and trace must match. The result includes the subject, original task reference when known, settlement sequence, provenance and outcome. |

A fork checks permission again when a client or provider has waited.
For a guest this includes a fresh station read of the same event and
question revision. A temporary station outage releases the reservation and waits
for a station or maintenance signal. A withdrawal after the last successful
check can race a model send. The station checks again before committing
the reply. Claude
Code checks before spawn with its system guidance and again after encoding
the user message. Codex checks after encoding each request that carries the
input: the thread with its guidance, the messages it adds to the thread, and
the turn.
ACP checks at the writer lock for a new session and for
the prompt. Agent Core checks at the HTTP POST boundary, including token
count and cache creation. If the provider needs a shared account claim,
the worker rechecks after recovering previous settlements and before
starting the claim. The claim itself can take time. After that handoff,
a successful grant commits the send. Each check compares what the order of the
original Keeper calls. Changing a step or its account under the same order name
ends the walk. The first refusal closes this walk, including tries at another
step. A fresh reservation can start a new walk. None of these checks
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
| `awaiting_snapshot` | Only an opaque event address has been captured. Reading the question calls no model. |
| `waiting` | Wait for an active lifetime and a free key. A station read can defer admission. A reserved fork can also settle a rejected check without a model call. |
| `running` | Only pure computation has been authorized. Once the old writer has exited, its reservation can return to waiting. Provider work may be repeated and billed. |
| `stopping` | Hold the key until writer exit. A late model result cannot undo the stop. |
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
If a line changes after dispatch, a Keeper with the original delivery
grant and current inbox access can still check closure. This check uses
the original station, output, event and question. It cannot authorize
another answer.
Closing the destination releases the hold and preserves uncertainty. A
missing reply, transport error or elapsed time supplies no such evidence.
A call already sent cannot be recalled.

A paused or replaced Owner invalidates an old check. An unavailable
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

This is a local read-only view. `journal` describes the workspace store.
It does not prove the current server has started an eligible provider.
The Keeper's **Fork 흐름** card in the dashboard reads the same journal.
Its first figure, 실행 중, counts forks that are running, stopping or
dispatching. `outstanding` covers every lifetime for
this Keeper, even on a short page. Held destinations and pending handoffs
can overlap. Rows are newest admissions first. Pass the decimal string
`next_before` to `--before` until the cursor is null. Treat tickets and
sequences as integers when comparing them.

The times in `masc.keeper-forks.v2` are Unix seconds. Admission to first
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

Compare matched channel, guest, model order and review requirements.
Distinguish overlap with a pre-existing parent turn. Record creation,
receipt, first execution, editorial decision, confirmed recording and
actual playout separately. Report late, missing, withdrawn and rejected
work. Check parent task acceptance per elapsed hour and per attributable
token alongside invitation latency. Raising the runtime's concurrency can
increase token usage and contention. Stop raising it when the extra work
stops improving the outcomes.

The optional `test/bench_keeper_fork.exe` takes a request count, simulated
model latency in milliseconds, repetition count, submission spacing in
milliseconds and optionally `varied`. Zero spacing preloads a burst. Positive
spacing uses the live runner and a fixed schedule. The varied fixture uses
one long request (double the specified latency) then two short ones (half).
Each repetition runs the independent, paired and serial shapes in turn.
Every run uses a new temporary workspace.

Wait starts at submission and ends on entry to the worker after reservation
and revalidation. `queue_ms` integrates this depth. Each p95 is the nearest
rank within the batch. The claim call and scheduled submission have separate
clocks. Timing ends at the last committed parent queue entry. The benchmark
then checks the journal acknowledgement, reopens both stores, verifies the
parent's intake order, replays every input and checks for extra work.
`runner_io_calls` counts only operations through the runner's I/O hook up
to that last parent entry. This measures simulated worker latency, SQLite
and intake. A real model, parent turn and playout need separate measurement.

For a paired model comparison, build `test/test_keeper_fork_loopback.exe`
and point it at the same local OpenAI-compatible endpoint for the entire run.
The executable uses a temporary workspace and expects a model exposed as
`local-fork`. An example with four sources and six trials follows.

```sh
_build/default/test/test_keeper_fork_loopback.exe 8765 4 6 --compare
```

Each trial presents the same codes to one request, serial forks sharing one
resource, and independent forks. Six trials cover all six execution orders.
A configuration completes the batch only if its full answer or every fork
contains the expected codes. The CSV retains incorrect answers, provider
failures and missing token counts. All configurations in a trial share the
same run deadline. A timeout leaves an explicit row with unavailable metrics.
Elapsed time ends at the last durable parent queue entry. Use complete batches
as the outcome for paired comparison
and keep rows with missing usage out of token rate calculations. This probe
uses a fixed answer oracle and measures isolated requests plus queue intake.
It does not measure a production Keeper turn, Task approval or independent
source review.

### Compare a frozen case through independent review

Use a private directory for the manifest, receipts and answers. The manifest
is one JSON object with a `case_id`, a `goal` and an ordered list of `stages`.
Each stage needs an `id`, an `instruction` and one or more `sources` with
`id` and `text`. Keep the IDs unique within each list. A single request sees
the whole case. Serial and independent forks receive one source each and
all answers from the preceding stage in source order. A later stage starts
only after all earlier answers have reached the parent queue.

With an authorized loopback provider, run the six orders once per case.
Keep the clock, model and cache configuration fixed. The last argument is
the requested output token limit within the lab's 4,096-token context.

```sh
probe=_build/default/test/test_keeper_fork_loopback.exe
"$probe" 8765 6 --evidence case.json blind.jsonl 512 > observations.jsonl
```

Use a fresh blind file. Give only the blind answers, the fixed references
and the rubric to an independent reviewer. They can hash each original JSON
line with SHA-256, omitting the final newline. Re-encoding the JSON can change
that hash. Save one JSON object per line in `reviews.jsonl`. This example
shows the fields for one review.

```json
{"case_id":"case-A","candidate_id":"opaque-id","candidate_sha256":"<line digest>","review_id":"review-1","reviewer":"reader-2","rubric":"v1","evidence_ref":"grades/1","blind":true,"decision":"accepted","decided_at":1798506000.5}
```

Use `accepted` or `rejected` and UTC Unix seconds for the decision. The
decision must follow the release of the whole blind batch. Retain
item-level reasons and evidence at the referenced location. The reviewer
attests to blindness. The scorer can check links and timing, but cannot
verify the reviewer's independence or judgment.

Join provider receipts to **every** `worker_starts[].request_id` and every
`review_id`, including failures, interrupted calls and retries. Use the
review ID as the usage row's `request_id` for judging. The worker ID belongs
to MASC. Each provider attempt has its own unique ID. Require an exact
mapping in the provider trace and keep a missing receipt absent if a join
cannot be established. Never join by time alone.

```json
{"request_id":"<worker or review id>","receipt_ref":"ledger/1","attempt_count":1,"attempts":[{"provider_request_id":"provider-1","model":"model-version","uncached_input_tokens":40,"cache_read_tokens":20,"cache_write_tokens":5,"output_tokens":8}]}
```

Save these rows in `usage.jsonl`. Use mutually exclusive counts. Subtract
any cache tokens already included in the provider's input before recording
uncached input. If the split is unknown, omit the incomplete attempt and
keep the full attempt count. A documented human review without model calls
has zero attempts. A complete worker ledger must cover at least the token
counts reported with the answer, even in an interrupted run. Keep the
source receipts for checking completeness. Give each candidate a separate
review. A single shared judge call cannot be charged in full to several
answers. The runner records MASC worker IDs, so the provider trace must
supply the link to its attempt IDs. If the runner exits before writing
the batch, the provider trace may be the only record of those attempts.

```sh
"$probe" --score-evidence case.json observations.jsonl reviews.jsonl usage.jsonl
```

Scoring is offline. An empty input file contributes no observations of its
kind. The report keeps all 18 planned positions, distinguishes missing runs,
ungraded answers, rejections and execution failures, and shows known token
subtotals. Contradictory or duplicate receipts fail the join.

#### Read a paired result

Group `arms` by trial within one case and run. Compare serial and independent
forks to study concurrency. Use the single request to see the cost of dividing
the work. The runner tries every order once. This balances positions for one
case. Six repetitions still represent one task.

The runner releases the answers together after the last configuration has
finished. The first answer waits while the other two run. Read the following
intervals together to see where a difference comes from.

| Field on each observed arm | Interval or observation |
| --- | --- |
| `run_wall_ms` | Input preparation to the end of this run, including workspace cleanup. |
| `batch_wait_ms` | End of the run to publication of the blind batch, including writing the answers. |
| `release_to_decision_ms` | Batch publication to the independent verdict, including any reviewer queue. |
| `decision_ms` | Input preparation to verdict. This is the sum of the three wall-clock intervals. |
| `decision_excluding_batch_wait_ms` | Run plus time from publication to verdict. Use this to check sensitivity to the shared release. |
| `run_elapsed_ms` | Monotonic duration of this run, measured independently of the wall clock. |
| `wall_minus_monotonic_ms` | Signed difference between wall and monotonic run durations. |
| `last_parent_intake_ms` | Monotonic time to the latest recorded queue entry. Null until an entry exists. An interrupted run may have delivered only part of its work. |
| `peak_active` | Maximum overlapping worker preparations in any one stage. A peak of one is possible with independent forks. An interruption leaves this unknown. |

Check the signed difference before comparing times. The timers start and
stop a few instructions apart. If the gap could change the conclusion,
withhold the time comparison and investigate clock adjustments. This check
covers the run itself. Clock changes after the run can still affect the
release or review interval.

Use the observations from the same runner version for all arms. The scorer
requires `run_finished_at` and `peak_active`. Keep the original wall timestamps.
The scorer rejects out-of-order runs, a stage that starts before all earlier
answers arrive, and a last intake that disagrees with the deliveries.
Worker overlap cannot establish simultaneous inference at the
provider. Queue entry also leaves the parent's actual read unmeasured.

For each mode, `ms_per_accepted` retains all wall time through the verdict.
The three parts have separate `*_ms_per_accepted` fields.
`ms_excluding_batch_wait_per_accepted` removes only the shared release wait.
A difference between the two measures can reveal an order effect. Neither
one predicts a live operator's queue.

Only six complete triples permit rates. Sum the cost of accepted and rejected
work, including review, and divide by accepted results for each mode. No
approvals means no rate. An execution failure cannot receive a blind verdict,
so even one such failure withholds the rates for this run. Keep every report,
including failed and partial runs. Do not combine positions across runs or
select the first success-only run. Check failure and rejection counts before
comparing time and tokens. Repeat on held-out tasks before changing production.

### Exercise the station and parent queue together

Run the station test from the source root. Dune reuses the Keeper timeline
executable. The Python peer uses the standard library and a temporary station.

```sh
dune build @@test/runtest-test_keeper_fork_station
```

The test holds a private proposal of one Keeper until a panel result of
the same Keeper is readable in the parent queue. It gives the Keeper the
installer's actual declaration for the output chosen by the worker, including
a return line. It checks the invitation body, model input, MCP calls, recording, review, refusal,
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
