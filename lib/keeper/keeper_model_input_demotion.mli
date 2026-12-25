(** Keeper_model_input_demotion — replace aged tool-result bodies and verified
    completed arguments with blob references in the provider-bound copy.

    A tool result is externalized at creation only when it exceeds the inline
    ceiling of the projection it crosses ({!Tool_output.inline_ceiling_bytes}):
    {!Common.max_tool_result_wire_bytes} by default, and the lane's own ceiling
    ({!Runtime_execution.tool_result_inline_ceiling_bytes}) where the lane
    widens it. Every result below that ceiling rides in history and is
    re-serialized into every later request.

    The caller selects the conversation range and verified completed boundary.
    Substitution reduces body bytes inside that range without adding or removing
    atoms. Every substitution rewrites a message a provider may already hold in
    its prompt cache, so the keeper's agent_core assembly asks for it in two
    places only: the results and verified arguments of turns that already
    ended, once each, on the first request after their turn ended
    (RFC-tool-results-age-out-of-context), and every result of the resend
    that answers a size refusal.

    Durable state is untouched. This runs on the provider-bound copy, like the
    window, so a blob written here has no durable referrer — see
    {!materialize} on what that means for its lifetime.

    {1 Two phases}

    A marker cannot be produced without hashing and storing the bytes, and the
    transmitted list is rebuilt from durable state every turn, so demoting
    everything eagerly would re-store thousands of blobs per turn. Instead
    the unmodified history first chooses the authoritative window cut. {!plan}
    substitutes a marker (a result's previews its first 200 bytes) below the caller's boundary (the
    keeper's assembly uses the refused request's end, see {!plan}), the window cuts
    again against the smaller messages, and {!materialize} stores only the
    messages that survived. The real marker is never larger than the
    placeholder, so a request that fit the plan still fits after
    materialization. *)

type pending
(** A demotion chosen by {!plan}, retaining its exact original block and
    placeholder. Tool IDs can recur in distinct closed protocol cycles and
    do not identify a payload. *)

type completed_arguments
(** Frozen argument occurrences from cycles already closed in the raw seed,
    bound to the immutable blocks of one provider attempt's first request. *)

val prepend_argument_messages :
  prefix:Agent_core.Types.message list -> completed_arguments -> completed_arguments
(** Shift frozen message coordinates by a caller-owned prefix. This adds no
    eligible occurrence and keeps every immutable block guard. The caller must
    verify that these exact prefix messages were prepended; a pinned official
    context prefix must not change the completed atom boundary. *)

type argument_binding_error =
  | Invalid_argument_seed of Keeper_transcript_unit.structural_error
  | Argument_seed_prefix_mismatch of Keeper_replay_prefix.prefix_mismatch
  | Argument_replay_prefix_mismatch of Keeper_replay_prefix.restore_error
  | Argument_occurrence_mismatch

val protect_argument_prefix : through_message:int -> completed_arguments -> completed_arguments
(** Keep arguments after this original request message occurrence eligible.
    Earlier arguments stay verbatim when a signed reasoning replay depends on
    their exact prefix. This can only narrow an already frozen set. *)

val bind_completed_arguments :
  completed_before:int ->
  seed:Agent_core.Types.message list ->
  replay_prefix:Keeper_replay_prefix.projection ->
  Agent_core.Types.message list ->
  (completed_arguments, argument_binding_error) result
(** Call once, before projecting the attempt's first request. [seed] must be
    the raw history before this turn's Gate or provider-transcript admission;
    a native continuation uses its retained initial seed, not its latest
    checkpoint. Later synthesized or journal-replayed results cannot enlarge
    this set. Only the seed's structurally closed prefix below the verified
    completed-turn [completed_before] atom boundary is eligible.

    The closed prefix must match the request's canonical replay view exactly.
    A typed media projection may change other blocks; within each corresponding
    message the complete ordered ToolUse sequence must still match exactly.
    The returned set binds the actual dispatch blocks and positions, so native
    deserialization and media projection do not depend on raw-seed pointer
    identity. A later request may append history, but replacing a bound block
    makes that occurrence ineligible. Failure disables argument demotion only;
    it is not authority to repair, trim or reject the conversation. *)

val bind_closed_arguments_in_messages :
  ?demote_before:int ->
  Agent_core.Types.message list ->
  (completed_arguments, Keeper_transcript_unit.structural_error) result
(** Bind every [ToolUse] block inside structurally closed units of [messages]
    (including already-closed tool rounds within the current turn) for
    emergency mid-turn overflow demotion. When [demote_before] is supplied,
    only atoms strictly below [demote_before] are eligible so brand-new tool
    rounds appended later in the same turn stay verbatim until the model has
    seen them. Open or unresolved tool cycles in [protected_suffix] are
    excluded. Existing normalized blob references are left untouched. *)

val preview_fallback_closed_tool_bodies :
  ?demote_before:int ->
  measure_message_bytes:(Agent_core.Types.message -> int) ->
  Agent_core.Types.message list ->
  Agent_core.Types.message list * bool
(** Deterministic head+tail UTF-8-safe preview fallback for already-closed
    [ToolUse] arguments and [ToolResult] text bodies when blob externalization
    cannot be used (for example when [keeper_artifact_read] is absent). Only
    structurally closed prefix units (and, when [demote_before] is supplied,
    only atoms strictly below [demote_before]) are rewritten; open tool cycles
    and fresh atoms at or past [demote_before] are never touched, and each
    message is rewritten only when [measure_message_bytes] strictly shrinks.
    Returns [(messages, changed)]. *)

val result_marker_preview : string -> string
(** The preview a result's marker carries: the body's sanitized first 200
    bytes. {!plan} measures a result's marker with it and {!materialize}
    writes it. A marker carrying the blob store's preview of up to 4 KiB is
    no smaller than a result under that bound, so such a result never left
    the request (#55296). *)

type plan_result =
  { messages : Agent_core.Types.message list
        (** [messages] with each planned demotion replaced by a saturating
            placeholder marker. Physically the input list when nothing was
            planned. *)
  ; pending : pending list  (** Empty when nothing was planned. *)
  }

val plan
  :  ?completed_arguments:completed_arguments
  -> ?min_result_bytes:int
  -> measure_message_bytes:(Agent_core.Types.message -> int)
  -> measure_wire_bytes:(Agent_core.Types.message -> int option)
  -> sent_from:int
  -> demote_before:int
  -> Agent_core.Types.message list
  -> plan_result
(** Choose demotions and substitute upper-bound placeholders. Pure: no I/O or
    hashing. The byte budget stays in the cut; this function receives only the
    exact cut result so it cannot invent a second moving boundary.

    A tool result is demoted only when all of these hold:

    - it is a text body of a [ToolResult]: its [content], and each [Text]
      block of one whose [content_blocks] is [Some]. Image, document and
      audio blocks keep their place; they have no marker form. The floor
      below is checked for the whole result; the other conditions for each
      body.
    - {!Tool_output.decode_from_agent_core} reports [Not_marker]. [Decoded] is already
      demoted; [Invalid_marker] is marker-shaped content that failed to parse
      and is left exactly as-is rather than being stored as a blob, which would
      make a corrupt payload content-addressed and permanent.
    - its atom index is at or past [sent_from], the first atom the caller's
      request sends. A message of an earlier atom is not sent, so it is left
      as it is and never measured, its completed arguments too. A history of
      tens of thousands of messages otherwise spent seconds per request
      measuring results the request cut off. A caller that chooses its window
      after the plan passes 0. Pinned messages are not atoms and are planned
      as before.
    - its atom index is below [demote_before], an atom index into this same
      unmodified message list. The caller owns where that boundary sits and
      owns the consequence: a boundary that moves while the range's front stays
      rewrites a message the provider already holds and costs its prompt cache
      from that message on. For a Keeper that can read markers back, the
      keeper's agent_core assembly passes the turn boundary, so each result
      changes once, on the first request after its turn ended, and a window
      that stays pays its prompt cache from that turn's first result once a
      turn. It passes the refused request's atom count for the one
      resend that answers a size refusal, so every result in the refused
      request leaves as a marker rather than failing the turn (#28845).
    - its result carries at least [min_result_bytes] bytes of text on one
      lane: [content], or with [Some] the longer of [content] and the sum of
      its [Text] blocks. The floor checks the whole result, not each body.
      It is 0 when the argument is omitted, so a result is demoted whenever
      the next bullets allow it. It applies to results only;
      [completed_arguments] are chosen by their own eligibility.
    - [measure_wire_bytes] of the result alone in its message is strictly
      smaller with the placeholder in that body than without it, each body
      measured on top of the bodies already chosen. Providers send different
      bodies of one result, and OpenAI chat, Responses, GLM and Ollama escape
      the blocks twice, so this is a question for the lane's own encoder
      ({!Keeper_model_input_wire_bytes.measurer}): a body the lane does not
      send leaves the measure equal, and a short body can grow into a longer
      marker once escaped twice. [None] keeps the body. Applies to results
      only.
    - the placeholder message measures strictly smaller under
      [measure_message_bytes] than the message does now, so the window's
      count of it never grows. A result's encoded marker runs from about 125
      bytes to 1,154 under one JSON escape and to about 1,730 under two,
      depending on the bytes of its 200-byte preview ({!result_marker_preview}),
      because {!Tool_output.encode_for_agent_core} escapes the preview with
      [%S] before any JSON encoder escapes it again; a fixed floor cannot
      stand in for either. [min_result_bytes] is a floor on what the caller
      wants to trade for a marker, checked in addition to these rules. An
      argument's reference keeps the blob store's preview of up to 4 KiB, and
      the bound arguments of one message are replaced together or not at
      all: a message of one call keeps an argument that preview holds whole,
      and a message of several calls replaces a small argument beside a
      large one.

    [measure_message_bytes] must be the encoder the window will use. The bound
    is obtained by measuring a real placeholder message through it rather than
    by restating the marker's format here.

    When [completed_arguments] is supplied, eligible ToolUse inputs are replaced
    with the existing normalized [_blob] JSON reference, preserving ID, name
    and every other block. Original arguments are stored as [application/json]
    bytes using [Yojson.Safe.to_string]. Existing or invalid normalized
    references are left verbatim. Argument eligibility is independent of the
    ToolResult [demote_before] range. The same per-message encoded-size
    comparison and two-phase materialization apply. Omitting the frozen set
    preserves all arguments. *)

val plan_official_start
  :  ?completed_arguments:completed_arguments
  -> min_result_bytes:int
  -> measure_message_bytes:(Agent_core.Types.message -> int)
  -> demote_before:int
  -> Agent_core.Types.message list
  -> plan_result
(** {!plan} before an official client's capacity cut. Use the memoized
    [Keeper_official_client_context_codec.encoded_length Canonical_source]
    for [measure_message_bytes]. Only this encoding lets the planner rule
    out groups of arguments fully covered by their reference previews.
    Other encoders must use {!plan}. *)

type materialize_outcome =
  { messages : Agent_core.Types.message list
  ; reverted : int
        (** Planned demotions whose blob write failed, so the body stayed in
            its slot. Non-zero means the list is larger than the plan
            measured. The range is a position, not a size, so the same atoms
            go out and the caller reports the failure. *)
  }

type materialized_replay

val capture_materialized :
  pending:pending list -> before:Agent_core.Types.message list ->
  after:Agent_core.Types.message list -> materialized_replay option
(** Capture the actual retained slot replacements, including failed writes
    that kept their original bodies. [None] rejects a changed message/block shape
    or changes outside planned placeholders. Pure; no store retry. *)

val replay_materialized :
  materialized_replay option -> pending:pending list ->
  Agent_core.Types.message list -> Agent_core.Types.message list
(** Apply exactly the captured outcomes to another plan over the same source
    occurrences, guarded by immutable original identity. Missing entries or
    [None] restore original blocks. This lets reasoning comparisons vary only
    arguments, without retrying a failed Result write inside the comparison. *)

type address_memo
(** What {!materialize} has already computed for the bodies of one provider
    attempt: each body's content address and the preview its marker carries.
    Keyed by original message/block position and guarded by physical identity
    of the immutable original block. *)

val create_address_memo : unit -> address_memo
(** One memo per provider attempt and blob store. Repeated requests reuse an
    entry only for the same original block at the same position. A changed
    history or reused tool ID cannot reuse another payload's entry. *)

val materialize
  :  store:Tool_blob_store.t
  -> addresses:address_memo
  -> pending:pending list
  -> Agent_core.Types.message list
  -> materialize_outcome
(** Store the bodies of the demotions still present in [messages] and swap
    their placeholders for real markers. Demotions the cut removed are not
    stored. Between {!plan} and this call, the projection must retain the
    physical identity of surviving content blocks. It may remove messages or
    add unrelated blocks, but must not clone planned placeholders. Existing
    markers are never matched by their text or tool ID alone.

    A body's address is computed once per attempt and reused by every later
    request in it ([addresses]); an address this call has not seen is computed
    through the process CPU pool ({!Tool_blob_store.address}). Only the writes
    run on the calling fiber.

    Both matter because the store skips writing an address it remembers
    writing (the 4,096 most recent in this process), so on a long-lived keeper
    the sha256 over every aged body is most of the cost of this call. The attempt runs 62 to 83 provider requests and
    each one repeated it, and doing it on the calling fiber held the main Eio
    domain for one uninterrupted run of 0.7 to 1.6 seconds (rtev, 2026-09-16).

    A planned block is built again from its original, with a real marker in
    each body whose bytes were written. A body whose write failed keeps its
    original text instead of a marker for bytes that were never persisted,
    and is counted in [reverted]; the result's other bodies keep the markers
    that were written. No write failure raises and none leaves a dangling
    reference. A planned body its original block no longer has raises
    [Invalid_argument]: [plan] read every body from that block. A cancelled fiber still
    propagates [Eio.Cancel.Cancelled], as the addressing awaits the pool.

    On blob lifetime: these blobs have no durable referrer, because the copy
    that carries the marker is never persisted. The body is still verbatim in
    the checkpoint, so a later put of the same bytes can restore a removed
    blob; without a put it stays removed. The first put of an address in a
    server process writes it; later puts of that address skip the write while
    the store remembers it (see {!Tool_blob_store.put}). So a blob removed
    from outside the store is written again by a put that follows a failed
    read of it, and a new process writes each address on its first put. On the
    CLI and ACP lanes that later put may never come. They give
    [Keeper_official_client_host.start_range_projection] an argument
    projection for a Start only. A Resume gives it none, so it plans and writes
    none of these blobs, while the vendor session it resumes can still hold
    the markers its Start sent. A deleting sweep can therefore remove a blob
    that the model may still read, and the server's daily sweep deletes nothing
    ([Server_tool_blob_sweep]). Offline {!Tool_blob_maintenance} deletion runs
    only under the exclusive BasePath process lease, which a running server
    holds, so the server has to be stopped. It chooses what to delete from
    candidate sets rather than file ages, and it counts only the references in
    the durable records its scope reads, to which these markers add none. *)
