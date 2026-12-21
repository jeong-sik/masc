(** Provider-neutral Keeper projection shared by official CLI runtimes.

    This module owns MASC/AGENT_CORE hooks, typed tool execution, and context
    injection. Protocol adapters only translate the resulting tool records to
    their official client's wire format. *)

val config_error : field:string -> string -> Agent_core.Error.t
(** Build the [InvalidConfig] error the official-client adapters report when a
    runtime is misconfigured. Shared so the three adapters name the offending
    field the same way. *)

val internal_error : string -> Agent_core.Error.t
(** Build the [Internal] error for a failure that is neither configuration nor
    provider behaviour. *)

val git_author_environment : Keeper_id.Keeper_name.t -> (string * string) list
(** [GIT_AUTHOR_NAME] and [GIT_COMMITTER_NAME] set to the Keeper's name: the
    entries a sandboxed Keeper command gets
    ({!Exec_ssh_protocol.keeper_git_author_env}), and like those, no email.
    Every adapter puts them in its client's config, and the client's spawn
    sets them over the environment it inherits. A client given
    [native = "full"] runs git in its own shell on the host, outside any
    sandbox, so its commits name the Keeper only through these. *)

type turn_observation
(** The Completion Authority and Goals Awaiting Proof blocks an official turn
    takes out of its context carrier: an event, and a
    Goal phase, that the vendor's persistent System must not keep past the
    turn. Each is delivered as current-turn input on Start and on every
    Resume. *)

type prepared_turn =
  { messages : Agent_core.Types.message list
    (** The turn's messages; the context carrier among them no longer holds
        [turn_observation]. *)
  ; system_prompt : string
  ; start_context : string
    (** Current-turn User observations kept out of the vendor's standing System
        and the canonical history. Each Start adapter must use [start_prompt]. *)
  ; composed_context : Keeper_context_assembly.t option
    (** The issuer snapshot read once after the hook, shared by Start and Resume.
        A stale issued System invalidates the snapshot for both projections.
        It is the issuer re-issued without [turn_observation]'s blocks. *)
  ; turn_observation : turn_observation option
  ; tools : Agent_core.Tool.t list
  ; reasoning_effort : Llm_provider.Reasoning_effort.t option
  }

val start_prompt : prepared_turn -> string -> string
(** Prepend the prepared current-turn User observations to the adapter's Start
    prompt, once. Does not change messages, history, Goal or pending events. *)

(** What an official-client lane can say about one turn's input handoff.

    [Whole_input_transmitted] carries the MASC-prepared messages handed to the
    client integration. It does not prove that the client placed every byte in
    the provider request or model context. Starts hand over the seed history.
    Codex resume behaviour needs its own evidence and is not inferred from the
    Claude Code path. Client-owned native conversation and tool history outside
    the snapshot are not included in this capture. Do not use this receipt to
    compare per-lane model-input byte totals.

    [Held_by_client_session] means that the lane did not retransmit that
    history, as on Antigravity and Claude Code resumes. The current goal and
    the composed per-turn context ({!resume_prompt}) may still be sent. The accumulated client-owned history is not observable
    here, so attributing the local prepared list would count bytes that were
    not sent. This distinction is not the [Start]/[Resume] distinction. *)
type transmitted_model_input =
  | Whole_input_transmitted of Agent_core.Types.message list
  | Held_by_client_session

type terminal_boundary_outcome = Runtime_official_client_tool.terminal_boundary_outcome =
  | Terminal_completed
  | Durable_stimulus_deferred
  | Terminal_failed of
      { failure_class : Tool_result.tool_failure_class
      ; effect_disposition : Tool_result.failure_effect_disposition
      ; detail : Keeper_terminal_effect_detail.t
      }

type host_stop = Runtime_official_client_tool.host_stop =
  | Terminal_tool_boundary of
      { tool_name : string
      ; outcome : terminal_boundary_outcome
      }

type dynamic_tool_result = Runtime_official_client_tool.dynamic_tool_result =
  { success : bool
  ; content : string
  ; content_blocks : Llm_provider.Types.content_block list option
  ; abort_turn : host_stop option
  ; on_response_sent : (unit -> unit) option
  }

type dynamic_tool = Runtime_official_client_tool.dynamic_tool =
  { name : string
  ; description : string
  ; input_schema : Yojson.Safe.t
  ; loading : Runtime_official_client_tool.loading
  ; result_bound : Runtime_official_client_tool.result_bound
  ; execution_mode : Yojson.Safe.t -> Agent_core.Tool_contract.execution_mode
  ; call_effect : Yojson.Safe.t -> Agent_core.Tool.call_effect
  ; call : call_id:string -> Yojson.Safe.t -> dynamic_tool_result
  }

(** What the Keeper tool bundle declares about each projected tool, for the
    official client to carry.

    The bundle decides this once per turn; the official-client lanes only
    carry it onto each {!dynamic_tool}:
    - [loading], from the deferred built-in tools and identity tools. Claude
      Code reads it as [_meta["anthropic/alwaysLoad"]], Codex as
      [deferLoading].
    - [result_bound], from the inline ceiling of the projection each built-in,
      Skill composition or attached-service result crosses. Claude Code reads it as
      [_meta["anthropic/maxResultSizeChars"]]. *)
type loading_plan =
  | All_on_demand
      (** Every projected tool loads on demand and declares no result bound.
          The shape every lane had before the bundle's declaration reached
          it; entry points that do not build a Keeper tool bundle keep it. *)
  | Declared of
      { on_demand : string list
            (** Only these tools load on demand; every other projected tool
                loads upfront. *)
      ; result_bounds : (string * int) list
            (** The byte ceiling of each tool whose result MASC bounds. A tool
                absent here (an attached-service tool) is
                {!Runtime_official_client_tool.Unbounded}. *)
      }

val loading_of_plan : loading_plan -> string -> Runtime_official_client_tool.loading
(** [loading_of_plan plan name] is the loading a tool named [name] gets. *)

val result_bound_of_plan
  :  loading_plan
  -> string
  -> Runtime_official_client_tool.result_bound
(** [result_bound_of_plan plan name] is the result bound a tool named [name]
    declares. *)

(** One pre_tool_use rejection (typed [Block]) recorded during a turn.
    The official-client CLI owns the live conversation; when it
    escalates the reject to a dead turn this record is the only
    surviving copy of the corrective round-trip (masc#28885). *)
type rejected_tool_call =
  { call_id : string
  ; tool_name : string
  ; input : Yojson.Safe.t
  ; detail : string
  }

type raw_trace_stage =
  | Run_start
  | Reasoning_effort
  | Assistant_block
  | Tool_start
  | Tool_finish
  | Native_tool_start
  | Native_tool_finish
  | Context_compaction
  | Arrival_projection
  | Run_finish

val observe_raw_trace
  :  keeper_name:string
  -> stage:raw_trace_stage
  -> (unit -> ('a, Agent_core.Error.t) result)
  -> 'a option
(** Attempt one secondary RAW-trace observation. A typed trace failure is
    logged and counted but cannot replace the authoritative provider, tool, or
    cancellation result. Reserved exceptions from the observation still
    propagate. *)

val start_raw_trace
  :  keeper_name:string
  -> raw_trace:Agent_core.Raw_trace.t option
  -> prompt:string
  -> ?model:string
  -> ?reasoning_effort:string
  -> unit
  -> Agent_core.Raw_trace.active_run option

val finish_raw_error
  :  keeper_name:string
  -> Agent_core.Raw_trace.active_run option
  -> Agent_core.Error.t
  -> unit

val finish_raw_success
  :  keeper_name:string
  -> Agent_core.Raw_trace.active_run option
  -> Runtime_agent.run_result
  -> Runtime_agent.run_result
(** Complete one official-client RAW run. Observation failure cannot replace
    the authoritative runtime result; a trace reference is returned only when
    every assistant block and the terminal record were persisted. *)

val record_raw_native_tool
  :  keeper_name:string
  -> raw_trace_run:Agent_core.Raw_trace.active_run option
  -> phase:[ `Started | `Finished ]
  -> Runtime_native_tools.observation
  -> unit
(** Best-effort durable observation of an official client's built-in tool.
    It is deliberately separate from MASC tool execution and approval rows. *)

val resolve_reasoning_effort :
  enable_thinking:bool option ->
  reasoning_effort:Llm_provider.Reasoning_effort.t option ->
  (Llm_provider.Reasoning_effort.t option, Agent_core.Error.t) result
(** Reconcile provider-neutral thinking control with an explicit
    official-client effort. An absent effort remains absent. A generic
    [enable_thinking] value is rejected rather than translated. *)

val text_and_images_of_blocks :
  media_store:Agent_core.History.media_store ->
  runtime_label:string ->
  field:string ->
  Agent_core.Types.content_block list ->
  (string * Runtime_official_client_tool.image_input list, Agent_core.Error.t) result
(** Project a goal into the prompt text plus its base64 images, in goal order.
    Use this for a transport that carries images alongside the prompt text;
    {!text_of_blocks} is for one that does not, and rejects an image rather
    than dropping it. A [Stored] image is read from [media_store]; [Url] and
    [File_id] sources and every other block kind are rejected. *)

val text_of_blocks :
  runtime_label:string ->
  field:string ->
  Agent_core.Types.content_block list ->
  (string, Agent_core.Error.t) result

val encode_history_message : Agent_core.Types.message -> string
(** Preserve one canonical message on a text-only official-client wire. Every
    role uses the same versioned envelope, so raw user bytes cannot spoof the
    framing layer and typed block payloads, tool identities, structured result
    content, failure provenance, and message metadata remain visible. This is
    the [Canonical_source] text: digests, held-context hashes, resumes and
    byte measures use it, and it holds no tool result's age. *)

val encode_start_message : started_at:float -> Agent_core.Types.message -> string
(** The same message as a new vendor session receives it when seeded at
    [started_at] (Unix seconds): {!encode_history_message} plus the age of a
    recorded tool result at that moment
    ({!Keeper_official_client_context_codec.Session_start}). *)

val invoke_turn_completion_hooks :
  runtime_label:string ->
  keeper_name:string ->
  turn_count:int ->
  hooks:Agent_core.Hooks.hooks ->
  Agent_core.Types.api_response ->
  (unit, Agent_core.Error.t) result
(** Run the Agent Core [after_turn] and [on_stop] lifecycle for a completed
    official-client turn. Host-stop projections use the same hook order as a
    provider-emitted terminal before their durable session is settled. *)

val is_composed_system_context : Agent_core.Types.message -> bool
(** Whether this host composed the message for the provider instruction
    surface: the per-turn context carrier or the Librarian working state.
    Adapters keep such messages out of the canonical history snapshot and
    carry them on a resume ({!resume_prompt}). *)

val history_role_label : Agent_core.Types.role -> string
(** The role line ([SYSTEM:], [USER:], ...) and its newline that an adapter
    writes in front of one encoded message when it carries messages as prompt
    text. *)

val is_carried_on_resume : Agent_core.Types.message -> bool
(** Whether a resume sends this message in front of its prompt: a message
    {!is_composed_system_context} selects, or the historical task reference
    ({!Keeper_official_task_reference.is_reference}). Both change per turn or
    per operation, which the vendor session cannot already hold.

    A resumed Claude Code session sends the system prompt it recorded at its
    first launch, so a per-turn System message reaches a resumed session only
    when it carries one of these markers. A new kind of per-turn System
    context must be tagged with one; an untagged one lands in the system
    prompt file only, which a resume does not read. *)

val is_canonical_source_snapshot_message : Agent_core.Types.message -> bool
(** Whether a message belongs in a [Canonical_source_guard] history digest
    (Antigravity): excludes both per-turn carried context
    ({!is_carried_on_resume}) and uncheckpointed official-client turns bridged
    by {!Keeper_turn_bridge.uncheckpointed_official_turns}. Bridged turns still
    reach fresh Starts in [prepared.messages], while Resumes already witnessed
    their own turns or receive intervening cross-runtime turns through
    {!Keeper_turn_bridge.prepend_resume_handoff}. *)

val standing_system_blocks : Prompt_block_id.t list
(** Standing System observation kinds eligible for snapshot replacement on
    official-client Resume. Shared by Codex and Antigravity. *)

val supported_standing_system_observation :
  Keeper_context_assembly.system_observation -> bool
(** Whether an issued System observation is covered by
    {!standing_system_blocks}. [Goals_awaiting_proof] returns [false]. *)

val standing_system_replacement_notice : string
(** Explicit replacement notice announcing that the accompanying standing
    System observation snapshot supersedes earlier observations of
    {!standing_system_blocks} and that omitted kinds have no current
    observation. *)

type composed_context = Keeper_context_assembly.t

type canonical_system_guard =
  { guard_system_prompt : string
  ; guard_rest : (string * Yojson.Safe.t) list
  ; resume_system_notice : string option
  }

val canonical_system_guard :
  raw_system_prompt:string ->
  static_notes:string list ->
  composed_context:composed_context option ->
  canonical_system_guard
(** Compute the System portion of a [Canonical_source_guard] digest for framed
    official clients (Antigravity). When [composed_context] carries a
    verified [system_prompt] matching [raw_system_prompt] byte-for-byte whose
    observations are all supported by {!supported_standing_system_observation},
    hashes [issued.base_text] joined with [static_notes] under an explicit
    [system_prompt_scope] tag and returns {!standing_system_replacement_notice}
    for Resume. Opaque overrides, missing assemblies, and [Goals_awaiting_proof]
    hash the full [raw_system_prompt] joined with [static_notes] with an empty
    scope tag and no Resume notice. *)

val transmitted_carrier_receipt :
  composed_context -> Keeper_context_assembly.receipt option
(** [transmitted_carrier_receipt issuer] is the receipt of the carrier
    {!prepare_turn} leaves in the messages when it finds [issuer]'s carrier
    there: the carrier without the Completion Authority and Goals Awaiting
    Proof blocks, which go out as current-turn input instead. [None] when
    those were the carrier's only blocks, or [issuer] has no carrier. *)
(** The immutable renderer-issued assembly behind a turn's context carrier.
    Only exact carrier bytes without an existing prefix and with unique block
    identities permit splitting. Otherwise the whole carrier is retained. *)

type resume_delivery =
  { prompt : string
  ; held_context : Keeper_official_client_session_store.held_context list
  ; unchanged_sections : Keeper_context_layers.source list
    (** World State sections the prompt left out because the session holds
        them unchanged, in render order; the prompt names exactly these
        ({!unchanged_sections_notice}). *)
  ; partly_held_sections : Keeper_context_layers.source list
    (** World State sections with rows the prompt sent in part because the
        session holds some of their rows: each goes out as its head, the rows
        the session lacks and its tail, in render order; the prompt names
        exactly these ({!held_rows_notice}). *)
  }

val start_held_context :
  turn_observation:turn_observation option ->
  ?composed_context:composed_context ->
  Agent_core.Types.message list ->
  Keeper_official_client_session_store.held_context list
(** What a start leaves the new vendor session holding: every context
    {!is_carried_on_resume} selects, named and digested as {!resume_prompt}
    names it, except blocks {!Prompt_block_id.resent_when_held} sends every
    time and World State sections
    {!Keeper_context_layers.resend_on_resume} sends every time. The issued
    System Goal observation is also held: a start sends it in the System
    prompt, while a later changed observation must use the Resume prompt. *)

type carried_summary =
  { label : string
  ; bytes : int
  ; sha256_prefix : string
  ; resent_every_resume : bool
  }
(** One carried context as a log line names it: what composed it, the bytes a
    resume renders for it, the first 12 hex digits of its digest, and whether
    its block is sent on every resume. *)

val carried_summaries :
  turn_observation:turn_observation option ->
  ?composed_context:composed_context ->
  Agent_core.Types.message list ->
  carried_summary list
(** The contexts {!resume_prompt} selects, in order, summarized for logging.
    A lane without a held set compares the digests across turns to see which
    contexts it resends unchanged. *)

val resume_prompt :
  goal:string ->
  held:Keeper_official_client_session_store.held_context list ->
  turn_observation:turn_observation option ->
  ?composed_context:composed_context ->
  ?system_observations_in_developer:Keeper_context_assembly.system_observation list ->
  Agent_core.Types.message list ->
  resume_delivery
(** The user prompt a lane sends when it resumes a vendor session that already
    holds the conversation and the system prompt it recorded at its first
    launch, and what that session holds once the prompt is delivered.
    [system_observations_in_developer] names exact current issued observations
    carried by a separate Developer packet. They are excluded from this User
    packet without claiming they were already held. The adapter must obtain
    that packet's ACK before turn/start and separately settle its receipts.

    The messages {!is_carried_on_resume} selects are carried contexts: the
    historical task reference, the Librarian working state, and the context
    carrier -- one carried context per typed block when [composed_context]
    proves its exact text contains only uniquely named blocks and separators,
    the whole carrier otherwise. [composed_context.system_prompt] supplies
    separately carried Goal and
    Completion Authority observations. The latter retains [Sent_every_resume].
    Each observation uses its own logical block.
    The Goal is a carried [Active_goals]
    context. An official session holds its first System prompt until native
    compaction, so a changed/new Goal is sent as a separate encoded User
    observation. It is not
    an extra-context carrier and never joins its blocks. A carried
    context goes out only when [held] does not already name it with the same
    digest, or when its block is {!Prompt_block_id.resent_when_held}. A
    resumed vendor session stores every prompt as history, so re-sending an
    unchanged context each turn grew it by one copy per turn. What goes out is
    rendered, in order, each behind its {!history_role_label}, in front of
    [goal] and separated from it by a blank line; blocks sent together form
    one carrier. Everything else in [messages] is left out: the vendor
    session holds it. With nothing to send the prompt is [goal] exactly.

    The [Dynamic_context] block is compared one World State section at a time
    when [composed_context] kept the renderer's partition of its exact text
    ({!Keeper_context_assembly.dynamic_context_sections}); otherwise it is one
    carried context like any block. It is left out only when the session holds
    every section it can leave out and it has none that is sent on every
    resume ({!Keeper_context_layers.resend_on_resume}). Otherwise it goes out
    with the sections that changed, the ones sent on every resume and its
    frame; each section the session holds unchanged is left out, and one
    System message after the carrier names those ({!unchanged_sections_notice},
    [unchanged_sections]). A section with rows
    ({!Keeper_context_layers.Head_and_rows}) is compared row by row: when the
    rows the session holds, in the order it was sent them, end with the rows
    this window starts with -- the window moved on and no row it holds was
    written again -- it goes out as its head, the rows after that run and its
    tail, and one more System message names it ({!held_rows_notice},
    [partly_held_sections]). Otherwise it goes out whole, so the session
    never holds two versions of one row. A line that does not render sends every
    section whole.

    [held_context] is [held] updated with every carried context this turn
    composed, whether sent or already held. Composed World State sections
    replace every section the session held before, and they and the whole
    [Dynamic_context] block or the whole carrier replace each other, so the
    set names only the latest copy of each. A claim that does not resume an
    acknowledged settlement reads [[]]
    ({!Keeper_official_client_session_store.held_context_for_resume}), and a
    lane that saw the client compact settles holding nothing, so after either
    every section goes out again. Antigravity passes [[]] and so
    sends every carried context; it refuses a task reference before it
    composes, so on that lane the selection is the composed context alone. *)

val unchanged_sections_notice :
  Keeper_context_layers.source list -> (string, string) result
(** The line {!resume_prompt} sends in place of the named World State sections
    ([keeper.world.frame.unchanged_sections]). *)

val held_rows_notice :
  Keeper_context_layers.source list -> (string, string) result
(** The line {!resume_prompt} sends after World State sections it sent in part,
    saying their earlier rows are still current in the session
    ([keeper.world.frame.held_rows_sections]). *)

val measure_message_bytes : Agent_core.Types.message -> int
(** Bytes one message occupies in the canonical MASC encoding
    ({!encode_history_message}), which is what the range this module composes
    is reported in. *)

(** What opens a range when the Memory writer's read end does not: the four
    starts a lane takes on its own, the same four {!carried_start_front}
    names when no working state goes. *)
type range_opener =
  | Opened_at_seed of Keeper_carried_front.source  (** {!Carried_seed}. *)
  | Opened_at_lane_cut  (** {!Lane_cut}. *)
  | Opened_at_turn_start  (** {!Turn_start}. *)
  | Opened_on_newest_atom of { reason : string }  (** {!Turn_start_unknown}. *)

(** Who named the front of a start seed. *)
type carried_start_front =
  | Carried_seed of Keeper_carried_front.source
      (** The seed: the newest completed turn record on this history,
          whichever runtime measured it, or the narrowest range an unfinished
          turn reached. *)
  | Lane_cut
      (** The lane's own cut, passed as [own_first_atom], sits at or past the
          seed's position. *)
  | Turn_start
      (** No seed held and the lane cut nothing later, so the range starts
          where the last completed turn on this history ended: this turn's
          own atoms (RFC keeper-context-window-in-tokens §13.4). *)
  | Turn_start_unknown of { reason : string }
      (** No seed, no lane cut, and the turn start could not be read
          ({!Keeper_carried_front.Turn_boundary_unknown}): the range opened
          on the newest atom alone. *)
  | Past_refused_start of { refused_first_atom : int }
      (** This runtime refused the range that opened at [refused_first_atom]
          and no response was observed since. The range opens strictly after
          it: at this turn's boundary when that is later, else on the newest
          atom alone. With no later atom the range stays at the refused start
          (RFC-librarian-lifecycle §4.10). No working state is
          carried; the atoms between a Librarian point and the range wait for
          the Librarian. *)
  | Covered_with_working_state of { end_atom : int }
      (** The Memory writer read this history through [end_atom] and
          committed what the keeper was in the middle of. The range starts
          there and carries that working state in place of the atoms before
          it. [first_atom] is that position clamped to the newest atom, so a
          range the writer read to the end still carries the turn it
          answers; the two differ only then. *)
  | Covered of { end_atom : int }
      (** The Memory writer read this history through [end_atom] and no
          working state goes: the range starts there and nothing is carried
          for the atoms before it, which are in the keeper's memory
          ([Keeper_carried_front.Covered] on the Agent Core lane).
          [first_atom] is that position clamped to the newest atom. *)
  | Past_librarian_point of { end_atom : int; opened_at : range_opener }
      (** The Memory writer read this history through [end_atom] and
          committed a working state, but [opened_at] sits past that point:
          the seed that holds, or the lane's own cut (with the turn start
          when that is later still). The range starts where [opened_at] puts
          it, and the working state goes in front of it, as the Agent Core
          lane carries it ahead of
          {!Keeper_turn_driver_try_provider.Past_librarian_point}
          (RFC-librarian-lifecycle §4.10, rules 2-4). The atoms between
          [end_atom] and the range are in neither; the Librarian reads them
          next. *)

type carried_start =
  { messages : Agent_core.Types.message list
        (** The carried range: the atoms from [first_atom], the pinned
            messages in place, and the preamble when the range opens on a
            non-[User] message. *)
  ; projection : Runtime_model_input_tail_window.projection
  ; history_atom_count : int
  ; first_atom : int
  ; transmitted_bytes : int
  ; front : carried_start_front
  ; accepted_front : Keeper_carried_front.seed option
      (** A validated response-observed seed at or past the lane's own cut.
          Retained when the writer's read end wins so its accepted empty range
          remains distinguishable from a nonempty range cut down to zero. *)
  }

val project_source :
  Keeper_history_projection.t option -> Keeper_history_projection.t
(** Apply the caller's explicit source projection, preserving its errors.
    Without one the messages go as they are. *)

val carried_start_front_to_string : carried_start_front -> string

(** What a lane reports for the range it sends: the front, the range's bytes,
    and where the request starts in the history
    ({!Runtime_model_input_tail_window.sends_from}). *)
type carried_front_observer =
  carried_start_front -> transmitted_bytes:int -> sends_from:int -> unit

val warn_if_sent_on_unknown_start : keeper_name:string -> carried_start_front -> unit
(** {!Keeper_carried_front.warn_range_opens_on_newest_atom} when the range a
    lane sent opened on an unknown turn start. Called where the lane reports
    the front it sent, so a Claude Code resume, which sends no range, says
    nothing; composing a range logs nothing. *)

val carried_start_range
  :  keeper_name:string
  -> runtime_id:string
  -> carried_front_seed:Keeper_carried_front.seed_reader option
  -> librarian_front:Keeper_turn_driver_try_provider.continuity
  -> own_first_atom:int
  -> turn_start:Keeper_carried_front.turn_start
  -> Agent_core.Types.message list
  -> carried_start
(** Where an official client's start seed begins
    (RFC keeper-context-window-in-tokens §10.4).

    The front is a position in the keeper's checkpoint history and this lane
    cuts from that same history, so a range an Agent Core turn measured names
    the same atoms here, and a lane walking to this candidate starts where the
    last completed turn ended instead of at the oldest atom.

    These lanes hold no ledger — it is written from the usage of a request
    this process composed, and an official client composes its own — so the
    caller's seed is the whole answer. Without one the range starts at
    [turn_start], the end of the last completed turn on this history, where
    the Agent Core path starts when no ledger answers either (RFC
    keeper-context-window-in-tokens §13.4); a history with no completed turn
    has [turn_start] 0.

    [librarian_front] is the turn's continuity, read once for every lane
    ({!Keeper_turn_driver_try_provider.read_keeper_continuity}): the writer's
    read end with its working state, the read end alone, or none. That read
    end opens the range when it is at or past the seed that holds, or the
    lane's own cut when no seed holds, so a writer that read less than the
    last request carried never moves the range back. [turn_start] is not
    weighed against it: it is where a request with no read end begins, so a
    read end behind it still names atoms nothing else carries, and they go
    out. A read end alone carries nothing for the atoms before it.

    A working state goes in front of the range, as extra system context,
    whether its read end opens the range ([Covered_with_working_state]) or
    the seed or the lane cut opens it past that read end
    ([Past_librarian_point]): it covers the atoms before the read end, and a
    range that opens past the read end holds none of them
    (RFC-librarian-lifecycle §4.10, rule 4). A range that opens past a
    refused start ([Past_refused_start]) carries none: the refused-start
    rules of §4.10 do not name a working state for that range.
    The working state's bytes are pinned, so a
    lane that cuts the range to a capacity has to be ready for a
    composition that does not fit it ({!compose_librarian_range}).

    [own_first_atom] is the front the lane already chose for its own reason
    (Claude Code and Codex cut their seed to the capacity a typed overflow
    narrowed the turn to). A seed at or past that cut decides, even when it is
    older than [turn_start]: the range the last answered request carried is
    this lane's continuity. Without a seed the range starts at the later of
    the lane's cut and [turn_start]; a lane with no cut of its own passes 0. A
    seed whose index this history does not open with the seed's message is
    dropped and reported, and the range starts over as with no seed. *)

(** {1 One window, one decision} *)

type windowed_range =
  { carried : carried_start
  ; sent : Agent_core.Types.message list  (** What goes out after the lane's window. *)
  ; atoms_kept : int  (** How many of the range's durable atoms are in [sent]. *)
  }

val carried_atoms : carried_start -> int
(** The durable atoms a range carries, before any window. *)

val read_seed_once
  :  Keeper_carried_front.seed_reader option
  -> Keeper_carried_front.seed_reader option
(** The same seed read, taken at most once, for a lane that composes a range
    more than once in a turn ({!compose_librarian_range}). Sequential use on
    one fiber only. *)

val windowed_projection : windowed_range -> Runtime_model_input_tail_window.projection
(** The window reading counted against the whole history, for
    {!Runtime_model_input_tail_window.observe}: the front it names is an atom
    a later seed can reopen, or the witnessed end of an omitted history. *)

val compose_librarian_range
  :  keeper_name:string
  -> runtime_id:string
  -> compose:(Keeper_turn_driver_try_provider.continuity -> (windowed_range, Agent_core.Error.t) result)
  -> Keeper_turn_driver_try_provider.continuity
  -> (windowed_range, Agent_core.Error.t) result
(** Compose and window the range from the turn's read end, with [compose]
    doing both the way the lane does them.

    A working state goes out only where it displaces none of the atoms after
    the range it leads. A read end with a working state is composed with it
    first, and kept when the window left every atom of the range. A witnessed
    accepted empty range may keep a fitting summary: the current goal travels
    separately, and no prior conversation atom has to be restored. Otherwise
    the same read end is composed alone, without its working state, and the
    working state goes only when the window kept at
    least the newest atom and as many atoms with it as without it. When it
    stays out, the request goes with the position alone, a WARN names the
    reason and the first atom sent, and
    [masc_keeper_librarian_working_state_not_carried_total] counts it -- the turn is not
    refused, because that band is usually a Librarian that has not caught up
    yet. A composition the position alone cannot carry is refused with its
    own error. A read end without a working state, and no read end, are
    composed once, as given. *)

type argument_source
(** One official attempt's frozen raw completed authority and address memo:
    the raw seed and completed-turn boundary that decide which tool-call
    arguments and finished-turn results a Start sends by reference. It never
    authorizes changing a remote client-held conversation. *)

val create_argument_source :
  base_path:string -> keeper_name:string ->
  seed:Agent_core.Types.message list option ->
  replay_prefix:Keeper_replay_prefix.projection ->
  turn_start:Keeper_carried_front.turn_start -> argument_source option
(** [None] for a missing raw seed, empty base path, or unknown/empty
    completed boundary. Creation performs no blob I/O or occurrence binding.
    The replay authority covers history only: official clients transmit the
    current goal separately, so its input obligation is not part of this
    binding. Both exact history prefix guards remain in force. *)

type argument_projection

val argument_projection :
  argument_source -> tools:Agent_core.Tool.t list ->
  history_prefix:Agent_core.Types.message list -> argument_projection option
(** Bind the actual prepared tool surface and caller-owned pinned prefix for a
    Start/reseed. [None] when that surface cannot recover canonical references
    or the prefix contains a conversation atom. The caller passes only the
    exact context it prepended, before its append-only hooks. A Resume must
    omit this projection; it transmits no MASC history. No I/O is performed. *)

val start_range_projection :
  input_source:Keeper_request_source.t ->
  ?argument_projection:argument_projection ->
  capacity_bytes:int ->
  unbounded_capacity_bytes:int ->
  reserved_bytes:int ->
  ?on_model_input_window_observation:(Runtime_model_input_tail_window.window_observation -> unit) ->
  ?carried_front_seed:Keeper_carried_front.seed_reader ->
  ?librarian_front:Keeper_turn_driver_try_provider.continuity ->
  ?on_carried_front:carried_front_observer ->
  turn_start:Keeper_carried_front.turn_start ->
  first_message:int ->
  base_path:string ->
  keeper_name:string ->
  runtime_id:string ->
  finish:Keeper_history_projection.t ->
  Agent_core.Types.message list ->
  (Agent_core.Types.message list, Agent_core.Error.t) result
(** Capacity-first Start projection shared by Codex, Claude Code, Antigravity
    and ACP. The
    zero-history floor stays empty and its front is {!Lane_cut}; otherwise
    the latest of the capacity, seed, Librarian, and turn-start fronts is
    composed. [on_carried_front] gets the front once, with the range's bytes
    and where the request starts in the history
    ({!Runtime_model_input_tail_window.sends_from}).
    Without [librarian_front] the turn has no read end.

    [first_message] is the message number of the list's first unpinned
    message: 0 for a whole history, the base for a checkpoint tail
    ({!Runtime_model_input_tail_window.openings_from}).

    [finish] is the rest of the lane's input: its rollover anchor, its
    overflow step and its source projection. It runs on the selected range,
    and its result is what this function returns. [on_model_input_window_observation]
    and [on_carried_front] are called only after [finish] returns [Ok], so a
    refused input publishes no range. Both keep the range's durable-history
    coordinates: what [finish] appends, such as a Gate replay reference,
    never becomes a front. A [Sessionless] input is [finish] alone.

    A [Keeper_history] input measures its messages with
    {!measure_message_bytes} through the table of the Keeper registered under
    [base_path] and [keeper_name] ({!Keeper_registry.message_sizes}), so a
    message an earlier projection of that Keeper measured is not encoded
    again. A Keeper the registry does not hold measures every message.

    With [argument_projection], verified closed raw-seed arguments and
    finished-turn tool results are planned before measuring capacity. A result
    can be planned only when its atom is below the completed-turn boundary and
    its text is at least
    {!Keeper_turn_driver_try_provider.aged_result_min_bytes} bytes, the floor
    the Agent Core request uses; {!Keeper_model_input_demotion.plan} then
    plans it only where its marker makes the message smaller. The current
    turn's results stay verbatim. The boundary was verified on the turn's
    admitted history, whose atoms are the raw seed's: admission adds only Tool
    results, which open no atom. When the raw seed does not bind
    ({!Keeper_model_input_demotion.bind_completed_arguments}), arguments and
    results both stay verbatim. A Resume passes no projection
    ({!argument_projection}). The seed check, digests and observation still
    use the original source and atom coordinates. Summary
    selection is pure with respect to blobs; only retained slots are
    materialized once. Actual success/failure outcomes are replayed, every
    unmaterialized slot is restored, and the full range/summary decision is
    repeated without I/O. *)

type framed_delivery =
  | Framed_start of { started_at : float }
      (** A new vendor session, seeded at [started_at] (Unix seconds). *)
  | Framed_resume

val framed_prompt_for_turn :
  ?composed_context:composed_context ->
  ?resume_system_notice:string ->
  held:Keeper_official_client_session_store.held_context list ->
  delivery:framed_delivery ->
  goal:string ->
  prepared_turn ->
  (string, Agent_core.Error.t) result
(** Input for clients whose Start has no separate System channel. A Start
    carries the shared Antigravity frame's System label, history encoded with
    {!encode_start_message} and current Goal in order, prefixed once by
    {!start_prompt}. A Resume uses
    {!resume_prompt} with the exact held/composed context supplied by its lane,
    prefixed by [resume_system_notice] when supplied to declare standing System
    observation snapshot supersession.
    Protocol/session handling and any historical-task input stay with the lane.
    @raise Invalid_argument when a required frame-label asset is missing. *)

val prepare_turn :
  runtime_label:string ->
  keeper_name:string ->
  turn_count:int ->
  system_prompt:string ->
  tools:Agent_core.Tool.t list ->
  initial_messages:Agent_core.Types.message list ->
  model_input_projection:
    (tools:Agent_core.Tool.t list -> Keeper_history_projection.t) option ->
  hooks:Agent_core.Hooks.hooks option ->
  composed_context:(unit -> composed_context option) option ->
  configured_reasoning_effort:Llm_provider.Reasoning_effort.t option ->
  (prepared_turn, Agent_core.Error.t) result
(** [configured_reasoning_effort] seeds the turn params the
    [before_turn_params] hook receives, so a hook can still override it.

    [model_input_projection] receives the actual hook-resolved tool surface.
    In particular [tool_choice=None_] supplies an empty surface; an unsupported
    forced tool choice is refused before the projection can store references.

    The system prompt is refused when it trims to nothing, after a hook's
    [system_prompt_override] has been applied, as
    [InvalidConfig { field = "system_prompt" }]. Every official client runs
    its own built-in instructions when masc names none, with masc's tool
    surface still attached, so a blank composition is a configuration defect
    named here once rather than in each lane (#33165). [composed_context] is
    read after the hook publishes its assembly. When the selected System
    bytes are that exact issued carrier, its underlying [base_text] must also
    be nonblank: a Goal observation does not supply Keeper instructions. A
    stale assembly cannot substitute for a different selected override. The
    issuer is read once and retained in [prepared_turn.composed_context]. For
    an exact issued System, only Completion Authority moves to [start_context]
    as a User observation; Goal remains in [system_prompt]. A missing or stale
    issuer leaves the selected System unchanged and cannot attest a new User
    observation. Ordinary HTTP assembly is unaffected.

    The hook's [extra_system_context] is appended as a raw [System] message
    carrying [origin = System_context]. Official
    adapters must keep that message on their provider instruction surface; it
    is not an Agent Core synthetic User carrier. The Librarian working state
    is a second [System] message on the same surface, tagged
    {!Runtime_model_input_tail_window.working_state_metadata}; adapters select
    both with {!is_composed_system_context}.

    The seed carries the projected history as-is. Nothing is cut here: the
    provider owns its context window and reports exceeding it as a typed
    terminal, which the shrink sequence in
    {!Keeper_context_overflow.retry}
    consumes to retry with less. A second ceiling applied before that one
    measured wire bytes instead of tokens and dropped the oldest atoms with no
    copy kept. *)

val project_turn_history :
  runtime_label:string ->
  model_input_projection:
    (tools:Agent_core.Tool.t list -> Keeper_history_projection.t) option ->
  prepared_turn ->
  (prepared_turn, Agent_core.Error.t) result
(** A client that checks admission after the hooks can call {!prepare_turn}
    with [model_input_projection:None], then apply its projection here once
    admitted. The projection sees the same resolved tools and messages,
    without invoking the hooks again. [None] leaves the turn unchanged. *)

type arrived_stimuli_source =
  | Arrived_stimuli_disabled
      (** Do not read Keeper arrived stimuli. Used for
          {!Keeper_request_source.Sessionless} turns, which read no Keeper
          readership metadata or inbound stimulus queue (a completion review
          runs under a disposable scratch root), and for prevalidation. *)
  | Arrived_stimuli_from_workspace
      (** Read pending queue rows through {!Keeper_arrived_stimuli_reader.read}
          for [base_path] and [keeper_name] when [base_path] is present. *)
  | Arrived_stimuli_reader of
      (unit -> (Keeper_event_queue_state.pending_selection list, string) result)
      (** Use an explicit reader instead of resolving [base_path]. *)

val arrived_stimuli_of_input_source : Keeper_request_source.t -> arrived_stimuli_source
(** Map {!Keeper_request_source.Sessionless} to
    {!Arrived_stimuli_disabled} and {!Keeper_request_source.Keeper_history} to
    {!Arrived_stimuli_from_workspace}. *)

val tool_result_origin : Keeper_continuation_channel.t option -> Keeper_continuation_channel.t
(** The [origin] a result of this turn's tools is retained with: the turn's
    [continuation_channel], or an [unrouted] value that says the turn had none. *)

val dynamic_tools :
  result_scope:Eio.Switch.t option ->
  ?base_path:string ->
  continuation_channel:Keeper_continuation_channel.t option ->
  arrived_stimuli:arrived_stimuli_source ->
  content_transport:Runtime_official_client_tool.content_transport ->
  accepts_image_input:bool ->
  tool_approval:Agent_core.Hooks.tool_approval_callback option ->
  runtime_label:string ->
  keeper_name:string ->
  turn_count:int ->
  tools:Agent_core.Tool.t list ->
  loading_plan:loading_plan ->
  hooks:Agent_core.Hooks.hooks ->
  event_bus:Agent_core.Event_bus.t option ->
  context_injector:Agent_core.Hooks.context_injector option ->
  context:Agent_core.Context.t option ->
  terminal_effect_state:(unit -> Keeper_tools_agent_core.terminal_effect_state) ->
  terminal_error:string option ref ->
  pre_tool_rejects:rejected_tool_call list ref ->
  ?on_tool_boundary:(tool_name:string -> (host_stop option, Agent_core.Error.t) result) ->
  ?on_result_handoff:
    (invocation:Agent_core.Tool_contract.Invocation.t -> content:string -> unit) ->
  raw_trace_run:Agent_core.Raw_trace.active_run option ->
  unit ->
  (dynamic_tool list * Keeper_client_tool_outbox.host_producer option, Agent_core.Error.t) result
(** Project Agent Core tools onto one official-client turn.

    [Some result_scope] is the real runtime's enclosing switch. Its producers
    stay live until that switch drains, so their results do not wake or enter a
    concurrent consumer before then. [None] is for prevalidation
    or a standalone projection; every real runtime passes its actual switch.
    This scope does not acknowledge results or permit tool replay.

    [accepts_image_input] is the runtime's answer to "may a tool result carry an
    image", read from {!Runtime_agent.runtime_accepts_image_input} so it is the
    same composition dispatch applies to a turn's own media. When it is [false]
    an image-bearing result becomes a delivery error before settlement, rather
    than a payload the provider rejects after the tool has already run.

    [on_tool_boundary ~tool_name] receives the actual settled tool name after tool
    settlement and result observers, including when
    exact terminal evidence already stops the turn. Its errors are recorded in
    [terminal_error] and close the host loop without inventing a checkpoint.
    An existing terminal result takes priority over a callback stop.
    With [base_path], every original result is durably retained under its
    host producer identity before post-execution hooks and context injection.
    The returned producer is [Some] exactly when tools and [base_path] exist;
    it freezes physical response writes at the client's terminal boundary.
    The result's [on_response_sent] marks only an unchanged original response.
    A block of arrived rows appended after it (below) leaves the original a
    prefix of the written response, so the marker still runs.
    Retention failure records [terminal_error] and a typed terminal failure,
    so the runtime cannot settle it as successful consumption. Without
    [base_path] no producer or durable result is created. Prevalidation omits
    [base_path].

    [arrived_stimuli] controls whether pending Keeper queue rows are projected
    onto settled tool results. {!Arrived_stimuli_from_workspace} reads them
    through {!Keeper_arrived_stimuli_reader.read} of [base_path] and
    [keeper_name], the reader the Agent Core post-tool round uses, so both
    previews withhold the Board rows the Keeper cannot read now.
    {!Arrived_stimuli_disabled} omits arrived-row projection altogether so
    {!Keeper_request_source.Sessionless} turns do not resolve their root through
    {!Workspace.default_config} or read nonexistent Keeper readership
    metadata. {!Arrived_stimuli_reader}
    supplies a caller-owned reader directly. Required rather than optional so
    every official-client lane chooses explicitly from its
    {!Keeper_request_source.t}. The
    official client runs its own model loop and asks MASC for nothing between
    rounds, so the rows that reached the queue after this projection was built
    ({!Keeper_arrived_stimuli}) go out after the text of the next tool result,
    once each, and stay queued. The block is the last step on a settled result:
    a result that ends the turn, and one that the block would take past the
    tool's [Bounded_bytes] ceiling, go out without it and the rows wait for the
    next result. A block that is appended is also recorded as the RAW trace
    hook [arrived_stimuli_projection], naming each listed row by its queue
    entry number and arrival time. A queue or readership metadata that cannot
    be read costs the result nothing: it goes out as it was.

    [tool_approval] settles a [pre_tool_use] hook that answers
    [ElicitToolApproval], exactly as it does on AGENT_CORE's own tool loop --
    both paths go through
    {!Agent_core.Agent_tool_pre_execution_gate.settle}. Without it such a
    decision is rejected rather than admitted, so a caller that does not
    supply one is no more permissive than before.

    Required rather than optional so a new runtime lane cannot inherit [None]
    by saying nothing. Silence is how one lane came to offer a decision the
    other refused. Repeated tool names, inputs or receipts do not establish
    lack of external progress and never synthesize [abort_turn]. *)

val persist_pre_tool_rejects :
  keeper_name:string ->
  session_dir:string ->
  session_id:string ->
  rejected_tool_call list ->
  (int, string) result
(** Append a dead turn's reject round-trips to the canonical checkpoint
    so the next turn's replay carries the corrective text (masc#28885:
    every escalated turn lost its correction and the model resent the
    same broken call). Each reject becomes the pair a surviving turn
    already persists — an assistant [ToolUse] block answered by a
    tool-role [ToolResult] with the deterministic validation failure —
    appended in call order. Returns how many rejects were persisted; an
    empty list and a missing checkpoint (no replay exists to correct)
    are both [Ok 0]. Callers flush only on a failed turn: a surviving
    turn's round-trips reach the checkpoint through the next turn's
    history, and appending them here too would duplicate them. *)

val with_run_lifecycle_events :
  event_bus:Agent_core.Event_bus.t option ->
  keeper_name:string ->
  (unit -> (Runtime_agent.run_result, Agent_core.Error.t) result) ->
  (Runtime_agent.run_result, Agent_core.Error.t) result
(** Publish the same typed start and terminal lifecycle owned by Agent Core.
    Official clients own their internal model loop, so this host boundary is
    the single MASC owner for those events. *)

val host_stop_result :
  keeper_name:string ->
  ?keeper_turn_id:int ->
  runtime_id:string ->
  model:string ->
  session_id:string ->
  turn_id:string ->
  provider_turn_ordinal:int ->
  turns_used:int ->
  latency_ms:int option ->
  request_context:Runtime_observation.request_context option ->
  host_stop ->
  (Runtime_agent.run_result, Agent_core.Error.t) result
(** Build the provider-neutral checkpoint terminal after an official-client
    adapter stops its vendor-owned loop. The external client session is the
    durable continuation owner, so no Agent Core checkpoint is synthesized.
    [provider_turn_ordinal] comes from that adapter's claimed turn, the same
    identity sent to its completion hook; [turns_used] remains an independent
    client count and is never used to derive the ordinal.

    The turn's spend is not observed: no adapter has a terminal usage frame
    after a host stop, so the response carries no usage and the scope is
    unavailable. [request_context] is the context the newest request
    occupied when the adapter saw one (Claude Code's assistant frames).

    Non-failed stops carry a one-attempt runtime observation (masc#31312)
    with its terminal log attributed to [keeper_name] and the optional MASC
    turn number [keeper_turn_id]. [turn_id] identifies the vendor response.
    The vendor loop did run to reach this boundary, and a [None] observation
    here made every host-stopped turn classify as [Runtime_not_observed],
    which the operator disposition surfaced as "unmapped_runtime_state". *)



val admit_native_posture :
  posture:Runtime_native_tools.posture ->
  approval_mode:Keeper_tool_approval_mode.mode ->
  none_supported:bool ->
  client_label:string ->
  (unit, string) result
(** Pure native-posture admission rule. [Native_none] is refused when the
    client cannot disable its built-in tools. [Native_full] is refused
    unless the keeper's approval stance is [Yolo]: built-in calls run inside
    the vendor process and never reach [ElicitToolApproval], so full native
    effects are admitted only where every MASC call would also run unasked.
    This is the typed predicate only — see {!resolve_native_posture} for
    what a refusal does to the turn. *)

val resolve_native_posture :
  posture_source:Runtime_native_tools.posture_source ->
  base_path:string ->
  keeper_name:string ->
  client_label:string ->
  default:Runtime_native_tools.posture ->
  none_supported:bool ->
  (Runtime_native_tools.posture, Agent_core.Error.t) result
(** The two sources of a posture are handled exhaustively.
    [Program_defined posture]: the program that created the keeper stated
    the posture; no [keepers/<name>.toml] is read (there is none — the
    task-completion reviewer runs in a fresh root it owns), and a stated
    posture is never degraded: failed admission is a config error.
    [Declared_on_disk]: read the keeper's declared posture from its profile
    TOML under [base_path], take [default] when the profile declares no
    [keeper.tools.native], then apply {!admit_native_posture} against the
    keeper's current approval stance. A profile that fails to load — a
    keeper nothing declares included (audit F386) — is a config error, not
    a silent default.
    An admission refusal does not fail this call: the posture degrades to
    the safest weaker one ([full] -> [read]; [none] -> [read] where the
    client cannot disable built-ins) and the downgrade is published as a
    typed event ([masc.keeper.native_posture_degraded]) — the turn keeps
    running, the record says what was declared and why it was not honored.

    Reporting cadence differs by branch (#30408 review): the [full] ->
    [read] degradation is turn state (the approval mode lives in process
    memory and can flip), so it emits one event per affected turn. The
    [none]-on-a-client-without-a-disable-switch case is a static
    profile-vs-assignment contradiction, so it emits once per process per
    (keeper, client) pair at the first offending resolution and then goes
    quiet until a resolution honors the declaration (which re-arms the
    gate). The effective posture returned is unchanged in both branches.
    The approval stance is in-memory by design; after a restart that means
    a [full] keeper runs degraded-to-[read] turns, each one recorded,
    until an operator re-arms [Yolo].

    The posture that results is then judged against the accounts of the
    process ({!Runtime_account_access.authorize_native}). A refusal is a
    config error of [keeper.tools.native]: a turn ends before it claims its
    session, and the effective tool surface reports the reason. *)

val workspace_requires_native_none : keeper_name:string -> bool
(** Whether the published process access and workspace account layout refuse
    native reads for [keeper_name]. Returns [false] when access is still
    unpublished or admits {!Runtime_native_tools.Native_read}; returns [true]
    when native reads are refused because other homes or person homes remain,
    or their presence cannot be read. *)

val profile_allows_native_none_fallback : base_path:string -> keeper_name:string -> bool
(** Whether [keeper_name]'s profile TOML under [base_path] leaves
    [keeper.tools.native] unset or explicitly declares ["none"]. Returns
    [false] for explicit ["read"]/["full"] and for profile load errors (so
    undeclared-keeper and explicit-posture refusals continue to surface). *)
