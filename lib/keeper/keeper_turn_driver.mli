(** Keeper_turn_driver — MASC named-runtime execution entry points.

    Public API for running AGENT_CORE agents through MASC-managed named runtime
    profiles ([run_named]), with optional MASC tool bridging variants.

    The facade intentionally exposes only the logical keeper entry points and
    typed MASC/AGENT_CORE error helpers. Provider/model-shaped AGENT_CORE runner helpers stay
    behind lower-level boundary modules.

    Owns one Keeper turn over the MASC runtime boundary. *)

(** {1 MASC/AGENT_CORE structured errors}

    Re-exported from {!Keeper_internal_error}. The manifest aliases keep the
    facade's public types identical to the internal-error SSOT instead of
    copying fresh nominal types into this interface. *)

(* [struct include ... end] strengthens every type to an alias of the SSOT's,
   which is what the hand-written [with type] list did one type at a time. It
   is written this way because [fenced_cause] and [masc_internal_error] are
   one recursive group: a [with type] on either member sees the
   other as the copy this include made, so the manifest is refused. *)
include module type of struct
  include Keeper_internal_error
end

(** {1 Turn pipeline records} *)

(** {1 Named runtime execution} *)

type output_contract = Provider_default | Tool_verdict
(** [Tool_verdict] leaves final prose unconstrained: API response_format is
    cleared and official clients use their ordinary tool-call channel. It does
    not suppress arbitrary provider transforms or validate tool arguments; the
    caller owns the typed verdict protocol. *)


(** The order {!resumed_runtime_lane} fixed for the walk that resumes a hint,
    head first. A hint a walk recorded, or one restored from disk, is
    [Not_resumed]. *)
type resumed_order =
  | Not_resumed
  | Resumed of
      { head : string
      ; rest : string list
      }

(** Where the next walk of a failed turn starts. A walk that cannot retry the
    turn's input on its next candidate records the candidates of the chain it
    had not tried ([next_runtime_id], then [later_runtime_ids]) and the runtime
    whose failure ended it. The next turn walks {!resumed_runtime_lane} of it,
    not the suffix alone; [resumed] holds that walk's order once it is fixed,
    and it is not part of the hint. *)
type deferred_runtime_lane = private
  { assignment_id : string
  ; failed_runtime_id : string
  ; next_runtime_id : string
  ; later_runtime_ids : string list
  ; failure : Agent_core.Error.t
  ; resumed : resumed_order
  ; stated_paths : Runtime_candidate_standing.stated_path list
    (** Model paths of a zero-call walk which can be released by a
        newer report. Restored hints have no in-process observations. *)
  }

(** What a candidate of the walk that resumes a hint is to the chain of turns
    the hint belongs to. [Untried]: the hint names it, so no turn of the chain
    attempted it (for a chat operation resumed on the path it failed on, the
    hint names that path). [Retry_of_tried]: a lane candidate the hint does not
    name. [Failed_last]: the runtime whose failure recorded the hint. Every
    candidate of a walk that resumes no hint is [Untried]. *)
type resumed_member =
  | Untried
  | Retry_of_tried
  | Failed_last

(** The request a candidate composed last in one walk attempt, counted as the
    carried range line counts it: the [measure_message_bytes] sum of the
    carried messages, system prompt and tools left out (RFC-0521 §4.3). An
    official client sends its own request and a candidate refused before its
    projection ran composed none: both are [Not_composed]. *)
type composed_request =
  | Composed of { transmitted_bytes : int }
  | Scope_probe_only
      (** Only the scope check reached the provider. No native turn began. *)
  | Not_composed

(** The bytes, or ["not_composed"]. *)
val composed_request_to_string : composed_request -> string

(** The candidate error a runtime walk returned as the lane's error, with the
    candidate that produced it. [origin_runtime_id] can differ from the
    candidate the walk ended on: on an exhausted lane a typed context overflow
    observed on an earlier candidate outranks a later recoverable error, and
    the lane returns that overflow. A wait learned during a later check
    also retains the last transmitted attempt as the failure owner. Reported through
    [on_runtime_lane_terminal_error] on every walk that returns a candidate's
    error; a lane with no candidates returns its own error and reports
    nothing. *)
type lane_terminal_error =
  { origin_runtime_id : string
  ; origin_attempt : int
  ; lane_error : Agent_core.Error.t
  ; failure_release_at : float option
    (** Absolute expiry of this response, including a local fallback
        when the provider gave no date. Only the route establishes who
        stated the time. *)
  ; checkpoint_after : Agent_core.Checkpoint.t option
  ; last_composed_request : composed_request
    (** What [origin_attempt] composed last, read when that attempt ended. *)
  ; held : Keeper_runtime_walk_evidence.held list
    (** The candidates the walk ended without calling, each inside the time
        its provider stated (RFC-provider-path-rest 6.1, K5), in walk order.
        They follow the last candidate the walk called, which is
        [origin_runtime_id] unless an earlier context overflow or a wait
        learned after transmission preserved an earlier failure. Empty when the walk ended for another reason. *)
  ; stated_paths : Runtime_candidate_standing.stated_path list
  ; checked_waits : Keeper_runtime_walk_evidence.held list
    (** The walk learned these provider waits while checking candidates
        without sending the turn. In check order, separately from uncalled
        candidates and independent of whether this input can be deferred. *)
  }

val deferred_runtime_ids : deferred_runtime_lane -> string list
(** The suffix the lane names: [next_runtime_id], then [later_runtime_ids]. *)

(** Where a chat operation's turn started, which says what the operation can
    go back to when the turn fails before it saves anything.
    - [From_admitted_input]: the turn ran the operation's admitted input.
      [on_input_restart] answers whether a stalled turn runs that input again;
      [false] leaves the failure as it is.
    - [From_runtime_retry]: the turn resumed a runtime retry whose checkpoint
      {!Keeper_direct_runtime_continuation.load} checked against the
      operation's original input and effects and saved as the session's
      current checkpoint. A request that was not sent changes nothing in that
      checkpoint, so the operation waits on it again.
    - [From_other_continuation]: the turn resumed a native session, a Gate
      approval or an official checkpoint continuation. Neither way back
      applies. *)
type operation_start =
  | From_admitted_input of { on_input_restart : unit -> bool }
  | From_runtime_retry
  | From_other_continuation

(** How the lane that dispatched a turn continues after the turn fails.
    - [Resume_operation_checkpoint]: the chat lane. The named operation resumes
      from its latest saved checkpoint, so tool results it saved are not run
      again. It carries the operation because only a lane that has one can
      resume: the heartbeat lane runs no chat operation, and a cycle that
      resumed a path this way would never end. The driver reports the
      operation when it defers one to the path it failed on. A turn that saved
      a checkpoint resumes from it. A turn that saved none goes back to where
      it started: a stalled turn from [From_admitted_input] runs the input
      again, and a turn from [From_runtime_retry] whose request was not sent
      waits on the checkpoint it resumed.
    - [Restart_cycle]: the heartbeat lane. The next cycle is a new turn. *)
type failure_continuation =
  | Resume_operation_checkpoint of
      { operation_id : Keeper_operation_id.t
      ; start : operation_start
      }
  | Restart_cycle

(** Where a lane walk hands the suffix a failed turn defers to, and how that
    lane continues. A walk without one defers nothing. *)
type runtime_retry_deferral =
  { continuation : failure_continuation
  ; on_deferred : deferred_runtime_lane -> unit
  }
val resumed_runtime_lane :
  ?keeper_name:string ->
  spill:Runtime.spill ->
  now:float ->
  deferred_runtime_lane ->
  deferred_runtime_lane
(** The hint with the order of the walk that resumes it fixed in [resumed]:
    its [Untried] candidates, then the [Retry_of_tried] ones in the order the
    assignment's current lane walks them (rotated for [keeper_name] on a
    [spread_by_keeper] lane, followed by the spare candidates
    {!Runtime.lane_walk} admits for [spill]), then the [Failed_last] runtime,
    all ordered by
    the quota and backpressure demotion that orders the rest of every walk.
    The hint fields are kept as they are. When an operator Keeper's
    assignment resolves, only candidates still in that walk can run.
    Call once before building
    pre-dispatch execution so prompt shaping and dispatch consume the same
    selected runtime. Resuming a resumed lane orders its hint again. *)

val resumed_walk_ids : deferred_runtime_lane -> string list
(** The candidates the walk that resumes the hint dispatches, head first: the
    order {!resumed_runtime_lane} fixed, or, before that, the same candidates
    without the demotion. *)

val resumed_head : deferred_runtime_lane -> string
(** The head of {!resumed_walk_ids}: the runtime a turn resuming the hint
    dispatches first and shapes its request for. *)

(** Who set the time a path's rest ends. [Stated_by_provider]: a usable
    Retry-After, or a quota reset the provider stated in a refusal or a usage
    read. [Bounded_by_masc]: a rest the provider gave no end, which MASC ends
    at its throttle floor or hard-quota fallback cap. *)
type release_basis =
  | Stated_by_provider
  | Bounded_by_masc

val release_basis_to_wire : release_basis -> string
(** ["stated_by_provider"] or ["bounded_by_masc"], the spelling the roster
    row and the next-request forecast send. *)

val release_basis_of_wire : string -> release_basis option
(** The inverse of {!release_basis_to_wire}, read through the same
    spellings; [None] for any other string. *)

val walk_rest_serving_wire : string
(** The [status] the roster row's [runtime_path_rest] gives a
    {!Walk_head_serving} walk. The server writes it and the TUI reads it. *)

val walk_rest_resting_wire : string
(** The [status] the roster row's [runtime_path_rest] gives a
    {!Walk_waits_until} walk. The server writes it and the TUI reads it. *)

(** Whether one runtime path is resting at a given instant
    (RFC-provider-path-rest §3.3). Read from the 429 candidate observation and
    the quota window; a failed attempt is no rest. At
    [release_at] the walk order moves the path ahead of the paths still told
    to rest; a failed attempt the path also holds keeps it behind the paths
    with no evidence. [release_basis] is who set the latest rest on the path,
    the one [release_at] reads. An id the runtime table cannot resolve is
    serving. *)
type path_rest =
  | Path_serving
  | Path_resting of
      { release_at : float
      ; release_basis : release_basis
      }

val path_rest : now:float -> string -> path_rest

(** What a walk dispatches first. [Walk_head_serving]: the head in walk order
    is not resting and takes the input. [Walk_waits_until]: the head rests; the
    wait ends at the head's release, or at an earlier release of a later path,
    which the walk order promotes at that moment. [resting_runtime_id] owns
    that release and [release_basis] is who set it on that path. *)
type walk_rest =
  | Walk_head_serving of { runtime_id : string }
  | Walk_waits_until of
      { release_at : float
      ; release_basis : release_basis
      ; resting_runtime_id : string
      }

(** Who a walk runs for.
    [Fleet_keeper_turn turn]: a fleet Keeper's turn. It comes back every
    cycle, so a failure it sees names the Keeper as the recorder
    ({!Runtime_candidate_backpressure.keeper_recorder}). An official CLI
    starts for it only on an account the access authorizes for that Keeper's
    turn ({!Runtime_account_access.Operator_keeper_turn}).
    [One_shot_walk]: a walk no cycle repeats, such as a completion review. It
    records no failed-attempt mark (timeout, 5xx, 529, network): a mark naming it
    would have no one to retry it, and would hold the candidate behind for
    every Keeper until something else dispatched it and got an answer. Its
    429 and 402 evidence is recorded as any walk's. An answer it receives
    still clears the candidate's evidence, whoever recorded it. An official CLI
    starts for it as an operator call ({!Runtime_account_access.Operator_call}). *)
type fleet_turn = { keeper_name : string  (** The Keeper, which is the name of its TOML. *) }

type person_turn =
  { owner : Authz_types.User_id.t
  ; keeper_id : Authz_types.Keeper_id.t
  ; engine_name : string
  ; channel : Authz_types.Channel.t
  ; stored_scope : Authz_types.Authorization_scope.t
  ; pat : Authz_types.Pat_binding.t
  }

(** A person's Keeper turn that a Slack guest of its owner opened (RFC
    a-slack-guest-speaks-in-the-keepers-chat-queue §3.4). It is that
    Keeper's turn as {!Person_keeper_turn} is, but for three things: it asks
    for its accounts as {!Runtime_account_access.Guest_turn}, which runs only
    on the owner's own Runtime; a reading it makes on no Runtime asks the
    same way; and its principal is nobody, whatever the guest's link. *)
type person_guest_turn =
  { owner : Authz_types.User_id.t
  ; keeper_id : Authz_types.Keeper_id.t
  ; engine_name : string
  }

(** The Keeper a guest walk borrows its persona and its Runtime from.
    [Person_host]: a person's Keeper, by its owner, its id and the engine
    name it runs as. [Operator_host]: a Keeper of the operator, by the name
    of its TOML. *)
type guest_host =
  | Person_host of
      { owner : Authz_types.User_id.t
      ; keeper_id : Authz_types.Keeper_id.t
      ; engine_name : string
      }
  | Operator_host of { keeper_name : string }

type fork_owner
(** Constructed only inside [run_fork]. A caller cannot pass a fork owner
    to [run_named] with an existing agent, checkpoint or continuation. *)

(** The walk [walk_id] that the patch [patch_id] declares, run once with the
    persona, lane and accounts of the operator Keeper [host]. Made only inside
    {!run_patch_walk}, so the tools a patch walk carries are always the
    closures of its declaration. *)
type patch_walk_owner = private
  { patch_id : string
  ; walk_id : Patchbay_first_class.slug
  ; host : string
  }

(** [Guest_walk host]: a walk that answers a Slack guest of [host]. It is no
    turn of [host]: like [One_shot_walk] it records no failed-attempt mark,
    while its 429 and 402 evidence is recorded as any walk's. It asks for its
    accounts as [host], never by the name the walk runs under: a person's
    Keeper as {!Runtime_account_access.Guest_turn}, which runs only on the
    owner's own Runtime, and an operator's Keeper as
    {!Runtime_account_access.Operator_keeper_turn}. It starts with no tools:
    {!run_named} empties both [tools] and [agent_core_tools] for it, so the
    tools an operator gives the guests of its Keeper (RFC guest walk §3.7)
    must change that gate for [Operator_host]. {!run_named} refuses it on any
    input but [Keeper_request_source.Sessionless Slack_guest], and refuses
    that input to every other owner. *)
type walk_owner =
  | Fleet_keeper_turn of fleet_turn
  | Person_keeper_turn of person_turn
  | Person_keeper_guest_turn of person_guest_turn
  | Fork_walk of fork_owner
      (** A sessionless computation of a registered operator Keeper.
          The assignment and account belong to this Keeper. The request
          runs under its own name and base with all tools disabled. *)
  | Patch_walk of patch_walk_owner
      (** A sessionless walk a patch cable runs (RFC
          a-patch-cable-runs-a-named-keeper-walk §3.4). Like [Fork_walk] it
          asks for its accounts as its host's turn, keeps to the host's own
          assignment, records no failed-attempt mark and runs with
          [Native_none]. Unlike it, {!run_named} keeps the [tools] and
          [agent_core_tools] it is given: the lookup closures of the walk's
          declaration. {!run_named} refuses it on any input but
          [Keeper_request_source.Sessionless Patch_walk], and refuses that
          input to every other owner. *)
  | Guest_walk of guest_host
  | One_shot_walk

(** Whether the walk goes on into [\[runtime\].spare]: an operator Keeper's own
    turn does; a person's Keeper turn, a guest walk (whoever hosts it) and a
    one-shot walk keep to their assignment. *)
val spill_of_walk_owner : walk_owner -> Runtime.spill

val delivers_masc_tools : walk_owner -> Keeper_masc_tools.t -> bool
(** Whether {!run_named} hands this walk the tools it was given, which were
    built for that set. A person's Keeper turn gets them only when the set is
    [Board_reads] and the request's scope has [read_state]. A turn that a
    guest of its owner opened has no scope and gets none. *)

val account_refused : Runtime_account_access.refusal -> Agent_core.Error.t
(** Converts an account authorization refusal to the non-rotating driver error. *)

(** Whose walk orders the lane.
    [Fresh_walk_by recorder]: a fleet Keeper's turn without a deferred
    suffix. A failed attempt that Keeper recorded does not demote its
    candidate, so its next cycle dispatches the first such candidate again
    (normally the head) and the answer renews or clears the mark; without this
    the fallback kept answering and the head never came back until restart
    (#38174). Failed attempts other Keepers recorded still demote.
    [Every_mark_demotes]: a failed turn's deferred suffix, a rotation inside a
    walk, a guest walk, or a one-shot walk. Every failed attempt demotes. *)
type walk_start = Runtime_candidate_standing.walk_start =
  | Fresh_walk_by of Runtime_candidate_backpressure.recorder
  | Every_mark_demotes

(** The rest of the walk a turn resuming a deferred suffix dispatches
    ({!resumed_runtime_lane}). A resting suffix path does not hold the turn
    while a lane candidate that was not told to rest can take it. *)
val deferred_lane_rest :
  ?keeper_name:string -> spill:Runtime.spill -> now:float -> deferred_runtime_lane -> walk_rest

(** The candidates a fresh walk of an assignment dispatches, in [order]: the
    lane [declared] (cyclically rotated per Keeper when the lane declares
    [order = "spread_by_keeper"]), with the spare candidates
    {!Runtime.lane_walk} admits for the walk's [spill] after the lane's in
    both, then quota and backpressure demotion, which
    moves a resting or exhausted candidate behind its siblings and excludes
    none. Nothing else reorders it: a success leaves no preference behind, so
    the cycle after a failover starts from that Keeper's entry candidate again.
    The walk may still replace the head for an input modality it cannot take.
    A turn that failed and deferred its input walks {!resumed_walk_ids}
    instead. The suffix it deferred only says where that walk starts: the
    candidates after the one that failed, or, for a chat operation with no
    untried candidate left when it failed after saving tool results, that
    candidate again. The walk goes on through the rest of the lane, the
    runtime that failed placed after the others (demotion still orders all of
    them), so the walk's last candidate is the end of the lane rather than the
    end of the suffix. A resumed walk that stops before the end of the lane
    defers only the [Untried] candidates it did not reach, and nothing when it
    reached none of them, so each suffix of a chain of deferred turns names
    fewer candidates than the one before and the chain ends. *)
type walk_order =
  { lane_id : string
  ; declared : string list
  ; order : string list
  }

(** Why a fresh walk would not dispatch the assignment at all, as
    [run_named] refuses it. *)
type assignment_refusal =
  | Assignment_missing  (** The id names no configured lane or runtime. *)
  | Catalog_unavailable of Runtime.missing_catalog_model
      (** The configured identity has no capability catalog entry. *)

val assignment_refusal_to_string : assignment_refusal -> string

val rate_limit_rest_sec : retry_after:float option -> float
(** The Keeper retry interval after a rate refusal. The path itself
    becomes callable at a shorter provider deadline. *)

val assignment_walk_order :
  now:float ->
  walk:walk_start ->
  spill:Runtime.spill ->
  string ->
  (walk_order, assignment_refusal) result

val first_request_head :
  now:float -> walk:walk_start -> spill:Runtime.spill ->
  model_choice:Keeper_model_choice.t option -> string -> string option
(** The expected first candidate for prompt reuse. A missing or stale route
    provides no basis. Admission is rechecked when the turn actually runs. *)

(** The next path or release for this resolved lane, with the same rotation
    and quota ordering as {!assignment_walk_rest}. An empty lane gives [None]. *)
val resolved_lane_walk_rest :
  ?keeper_name:string -> spill:Runtime.spill -> now:float -> Runtime_lane.t -> walk_rest option

(** A fresh walk of an assignment, ordered as a turn without a deferred suffix
    orders it: {!assignment_walk_order}'s head and its rest. When [keeper_name]
    is supplied, a [spread_by_keeper] lane rotates to that Keeper's entry
    candidate before checking rest. With [Operator_keeper_spill] the spare
    candidates {!Runtime.lane_walk} admits follow the lane's, as they do in
    the turn's walk. *)
val assignment_walk_rest :
  ?keeper_name:string -> spill:Runtime.spill -> now:float -> string -> walk_rest

val assignment_next_dated_release : now:float -> spill:Runtime.spill -> string -> float option
(** The earliest time after [now] at which a rest on the assignment's fresh
    walk ends, if any. {!assignment_walk_rest} can change at that time with no
    write. *)

(** The next dispatch after a failed turn (RFC-provider-path-rest §3.1),
    shared by the heartbeat cycle and the chat lane's deferred retry.
    A deferred suffix dispatches now when the head of its resumed walk
    serves, else waits as {!deferred_lane_rest} says.
    Without a suffix a multi-candidate assignment uses its fresh walk's rest:
    a serving head returns [None] (ordinary cadence), while a resting head
    waits for that walk's release. A walk of one candidate, with no spare
    candidate joined, or an unresolved assignment also retains the failed
    response's own rest. When available,
    [failure_release_at] is its original deadline. An elapsed response
    gives a zero-duration wait unless the path still rests. Every other failure without a
    suffix reads its fresh walk's rest the same way, without a rest of its
    own: [None] while the head serves. An effect fence ends a turn as
    [Exhausted_visible_alive] even when its attempt was refused for a
    provider-stated quota, and the walk still holds that path's rest. *)
type wait_basis =
  | Failure_response
  | Observed_path_rest
  | Retry_floor of
      { candidate : Runtime_candidate_backpressure.candidate
      ; noted_at : float
      ; floor : float
      }
  | Stated_walk_wait of Runtime_candidate_standing.stated_path list
(** Whether a wait has only the failed response as evidence, a path rest
    observed while choosing the next dispatch, or a walk whose every candidate
    was inside a provider-stated wait so no provider call was made
    (RFC-provider-path-rest §6.1, K3). [Observed_path_rest] can be invalidated
    by another execution succeeding before sleep starts. [Retry_floor]
    additionally distinguishes a shorter hint expiring from a successful
    recovery. [Failure_response] breaks sleep only on a dispatch edit.
    [Stated_walk_wait] also rechecks the captured paths. It never
    consults a serving sibling outside the original narrowed walk. *)

type next_dispatch =
  | Dispatch_now of { runtime_id : string }
  | Wait_until of
      { release_at : float
      ; waiting_on : string
      ; basis : wait_basis
      }

val next_dispatch_after_failure :
  ?stated_paths:Runtime_candidate_standing.stated_path list ->
  ?keeper_name:string ->
  ?failure_release_at:float ->
  spill:Runtime.spill ->
  now:float ->
  route:Keeper_runtime_failure_route.route ->
  assignment_id:string ->
  deferred_runtime_lane option ->
  next_dispatch option

(** A Keeper resting on a provider's own dated quota refusal: no dispatch
    until [release_at], and [waiting_on] names the runtime or assignment whose
    release that is. [basis] is the wait's evidence, as in
    {!next_dispatch}. *)
type provider_rest =
  { release_at : float
  ; waiting_on : string
  ; basis : wait_basis
  }

val stated_walk_rest :
  ?stated_paths:Runtime_candidate_standing.stated_path list ->
  now:float ->
  waiting_on:string ->
  release_at:float ->
  deferred_runtime_lane option ->
  provider_rest
(** The release of a walk that made no provider call. A report during
    finalization can change the releasing path. An already released walk
    names that path with [release_at = now] for turn accounting. *)

val provider_rest_of_failure :
  ?stated_paths:Runtime_candidate_standing.stated_path list ->
  ?failure_release_at:float ->
  spill:Runtime.spill ->
  now:float ->
  route:Keeper_runtime_failure_route.route ->
  assignment_id:string ->
  deferred_runtime_lane option ->
  provider_rest option
(** [Some] when the failed turn's route is
    [Wait_for_stated_release { release_at; waiting_on }] (RFC-provider-path-rest
    §6.1, K3: returns that release directly with basis [Stated_walk_wait]
    while [now < release_at] without re-reading the wider assignment walk, and
    [None] once [release_at] has elapsed), or when the route is
    [Retry_after_observed { retry_class = Hard_quota; retry_after }] with a
    usable [retry_after]
    ({!Keeper_runtime_failure_route.usable_retry_after}), and
    {!next_dispatch_after_failure} waits. The rest carries that wait.

    [None] for a quota refusal with no stated time (an account out of
    credit needs an operator), for every other retry class, rotation and
    terminal class, and when the next dispatch does not wait. [Rate_limited]
    is [None] too: a throttle that keeps stating a short wait would rest the
    Keeper forever with no failure on record (#31958). An attempt that
    attempted a tool effect, or could not observe one, is fenced and routes
    as [Exhausted_visible_alive], so it is [None]. *)

val seat_contention_rest_of_failure :
  now:float ->
  error:Agent_core.Error.t ->
  assignment_id:string ->
  deferred_runtime_lane option ->
  provider_rest option
(** Non-fault contention backoff for autonomous keepalive when the lane
    exhausted its final candidate solely on {!Keeper_provider_refusal.Account_busy}
    after bounded FIFO admission timed out (and no deferred lane suffix
    remains). Returns [Some] short bounded {!provider_rest} so healthy Keepers
    sharing one person seat back off cleanly without incrementing crash streaks. *)

val equal_deferred_runtime_lane :
  deferred_runtime_lane -> deferred_runtime_lane -> bool

val restore_deferred_runtime_lane :
  assignment_id:string ->
  failed_runtime_id:string ->
  next_runtime_id:string ->
  later_runtime_ids:string list ->
  failure:Agent_core.Error.t ->
  deferred_runtime_lane
(** Rebuild a lane suffix from the strict durable checkpoint owned by MASC.
    Runtime ids remain frozen; no current runtime-table lookup or compatibility
    fallback occurs at this boundary. *)

type named_run_result =
  { run_result : Runtime_agent.run_result
  ; official_client_settlement : Keeper_official_client_session_store.t option
  ; selected_runtime_id : string
  ; selected_max_context : int
  ; checkpoint_owner : Runtime_execution.checkpoint_owner
  ; lane_attempt_index : int
    (** Position of the winning candidate in this turn's lane walk
        ([attempt_runtime_candidates]'s [idx], 0-based). 0 means the turn
        settled on the first candidate; a later index means the lane
        rotated past one or more failed candidates before landing here.
        This is the truth source for the execution receipt's
        [runtime_fallback_applied] / [runtime_outcome]. *)
  }

type runtime_attempt =
  { routing_run_id : string
  ; runtime_id : string
  ; lane_attempt_index : int
  ; checkpoint_owner : Runtime_execution.checkpoint_owner
  ; supports_request_only_context : bool
  ; retains_outside_in_history : bool
  ; tool_result_inline_ceiling_bytes : int
  ; tool_surface_enabled : bool
  ; usage_report : Runtime_execution.usage_report
  }
(** Exact materialized candidate selected immediately before dispatch.
    [routing_run_id] identifies one lane walk, including reentry into the same
    Keeper turn. Together with [lane_attempt_index] it joins raw response usage
    to routed/completed/failed manifest rows. Lane
    assignment ids and later runtime-table lookups are not attempt authority.
    [tool_surface_enabled] reflects the selected runtime's tool capability,
    including Claude Code's model-level tools suppression. Hooks intersect
    this with their current tool names before advertising retrieval. *)

(** [raw_trace] must be passed explicitly. Keeper turns supply their prepared
    sink; [None] records a deliberate untraced dispatch, including sink failure.
    [on_request_observation] enables canonical journals for outer native calls
    without a direct-operation binding. Such calls require the application
    execution runtime, filesystem and a valid [keeper_name]. Journal setup or
    locator publication failure aborts before provider effects; readback failure
    is explicit evidence rather than synthesized wire settings. An official
    client sends its provider requests itself, so its call is observed as
    [No_durable_scope] with or without a direct-operation binding.
    [on_request_execution_ready] confirms native ownership after locator
    publication and official-session ownership after admission, before provider
    effects. Its typed reference distinguishes these capabilities. A
    direct-native binding cannot be replaced by this owner callback.
    [on_request_wire_observation] reports the Agent Core lane's final
    successful projection together with the serialization observation. The
    messages are serializer input, not provider-specific wire bytes or proof
    of delivery. [None] means no matching projection was observed.

    [on_reply_request] reports the exact native request whose response the
    host accepted as a completion. It uses that invocation's journal and does
    not run for a cached or unobserved response. Reply delivery is settled
    separately by the caller.

    This is not a nested Agent-call entry point. *)
val run_named :
  ?continuation_channel:Keeper_continuation_channel.t ->
  runtime_id:string ->
  ?keeper_name:string ->
  walk_owner:walk_owner ->
  ?pre_tool_rejects:Keeper_official_client_host.rejected_tool_call list ref ->
  base_path:string ->
  media_store:Agent_core.History.media_store ->
  ?media_readers:Keeper_media_reading.source_readers ->
  goal:string ->
  ?goal_blocks:Agent_core.Types.content_block list ->
  ?goal_metadata:Agent_core.Types.metadata ->
  input_source:Keeper_request_source.t ->
  ?keeper_turn_ref:Ids.Turn_ref.t ->
  system_prompt:string ->
  ?masc_tools:Keeper_masc_tools.t ->
  ?tools:Agent_core.Tool.t list ->
  ?loading_plan:Keeper_official_client_host.loading_plan ->
  agent_core_tools:Agent_core.Tool.t list ->
  ?project_for_runtime:Keeper_tools_agent_core.model_tool_projection ->
  (* Keeper bundles supply this per-candidate projection. Its captured image
      admission also governs the execution hook and official-client host. *)
  ?tool_requirement:Keeper_required_tools.t ->
  ?required_native_posture:Runtime_native_tools.posture ->
  ?initial_messages:Agent_core.Types.message list ->
  ?history_front:Keeper_turn_history.front ->
  (* Where [initial_messages]' first message stands in the stored history:
     message 0, the default, for a whole history, a checkpoint tail's base
     for a tail. Its message number names the atoms the turn counts, and a
     compaction producer reads the messages before it to commit over the
     whole history. *)
  ?argument_demotion_seed:Agent_core.Types.message list ->
  (* Raw pre-admission history; native continuations supply their retained
     initial seed. Absence leaves ToolUse inputs verbatim. *)
  ?this_turn_opening:Keeper_turn_driver_try_provider.this_turn_opening ->
  (* Whether the turn log's open [Opened] came before this turn's input, so
     its baseline is where the turn began (rules 7 and 8 of RFC
     librarian-lifecycle §4.10; {!Keeper_run_prompt.this_turn_opening}).
     A caller that does not say gets [Opened_after_its_input]: no start is
     read, and rule 8 has nothing to resend from. *)
  ?model_input_projection:Keeper_history_projection.t ->
  ?temperature:float ->
  ?accept:(Agent_core.Types.api_response -> bool) ->
  ?hooks:Agent_core.Hooks.hooks ->
  ?approval_gate:Keeper_tool_approval_gate.t ->
  raw_trace:Agent_core.Raw_trace.t option ->
  ?live_stream_consumer:bool ->
  (* Whether [on_event] delivers user-visible text deltas to a live consumer
     (e.g. SSE/TUI chat stream). Defaults to [Option.is_some on_event]. When
     true, emitting any non-empty user-visible text delta fences same-turn
     failover so a backup candidate cannot splice a duplicate reply onto
     already-streamed tokens. *)
  ?on_event:(Agent_core.Types.sse_event -> unit) ->
  ?on_yield:(unit -> unit) ->
  ?on_resume:(unit -> unit) ->
  ?agent_ref:Agent_core.Agent.t option ref ->
  ?checkpoint_sidecar:Yojson.Safe.t ->
  ?cache_system_prompt:bool ->
  ?checkpoint_sink:Agent_core.Agent.checkpoint_sink ->
  ?saved_tool_boundary_is_current:(turn:int -> bool) ->
  ?context_injector:Agent_core.Hooks.context_injector ->
  ?context:Agent_core.Context.t ->
  ?terminal_effect_state:(unit -> Keeper_tools_agent_core.terminal_effect_state) ->
  ?enable_thinking:bool ->
  ?cooperative_yield_probe:Runtime_agent.cooperative_yield_probe ->
  ?agent_core_checkpoint:Agent_core.Checkpoint.t ->
  ?native_binding:Keeper_direct_native_continuation.binding ->
  ?continue_from_checkpoint:bool ->
  ?trace_link:string * string ->
  ?event_bus:Agent_core.Event_bus.t ->
  ?on_runtime_observation:(Runtime_observation.runtime_observation -> unit) ->
  ?on_request_wire_observation:
    (runtime_id:string ->
     body_bytes:int ->
     serialized:Llm_provider.Request_wire_observer.observation option ->
     projected_messages:Agent_core.Types.message list option ->
     unit) ->
  ?on_reply_request:
    (runtime_id:string ->
     attempt:int ->
     node_id:string ->
     provider_turn:int ->
     wire:Llm_provider.Request_wire_observer.observation ->
     unit) ->
  ?on_request_attribution:
    (runtime_id:string ->
     tools:Agent_core.Tool.t list ->
     transmitted:Keeper_official_client_host.transmitted_model_input ->
     unit) ->
  ?official_client_continuation:Keeper_semantic_execution.official_client_checkpoint ->
  (* The retained client must belong to the walk. Only that client can
     resume its vendor session, even if the assignment has spares. *)
  (* Admit the retained checkpoint after guidance and before native session/call
     entry. Fallback candidates may invoke it again; consumption is idempotent. *)
  ?on_checkpoint_prepared:(unit -> (unit,Agent_core.Error.t) result) ->
  ?official_task_reference:Keeper_official_task_reference.t ->
  ?direct_scope:Keeper_execution_scope_id.t ->
  (* The chat execution this run serves: its retained receipts, and those no
     execution owns, are the ones the run may carry. A run that serves none
     (autonomous, verifier, metric hook) carries only receipts no execution
     owns. *)
  ?official_client_composed_context:
    (unit -> Keeper_official_client_host.composed_context option) ->
  ?on_official_client_tool_boundary:
    (tool_name:string -> (Keeper_official_client_host.host_stop option, Agent_core.Error.t) result) ->
  ?on_child_content_observation:
    (attempt:Runtime_native_tasks.attempt -> Keeper_claude_task_binding.child_observation -> unit) ->
  (* Actual sealed Child decision, with frozen materialized dispatch. It is
     independent of root stream scope, current input or active native blocks. *)
  ?on_native_task_observation:
    (attempt:Runtime_native_tasks.attempt -> Keeper_claude_task_binding.bound -> unit) ->
  ?on_provider_retry:
    (attempt:Runtime_native_tasks.attempt -> Runtime_claude_api_retry.t -> unit) ->
  (* Session-owned Claude API retry with the original dispatched runtime
     attempt, independent of tools and model content. *)
  (* Frozen materialized dispatch and original input/native ownership. This
     callback is independent of active tool blocks and root stream scopes. *)
  ?on_native_tool_progress:
    (block_index:int -> tool_call_id:string option -> Runtime_native_tools.progress -> unit) ->
  ?on_native_tool_completion:
    (block_index:int -> tool_call_id:string option -> Runtime_native_tools.completion -> unit) ->
  ?on_tool_execution:
    (block_index:int -> tool_call_id:string -> execution_id:Ids.Execution_id.t -> unit) ->
  ?on_official_client_result_handoff:
    (runtime_id:string ->
     invocation:Agent_core.Tool_contract.Invocation.t ->
     content:string ->
       unit) ->
  ?on_official_client_native_action:
    (runtime_id:string -> official_turn:int ->
     identity:Runtime_native_tools.action_identity -> tool_name:string -> unit) ->
  ?on_official_client_usage_report:
    (Keeper_client_usage_report.t -> unit) ->
  ?on_model_input_window_observation:
    (measurement:Turn_record.model_input_measurement
     -> Runtime_model_input_tail_window.window_observation
     -> unit) ->
  ?on_response_observed_model_input:
    (Turn_record.response_observed_model_input -> unit) ->
  ?on_refused_model_input:(Turn_record.refused_model_input -> unit) ->
  ?carried_front_seed:Keeper_carried_front.seed_reader ->
  ?runtime_manifest_context:Keeper_runtime_manifest.turn_context ->
  ?runtime_manifest_append:(Keeper_runtime_manifest.t -> unit) ->
  ?model_choice:Keeper_model_choice.t ->
  ?deferred_runtime_lane:deferred_runtime_lane ->
  ?on_memory_capacity_refusal:Keeper_memory_delivery_reprojection.t ->
  ?fork_history:Keeper_request_tool_access.fork_history ->
  ?on_runtime_attempt:(runtime_attempt -> unit) ->
  ?on_request_observation:(Request_observation.t -> unit) ->
  ?on_request_execution_ready:(runtime_id:string -> execution:Types_core.verifier_execution_reference -> (unit, string) result) ->
  ?runtime_retry_deferral:runtime_retry_deferral ->
  ?checkpoint_progress:
    Keeper_checkpoint_progress.t ->
  ?attempt_continuation:
    (dispatch:Keeper_attempt_dispatch.t -> Agent_core.Error.t -> Runtime_attempt_dispatch.continuation) ->
  ?on_runtime_attempt_error:
    (runtime_id:string ->
    attempt:int ->
    dispatch:Keeper_attempt_dispatch.t ->
    Agent_core.Error.t ->
    unit) ->
  ?on_runtime_lane_terminal_error:(lane_terminal_error -> unit) ->
  ?on_deferred_runtime_consumed:(unit -> unit) ->
  ?output_contract:output_contract ->
  ?provider_config_transform:
    (Llm_provider.Provider_config.t ->
    (Llm_provider.Provider_config.t, Agent_core.Error.t) result) ->
  ?sw:Eio.Switch.t ->
  ?net:Eio_context.eio_net ->
  unit ->
  (named_run_result, Agent_core.Error.t) result
(** Run a single [Agent.run] call with MASC-driven runtime model fallback.
    Keeper-history requests deliver retained original tool results after the
    final model-input projection. Agent Core acknowledges the exact snapshot
    only after an accepted, newly observed completed response and a successful
    caller-owned assistant checkpoint save. With no checkpoint sink the
    results stay retained. Sessionless requests (a completion review, a Slack
    guest walk) do not consume them.
    MASC drives the runtime FSM directly: resolves runtime providers,
    resolves each candidate's model temperature before trying it with AGENT_CORE, and
    asks [Runtime_attempt_fsm.should_try_next] on failure.
    The runtime loop runs inside a capacity-managed queue permit.

    [attempt_continuation] supplies the request owner's explicit disposition
    at the existing retry-admission point after each concrete attempt failure.
    [Original_must_resolve] prevents a new candidate or deferred suffix even
    when the error is transient and no effect-capable tool was observed.
    Existing callers default to [Next_may_dispatch].

    [on_runtime_attempt_error] observes every typed candidate failure after
    its runtime manifest row and provider-rest evidence are recorded, before
    the next candidate runs, with [dispatch] saying whether the
    candidate's provider or client was invoked or the walk refused the
    candidate first. It does not change candidate selection or the final
    error; verifier callers use it to learn whether an attempt on the one
    runtime a [Tool_verdict] turn dispatches failed retryably.

    [on_runtime_lane_terminal_error] observes the candidate error the walk
    returns as the lane's error, with the candidate that produced it, once per
    walk that ends on a candidate's error.

    [official_client_composed_context] names the typed blocks behind the
    context carrier this turn's hooks assembled. The Claude Code lane reads it
    after its hooks run, so a resume sends only the blocks its vendor session
    does not already hold ({!Keeper_official_client_host.resume_prompt}).

    [on_request_attribution] reports what an official-client lane could
    observe of its own model input, together with the tool list that lane
    sent. It fires once per attempt on the Codex, Antigravity and Claude Code
    lanes, which assemble the wire inside the client and therefore never reach
    [on_request_wire_observation]. The Agent Core lane does not use it: its
    own serializer produced the bytes, so it reports through
    [on_request_wire_observation] instead.

    [transmitted] carries the history only when the lane started the
    conversation. On a resume it says the client's session holds the input, so
    the caller records a gap rather than attributing a local list the client
    never re-sent. [tools] is the lane's own list, not the one passed to
    [run_named]: the Claude Code lane sends [[]] to a target that declares no
    tool support.

    [loading_plan] tells the official-client lanes which of [tools] load on
    demand (#39445). The default [All_on_demand] is the shape those lanes had
    before a Keeper's tool bundle reached them, so entry points without a
    bundle keep it; {!Keeper_agent_run} passes the bundle's declaration. *)

type attempt_inference_policy =
  { attempt_enable_thinking : bool option
  ; attempt_preserve_thinking : bool option
  }

val run_fork :
  workspace:Keeper_isolated_walk.resolved_walk_base ->
  recheck:(unit -> (unit, string) result) ->
  owner:string -> runtime_id:string -> system_prompt:string -> goal:string ->
  (named_run_result, Agent_core.Error.t) result
(** A fresh session under the disposable name derived from [workspace].
    The caller supplies no agent, tool surface, history or continuation.
    Recheck authority on each candidate and after transport admission waits.
    A refusal applies to all later attempts in this walk. *)

(** How a patch walk's lane ended without an answer. *)
type patch_walk_failure =
  { error : Agent_core.Error.t  (** What {!run_named} returned. *)
  ; attempt_errors : Agent_core.Error.t list
      (** Every candidate's own failure, in walk order. [error] alone is one
          candidate's, or the lane's. *)
  ; held : Keeper_runtime_walk_evidence.held list
      (** The candidates the walk did not call, each inside the time its
          provider stated. *)
  }

val run_patch_walk :
  workspace:Keeper_isolated_walk.resolved_walk_base ->
  patch_id:string -> walk_id:Patchbay_first_class.slug -> host:string ->
  runtime_id:string -> system_prompt:string -> goal:string ->
  tools:Agent_core.Tool.t list ->
  (named_run_result, patch_walk_failure) result
(** One patch walk: a fresh session under the disposable name derived from
    [workspace], on [workspace] as its base path, with owner [Patch_walk] and
    input [Sessionless Patch_walk]. [tools] are its only tools, given to both
    the official-client and the Agent Core surface, and [Native_none] turns
    the runtime's own tools off. A walk with tools passes over a candidate
    that cannot carry them ({!Keeper_required_tools.Required}), so it never
    answers without the lookups it declares. The system prompt is cached
    ([~cache_system_prompt:true]): the walk's runs share it. No history,
    checkpoint or continuation. *)

module For_testing : sig
  val model_retry_same_account : Runtime_instance.t -> Runtime_instance.t -> bool

  val walk_input_pairing :
    walk_owner -> Keeper_request_source.t -> (unit, Agent_core.Error.t) result
  (** The check {!run_named} makes before any candidate: [Ok ()] when the
      owner may take the input. *)

  val patch_walk_owner :
    patch_id:string -> walk_id:Patchbay_first_class.slug -> host:string -> walk_owner

  val model_retry_candidate_admitted :
    tool_requirement:Keeper_required_tools.t ->
    Runtime_instance.t -> Llm_provider.Provider_config.t -> bool

  val model_retry_same_endpoint :
    current:Llm_provider.Provider_config.t -> Llm_provider.Provider_config.t -> bool

  val official_client_turn_start :
    session_id:string option ->
    read_boundary:(unit -> Keeper_carried_front.turn_start) ->
    Keeper_carried_front.turn_start
  (** Where an official client's carried range begins when nothing later
      names a front: the boundary read from the session trace, and
      [Turn_boundary_unknown] (the newest atom alone) for a turn with no
      session trace, never the whole history. *)

  val provider_attempt_dispatch :
    request_serialized:bool ->
    (Runtime_agent.run_result, Agent_core.Error.t) result -> Keeper_attempt_dispatch.t
  (** [Rejected_before_dispatch] when no request of the attempt was serialized
      for sending and it ended with a refusal the pipeline's route stage makes
      before sending ([Attempt_rejected], [InputCapacity], [ContextOverflow],
      [InvalidConfig]); [Dispatched] otherwise. *)

  val run_result_answered : Runtime_agent.run_result -> bool
  (** Whether the returned outcome carries a completed provider-turn witness.
      Completed/yielded outcomes have an exact ordinal even when a client's
      count is zero; [InputRequired] has no such witness. Runtime-specific or
      restored turn counts alone never clear candidate failure evidence. *)

  val read_provider_progress :
    base_path:string ->
    keeper_name:string ->
    unit -> Keeper_turn_driver_try_provider.provider_progress_sample option
  (** The production watchdog's registry probe. Missing observations and read
      failures return [None]; Eio cancellation propagates. Approval waits are
      read from the shared approval registry, not copied onto the turn. *)

  val make_deferred_runtime_lane :
    assignment_id:string ->
    failed_runtime_id:string ->
    next_runtime_id:string ->
    later_runtime_ids:string list ->
    failure:Agent_core.Error.t ->
    deferred_runtime_lane

  val resumed_member : deferred_runtime_lane -> string -> resumed_member
  (** What the runtime is to the chain of the hint, as [run_named] reads it
      for the walk that resumes the hint. *)

  val checkpoint_after_attempt :
    ?agent_before_attempt:Agent_core.Agent.t ->
    ?session_id:string -> ?working_context:Yojson.Safe.t ->
    ?agent_ref:Agent_core.Agent.t option ref ->
    Agent_core.Agent.t option ->
    Agent_core.Checkpoint.t option

  val apply_accept :
    runtime_id:string ->
    accept:(Agent_core.Types.api_response -> bool) ->
    Runtime_agent.run_result ->
    (Runtime_agent.run_result, Agent_core.Error.t) result

  val official_client_observation :
    keeper_name:string ->
    ?turn_id:int ->
    runtime_id:string ->
    prompt_sent_at:float option ->
    ?failed_execution:Runtime_observation.runtime_observation ->
    execution_result:(Runtime_agent.run_result, Agent_core.Error.t) result ->
    (Runtime_agent.run_result, Agent_core.Error.t) result ->
    Runtime_observation.runtime_observation option
  (** A successful execution retains its identity and attempts when the host
      accepts or rejects it. A producer's completed execution evidence also
      survives an error result. After prompt transmission, a failure without
      that evidence remains an explicit gap. *)

  val apply_official_client_accept :
    runtime_id:string ->
    accept:(Agent_core.Types.api_response -> bool) ->
    terminal_effect_state:(unit -> Keeper_tools_agent_core.terminal_effect_state) ->
    Runtime_agent.run_result ->
    (Runtime_agent.run_result, Agent_core.Error.t) result

  val log_modality_reroute :
    keeper_name:string ->
    assignment_id:string ->
    first_candidate_id:string ->
    Runtime_instance.t Runtime_agent.reroute_decision ->
    unit
  (** On [Reroute], logs a WARN naming the lane head, the lane candidate the
      image turn starts from, and [assignment_id]. Logs nothing otherwise (the
      caller reports the degrade). *)

  val modality_reroute_candidates :
    now:float ->
    walk:walk_start ->
    deferred_runtime_lane:deferred_runtime_lane option ->
    first_candidate:Runtime_instance.t ->
    remaining_runtimes:Runtime_instance.t list ->
    Runtime_instance.t list

  val attempt_runtimes_for_turn :
    media_walk:Runtime_instance.t list ->
    lane:Runtime_instance.t list ->
    Runtime_instance.t list

  val lane_modality_reroute_decision :
    checkpoint_messages:Agent_core.Types.message list ->
    initial_messages:Agent_core.Types.message list ->
    goal_blocks:Agent_core.Types.content_block list ->
    first_candidate:Runtime_instance.t ->
    candidates:Runtime_instance.t list ->
    Runtime_instance.t Runtime_agent.reroute_decision

  val dedupe_runtimes_preserve_order : Runtime_instance.t list -> Runtime_instance.t list
  val resolve_runtime_candidates :
    string list ->
    (Runtime_instance.t list, Agent_core.Error.t) result

  val resolve_runtime_candidate_for_attempt :
    ?on_missing:(unit -> unit) ->
    string ->
    (Runtime_instance.t, Agent_core.Error.t) result

  val selected_runtime_result :
    ?official_client_settlement:Keeper_official_client_session_store.t ->
    Runtime_instance.t ->
    lane_attempt_index:int ->
    (Runtime_agent.run_result, Agent_core.Error.t) result ->
    (named_run_result, Agent_core.Error.t) result

  val attempt_inference_policy :
    runtime_id:string ->
    fallback_enable_thinking:bool option ->
    unit ->
    attempt_inference_policy

  val attempt_runtime_candidates :
    run_attempt:
      (idx:int ->
      runtime_id:string ->
      'candidate ->
      ('result, Agent_core.Error.t) result
      * Agent_core.Checkpoint.t option
      * Keeper_provider_attempt_effect.t
      * Keeper_attempt_dispatch.t) ->
    ?pre_tool_rejects:Keeper_official_client_host.rejected_tool_call list ref ->
    ?allow_retry:
      (runtime_id:string -> attempt:int -> Agent_core.Error.t -> bool) ->
    ?allow_accept_no_progress_retry:
      (runtime_id:string -> attempt:int -> Agent_core.Error.t -> bool) ->
    ?retry_deferral:runtime_retry_deferral ->
    ?tool_results_saved:(unit -> bool) ->
    ?attempt_continuation:
      (dispatch:Keeper_attempt_dispatch.t -> Agent_core.Error.t -> Runtime_attempt_dispatch.continuation) ->
    ?on_attempt_error:
      (runtime_id:string ->
      attempt:int ->
      dispatch:Keeper_attempt_dispatch.t ->
      Agent_core.Error.t ->
      unit) ->
    ?on_lane_terminal_error:(lane_terminal_error -> unit) ->
    ?composed_request_of:(attempt:int -> composed_request) ->
    ?provider_answered:('result -> bool) ->
    ?quota_scope_of:('candidate -> Runtime_quota_window.scope option) ->
    ?candidate_backpressure_of:('candidate -> Runtime_candidate_backpressure.candidate option) ->
    ?candidate_dispatchable:('candidate -> bool) ->
    ?read_usage_after_account_refusal:('candidate -> unit) ->
    ?member_of:('candidate -> resumed_member) ->
    ?on_attempt_context:(has_remaining_candidates:bool -> unit) ->
    walk_owner:walk_owner ->
    runtime_id:string ->
    runtime_id_of:('candidate -> string) ->
    emit_runtime_manifest:
      (?status:string ->
      ?decision:Yojson.Safe.t ->
      Keeper_runtime_manifest.event_kind ->
      unit) ->
    'candidate list ->
    ('result, Agent_core.Error.t) result
  (** [tool_results_saved] reads whether the attempt that just failed saved
      tool results; without it the walk reads [false]. A [retry_deferral] with
      [Resume_operation_checkpoint] defers a candidate to itself only when no
      [Untried] candidate is left to defer to, it reads [true], and the
      failure's route passes with time. A turn that started
      [From_runtime_retry] also defers to itself when it reads [false] and
      the connection did not open, or when a scope check alone learned
      a provider wait. Neither sent the turn. An attempt fenced with
      [Observation_unavailable] defers to itself on the same terms, even
      with candidates left: the fence stops the hand-over, not the resume.
      [member_of] says what each candidate
      is to the chain of the hint the walk resumes; without it every
      candidate is [Untried], as in a walk that resumes no hint. A walk that
      stops before its last candidate defers the [Untried] candidates it did
      not reach, and defers no suffix when it reached none. *)

  val accept_no_progress_should_try_next : Agent_core.Error.t -> bool

  val lane_should_retry :
    dispatch:Keeper_attempt_dispatch.t ->
    is_last:bool ->
    allow_retry:bool ->
    allow_accept_no_progress_retry:bool ->
    Agent_core.Error.t ->
    bool
  (** The lane walk's whole advance decision after an attempt error: every
      [should_try_next] predicate in its order, then the HTTP fallback through
      [Runtime_attempt_fsm.should_try_next]. The route/walk agreement test
      calls this instead of re-typing the predicate chain, so a predicate
      added to the chain is part of the comparison without a test edit. *)

  val official_continuation_admission :
    continuation_runtime_id:string option ->
    attempt_runtime_id:string ->
    checkpoint_owner:Runtime_execution.checkpoint_owner ->
    (unit, Agent_core.Error.t) result
  (** Whether a lane candidate may take an official-client Gate or checkpoint
      continuation: another runtime than the continuation's is refused with
      {!Keeper_official_client_session_refusal.Continuation_on_other_runtime},
      which the walk moves past (#38402). *)

  val past_input_limit_of_deferral :
    runtime_retry_deferral option ->
    Keeper_turn_driver_try_provider.past_input_limit
  (** Whether a lane rolls over at the active binding's declared input limit
      ({!Keeper_turn_driver_try_provider.Rolls_over}) or runs to a provider
      size refusal ({!Keeper_turn_driver_try_provider.Runs_to_size_refusal}):
      both heartbeat cycles ([Restart_cycle]) and message operations
      ([Resume_operation_checkpoint]) roll over; runs with no lane continuation
      ([None]) run to size refusal (#58097). *)

end
