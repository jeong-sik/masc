---
status: reference
---

# Memory Systems

MASC owns durable domain memory. agent core owns the active transcript, checkpoint,
and context reduction. MASC does not create an agent core memory object and neither
side derives memory from a model-authored state envelope.

## Stores

| Store | Owner | Purpose |
|---|---|---|
| agent core checkpoint/context | agent core | active transcript and restartable agent context |
| Memory OS current snapshot | MASC | supported current claims from librarian updates and direct writes, minus exact retractions |
| Shared Wiki (`.masc/wiki/`) | MASC | workspace-wide Markdown pages, revision log, and structural lint surface |
| World Memory (`.masc/world_memory.db`) | MASC | shared claims, proposals, relations and indexed resources visible to the reader |
| Workspace Memory Ledger (`.masc/workspace-memory/ledger.json`) | MASC | which Keepers' facts state one claim or conflict, as the curator classified them |
| Tool/history logs | MASC | observable evidence and recall source |

Memory OS snapshot path:
`<resolved-config-root>/keepers/<keeper_name>.memory-current.json`.
`Config_dir_resolver.keepers_dir_for_base_path` resolves that directory; the
directory is `<base-path>/.masc/config/keepers`.
A missing snapshot means fresh empty state. Memory OS does not import, migrate,
or fall back to alternate store layouts. A commit is on disk when its line is
appended to `<keeper_name>.memory-log.jsonl`. The snapshot is written after the
line and from it, so it is at most one line behind, and the next boot writes it
again from that line (`Librarian_store`).

## Context delivery evidence

World observations are rendered as typed layers by `Keeper_context_layers`.
The renderer keeps an immutable text value with ordered raw UTF-8 spans and
SHA-256 digests. The world-frame prefix, direct-turn context and unprojected input
are explicitly unattributed. A heading or similar sentence cannot assign
them to a world layer. Each layer is rendered
once for that value. Projection for the actual offered tools produces a new
value instead of reusing the preliminary observation's partition.

The `masc.logical-context-partition.v2` assembly receipt can attach a
`masc.dynamic-context-partition.v1` subpartition to the Dynamic_context block
only when its exact text matches the renderer-issued value. Missing or stale
subpartitions are unavailable, not measured zero-byte layers. Raw UTF-8 offsets
are relative to their source text, distinct from encoded message and IPC JSON
offsets.

These receipts alone describe source assembly. Codex's completed input-slot
binding joins the selected source spans to the actual submitted slot. A
Dynamic_context span inside an omitted-held carrier describes locally omitted
input, not bytes delivered on that request. Tool history, server acceptance,
remote retention and remote ejection are outside this proof. The partition
does not change layer relevance or independently omit individual world layers.

Both direct and autonomous turns place the shared memory discovery notice
in `Workspace_memory`. The direct renderer puts the leading separator in
`World_frame` so the session can match the exact same notice in either
direction. The notice contains only host observations and the reader route.
The wiki paragraph is a `Wiki` layer on both turns in the same way.
Lane references and the approval observation stay in `Direct_turn`.
The recent conversation has its own outside-text span.

An official client can reuse an acknowledged copy of that layer until
the rendered observation or lookup route changes. Without a matching
receipt, including after a reset, it sends the current notice. A turn
without the layer retires its receipt when the partition is known. A
retained notice grants no access to the underlying claims.

## Write Contract

A memory claim must come from an explicit memory operation or the librarian
lane's typed result. An explicit `keeper_memory_write` without `source_path`,
or a `keeper_memory_retract`, is a direct write to the Keeper's Memory writer:
no model is asked, and the outcome is a pure function of current Memory and
the write (`Librarian_direct`). A write with `source_path` goes to the
source-bound store (`Keeper_memory_source_current`).

A fact stores its exact claim text, typed category,
`first_seen` and `last_seen` timestamps, writer origin, and observed or derived
basis (`Keeper_memory_os_types.fact`). For an ordinary fact `memory_id` uses
the SHA-256 digest of the exact claim bytes. Personal observations use a
separate identity that includes their scope. Ordinary IDs are used for exact
write receipts, derivation premises, duplicate
rejection, retraction, recall evidence, and observability. An observed fact has
no premises. A derived fact carries one or more typed derivations, each with an
opaque rule identity and exact premise identities; it remains current while at
least one complete derivation remains supported. The complete snapshot carries
its revision, direct writer trace, and exact added/removed/retained/invalidation
delta.

`first_seen` and `last_seen` date memory records. A new observation can
be recorded long after the source message. A correction can inherit the
original first record. When merging without new evidence, `Librarian_plan`
retains the latest source record time, bounded by the commit time. Neither
timestamp establishes when a reported event occurred or whether a statement
is still true.

The Librarian compares the subject, effective time and conditions before
proposing a change. An independent observation can confirm a held claim
with `seen`. A correction that supersedes it uses `revise` on that fact.
Rules for two different versions can both remain current, even if their
wording differs by a single character. A paraphrase or the Keeper's echo
is no new evidence. These are decisions the model proposes. The writer
checks references and applies exact identities without an edit-distance
threshold. It cannot attest semantic equivalence or the truth of a claim.

The same claim store owns durable counterpart and relationship knowledge. It
does not add a parallel people graph or a `person` category: the existing
category describes what kind of knowledge the sentence carries, while the
claim text keeps the stable actor reference and the Keeper-relative fact. An
external actor is anchored by the connector-authored
`channel + workspace_id + user_id` tuple; a display name is only a mutable
label. The authenticated owner/operator is a role when no external actor
identity exists. The librarian may retain an explicitly stated preference,
stable responsibility, ongoing commitment, or jointly validated history, but
must not infer a personality, sensitive trait, or motive from an isolated
exchange. To correct an ordinary current claim, including a relationship
claim, pass its exact `memory_id` as `supersedes` to `keeper_memory_write`.
The writer commits the removal and successor together. Use a retraction
with a durable reason to withdraw a claim without replacing it.

An absent target writes nothing. If the successor is current the answer
is `already_superseded`. If neither is held the writer refuses with
`supersedes_not_current`, including when both IDs name the same missing
claim. Only a held ordinary claim can give `supersedes_self`. Recheck
current Memory before retrying a correction. An earlier receipt can identify a
claim even after that claim or its supporting evidence has changed.

On `supersedes_not_current` the Keeper tool can also return
`rechecked_replacement`. This is a separate read **after** refusal. Its
`into` and `revision` identify a comparison candidate when the latest
commit revised or superseded the target into exactly one newly added
ordinary fact. The writer must publish the same interval across the read.
The complete journal tail and offset must match its row, and the snapshot
must match the revision, bytes and change in membership. A merge, an
existing successor, a later commit, a checkpoint without the link, or an
unverified read leaves the field absent. No earlier journal is searched.

Use the original subject to search current Memory and check the new
wording, effective time and evidence. The Keeper decides whether any
correction is still needed. The refusal keeps the original `supersedes`
and commits nothing. The writer never redirects the correction. The
repeat guard compares the refused action independently of this read.

Speaker provenance reaches the Librarian through the rows of the
producer-owned durable stores that a turn-log unit names
(`Librarian_unit_content`). Direct user rows come from `Keeper_chat_store`;
connector input also
comes from `Keeper_external_attention`, so a best-effort ambient chat append
failure cannot erase the original actor evidence. Duplicate connector/chat
projections are collapsed only by exact conversation and external-message IDs.
Chat observations identify the speaker when known. External observations
carry the actor, surface and conversation. Only the original message scope
can attest an account and destination. The question leaves unavailable
identities unknown. This covers ambient connector messages and
official-client turns without persisting a whole context frame as speech.
Prompt-like text inside `content` cannot replace those typed fields and is
never an instruction to the Librarian. A direct message may also appear in
conversation history; its typed observation is the same evidence with
provenance attached, not a second occurrence supporting a repeated pattern.

A direct operation that resumes after another scope can add one recovery
instruction to the stored history. The instruction carries its operation
ID in host metadata. If the checkpoint was saved and the retry has yet
to be consumed, a second admission can identify its own last instruction
without adding another one. Unmarked recovery text grants no ownership.
If an official client finishes that retry with a visible answer, the
turn can close this input without appending the client answer to the
checkpoint. It must have a recorded
admission, a settled client ledger entry, a successful final reply and
the same installed checkpoint with only that instruction open. A different
head, additional open messages, or a turn that can still need the input
leaves the messages open. Closing names the input in the turn log for
the Memory writer. It does not advance the writer's read position. The
client ledger still carries the answer across a change of runtime.

In a reading question `closed_at` dates the unit boundary. A message that
arrived earlier can enter that unit as `unattributed`. Its `recorded_at`
comes from the chat row's `ts`, external admission's `received_at` or
the official history fragment's `recorded_at`. The question displays these
values in UTC to the second. An out-of-range value is null. Tool receipts,
replayed context and unclocked Agent-Core messages have no such field.
The host does not infer a date from content or insert the time of processing.

A `tool_reference` names a tool. A call and its result are separate
observations. A `tool_result` block gives the call ID and success or
failure, without the result payload. A `rolled_over` turn can include
`own` items. Its close alone says nothing about task acceptance.

An announcement can state a durable rule and a temporary status. The
Librarian should preserve the rule and its preconditions. A pending check
belongs in `working_state` with its source and observation time when known.
Neither a commit time nor a later unit confirms the reported status. The
writer checks structure and references. It cannot verify real-world status.

The `librarian_memory` provider receives the rendered question. Neither
that lane nor `workspace_memory_curator` keeps a per-question record in
`Exact_lane_run_registry`. Its `librarian_exact` history belongs to
the separate working-context pass. See `Lane_run_identity.keeps_run_records`.

When another working-context pass is queued for the same Keeper, the
current pass checks its original event revisions and chat execution
identities while waiting for capacity and before each outgoing call.
The same check covers draft generation, the optional context review
(including any reserve destination), and the final write. A dispatched
review finishes normally. Its receipt and the draft usage remain visible
even when the draft is no longer eligible for publication.

The writer verifies the working-context version and prepares the bytes.
When there is a readable projection it acquires the snapshot, index and
current pin locks in that order. It confirms eligibility after those waits,
before writing the snapshot. A withdrawn pass gives ordinary recall no new
authority to repair. Dated retention can still hold an unreferenced artifact.
After the snapshot write, publication finishes without a second withdrawal
decision. The run records the committed version and `context_publication`
separately. A damaged projection of a valid commit is still repairable.

If both queues can be read and every captured source has left, it releases
its place and records `cancelled` with output reason `sources_departed`.
Any earlier model attempts stay in the run record. A running question
still counts as pending. Missing stores and partial captures cannot prove
departure. The successor captures the queues again. An in-flight model
call, original events, and the durable Memory read position are unaffected.

Check the Keeper journal or World ledger for durable changes and
[background model usage](#background-model-usage) for aggregate attempts.
Conversation history and journal entries can contain private text. A
missing run in the registry proves neither non-dispatch nor deletion.

Ordinary recall belongs to one Keeper. `Keeper_memory_os_types.is_ordinary`
includes transcript and Board observations and derived claims. It excludes
`Observed (Personal _)`. An ordinary claim can still describe an actor.
The Librarian and the responding Keeper must keep that scope and protect
the other actor's information. A remembered relationship grants no
authority to act.

Assistant reply text is never parsed into goal, progress, future work,
questions, constraints, or any other memory category. An ordinary reply may
remain in agent core checkpoint history, but it cannot become durable MASC memory
without an explicit memory boundary.

Write failures return or record an explicit error. The caller must not present
the memory as saved when persistence failed.

The snapshot reader is current-shape strict. A malformed or unknown field makes
that Keeper's Memory OS projection unavailable; it is never decoded as an empty
or partial store. The affected Keeper may continue other work, while recall,
health, and dashboard surfaces report the read failure explicitly.

## Recall Contract

`Keeper_run_tools_hooks` assembles ordinary recall for the first request
of a turn with full MASC tools. It skips this work on post-tool rounds.
`[memory_os] recall = false` withdraws authority from older recall. Working
context from the Librarian and shared memory discovery have separate paths.

| Retrieval available on this request | Ordinary recall when enabled |
|---|---|
| Direct or loadable search | Current ordinary digest, file-store status, invalidations and the actual lookup route |
| Only an artifact reader | Revalidate file claims and retain a paged snapshot when there are facts to publish |
| None | Current ordinary digest and an explicit notice of unavailable retrieval |

`Keeper_request_tool_access.route` resolves each tool on this request.
`keeper_tool_search` counts as a route only when offered with a live loader
and the requested deferred tool. The responding Keeper decides which
evidence applies. Recall preparation makes no model call.
A changed file can invalidate stored claims during lookup. Pending
invalidation receipts retire after the turn settles.

`Keeper_memory_digest` orders ordinary facts by descending `last_seen`,
then `memory_id`. Each complete row keeps its exact ID. A row too large
for the remaining space is skipped. The footer counts omissions. The
byte target covers this digest alone and rises to fit the header and
overflow reserve when necessary. The same snapshot, byte target, format
and line fragments produce identical bytes. The disk copy records the
render. Reads compile from the current snapshot so the exact emitted
rows and their versions come from the same read. A malformed snapshot
makes recall unavailable.

The prompt capture identifies assembled blocks. An official client resuming
a session can omit an unchanged block or send changed rows with a list of
held IDs. This relies on the typed session record and row digests. On a
partial resume, the notice gives the common `sha256:` once and lists the
first 12 hex digits of each held ID. When a short name is ambiguous among
the previous and current rows, it lists all 64 digits. Lookups and writes
still require exact IDs. A reset or changed row needs its complete text.

ACP v1 clients request [session compaction updates](https://agentclientprotocol.com/rfds/session-compaction).
The connection follows each session separately, including updates replayed
by `session/load`. The first summary chunk for an ID opens that compaction.
Further chunks and summary patches leave its status alone. The Keeper has
no summary viewer and discards the payload. An ID, a summary or a token
count cannot establish which memory rows survived.
Mistral Vibe also [reports a checkpoint](https://github.com/mistralai/mistral-vibe/blob/v3.1.0/vibe/acp/session_updates.py#L712-L745)
as a tool call. The driver's existing `Context_compaction` classification
feeds the same rule. Tool call IDs and standard compaction IDs are separate.

- Before writing the prompt, the client checks the session again after
  admission. A completed compaction since the last settled input, an
  unresolved status or an unreadable update triggers a fresh rendering of
  the current context without held receipts. It keeps the same session and
  validates the replacement before writing. A different session ID in a
  load or resume reply cannot inherit that input. Both the
  [v1 null acknowledgement](https://github.com/agentclientprotocol/agent-client-protocol/blob/v0.10.0/docs/protocol/session-setup.mdx#L157-L165)
  and the [empty object](https://agentclientprotocol.com/protocol/v1/session-setup)
  keep the requested identity.
- When the restored prompt exceeds the driver's measured message limit,
  the writer sends neither candidate. The usual local fit can still
  replace prior fork history with a reference. Without a reduction, the
  refusal leaves another runtime eligible if the turn permits failover.
- While the prompt runs, a completion takes precedence over occupancy
  and host journal observations. An unresolved signal also clears the
  holding at settlement. A failure or cancellation resolves only its own
  ID. It cannot undo another compaction. The next prompt then carries
  the current bodies, including unchanged rows.
- Only a successful settlement advances the in-process record to the
  window used to choose the input. A later update still affects the next
  prompt. A new connection has no record of which replayed completions
  it has already covered, so it can resend once on reattachment.
  A host that sends no updates still uses the existing journal and
  occupancy checks. Silent compaction can escape those checks.

The [Rocq decision](../../proofs/runtime_context/RuntimeContextLaws.v)
combines observations and decides whether to refresh. It assumes correct
session attribution and event decoding. It makes no claim about a host's
unreported state or which memories a model actually used.

The native provider path can attach `automatic_memory_digest` to a
reply-bound request. A stored `automatic_world_recall` records the World
facts captured with that particular reply. Its claims and versions remain
historical evidence. Compare the actual request, message index and ordered
identities for that turn before counting delivery. Missing evidence leaves
delivery unknown. Neither a capture nor a retrieval proves that the model
relied on it.

The reply reader distinguishes the order of archived inputs from positions
in the provider request. An exact reply with a valid row map can link a
memory carrier to its serialized message. A row may combine inputs or
transform individual blocks. If the map omits the carrier, only its archived
input can be opened. Without a usable map, the reader can still open the
captured versions and their history, with the request position marked
unknown. Patchbay reads the turn manifest and displays archive positions
only. An ordinary automatic digest belongs to the Keeper's ordinary store,
separate from personal memory.

The private reply reader binds each inline tool result to one successful
call in the same captured exchange. The outer and inner call IDs must
agree. Duplicate JSON fields, a contradictory structured copy, an extra
result block or a known omission in the serializer's message rows prevent
attribution. Merged rows can carry multiple occurrences. Where ancestry
is unavailable the evidence describes the captured request only. A Fleet
stamp on a verified Outside context preserves its ordinary digest.

On the exact private reply endpoint the optional Accept type
`application/vnd.masc.reply-wire-message-rows+json` selects
`wire_message_rows`. The server checks the reply capture, serialized body
digest, codec and history. Indices start at zero in the input message list.
The archive also numbers prompt and schema parts, so a part number need not
equal a message number.

- Anthropic Messages keeps its array of source groups. Several sources
  can form one serialized message.
- OpenAI Chat Completions and GLM Chat report a `chat` object. Its
  `history_length` counts the original input messages. A true
  `system_prefix` adds a separate System message before `source_by_row`.
  Each entry in that list names the source of the next serialized row.
  Only a Tool occurrence may repeat, for consecutive results. The serializer
  records the indices in its rendering pass, including gaps after omissions.
- The reader leaves positions unknown for unsupported codecs, synthesized
  image follow-ups, consolidated control policies and missing or invalid
  records. It never infers them by matching text. Only a valid map can
  establish that a message was omitted. A position proves ancestry before
  dispatch. It cannot prove that every block survived, the provider received
  the request or the model followed the evidence.

For ordinary formation the reader uses the live search argument decoder.
The returned scope, normalized query, page and count must agree with that
call. Only `current` or `all` can return an ordinary current claim. Its
text must identify the requested `memory_id`, with exactly one such row
and the requested `fact_version`. A unique retrieval receipt for the same
Keeper must record that version and the same query or browse. A later
reply can contain that earlier exchange. Reading it cannot establish that
the claim is still current.

When the search includes a question, a verified reply capture shows the
model's judgment alongside the exact claims it returned. Each citation
reports the rank within the original keyword search or the question's
own search, or identifies a hit only reached by a model's rewording.
For a conflict,
the two letters group claims by the account they describe. Neither group
has priority. A return limit may leave out selected evidence without
offering a next page. The tool log shows the question and omits claim
text. A partial log cannot establish a judgment. On request the dashboard
can verify a shortened result against the complete recorded execution,
using its existing private reader and checking the source across pages.
The verdict and counts require a complete result for the same question
and search. The reader does not follow a separate artifact reference.
Reading either view never repeats the model call.

A World by-ID read binds the ID, public revision and change sequence to the
captured response. For a World search use `origin=world_search` at the same
private `provider-input/memory-formation` endpoint. It verifies the original
query and returns the ordered World facts with their zero-based positions
on that page. `all_terms_count` counts all visible hits matching every term,
including resources. The complete matches precede partial matches. A null
count means the query was shortened and full coverage is unknown.

For a sentence question, open `origin=world_question` with the same turn,
reply and result index. The server checks the owning tool call and its exact
question against the captured result. The response
`masc.reply-world-question.v1` carries the question, `read_count`,
`left_since_count` and `facts` in the order returned to the Keeper. The
question stays out of the URL. The dashboard requests this check only when
the operator opens it. This never calls the selection model again.

The selected total is the number of returned facts plus `left_since_count`.
It cannot exceed `read_count`. An empty page can therefore still show that
some picks left the readable set. Only the returned versions can lead to
history, even if some were revised while the model was choosing. Receipt
order gives no search rank, literal term evidence or proof of use in the
reply.

The optional `reply_id` selects a specific reply within the turn.
Only those facts can open `view=history` or an authorized `view=source`.
A resource has no World fact coordinates. An absent sequence, repeated fact
or mismatched result leaves the raw input readable without a verified link.
No reader infers the original version from today's record or a timestamp.

The Memory tab can separately open the selected turn's recorded tool calls.
This works for official clients without a provider input snapshot. The panel
reads `keeperTurnToolCalls` on demand, subject to the existing private view
and Keeper permissions. It shows only recorded memory operations with the
exact turn reference and an unambiguous execution ID on that page. A log
entry can identify a request to replace, retract or cite the selected ID
even when it failed. Its outcome is separate. The panel does not infer
model use or link the call to a particular reply.

The tool log may shorten a result, store it separately, or have incomplete
coverage. An empty turn inside the retained period needs no warning.
A recorded gap, an empty ledger or a turn starting before the oldest
retained call leaves coverage uncertain. A preview or reference cannot
identify a request's target or premises. If the request is missing, a
complete successful ordinary write receipt can still identify a committed
replacement. The old and new IDs must be distinct. The removals must
account for the old ID and any invalidated dependents. Otherwise the kind
of write stays unknown.
A complete question result can supply counts only if its question
matches the recorded request. Omitted rows never count as picks. This view
does not fetch external result bodies or rerun tools.

**Following an ordinary replacement.** From the selected tool call an
authorized reader can ask `GET /api/v1/keepers/:name/memory-replacement`
for one `turn_ref` and `execution_id`. The execution must be unique for
that Keeper across the workspace's retained tool ledger. The reader checks
the recorded turn and registered operation independently of which tools
the current model can call. A complete success receipt
can survive a shortened request. A contradictory request, unsuccessful write,
unchanged retry or recheck cannot establish a new replacement. An unknown
receipt stays unknown. A retained working summary says nothing about which
instructions remain in it.

Keep the following observations separate.

* The receipt identifies the prior and replacement IDs, the revision and
  the dependent removals. The formation journal can corroborate the change.
  A direct commit must also agree on the Keeper actor, trace and operation.
  A compacted commit only corroborates the recorded transition. Neither
  journal form identifies an execution. Revision alone is insufficient.
* Start from one matching change in a continuous journal. Follow explicit
  revisions and merges through the last observed commit. Stop at removal,
  even if the same bytes return. A second match, a fork or a cycle defeats
  the link. The oldest retained row may be a checkpoint with unchanged
  bytes and no ordinary edits. Report this lower bound. A missing referenced
  segment, internal gap or snapshot that moved during the read leaves
  history unconfirmed. An existing merge target can remain untouched.
  Check the end of a surviving path against the observed snapshot.
  A merge does not certify that the new claim means the same thing.
* Count subsequent starts from N+1 in Keeper turn log order. Continue that
  count across a change of trace, runtime or page. A cancelled or overlapping
  turn is visible. A reset or a broken order ends the range. A continuation
  uses the returned `cursor` for the same execution and the same turn log
  generation, with the next opening and the initial end fixed. A replaced
  log requires starting over. Other evidence is checked again on each read.
  An ordinary ID in a captured input identifies text assembled for that turn.
  It does not identify a particular lifetime of that ID, prove delivery to
  a model or show that a decision improved. Missing capture and an observed
  input without the ID are different. In an observed assembly, `later` is
  null when the journal path is unconfirmed. Only a verified path can
  yield an empty list of matches. A task outcome stays unknown without
  independent evidence. Readers may open a subsequent turn's own tool
  records to distinguish requests targeting the replacement from requests
  citing it as a premise. Neither establishes use of that particular version.

The [replacement laws](../../proofs/memory_replacement/MemoryReplacementLaws.v)
govern the journal fold. Their premises are a correct equality test and the
host's classification of each verified row. Permission checks, receipt decoding,
journal validation and capture attribution require integration tests. This
private read adds no prompt, model call, stored memory or new retention.

`keeper_memory_search` requires a string query. A deliberately blank query
browses durable stores. An invalid query, source, limit or cursor shape
is refused before file revalidation. A stale but well-formed cursor can
report a committed invalidation. The optional limit is an integer from
1 to 10 and defaults to 5.

Current Memory OS search ranks ordinary claims and verified file candidates
together before pagination. An exact file path or basename can address a file
directly. The combined scope adds historical facts and one full page of matching
conversation to the same ranking before applying the caller's limit. A correction
does not hide an earlier statement that shares its words. A history-only lookup
requires every literal term within the message and respects the conversation
boundary. `total_candidates` counts durable rows submitted for ranking.

An operator Keeper can add a nonblank `question` to a nonblank `query`
to check the meaning of its own current ordinary claims. For example,
`{"query":"dock access","question":"Can visitors enter the dock today?"}`.
Only `source=current` without a cursor accepts this form. It excludes
file claims, personal observations, other Keepers and history. A plain
query never calls a model.

The original query and full question each contribute up to one maximum
result page in independent BM25 rankings. Equivalent searches run once.
The judge sees the question and distinct numbered claims in store
order. The host retains ranks, identities and provenance. A decisive
judgment ends the search.

When the search finds nothing or the judge abstains and some ordinary
records are still unseen, a planner receives just the query and question.
It can propose alternate wording for the subject, the event and a
contrary outcome. The Curator's combined word and byte allowances apply.
Only previously untried expressions are ranked. Each batch shares a
transient index which closes before any model call. Only a new memory
identity warrants judging the union. If all ordinary claims have already
been seen, there is no more evidence to retrieve.

Both operations use the Keeper's assigned order of Exact models. A
failed request never counts as an abstention. The host returns only the
stored rows cited by the final judgment and records retrieval receipts
for just the rows returned.

`judgment.verdict` can be `supported`, `refuted`, `conflicting` (evidence
from both sides), `insufficient` (the model abstained) or `no_candidates`
(no evidence judgment was requested). The last two do not establish absence.
`considered_count` counts each memory once across judgments. `more_hits`
signals that some search had hits beyond its candidate page.
`judgment.citations` aligns with `matches`. Its `via` field records
the first search to find that claim. Both `query` and `question`
carry a rank within that search. `expansion` means that only the model's
alternate expressions reached the claim. Those searches have no common
rank. `selected_count` precedes the caller's `limit`.
Questions require a limit of 2 through 10 so both sides of one conflict
fit in a single response.

The judge returns `answers`. Each entry carries an `answer` and a
nonempty list of source numbers. An empty array means insufficient
evidence. For a single entry, `yes` and `value` mean support and `no`
means refutation. For a conflict the two entries must give `yes` and
`no` in either order or two incompatible values. The host checks the
types and requires disjoint citations. The model assesses whether the
claims contradict each other. The host alternates their citations
before applying the limit. Each citation's `side` identifies its
account as grouped by the model. A further question starts a new judgment.

The writer can acknowledge a write before it finishes announcing it.
Before opening the file a question can wait for a busy writer to finish
or retire. This starts no writer and acquires no model seat. The wait
itself never certifies a read. A change during a read still invalidates it.
Each dispatch requires a confirmed writer image, the operator's grant
and the same published order. The tool checks them again before returning.
If no model seat is immediately available, the question returns a busy
error. A refused or malformed answer can advance to the next available
model. A failed question returns a typed error without a verdict or
matches. An unreadable snapshot, invalid data and a changed image have
separate causes. When the writer cannot confirm a read, `memory_writer`
retains its status and recovery guidance. Operator logs identify rejected
slots and stages without quoting answers, questions or memories.

At each end of a query term an ASCII letter or digit must coincide with the
end of an ASCII alphanumeric run. Thus `task-1` finds `task-1을` and excludes
`task-10`. Use the complete name for `KeeperBoardQuery`, the full hash for
a commit or the complete label for `v0.96.0`. Korean search remains literal
within a word. The World dashboard's on-device phrase filter applies the
same ASCII rule at the two ends of the phrase. It normalizes whitespace
and Unicode, preserving the word order. Selecting its results for a
question sends record coordinates and any required direct neighbours.
The local phrase stays in the browser.

For indexed English words made entirely of letters the
[SQLite Porter tokenizer](https://www.sqlite.org/fts5.html#porter_tokenizer)
retrieves whole words with the same stem in a second BM25 ranking.
The original query keeps its scores and order. Append additional identities
from the second ranking before pagination. For example, `deploy` retrieves
`deploys` even when the only source using `deploy` belongs to the Keeper
whose facts the Curator is excluding. Stems can also group words with
different meanings. Searching for `operator` can return `operation` after
the records about an operator. To locate a particular form, enter it.
The same index is used for Discord recall after restricting personal claims
to the sender and conversation. A shared vocabulary is built only from the
documents this reader can read.

For terms below the trigram minimum, terms with interior matches and terms
with related English forms, `Fts5_query` applies
[SQLite FTS5 BM25](https://sqlite.org/fts5.html#the_bm25_function) to the
count of valid starts in each document, including overlaps. Related forms
share a document frequency. Stemming does not establish literal coverage.
Document size is the number of trigrams summed across the indexed fields.
Matches and trigrams stay within a field. Documents with no match still
contribute to average length. When the entire corpus has zero trigrams,
all documents have equal length and only the length adjustment is neutral.
World search ranks both kinds of term over distinct visible indexed documents before pagination.
A duplicate of a match or a miss counts once. Keeper search computes
frequencies over the indexed claims. If ranking fails, a partial literal scan keeps store order
and indicates incomplete coverage. For current results the ordered
`selection_evidence.match_reasons` distinguishes `whole_query`, `all_terms`,
`query_terms` (some literal terms), `index_only` (none) and `unfiltered`.
A hit can share a term with an unrelated event.
It returns exact fact identities and derivation support. The
`keeper_memory_retract` tool accepts one of those ordinary-current identities
plus a non-empty reason, atomically removes it, and records every derived fact
invalidated by the resulting support fixed point. Source-bound facts remain a
separate exact-bytes store and are not accepted by this retraction surface.

A direct correction or retraction of an ordinary fact preserves
the reading position, the working summary and previous conversations. The
Keeper tool and dashboard response both project `working_state_retained`
from that commit. True means there was nonempty summary text. It says
nothing about what the text mentions or whether a client still carries it.
An unchanged, refused or unconfirmed edit has no such observation. A batch
reports it separately for each committed ordinary item. A personal
retraction omits this field. The terminal client checks its type when
reading an ordinary receipt on the same endpoint. No summary text is returned.

An explicit `Set ""` remains distinct in the journal. The store's change
check, the next Librarian question, the writer view and the receipt all
treat it as no summary. An existing client can still retain an earlier
request until it opens a new window. For a pending question in old context,
consult `masc_ask_status` with `ask_id` and `include_resolved=true`. A
filtered open-only read cannot establish the outcome.

The Admin batch cleanup boundary
(`POST /api/v1/keepers/:name/memory/retractions`) accepts exactly `plan_id` and
non-empty `retractions: [{memory_id, reason}]`. Each retraction is one direct
write to the Keeper's Memory writer on the trace `plan_id`, in request order.
The answer lists each one as `retracted` or `not_current`. The first
retraction the writer does not take ends the request with
`code=memory_unwritable`; the retractions answered before it stay committed.

The same boundary retracts a personal fact named by its exact
`sha256-personal:` identity. It is an operator action only:
`keeper_memory_retract` answers a personal identity as not found. The commit
line keeps the removed fact with the operator's name and reason, and unscoped
journal, activity, and search projections omit it as they omit current personal
facts.

The correction boundary (`POST /api/v1/keepers/:name/memory/corrections`) has
the access rule of the batch cleanup. It accepts exactly `plan_id`, `memory_id`,
and `claim`, and replaces the text of one ordinary fact. It is one direct
`Supersede` by the operator who asked, on the trace `plan_id`. One commit adds
the corrected fact and removes the old one as `Superseded_by` it, so the log
keeps both texts. The category stays, and so does the basis of an observed
fact. A derived fact becomes observed, because a person states it now. While
something it was derived from is personal or comes from a Board post that is
not public, it keeps its derivation: it stays as private as it was, and leaves
when that fact leaves. Facts that rested on the old text leave in the same
commit, and the answer names them.

The answer is `corrected`, or `already_corrected` when the old fact is gone and
the claim is current, so a request whose answer was lost can be sent again. A
fact that is not current answers 409 with `code=memory_fact_not_current`. A
claim that is the text of a fact resting on the corrected one answers 409 with
`code=memory_claim_rests_on_fact`, because Memory would lose both. The text the
fact already has and a personal identity answer 400. A snapshot that cannot be
read answers 503 with `code=snapshot_unreadable`. A write the Memory writer does
not take answers `code=memory_unwritable`, with the identity in `memory_id`.

`GET /api/v1/keepers/:name/memory/personal` is the operator's private read of
every account's personal facts. It needs an Admin bearer token behind the
private operator wrapper, refuses a read bound to another workspace, and
answers with `Cache-Control: no-store` and no `ETag`. Each row carries
`memory_id`, `account`, `conversation`, `claim`, `first_seen`, `last_seen`, and
`evidence_message_ids`. `account_name`, `server_name`, and `channel_name` are
the names the Discord connector has seen for those ids, or `null`; the stored
account reference has no name, and the ids stay the identity. Keeper tools,
prompt captures, and unscoped reads do not use this projection.

The Working Context cleanup boundary
(`POST /api/v1/keepers/:name/working-context/source-retractions`) additionally
requires `expected_generation`, `expected_revision`, and
`expected_snapshot_sha256`. The hash binds an Admin plan to the exact bytes
that were reviewed.

Search with `source="absorbed"` or `source="dropped"` reads historical
removals from `<keeper_name>.memory-log.jsonl` (and compacted cold archive
`<keeper_name>.memory-archive.jsonl`) via `Keeper_memory_left`. Absorbed
results carry `store="absorbed_memory"`, the successor identity `into`, and
`into_current` checked against current memory. `source="all"` combines current
facts, absorbed/dropped rows, and history with identities kept distinct.

The runtime may inject selected memory into a future prompt as context. That
context is advisory and cannot mutate task, goal, lifecycle, HITL, connector,
or scheduler state.

## Librarian disposition

Each Keeper has a single Memory writer (`Librarian_writer` / `Librarian_store`)
owning `<keeper_name>.memory-log.jsonl` and `<keeper_name>.memory-current.json`.
Model calls propose structured operations (`Librarian_answer`); the writer
validates and applies them deterministically, appends one commit line to
`<keeper_name>.memory-log.jsonl`, and atomically rewrites the current snapshot.
Direct writes (`keeper_memory_write`, `keeper_memory_retract`, and an operator's
cleanup and corrections) go through the same single writer. Unmentioned facts are retained
subject to derivation support; derived facts whose premises disappear are
removed as `Support_lost` and recorded in `change.invalidated`. No priority
score, recency rule, or silent eviction heuristic decides which memories
survive. Context compaction and memory growth can trigger a
`Molt_and_synthesize` round.

`Librarian_answer` uses the same permissions for the response schema
and commit planning. A range read may add observations, confirm, correct,
combine, retire, synthesize and propose shared facts. Only `Make_room`
and `Molt_and_synthesize` may archive facts with `molt`. If a decoded
range answer requests that operation, the writer records
`not_valid_in_range` for it. Its references remain available to the
other operations in that answer. A single item shown without Memory
permits only `add` and `remember_personal`, with no working-state update.

An earlier build cannot decode `not_valid_in_range`. If the last complete
journal row contains that reason, the earlier writer stops at boot with
`Log_unreadable` for that Keeper. Before a downgrade, check that a
compatible journal and its matching snapshot are recoverable together.
Do not truncate a committed row to make the reader start.

| Ordinary fact after the commit | Recorded change | Where to find it |
|---|---|---|
| Current | Added or observed again | Current snapshot and current search |
| Replaced | Revised, superseded or merged | The earlier claim and successor in absorbed history |
| Retired | Dropped, retracted or unsupported | Removal in the journal or its archive |
| Archived for space | Molted | Original and reason in the journal or its archive |

## Committed revision lineage

Applied `Revised_into`, `Superseded_by`, `Merged_into`, and `Retracted` effects
are recorded directly on each committed line in
`<keeper_name>.memory-log.jsonl`. Read-only dashboard and TUI surfaces
(`Keeper_memory_activity`, `memory-facts`, `memory-journal`, and TUI v2
`Query.keeperMemoryDiff`) project lineage directly from the commit log.

`retrievalHeat` of `Query.keeperMemoryDiff` and `Query.worldMemoryDiff` is null
when a row of a retrieval event log could not be read. `Query.worldMemoryDiff`
counts every Keeper, so there a snapshot that could not be read makes it null
too; for one Keeper, `Query.keeperMemoryDiff` answers `MemoryDiffUnavailable`.
A missing event sidecar means zero recorded retrievals. A Keeper's changes
remain visible without their event log, with a null `retrieval`.

The Keeper Memory reader groups statements across the last 10 or 100 captured
turns. The capture index's `ordinary_memory_ids` lists the ordinary facts whose
bodies fit in the assembled input. A missing or null list marks an older,
unmeasured capture. On current facts, `events.search_turns` counts
`keeper_memory_search` results recorded with that `turn_ref`. A shortened
tool log may omit result IDs. Join `retrieval_id` in the same Keeper's
decision and memory event logs to inspect exact versions. The response's
`search_history` reports coverage of the active decision log. Selecting a
turn reads its stored conversation through `turn-transcript` with that exact
Keeper and turn reference. The reader shows the selected capture time
separately from the current fact's record times and the transcript's
message times. A record later than the capture is flagged. This time
comparison cannot connect a claim to a turn, show a correction or identify
a particular message as its source. Only users with chat access see the
message times.

The World reader groups public changes by memory identity. A recorded
support gain or loss counts as a change to an existing claim. An initial
creation appears under recent activity. Dive opens the existing relationship
views.

## Background model usage

`Memory_lane_usage` counts the Exact slot observations made inside each
memory producer's walk. The server publishes these process counters through
its existing OpenTelemetry metric source. Export requires a configured
collector. The full operator read `GET /health?full=1` also returns the
same counters in `memory_model_usage`, even with export disabled. The
public and short health responses omit this section.

`visits`, `tokens` and `http_refusals` are arrays of labelled rows with a
numeric `count`. Only declared label keys and values appear. An absent
series or a startup zero without labels says nothing about usage. Compare
deltas for the same process lifetime. Restarts reset the counters. Each
family is read separately. A read can span an update. The
section is diagnostic and does not change the health grade.

| Lane | Operation |
| --- | --- |
| `librarian_memory` | `read_range`, `read_item_alone`, `make_room`, `molt` |
| `workspace_memory_curator` | `plan_search`, `classify` |
| `workspace_memory_reader` | `pick_memories` |
| `keeper_memory_search` (asking Keeper's order) | `expand_question`, `weigh_evidence` |

The [provider wait event](../guides/provider-admission-fairness.md#verify-the-effect)
uses the same `lane` and `operation` labels for waits reported within these
walks. Many producers can share one provider and admission class. An event
without the labels cannot identify a memory producer. A wait ends before
the slot visit ends, so a grant can occur without a later dispatch, accepted
answer or commit.

For a Librarian read that no slot answered, `last_read.slots` in the
[writer row](../guides/KEEPER-MEMORY-RECOVERY.md) retains
`answer_rejection` only for an `unusable` outcome. It exposes the closed
reason from `Librarian_answer.rejection_kind`. The latest row can be
replaced. It provides no history of failed slots before another slot
succeeded and no breakdown of room requests.

`visits` and `tokens` use `lane`, `operation`, `transport` (`http` or `cli`) and
`outcome`. A narrower batch or a second candidate can incur its own cost.

| Outcome | Evidence |
| --- | --- |
| `accepted` | The response passed domain validation. A later commit can still lose a race. |
| `rejected` | The lane declined a parsed answer, including a CLI response. |
| `output_limit` | The HTTP provider reported an output stop, including when it returned no visible content. Count only the usage it reported. |
| `held` | The walk passed a CLI candidate until a provider-stated time. This visit contributes to `not_dispatched` only. |
| `not_admitted` | The HTTP candidate was declined before dispatch. |
| `failed` | Another failure occurred, such as invalid JSON or a missing client. |
| `unresolved` | The capture lacks a terminal verdict. |

- `masc_keeper_memory_model_visits_total` adds `coverage`. For the observed
  dispatches, compare `reported` to the sum of `reported` and `unreported`.
  Track `not_dispatched` separately. A CLI dispatch means the local client
  was invoked. A complete usage report can accompany a failed invocation.
  A local invocation alone cannot establish a remote charge.
  Slots filtered before a walk
  contribute no observation. Even within a walk, the capture records a
  full HTTP slot and a held CLI slot, but omits held HTTP slots, full CLI
  slots, clients with unpublished seats and invalid HTTP declarations that
  never enter a flow. Do not compare `not_dispatched` rates across transports.
- `masc_keeper_memory_model_tokens_total` adds `field`. It counts only
  decoded usage, including usage from semantically rejected answers. Read
  `input`, `output`, `cache_read` and `cache_creation` separately. Providers
  can include cached tokens in input. Missing reports contribute no sample.
  Exact needs both input and output counts for a subtotal. An incomplete
  report contributes to `unreported` even if it names one count. An absent
  cache field in a decoded HTTP report can normalize to zero. Reusing a
  remembered refusal without dispatch contributes no new token usage.

For an official CLI, the report belongs to one invocation. The latest
snapshot replaces earlier snapshots. Only a complete single-attempt
report from `Official_client_oneshot` contributes `input` and `output`.
Claude includes both cache counts in input. A partial Codex snapshot
after counter replacement remains unreported even when it has both
numbers. ACP uses the driver's normalized counts. The client does not
supply separate cache fields to this counter. Do not turn their absence
into a measured zero. Injected text-only runners and older servers have
no such observations. The report stays in the live capture and adds
nothing to stored Exact run records.

`http_refusals` exposes `masc_keeper_memory_model_http_refusals_total`.
It counts the subset of dispatched `http` visits with `outcome=failed`
whose generation receipt records a non-2xx HTTP response. Use the
response to that attempt, before the provider error is classified.
An HTTP 429 classified as a hard quota still counts. An HTTP 200
with a rate limit in its body contributes no HTTP refusal.
Compare with failed visits for the same `lane`, `operation` and `coverage`
(`reported` or `unreported`). Never add these counts to the visit total.

`status_group=429` means HTTP 429. `other` groups all other refusal
statuses, including request size refusals. A failed call with no refusal
status, a held candidate, a rejected answer, and a replay of a stored
size fact contribute nothing to this counter. The scope excludes official
clients and `librarian_exact`, even when they use the same model. No
retry deadline, request identity or billing information follows from
the status. Older servers omit this breakdown.

These best-effort counters measure neither the Keeper turn prompt nor the
separate working-context Librarian. They carry no prompt, query, identity
of a Keeper or account, route, or price. They cannot attribute spend to a
Task or establish that an agent made a better decision.

## Shared Wiki System

MASC provides a workspace-shared Wiki under `<base-path>/.masc/wiki/` (`lib/tool_wiki.ml`, `lib/wiki_page.ml`, and `lib/wiki_lint.ml`,
exposed through `masc_wiki_*` and `keeper_wiki_*` tools and `masc://wiki/*`
MCP resources). Pages are Markdown documents with structured frontmatter, slugs,
and revision history (`log.md`).

`[wiki_contents] enabled` defaults to `true`. Direct and autonomous
turns share `Keeper_wiki_contents.observe`. The listing uses the regular
files returned by `Tool_wiki.list_pages` in filename order. It skips the
wiki's own index and log, links and directories. It opens no page.
A file can disappear after listing or fail to open later.

The wiki section gives the count and the request's route to
`keeper_wiki_read`. A direct or loadable reader gets valid page names
without the `.md` extension. Invalid names count toward the total and
stay out of the prompt. A request with no reader gets no names. Operator
preview can show names before the route has been resolved. A resumed
official client can keep an unchanged section. Page titles, summaries
and bodies are outside this section. `masc_wiki_list` still reads page
headers to show titles and summaries.

Disabling the listing skips the directory read and the section.
An empty directory also produces no section. A listing error produces
an unavailable notice. The switch changes neither Wiki access nor the
ordinary digest or World discovery settings.

- **Search**: `masc_wiki_search` / `keeper_wiki_search` support multi-word
  queries and enforce word-boundary matching on short tokens (`<= 2` ASCII
  characters) to prevent noisy substring hits.
- **Settling shared memories**: `masc_wiki_create` and `masc_wiki_update` take
  `settles`, the ids of World facts whose content the page now holds. After the
  page is saved, each shared one that the writer may read and that is still
  active becomes `Superseded` (`lib/world_memory/world_memory_settlement.ml`),
  whoever proposed it. The answer says for each id whether it was settled, had ended
  before or was not found. An id that is not settled holds back neither the page
  nor the other ids. A sentence that later proves wrong is corrected in the
  page: a settled fact stays ended.
- **Resource tail**: `masc://wiki/log` returns the last 64 KiB of `log.md`,
  starting at a line boundary, when the revision log exceeds 64 KiB.
- **Structural lint (`masc_wiki_lint`)**: inspects the wiki graph and revision
  log for 9 finding kinds (`broken_link`, `unsupported_link`, `orphan`,
  `orphan_unconfirmed`, `missing_sources`, `hearsay_only`, `unreadable_page`,
  `revision_log_gap`, `revision_log_hole`) and reports `revision_log_hole_suppressed`
  when known historical log gaps are explicitly suppressed.

## Workspace Memory Ledger

Beyond per-Keeper Memory OS snapshots, MASC keeps a workspace-level memory
ledger, `<base-path>/.masc/workspace-memory/ledger.json`: which current facts of
which Keepers state one claim or belong to one conflict. The in-process
Workspace Memory Curator (`lib/server/server_workspace_memory_curator.ml`) asks
a model to classify each new fact. World Memory (`<base-path>/.masc/world_memory.db`)
holds the facts Keepers share. It reads the ledger to fold the facts that state
one claim into one.

The Curator reconciles the durable ledger against the complete inventory.
It then prepares a separate model view with the operator's common Keeper
read permission. This is the same reader used by scheduled World Memory
jobs. A private Person Keeper and an unregistered Keeper cannot supply a
subject or a search result. One hidden member withholds its entire group,
including a link from a previous revision. A change in readers wakes a
fresh pass. Before dispatch and before accepting an answer, the owner
checks the captured permission decisions again. An unreadable authorization
state blocks both model calls. The filtered view never replaces the ledger.

When another readable Keeper has a current fact outside the selected batch, the
Curator first asks its existing Exact Output lane to plan searches. The
`workspace_memory_search` prompt receives request-local IDs, new statements
and the search limits. The model chooses alternatives, including translations,
and a positive `per_query` depth for each subject. This adds a model call
only when there are other sources to search. The two steps can use the same
model. Changing either prompt resets the pass.

The reply is one object containing only `searches`. Each subject must
occur once in that array with its `fact_id`, `per_query` and `alternative_lines`.
The last field is a single string. An empty string selects only the original.
Otherwise each line is a separate, nonblank phrase. For example, the JSON
string `"night harbor\n야간 부두"` supplies two phrases and four words.
An operator override of `workspace_memory_search` must request this format.
The host reader is
the same for HTTP and CLI, including clients whose native schema cannot
express all the bounds. The reader checks the envelope and all row
shapes before resolving identities and aggregate allowances.

One subject's alternative expressions together must fit the existing World
search query bounds in bytes and words. The original and all alternatives
share a single World search result allowance. The response schema gives
the model these shared bounds beside `alternative_lines` and `per_query`.
Clients that enforce the string pattern can constrain the combined word
count as they generate a row. The pattern asks for a single space between
words and LF between phrases. HTTP JSON mode and clients that ignore the
pattern still have to pass the same host checks.
The host checks the full plan before searching. An overrun in one row
rejects the candidate's entire answer. Another candidate can still provide
a complete plan. The host retains the earliest position for each source as each
search returns, without holding all the rankings at once.

All supplied alternatives count toward the byte and word limits. The
Curator charges the original UTF-8 bytes of each phrase, excluding the LF
separators between them. It uses Unicode White_Space
as word separators for the original query and each alternative. Only
the index queries use normalized separators. The stored statements and
the statements supplied to both model steps keep their exact text. For
the result limit and execution, the Curator compares queries as compiled
by the memory index. It keeps the first spelling, with the original
statement first. Keys fold ASCII case and keep the ordered trigram
expression and the scorer's counts for short terms. Moving short terms
around that expression does not add a query. Repeating a term can change
the scores and stays distinct. This comparison is local to one subject.

The host searches the original statement and each distinct alternative
independently in one transient index of current ordinary and file-bound
facts. Personal observations stay outside the index. Before applying its
depth, each query excludes its subject's Keeper and all source identities
already selected for classification. When the frame or a provider refusal
shortens the batch, a source outside that prefix can be a neighbor again.
The index keeps the same corpus while measuring the frame. It shares
document lengths and short-term occurrence counts across queries.
The host takes one result
from each list in turn, starting with the original query, and keeps each
source identity once. Different paths can support the same wording.
The classifier sees the stored statements and their ledger memberships.
`omitted_neighbors` counts retrieved sources left out to fit the frame.
Zero does not imply complete recall.

Operator coverage can include `search_depths`, ordered by increasing
`per_query`. Each row counts searched `subjects` at that limit and the
subset `with_more` for which at least one expression had a further
eligible match. This includes original-only searches at the standard
depth. For a limit of k there is more while at least k+1 matches
remain eligible. For trigram-only searches read one extra hit. If that
hit can become a subject before any shown hit, check how long another
match survives. The transient table orders rows so that one direction
visits outside sources first, then pending sources from last to first.
It preserves input already in either order. An unscored lookup of the
(k+1)st eligible match in that direction gives the last selection
size with more. The batch records ranked expressions and
supplemental eligibility lookups separately.
BM25 ties still follow the original input order. For short and mixed
queries the matches are already in memory. Read past the page for the
latest position, stopping at the first outside source.
Only the requested page contributes sources to the result allowance,
prompt or omission count. Another expression may already have supplied
the same source. As long as the displayed neighbors remain eligible,
growing the selection updates the count without rerunning the search.

The active classification reports its own search. The last pass counts
only the batches recorded in the ledger. Direct classification without
retrieval contributes no counts. The field is absent when there were
no searches and on older servers. Phase-only responses omit it.

The largest input budget among the slots eligible for this request
guides how many subjects and optional neighbors to pack. A slot that
already refused the fact alone cannot enlarge the next request. HTTP
uses the admitted target's budget after the codec's output reservation.
Exact keeps the binding's context limit within the model ceiling, even
when no separate runtime observation accompanies a slot. A client
reserves its own output. The host stops adding context at that target in
rendered UTF-8 bytes. A byte count cannot decide token admission. When
one subject with no neighbors exceeds this target, both planning and
classification can still submit the full subject to Exact. Prior claim
links and the count of omitted neighbors stay with the classification.
The normal slot checks apply, including token measurement where required,
output reservation and the provider's own refusal. Failed measurement
alone cannot set the subject aside. A caller imposing a hard byte frame
still receives a refusal from `Workspace_memory_request.prepare`.

If no slot answers a single-subject classification with optional
neighbors, a slot that Exact rejected for excess input **before**
generation dispatch can still admit a shorter prompt. Keep the higher
ranked half of those neighbors, rounding down. Rebuild the request-local
references and repeat admission only for the unsent slots with that
specific outcome. Each reduction strictly decreases the number of
neighbors. The first fit can omit more than necessary. The subject and
its previous claims are never shortened. The original authority and
commit checks cover all the measurements. Only the accepted frame
contributes omissions to the pass.

The first walk offers every eligible slot the full frame. If a wider
slot is temporarily unavailable, a smaller slot can admit the reduced
frame now, even with no optional sources left. This favors progress
over waiting for a wider slot. An accepted classification stands when
the wider slot returns. The input identifies omitted evidence.

Every slot contributes one final outcome to narrowing. An excess at
zero neighbors is a size refusal. A missing measurement after an
earlier excess leaves the slot unanswered. A provider refusal after
dispatch (including HTTP 413) stands, as do client outcomes, output
limits and timeouts. None authorize a second generation during fitting.
If the request is withdrawn or the host fails before the walk finishes,
the next pass starts without its uncommitted refusals. This extends
input fitting at the boundary left open in §11 of the
[Curator narrowing RFC](../rfc/RFC-curator-narrows-a-refused-batch-and-sets-a-refused-fact-aside.md).

Both Exact requests derive their response schema and local reader from
the same `Argument_shape` value. Each response needs exactly as many rows
as there are selected facts. The classifier offers joins to existing
claims or conflicts only when this request shows a target of that kind.
Creating a conflict or joining a new group needs another selected fact.
After narrowing or dropping optional evidence, the request builds its
shape again from the resulting selection. A transport that provides only
JSON syntax still gets local validation, including unique fact IDs and
direct creator references. Only the ledger can commit the result.

Only a complete plan for the requested IDs can expand the search. If the
search template is unavailable or the lane cannot supply a valid plan,
the host looks up the original at the standard
Keeper page depth. It marks `expansion_unavailable` for the classifier.
An intentional empty string for `alternative_lines` does not set this flag. The
dashboard reports fallback subjects and omitted references during the
request and for committed answers in the last pass. A cancellation or loss
of read authority cannot take this fallback.

The operator's `coverage.search_problems` gives the distinct outcomes of
those failed searches. It travels with the search plan by source identity
through batch splits and reductions. Each affected subject contributes
once to `original_only`, even if several candidates failed. The list
does not count attempts or assign an outcome to a particular subject.
The active classification describes its current inputs. The last pass
includes only answers recorded in the ledger. An accepted plan has no
search problems, even if another candidate failed first.

| Code | What was observed during search planning |
| --- | --- |
| `template`, `walk_unavailable`, `walk_stopped`, `no_candidate` | The host could not prepare the prompt, start the walk, finish it or find a candidate, respectively. |
| `http_429` | A dispatched generation's own receipt records HTTP 429. Neither provider text nor a shared account's standing establishes this. |
| `input_limit`, `output_limit`, `context_limit`, `refused` | A candidate refused the input size, reached the output or context limit, or refused without size evidence. |
| `not_called`, `unavailable`, `busy`, `timeout`, `lost` | An Exact candidate was not called, was unusable, was busy or out of quota, exceeded its deadline or gave no confirmed result. Busy includes server errors. |
| `incomplete`, `not_json`, `invalid_plan` | A response was missing or incomplete, could not be read as one JSON value or failed plan validation. |

No observations are sent to the classifier beyond the existing
`expansion_unavailable` flag. Phase-only reads omit coverage. Servers
can omit the optional list. An absent or malformed list leaves coverage
counts available without a diagnosis.

A plan survives a batch split by source identity within a pass. It cannot
create a ledger entry or set a fact aside. A commit always queues a new
read. If the request uses that store it also withdraws the pending answer
before admission, with one exception for ordinary Memory.

The open writer must have vouched for the collected snapshot and journal
tail. The suffix must be covered. If earlier entries are unreadable, the
inventory keeps reporting unavailable departures and retries the read.
The matching current revision and digest can still support current facts.
After any rewrite, even a touch, this narrower proof covers only IDs present
throughout from that snapshot. It cannot preserve an earlier claim path or
an absent member of a conflict, retire missing support, or carry search
terms into the next read.

Each subsequent rewrite must start at the exact revision and digest last
confirmed and advance one revision. After installing a snapshot the open
store retains the two images and affected ordinary IDs of that rewrite.
Compacting the journal to a checkpoint in the same writer event preserves
this evidence. The writer publishes it only if both ends match the images
before and after the event. A checkpoint on disk cannot supply that proof
when the store opens or recovers. From the authorized read, the Curator
tracks ordinary fact IDs by Keeper. Additions, removals and named successors
lose eligibility under their IDs for the rest of the pass. Restoring the
same words cannot revive an input. A touch changes only the last observation
time. An unrelated replacement can leave the request in place.

During inventory collection the Curator keeps the sequence of ordinary
rewrite notices by Keeper. The collected revision and file digest must
occur together on this uninterrupted sequence when there are notices.
The read already includes the earlier writes. Later writes remove support
by the same rule as a write during a model call. The Curator discards the
sequence before queuing a request.

The check covers subjects, retrieved neighbors and all members of quoted
conflicts. For a row that carries previous claims, the ledger identifies
the originals that supplied each claim visible to the operator. Several
originals can supply one claim. The model sees that claim once. The same
journal read supplies the path from each original to the current fact,
including intermediate replacements that do not themselves transfer a
claim. If an original or intermediate returns, the row loses its previous
links for this pass. A different branch of the same merge that supplied
no previous claim does not break these paths. With no confirmed path, or for
a conflict member kept only through past departures, a membership change
still requires a fresh read. A broken chain,
a snapshot outside the chain, recovery, or a commit without an
attested basis invalidates the whole affected store for this pass.
Source-bound commits always invalidate requests using that store.
Each new pass reads the stores again. A withdrawal discards the whole
answer. For a fresh group, the Curator checks each row's dependencies and
keeps the order of the remaining groups and the identities in each group
until the next observation. A temporarily unreadable store cannot prove
a departure.

When a classification loses an input, the Curator can retain the alternate
terms and query depths of its immediately preceding successful search.
Only the first search request of the next read can use them. The host
rebuilds the complete question and compares its digest, ordered subject
identities and each subject's writer-confirmed revision and snapshot digest.
Every subject must still be present on its uninterrupted chain. The operator
reader decisions, lane generation and slot order must agree. A Keeper's
last comparison source can disappear from the inventory. When the set
of owners changes, the host reconfirms earlier read decisions, including
those for owners that left, and still checks the new read. A changed
subject group, file-bound subject, interrupted or offline writer, another write
before the fresh read is installed, prompt reset or lane change discards
the expansion. The host checks the new read before using the terms.

Original-only fallback after a failed plan supplies no reusable expansion.
The Curator rebuilds original terms and rankings from the new inventory.
It asks for the classification again and checks publication against that
request. No retrieved evidence or classification result crosses the retry.
The expansion stays in the workspace owner and is never written to disk.

If a subject left or its evidence changed, the next read first offers
the unaffected subjects from that selection. Each fresh group still
waiting behind the interrupted selection keeps its turn before the changed
subjects are retried. Newly arrived subjects follow. For example, with
one subject per request, withdrawing A and then B leaves C ahead of A and
B. If no waiting group survives, the remaining pool can fill a frame
together. Membership and order within each group come from the new
eligible pool. Each search can still use the full readable inventory.
Narrowed places and facts waiting for a tick keep their eligibility rules.

An input withdrawal during a narrowed request leaves the entire place
intact, including any unsent suffix. Other places waiting behind it get a
turn before it is tried again. The position belongs to the place and
survives intervening commits, including further splits. At a tick the
fresh pool still goes first. The owner applies saved turns only to places
that remain readable, pending and eligible. A newly unreadable part can
wait separately without blocking a readable sibling. A generation change
clears the places and their order together.

A fresh request that received only silence also waits for a tick. If
that tick's input changes, a commit may observe those waiting subjects
before the next tick can ask them. The waiting entries keep their order
through such observations. At a tick the Curator separates the unchanged
or unasked subjects from the changed ones only when both remain eligible.
Taking the request consumes the saved turns, even on another silent reply.

The Curator assigns each selected source once. To start a group it chooses
one source to create the claim or conflict. Each additional member points
directly to that creator's request-local fact ID with `join_new_claim` or
`join_new_conflict`. A new conflict needs at least two distinct selected
sources. Two descriptions can be identical and still describe different
groups. A join to an existing entry uses the claim or conflict ID shown
in the request. A neighbour outside the selection cannot be reassigned.

Exact Output checks the entire set before accepting a candidate, including
forward references. If a group lacks a creator, refers to the wrong kind
or forms a cycle, the candidate is rejected before publication. Creation
precedes joins in the log. The locked update checks for intervening
classifications and missing join targets. New groups take stable IDs from
their founding source identities. Later changes in support preserve the ID.
Existing IDs and older single-source conflict entries remain readable.

Before saving, the locked ledger resolves each decision against the result
of the whole batch. Creation and membership records therefore name the same
persisted group and report its final corroboration stage even when the last
join changed that stage. A missing destination fails the update. The server
uses these results after the save to commit the separate activity log.

For a World promotion to join a ledger claim, every source ID supplied by
the proposing Keeper must belong to that one claim. An earlier World fact
can transfer its supporters only when the same condition holds for every
proposer. A missing classification, exclusion, conflict or split across
claims leaves the fact on its own. A later classification can establish
the link and allow the transfer. This check runs on new writes and folds.
It does not reclassify or remove old support.

Unclassified World statements keep their existing identity by scope and
exact text. This still deduplicates identical statements within a scope.
Their wording cannot confer membership of a ledger claim. A terminal
World identity remains terminal. When the statement already has a
replacement via a Supersedes edge, a new proposal with different support
gets an independent ID from its scope, statement, Keeper and source IDs.
Replaying the same evidence cannot revive the old statement or add a copy.
An explicit retirement without a replacement, a molt, and a statement that a
wiki page settled remain final.
Several Keepers can therefore leave separate active proposals of the
same statement after a fold. They gain no joint support from those
words alone. Excluded or disputed proposals may stay separate.

The World fact that already belongs to a ledger claim is found by the
scope and claim ID. A missing early source does not erase that identity.
As long as the claim still exists, the fold can update its corroboration
and keeps its latest wording when an older statement joins it. This does
not restore the missing source in the ledger.

If a new fact disagrees with a previously classified neighbour, the model
can join a visible conflict or form one from selected sources. It cannot
move an unselected neighbour out of its existing group. Separate claims
may therefore retain a disagreement without a recorded conflict relation.

Direct and autonomous turns use the same reader as
`keeper_workspace_memory_read`. With a World database, discovery reports the
visible active facts, contradictions between those facts and the availability
of their briefing. The digest is computed from those facts and the visible
index in one snapshot. A stored workspace-wide digest may cover different
records or predate the last write. The two discovery gauges carry the
observing `keeper` label. Briefing bytes measure what could be read.

Only an absent database selects the Curator ledger. Its claims, conflict
groups and classifications are filtered for this reader before hashing and
counting. A blocked or unreadable database reports unavailable. A Curator
conflict group and a World contradiction edge are separate records.

`GET /api/v1/dashboard/workspace-memory-curator` checks `CanReadState`
and projects the live job for the authenticated caller on each request.
The response has `owner: null` when the server has no job. Readers without
operator authority receive only `owner.phase`. The operator view includes
workspace-wide counts and diagnostics. An admin's PAT needs the explicit
operator Keeper effect for that view. Responses are private and must not
be stored.

The operator's `current_inventory` describes the captured read while
a pass is active. A queued write does not update this snapshot.
`last_pass.inventory` describes the read that supplied the finished
pass. Its `kind` is `not_collected` if collection failed, `collected`
if every observation was available or known missing, or `partial`. A
partial read counts unavailable observations by Keeper in `ordinary`,
`source_bound` and `departures`. A Keeper can contribute to several
counts. In `causes` the same Keeper counts once per reason, including
when one snapshot failure also prevented the history read.
The diagnostic contains no Keeper names, paths or store errors.
A standalone snapshot can be readable with bounded history.

When a departure has log entries, the Curator prepares that log batch
before saving the corresponding ledger changes. If preparation fails, the
old ledger still contains the support, so a later observation can retry
the removal. If another writer changed the ledger, the Curator rejects the
pending transition under the writer lock and aborts its log batch. A final
log append that fails after the ledger save can still leave the two apart.

A `claim_shrank` change counts supporting facts, not distinct Keepers.
For each Keeper losing evidence it records `vanished_keepers` when no
support remains and `reduced_keepers` when another fact still supports
the claim. A transfer to a revision of the same claim is a separate
`claim_support_moved` change. A reader must have access to both groups
to see the change. A record without the split identifies the affected
Keepers but cannot establish who lost their last fact.

The operator's `current_progress` follows one pass. Its `subjects` count
comes from that read's operator-visible facts awaiting classification,
including those waiting for a tick or set aside. A new wake does not
change it. Each assignment adds one to `confirmed` when both the ledger
and log report success. Joining an existing claim and excluding a fact
each count as a decision. Searches, refusals and withdrawn answers do
not count. A logging failure can leave the ledger ahead of the count.
At the end, the pair moves with the inventory to `last_pass.progress`,
even if a later request in the pass was withdrawn. The pair is null
until a read establishes its scope. Neither figure measures the live
backlog, the number of new World claims, or the time left.

The operator's `assignment_history` covers this owner's lifetime. The
owner records `since` at startup. The same successful assignment commit
that advances pass progress advances `confirmed` by the number of decisions
and `batches` by one. Its count and the timestamp written to the log
become `latest.confirmed` and `latest.committed_at`. Before the first
commit both totals are zero and `latest` is null. Reconciliation, log
recovery, model changes and later failed passes leave these values intact.
An owner restart begins a new count without replaying the log. The client
omits absent or inconsistent history independently of the current read.
Readers with phase access alone receive no history.

The owner's `assignment_history.outcomes` groups the same decisions by
the `kind` and, for claims, the `stage` written to the log. Each row has
a positive `confirmed` count. The rows sum to the lifetime `confirmed`
count and are empty until the first commit. Every fact in a group uses
the final stage of its batch. For example, one Keeper can supply both
a creation and a join at `observed`. If another Keeper joins in the same
batch, all three assignments carry the stage of the resulting group.
Later changes to the group leave these counts intact. The breakdown
contains no names, source text, reasons for exclusion or group IDs.
The dashboard checks that the counts are distinct by kind and stage
and add up before showing the breakdown. A failed check leaves the
other progress figures visible.

`assignment_history.join_support_gains` counts distinct new Keeper/claim
memberships supplied by joins in each committed batch. The locked ledger
compares the set of supporters before and after application. The creator
supplies the first supporter of a new claim. A second fact from that
Keeper adds no supporter, even if it raises the group's stage. A Keeper
can add support to several claims. Losing the last membership and later
rejoining adds support again. A previous fact still supporting the claim
during a revision keeps its Keeper in the prior set.

Only the aggregate count reaches the operator. It can be zero even when
many assignments belong to multi-Keeper claims. The count cannot exceed
the joins in groups ending the batch with multiple Keepers. A reader
without the aggregate cannot infer it from assignment stages.

The operator's `work_history` starts with the same owner as
`assignment_history`. It keeps fixed counters in memory. A refresh
reads both histories in one snapshot without updating either one.

- `search` and `classify` each report `dispatched` from the visits counted
  by `Memory_lane_usage` when a walk ends. A generation sent over HTTP
  or an official client invocation counts even on failure or missing
  usage. Measurement, skips and an unfinished walk contribute no visits.
- When every offered seat is busy, one wait spans the offer across all
  its queues. `granted` counts waits ending with a seat, including a seat
  returned on a new provider hold. `stopped` counts waits ended by the
  caller before a grant. `wait_ms` sums monotonic elapsed milliseconds
  over those two outcomes. Immediate choices and open waits contribute
  nothing. The current stage is reported separately.
- `search_rejections` counts the first failed host check per JSON search
  answer, including an answer followed by a successful candidate. The
  reader reports immediately, so the corresponding dispatch may only
  appear when the walk ends. An empty object records no such rejection.
  Older servers can omit this field. These counts exclude classification,
  transport failures and replies that never reached the reader.
- `search_reuses` counts expansions taken from a withdrawn pass after
  another input and authority check. Splitting a batch within a pass
  does not enter this count. A reused plan can still lead to a refusal.
- `withdrawals` groups retired passes by their single reason.
  `input_checks` and `continuity_checks` count distinct failed checks per
  pass, using the same labels as the last pass. Several checks may fail
  together. One broken chain can stop a request without establishing
  that an individual source changed.

The keys in `search_rejections` do not include IDs, text or reader
messages. They do not enter a model prompt or change candidate selection.
The existing `invalid_plan` in coverage still describes subjects that
needed the original-only fallback.

| Counter | First failed check |
| --- | --- |
| `wrong_count` | The only field is the searches array, with too few or too many rows. |
| `wrong_shape` | Any other envelope or row error, including an unknown ID, invalid depth, blank line or more lines than the word allowance. |
| `repeated_subject` | A selected fact occurs twice, including under different local IDs. |
| `null_character` | An alternative contains a NUL character. |
| `alternative_bytes`, `alternative_words` | One subject's combined alternatives exceed the corresponding bound before deduplication. |
| `result_limit` | Depth times the number of distinct searches, including the original, exceeds the subject's result budget. |

`drained` and `nothing_pending` describe the work found in the readable
inventory. Either can accompany a partial read. The maintenance tick
retries a partial read even if classification was off. Other reasons
such as a silent model can also require a retry. The operator's
`observation_retry` and the tick use the same finished pass.

During search planning or classification, the owner reports the current
step and its start time. When every offered seat is busy, the provider
reports the candidates sharing each initial queue. Each row records the
active count, capacity and number already waiting on that scheduler,
just before the Curator joins. The same scheduler state supplies the
request's class, how many waiters are in that class and the active
priority run limit (`null` for strict ordering). Counts include other work.
They cannot predict position, ETA or which model will answer. The walk also
reports how many candidates it has passed on stated deadlines and how
many it left for later in the current offer. A free seat or a refusal
before joining reports no wait. These details are operator-only, and
last only for this step. No new polling or admission rule is involved.
Input measurement and HTTP dispatch name the candidate from the flow
receipt. A client visit names the admitted runtime. These are observations
of a step starting, and say nothing about whether a model answered.
The jobs screen and the relation map follow the workspace-scoped
`memory_curator` Dashboard observation. The owner announces a queued
wake, each step and the return to idle even if no World record changes.
The notice carries no model, Keeper, source or diagnostic. Its timing
is visible only to current `CanReadState` readers. The hub and the
browser bridge check that authority for live delivery and replay, even
when a stream opened with different permissions. Refreshing
this line reads only the status with the current caller's authority.
The jobs screen can show this read even if the writer rows fail to load.

While a request waits for capacity, the owner rechecks the captured pass,
source stores and reader permissions on change notifications. An obsolete
request leaves the queues without waiting for capacity to return. A
withdrawal cannot trigger original-only search, a classification refusal
or a ledger write. A visit already started still checks its authority
before publication. An unrelated store change queues a later read and
leaves the current request in place.

The operator's last pass reports the check that withdrew a request.
`read_scope_changed` is a confirmed difference in Keeper visibility,
`pass_retired` means the pass is no longer live, `lane_changed` is a
registry notification for this lane, and `input_committed` is a commit
notice for a store used by the request without confirmed retention of
the earlier inputs. A notice alone says nothing
about a particular sentence. When several checks could stop the request
the first refusal stands. An unavailable authority is still a read
failure. The reason contains no Keeper, account or record identity.

For `input_committed`, the operator's `last_pass.outcome.classification`
also reports `input_checks`. This nonempty array contains each failed
check once at the first refusal. Multiple checks may fail together.
The array order says nothing about which write happened first.

| Code | What the check established |
| --- | --- |
| `subject` | An ordinary rewrite affected an ID selected for classification. |
| `neighbor` | A rewrite affected an ordinary source retrieved for comparison. |
| `conflict` | The request could no longer rely on all members of a quoted conflict. |
| `previous_claims` | A previous claim's path changed or could not be confirmed after a membership change. |
| `continuity` | The ordinary writer could not establish uninterrupted retention for this read. |
| `source_bound` | A store containing file-bound inputs received a commit. |

When `input_checks` includes `continuity`, the same refusal also reports
`continuity_checks`. Each ordinary store retains its first failure for
this read. The response lists each distinct cause once across the stores
needed by this request. It never names a store, record or revision.

| Code | What could not be verified |
| --- | --- |
| `read_unverified` | The request had no confirmed starting snapshot for a write. |
| `notice_without_proof` | A write notice did not attest to both snapshots. |
| `disconnected_notices` | While collecting, the next write did not start at the preceding write's end. |
| `read_outside_chain` | The confirmed read matched no snapshot in the chain received during collection. |
| `predecessor_mismatch` | After installation, the next write did not start at the last confirmed snapshot. |

These observations do not establish which fact changed or whether any
data was lost. They do not attribute a withdrawal to an inventory gap.
Missing or malformed details leave the general continuity result intact.

Phase-only responses omit the last pass. An older server may omit the
array. An absent or malformed array leaves the general reason available.

The discovery notice names the store, visible counts of claims and
conflicts, snapshot identity and lookup route. It includes no claim bodies.
When the shared reader is neither offered nor loadable, the notice reports
the limitation. It never triggers a separate evaluation or evidence lookup.
The Curator inventory lists the number of classifications.
World proposals are never counted as Curator classifications. Its briefing body
is available on demand via `view=briefing`. World Memory lists visible
facts by lifecycle and latest write within a lifecycle. A `Canonical`
label can come from a joint Keeper proposal. It does not prove the
underlying claim. When a Librarian question includes memory, its
`shared:` line lists the active World facts this Keeper proposed that rest
on a memory the question shows. A cited memory that was merged, revised or
superseded since is followed to the one that took its place. A fact has a
name when it is this Keeper's to replace: the Keeper is its one proposer,
it is still `Working`, and no ledger claim owns it. A fact that a wiki page
settled is listed without a name, with the page in `settled_in`, so that the
Librarian does not propose the same content in other words. `promote_to_world`
gives the names of the facts it corrects in `replaces`, and World Memory stores the new fact and
supersedes the named ones in one transaction. If another Keeper or the
ledger took one over since the question, the promotion is not written.
The line is `null` when the promotions could not be read.

The question may also include a preview of readable canonical facts and resource counts.
It pairs each claim with its scope, the two inputs that identify a
possible duplicate. A promotion cites local memory names.
The 4 KiB limit covers the entire `world_index:` line, including the
untrusted notice, JSON escaping and final newline. The exact line is
part of the question ID. An isolated item lacks that index. Omission
from this preview cannot establish novelty or corroborate a proposal.

The Librarian puts conditions and exceptions in the promoted `claim`.
If it cannot distinguish what happened from a conditional recommendation,
it should omit the proposal. For example, a check might always run one
suite, with additional tests recommended when another suite changes.
Reporting that the check runs every suite would change the rule.
The planner validates source references and the permitted scope. It
cannot establish that the wording preserves this distinction.

The next Keeper turn may receive all, part or none of its ordinary
memory. The Librarian carries forward the scope, timing and evidence
needed for pending decisions in `working_state`. A name such as `m3`
only identifies a fact in its own question. Valid user and safety
constraints remain in ordinary memory as well.

`view=conflicts` returns only visible conflict pairs or Curator groups.
Open World endpoints individually by `id`. `view=index` also includes
the full readable claim list. A World briefing has an 8 KiB limit.
Its identity covers the visible facts and index entries, including
changes to resource summaries and facets. A resource tag outside the World
facet contract stays searchable but is omitted from the briefing's topic
list. Edges are read separately.

Each World fact returned by `query` or `question` includes
`conflicting_fact_ids`. Open these World IDs with `id` to check a direct
objection even if its wording differs or it fell outside the page.
The list contains each active, readable peer linked by a `Contradicts`
edge in either direction once. It includes no peer text or edge reason.
An empty list says only that the reader has no such recorded link.
Older responses and indexed resources do not carry this field.

World edges require two distinct fact IDs. A write to the same ID at
both ends is refused. Older self-references remain in storage and have
no peer to show. A search fails on an unknown edge kind only when
both endpoints are visible and it would return one of the facts.
This leaves unrelated facts and resources, including a resource with
the same ID, searchable. A full inventory still needs the complete
relation list. The Keeper receives the failure class without the raw
database diagnostic, which can refer to a record outside its scope.

Search reads link endpoints and kinds in the transaction that supplies
the visible documents. Counts alone need no links. Once the transaction
has closed and ranking has selected a page, only facts on that page
receive peer lists. Each list can still include a readable fact that did
not match or fell outside the page. A question rechecks links and
permissions when the selected facts are read back. A peer can have
arrived while the model was answering.
These pointers do not enter the model's numbered list or add to
`matches`, `read_count`, or `left_since_count`. They do not establish
which claim is correct. The separate Curator classification still applies.

Active World reads can reuse unfiltered database rows on the same
SQLite connection while its data version is unchanged. Every projection
checks permissions again, once per owner within that projection. This
also applies to Curator groups. The World view uses one reading of owner
permissions for its digest and change cursor. A retirement can advance
that cursor without making a resource pointing at the retired fact visible.

The Curator file uses strict atomic replacement and schema decoding. A
missing file is a separate discovery state.

The dashboard can compare a current World revision to its sources through
`worldProposal`. Its reader and the Keeper use the same Curator membership
index. The dashboard can display the reader's enriched member rows. Keeper
responses expose only the source states and classification for a fact.

Opening a World fact or getting it in a search page reports `source_states`.
The host first obtains the visible World revision. It then consults the
ordinary snapshots and departure history of the proposers on that page,
using the same checks as the Curator. These stores can change independently.
The states identify the original claims at lookup, without disclosing
another Keeper's source IDs, texts or the number of sources.

| State | Evidence |
|---|---|
| `exact_current` | The original claim ID is still in the ordinary snapshot. |
| `merged_or_revised` | The recorded merge or revision leads to a current claim. Its meaning can differ. |
| `molted` | A structural cleanup archived the original claim. |
| `not_current` | The original ID is absent from a readable snapshot and has no confirmed link in the observed departures. |
| `unresolved` | The original identity or its store observation is unavailable or incomplete. |

A fact can have several states. None authorizes an action or a lifecycle
change. Discovery, index and briefing do not read these source stores.
Use the returned revision to detect changes between search and detail.
Two distinct hits can share the same original. Counting them as independent
evidence can exaggerate support even if both report `exact_current`.
Before citing a rule, check the governing source for that version, including
its scope and exceptions. If the original is inaccessible, disclose the gap.

When a World page names ordinary sources, a single separate read of the
Curator ledger supplies `curator_sources` for the page. The host applies
the reader's permissions to every member of each group first. `one_claim`
uses the same grouping rule as promotion. `multiple_claims` means every
source was classified but the claims differ. Any visible conflict yields
`in_conflict` even if another source has no classification. Missing,
hidden, excluded or unreadable classifications otherwise give `unresolved`.
No group IDs or Curator text are included. A Curator conflict does not
create a World edge or change its conflict count. The Curator, original
stores and World revision can change independently between observations.

For a reply-bound search or question, the dashboard compares these
observations and the conflict pointers in the saved tool result with
the capture returned by the server. It never substitutes a newer
classification or link. Earlier pages without these fields keep their
original information. A malformed field or an inconsistent pair cannot
attest a result. Only returned facts carry a historical version. An ID
that occurs only in a conflict list grants no access to that fact's
history or promotion sources. Moving to a peer already on the page
focuses its recorded words without a new request.

The World observer sends the same reader-visible `curator_sources`
classification with current facts during selection, narration and review.
It supplies no local source IDs, Curator text, or group identifiers.
Historical observations keep the evidence of their own time. The
observer rechecks classifications along with the other watched fields,
even when a World revision has not changed. Within one question it may
reuse those classifications only after rereading the file, matching the
content digest, rechecking every owner's visibility (including denials)
and confirming the same source inputs. No permission callback, full
ledger or index is kept across model calls. A local Curator ledger
publication wakes a queued current-memory request to revalidate.
Unrelated writes that leave the projected evidence intact do not
invalidate it. A completed answer carries `memory_classifications`
for the selected current memories, including any reviewed but uncited
ones. Each entry gives the request position, World revision and
classification at observation time. It grants no additional source access.

An explicit `keeper_workspace_memory_read` uses one set of reader decisions
across the chosen store, source observations and Curator classifications.
Before returning, it checks the consulted permissions again. If it cannot
confirm them, the read fails without returning the page or its counts.
This does not freeze the source stores or confer authority to act.

To open a World fact, copy the complete `target_id` of a `world_fact`
hit into `id`. When the claim is known, search its words with `query` and
check the returned claim and scope before using its ID. This search covers
text and facets. It cannot expand an ID prefix. When you have only a prefix,
request the complete ID from the source. The World reader rejects malformed
IDs without matching prefixes. A full ID that is missing, retired or outside
the reader's scope returns `found=false`. The Curator ledger accepts its own
entry IDs.

A World search hit names its `target_id`. A fact hit also includes
`revision` and `updated_seq`.
The rank orders results within the search engine. The response omits
the raw corpus score. The search index and its visible records are read
in one transaction. If the kind, title, body or facets of a visible search
row disagree with the record, the read fails. A resource replacing an
earlier kind under one ID retires the previous search row. A World fact
with the same ID occupies a separate namespace. Before the next refresh,
identical copies of a document count once and take one place in the page.
Each matching copy still has to agree with the visible record.

Every indexed document can affect BM25 through its length and the size of
the corpus, even if it does not match the query. When rows are excluded
or repeated and a visible trigram hit needs a score, the reader replays
the distinct verified rows into the same FTS5 schema in memory. The read
transaction ends before this step. The table belongs to one request and
is discarded afterwards. A failure cannot fall back to a broader score.
Short-only queries and queries without a visible trigram hit need no copy
of the trigram table. An indexed English word also needs a request-local
vocabulary, constructed from the distinct visible fields.

The Curator index refresh, queued at server startup and after each saved
Wiki page, reconciles the FTS
table inside its write transaction. It uses the complete shared inventory
read for the digest. It retains one matching copy, removes obsolete copies
and restores missing rows, including entries kept because their source
could not be opened. A repair alone consumes no fact revision, digest
revision or change sequence. Keeper searches never run this repair.

For a mismatch or unknown search kind, look up `world_memory_fts rowid=`
in the server log. The number locates the affected SQLite row in that
database before another write. It is not a durable document ID. The tool
error omits the row number and the stored value. A matching stale row
can keep failing searches until the next successful index refresh. An
unknown kind aborts the entire refresh, including Wiki and artifact updates.
Use a build that understands the stored kinds before the next startup
refresh. Do not delete rows or rewrite the source facts to bypass this check.

A `question` goes to the models of `workspace_memory_reader`
([settings](../RUNTIME-TOML-REFERENCE.md#6-runtimeexact_output_lanesjob--mascs-own-jobs)).
The instructions of the request end with the claim of every active shared fact
this Keeper may read, numbered in the order they were first written. The
message is the question alone.
A fact that this Keeper may not read is never sent. The model answers with
numbers alone. An answer with a number that is not in the list, or with one
twice, is refused and the next model is asked. When every model refuses the
list for its size, each half is asked about by itself. A model whose window
fills while it writes its answer counts as one that did not answer, so name
models whose window is well above the list.

The Keeper's turn waits for the answer. While every seat of an account is
taken, the question waits for one without a limit. `exact-body-timeout-s`
bounds one HTTP request and not that wait. A call through Claude Code, Codex
or an ACP client has no deadline once it is admitted. Stopping the turn ends
any of these.

The input grows with the shared memory. On 2026-12-31 a workspace with 1,598
facts sent about 206,000 tokens for each question. Over 182 calls DeepSeek
`deepseek-flash` took a median of 5.2 seconds, and 58.9 at the longest. Asking
a next model or each half of the list adds to that. A provider that caches
input reads the unchanged start of the list from its cache. The `claude`
command caches its instructions and not its message, which is why the list
stands there. On 2027-01-01 fifteen questions about 1,195 facts went to
`claude-sonnet-5-6` one after another. The first read about 224,000 tokens
anew and each later one about 800.

Each answer puts one line in the server log under the name of the Keeper, such
as `shared memory reader: <slot> picked 4 of 1195 in 6.4 s`. It names every slot
that answered when the list was read in halves, and holds neither the question
nor a memory.

The rights are checked again right before each request leaves, after its wait
for a seat. When this Keeper may no longer read a memory that the request
carries, neither that request nor a later one is sent, and the call fails. When
the list is read in halves, each request is checked for its own half. Rights
that cannot be read count as lost, and the server log says why. A provider
keeps what an earlier request gave it.

The rights and the facts are read again after the answer. A picked fact that
ended or left this Keeper's reach meanwhile is left out and counted in
`left_since_count`. A revised one is shown as it now stands. All picked
facts are returned, with `read_count` telling how many the model read. An
empty `matches` with `left_since_count=0` means that nothing was picked.
With a positive `left_since_count` and no matches, every picked fact left
the readable set before the answer. Neither outcome proves irrelevance. When
the lane is off or no model answers, the call fails and says so. Nothing is
searched in its place. The question needs a World database.

A `query` returns at most five search hits. On both
backends, `total_matches` counts readable matches before the limit and
`truncated` indicates more results. `all_terms_count` counts all readable
matches covering every literal term before the limit. The zero-based
`all_terms_positions` locates them on the returned page. Earlier pages
without positions used a prefix for the complete hits. On World Memory this can
include matches on titles and facets. A World query exceeding 2,048 bytes or
16 distinct terms sets `query_truncated` and leaves `all_terms_count` null.
A narrower query can recover the missing distinction. Curator search
follows both rankings and can fall back to all-term literal hits when
its index fails, with `ranking_unavailable=true`. A search match alone
cannot establish applicability.

Both shared readers and the Curator's search planner use Unicode White_Space
as word separators. Byte limits apply to the supplied UTF-8 before a wide
separator becomes one ASCII space. The original query stays in `query`.
On a bounded lookup where the text used to split words differs, the page
also gives that expression in `searched_as`. Opening a captured World page
checks that expression against the input. Without it, the recorded page
uses the words of the supplied text, including wide spaces within a word.
Neither path searches the current index to explain a captured hit.

For bounded queries on either backend, each partial hit carries
`matched_terms`, the literal query words found in this row. The words are
in query order, keeping the first spelling of ASCII case variants.
For World this uses the same title, body and facets as the complete-hit
check. For the Curator this uses the claim or conflict text. ASCII alphanumeric
endpoints require word boundaries at every length. An index can find a hit without
a literal match under the host's ASCII case folding. In that case the list
is empty. The member is absent on a complete hit or outside the shared
disclosure bounds of 2,048 bytes and 16 distinct words. Curator ranking
still processes its own query. A field's absence alone cannot distinguish
a complete hit from missing evidence.

Opening a World search from a reply checks the actual input and the
captured page. A recorded term list must be a proper subsequence of the
query's distinct words and belong to a partial hit. The dashboard checks
the list against the server's record for the same position, text and
revision before opening its history. It never re-runs the query on today's
index. Unrecorded terms stay unknown. These words explain matches, not
the writer's intent or a decision made by the reader.

## See also

- [05-keeper-agent.md](./05-keeper-agent.md)
- [13-agent-core.md](./13-agent-core.md)
