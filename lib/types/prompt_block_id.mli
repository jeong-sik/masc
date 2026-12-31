(** Closed identity for keeper prompt-assembly blocks.

    Each constructor names one injection site of the per-turn context
    assembly. Adding a new injection site without extending this variant
    is a compile-time error at the TurnRecord write site — that is the
    leverage that keeps the record honest.

    [Keeper_instructions] is the rendered system prompt (keeper_prompt.ml).
    [Active_goals] is the renderer-attributed Goal snapshot split from the
    per-turn world context, including current criterion and measurement.
    [Direct_input_source] is the immutable source of an admitted direct
    operation, issued to an official client as a separate System observation
    after [Active_goals]. Agent Core does not issue it: the source stays inside
    the first round's [Dynamic_context], so the System does not change with
    the turn kind. It names that operation's typed source without granting authority
    or authenticating a local request as an operator.
    [Completion_authority] is the existing completion-authority renderer's
    Task approval/rejection event observations with their correlation keys.
    [Goals_awaiting_proof] names the Goals in [Verifying]: completion was
    requested and the verifier is judging the proof. It exists only while one
    is. The [Active_goals] rows carry no such mark, so a Goal entering or
    leaving [Verifying] does not change the System.
    [Constitution_amendments] names the world articles written or taken back
    since the turn's System rendered its [<norms>]. That
    delta exists only beside a System rendered with articles the world has
    since changed. The same id names the complete current article set of a
    turn that carries one, whatever its System was rendered
    with.
    [Available_skills] lists the Skills the Keeper sees and says when to read
    one. An official client receives it as a block. Agent Core carries it in
    the issued System, behind the norms.
    [Dynamic_context] is the remaining composite soft-context string built by
    keeper_direct_turn_prompt.ml/keeper_run_prompt.ml (continuity snapshot,
    skill route, telemetry feedback, turn instructions, recent
    failure memory). This is a closed current contract:
    constructors without a producer and forward-compatible catch-alls
    are intentionally excluded.

    [Librarian_working_context] names the small working-context artifact index.
    It changes independently of the ordinary facts in [Memory_os_recall], so
    official-client resumes compare and deliver these two blocks separately.

    [Recalled_memory_status] and [Recalled_memory] are the two texts of a recall
    judgment. The
    status line says what the judgment came to, names its turn and lists the
    ids it carried. The body holds those memories and exists only when the
    judgment carried some. A Keeper whose recall judgment is off has neither.

    [Arrived_stimuli] lists the queue rows that reached a Keeper's queue after
    the running turn began. The queue is read between turns, so a row that
    arrives during a turn waited for the turn to end; this block shows it on
    the next provider round that follows tool results, once, and the row stays
    queued.

    [Meter] carries the host's current readings on Agent Core attempts.
    It includes a count of queued chat operations when one is eligible
    (docs/rfc/RFC-backlog-never-preempts-a-running-turn.md). No outside
    writer or message content comes with the count. Only [keeper.meter = true]
    adds request number, previous request size, tokens, cost and elapsed
    time ([Keeper_turn_meter], docs/rfc/RFC-keeper-sees-a-meter-each-step.md). *)

type t =
  | Keeper_instructions
  | Dynamic_context
  | Active_goals
  | Direct_input_source
  | Completion_authority
  | Goals_awaiting_proof
  | Constitution_amendments
  | Available_skills
  | Temporal_summary
  | Memory_os_recall
  | Librarian_working_context
  | Recalled_memory
  | Recalled_memory_status
  | Operator_note
  | Arrived_stimuli
  | Meter

val equal : t -> t -> bool
val to_string : t -> string

val of_string : string -> (t, string) result
(** Decode the closed current wire vocabulary. Unknown names are rejected. *)

val all_known : t list
(** Every current producer-backed constructor, for exhaustive codec tests. *)

val cache_rank : t -> int
(** Where this block sits in the assembled extra system context: lower first.

    The assembly is a prefix the provider caches. A block that changes on
    almost every turn invalidates everything after it, so the order that costs
    least puts the blocks that rarely change in front of the blocks that
    always do — regardless of their size.

    Measured over 386 consecutive one measured Keeper turns (2026-09-08), distinct contents
    per block: [keeper_instructions] 5, [memory_os_recall] 65,
    [dynamic_context] 295, [temporal_summary] 306.
    Size runs the other way: [memory_os_recall] was 51,518 B of the 88,177 B
    assembled, sitting behind an 81 B clock line that changed nearly every
    turn. That turn reported 314,080 cache-creation tokens against 50,788
    cache reads.

    [constitution_amendments] comes first in the assembly: it changes only
    when the world's article ledger is written. The delta leaves when the
    System is rendered again; the complete current article set does not.

    [available_skills] follows it: the Skill catalog changed 1 to 12 times a
    day (2026-12-25 to 12-31).

    [goals_awaiting_proof] sits just in front of [completion_authority]: it
    changes when a Goal is asked to complete or its proof is refuted, a few
    times an hour, while a Task decision is new on the turn it lands.

    [direct_input_source] sits just behind [active_goals], the order the two
    are issued in. Its bytes change when another operation is admitted; how
    often that is has not been measured.

    [recalled_memory] and [recalled_memory_status] have not been measured yet:
    the body is placed in front of [dynamic_context] because it changes only
    when the carried set does, and the status line behind it because it names
    its turn and so changes on every turn. The canary measures both and the
    ranks follow.

    [meter] changes on every request, so it sits last but for
    [operator_note]: the operator stays the newest thing in the assembly.

    Equal ranks keep their assembly order, so this decides only what the
    measurement decided. A new constructor must choose a rank here; the
    exhaustive match is what makes that a decision rather than an accident. *)

val injected_on_post_tool_round : t -> bool
(** Whether the per-turn context assembly re-injects this block on a
    provider round that follows tool results.

    Extra context rides the wire as a trailing User-role message, so on a
    post-tool round it reads to the model as "someone spoke again" — the
    documented DeepSeek and GLM tool loops end such a request with the tool
    result instead, and re-broadcasting the world state there made models
    re-answer it on every round (task-514, 2026-08-24). Recurring state
    blocks therefore stay on the first round only. [Active_goals] is the
    separately produced immutable Goal snapshot and stays in the System after
    tools. [Direct_input_source] stays in an official client's System as
    well. On Agent Core it rides the first round's [Dynamic_context] only, so
    no round that follows tool results adds a User tail for it. An Anthropic
    lane keeps that first context in its history after a response with
    signed thinking ([Historical_system_context], RFC-AC-041) and sends it
    again in place, source included. [Completion_authority] carries this turn's approval/rejection
    correlation keys and rides every round of its turn, without rebroadcasting
    Task, Gate, Lane or other inbox state. [Goals_awaiting_proof] rides every
    round as well: a later round that lost it would read a Goal under proof as
    ordinary open work. [Constitution_amendments]
    rides every round of the turn, as the System it amends does: without it a
    later round reads only the older norms that System holds. Agent Core
    carries the complete current norms in the issued System instead of this
    block, where they ride every round as well. [Available_skills] rides every
    round for the same reason: Agent Core carries it in the issued System, and
    a System that lost it after a tool result would miss the cache. Operator
    speech remains [Operator_note]. A new constructor must declare
    its class here before it can ride a post-tool round.

    [Recalled_memory] and [Recalled_memory_status] are first-round blocks as
    well: the judgment is made once, before the turn's first request.

    [Arrived_stimuli] answers [true]. Each event row is listed only once
    after tool results.

    [Meter] answers [true]. The chat count is available from the first
    request. Request-only contexts need a fresh reading on each request.
    Retained attempts report a rise. The optional usage line is fresh on
    every request of an Agent Core attempt.

    [Temporal_summary] is one of those first-round blocks for the same
    reason, so the clock a Keeper reads is the one rendered for its turn's
    first provider request: a round that follows tool results carries no
    [[Temporal]] line, however long those tools ran. An official client gets
    the assembly once per dispatch, and its own tool loop runs on that one
    reading. *)

val resent_when_held : t -> bool
(** Whether a resumed official-client session is sent this block again when
    the bytes it holds from an earlier turn are the same.

    A resumed vendor session stores every prompt it was sent as conversation
    history, so a block re-sent unchanged on every resume grew the session by
    one copy per turn. Recurring state blocks answer [false]: an unchanged copy
    adds nothing the session does not already hold. [Operator_note] answers
    [true]: a note is someone speaking, and an operator repeating the same
    words is a new utterance, not a copy of the earlier one. A new constructor
    must declare its class here.

    [Completion_authority] also answers [true], preserving its producer
    layer's [Sent_every_resume] semantics even when the session saw identical
    bytes. [Goals_awaiting_proof] answers [true]: a Goal's phase moves between
    resumes, so each resume states the Goals under proof now.
    [Constitution_amendments] answers [false]: the same bytes name the same
    articles the session already holds.

    [Available_skills] answers [false]: a conversation that holds the same list
    needs no second copy. A client that compacted the conversation holds
    nothing, so the list goes out again.

    [Direct_input_source] answers [false]: the same operation id and typed
    source name the same admitted operation. A different operation changes
    the observation bytes and is delivered independently.

    [Arrived_stimuli] and [Meter] answer [false]. An official-client
    resume carries neither.

    [Recalled_memory_status] answers [true]: each turn's line names its own
    turn, so an unchanged copy is still a new line, and the session reads the
    lines over turns. [Recalled_memory] answers [false]: the session keeps the
    body it holds, and the status line says which of its memories this turn
    carries.

    [Dynamic_context] answers for the block as one text. When the renderer's
    partition of the block is known, a resume compares its World State
    sections one at a time instead, each with its own class
    ([Keeper_context_layers.resend_on_resume]). *)
