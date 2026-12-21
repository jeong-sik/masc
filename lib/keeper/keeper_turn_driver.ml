(** Keeper_turn_driver — MASC named-runtime execution entry points.

    Public API for running AGENT_CORE agents through MASC-managed named runtime
    profiles ([run_named]), with optional MASC tool bridging variants.

    Owns one Keeper turn over the MASC runtime boundary. *)

open Result.Syntax

(* Sub-module includes (God file decomposition).
   Each sub-module is self-contained; the facade re-exports everything
   so existing callers do not need qualification. *)
include Runtime_agent_core_runner
include Keeper_internal_error
include Keeper_turn_driver_helpers

type output_contract = Provider_default | Tool_verdict


type named_run_result =
  { run_result : Runtime_agent.run_result
  ; official_client_settlement : Keeper_official_client_session_store.t option
  ; selected_runtime_id : string
  ; selected_max_context : int
  ; checkpoint_owner : Runtime_execution.checkpoint_owner
  ; lane_attempt_index : int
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

type runtime_attempt_candidate =
  | Resolved_runtime of Runtime_instance.t
  | Missing_runtime of string

let selected_runtime_result ?official_client_settlement (runtime : Runtime_instance.t) ~lane_attempt_index result =
  Result.map
    (fun run_result ->
       { run_result
       ; official_client_settlement
       ; selected_runtime_id = runtime.id
       ; selected_max_context = Runtime_instance.max_context_of_runtime runtime
       ; checkpoint_owner = Runtime_execution.checkpoint_owner runtime.execution
       ; lane_attempt_index
       })
    result
;;

(* Only the returned provider-turn witness establishes that this candidate
   answered. A client count or a restored counter is not that observation. *)
let run_result_answered (run_result : Runtime_agent.run_result) =
  match run_result.Runtime_agent.stop_reason with
  | Runtime_agent.Completed _
  | Runtime_agent.Yielded_to_durable_stimulus _
  | Runtime_agent.Rolled_over _ -> true
  | Runtime_agent.InputRequired _ -> false
;;

(* A native-client HTTP failure may come with execution from its own
   terminal. Otherwise a complete prompt handoff permits reporting the gap,
   while a pre-transmission refusal has no execution observation. *)
let official_client_observation ~keeper_name ?turn_id ~runtime_id
    ~prompt_sent_at ?failed_execution ~execution_result result =
  let accept observation =
    let acceptance = match result with
      | Ok _ -> Runtime_observation.Accepted
      | Error error -> Runtime_observation.Rejected (Agent_core.Error.to_string error) in
    Runtime_observation.record_host_acceptance ~keeper_name ?turn_id observation acceptance
  in
  match execution_result with
  | Ok (execution : Runtime_agent.run_result) ->
    Option.map accept execution.runtime_observation
  | Error error ->
    (match failed_execution with
     | Some observation -> Some (accept observation)
     | None ->
       Option.map (fun _ -> Runtime_observation.observe_uncaptured_failure
         ~runtime_id ~keeper_name ?turn_id ~error:(Agent_core.Error.to_string error) ())
         prompt_sent_at)
;;

let apply_official_client_accept ~runtime_id ~accept ~terminal_effect_state
    (run_result : Runtime_agent.run_result) =
  match run_result.stop_reason, terminal_effect_state () with
  | ( Runtime_agent.Completed _
    , Keeper_tools_agent_core.Terminal_effect_completed _ ) ->
    Ok run_result
  | (Runtime_agent.Completed _, (Keeper_tools_agent_core.Terminal_effect_open | (Keeper_tools_agent_core.Deferred_tool_result | (Keeper_tools_agent_core.External_effect_deferred | Keeper_tools_agent_core.Terminal_effect_failed _))))
  | ((Runtime_agent_context.Yielded_to_durable_stimulus _ | Runtime_agent_context.Rolled_over _ | Runtime_agent_context.InputRequired _), _) -> Keeper_turn_driver_try_provider.apply_accept
      ~runtime_id
      ~accept
      run_result
;;

let settle_accepted_official_client_results ~pending_result_receipts result =
  Result.bind result (fun (accepted : Runtime_agent.run_result) ->
    let settled = match pending_result_receipts with
      | None -> Ok ()
      | Some consumption -> Keeper_client_tool_outbox.settle_consumption consumption
          ~stop_reason:accepted.stop_reason
          |> Result.map_error Keeper_official_client_host.internal_error in
    Result.map (fun () -> accepted) settled)
;;

(* The order [resumed_runtime_lane] fixed for the walk that resumes a hint,
   read before pre-dispatch shaping so the request is shaped for the head of
   that order. The walk calls that head first unless it is inside a wait its
   provider stated (K1). A hint a walk recorded, or one restored from disk, is
   [Not_resumed]. *)
type resumed_order =
  | Not_resumed
  | Resumed of
      { head : string
      ; rest : string list
      }

type deferred_runtime_lane =
  { assignment_id : string
  ; failed_runtime_id : string
  ; next_runtime_id : string
  ; later_runtime_ids : string list
  ; failure : Agent_core.Error.t
  ; resumed : resumed_order
  ; stated_paths : Runtime_candidate_standing.stated_path list
  }

let deferred_runtime_ids hint =
  hint.next_runtime_id :: hint.later_runtime_ids

(* What a candidate of the walk that resumes a hint is to the chain of turns
   that hint belongs to. [Untried]: the hint names it, so no turn of the chain
   has attempted it (for a chat operation resumed on the path it failed on,
   the hint names that path). [Retry_of_tried]: a candidate of the lane the
   hint does not name. A spare candidate the recording walk did not hold is
   one too: the hint cannot tell it from a candidate tried before the
   failure, so it is not counted as a candidate still behind. [Failed_last]:
   the runtime whose failure recorded the hint. A walk that did not resume a
   hint has only [Untried] candidates. *)
type resumed_member =
  | Untried
  | Retry_of_tried
  | Failed_last

let resumed_member hint runtime_id =
  if List.exists (String.equal runtime_id) (deferred_runtime_ids hint)
  then Untried
  else if String.equal runtime_id hint.failed_runtime_id
  then Failed_last
  else Retry_of_tried

type operation_start =
  | From_admitted_input of { on_input_restart : unit -> bool }
  | From_runtime_retry
  | From_other_continuation

type failure_continuation =
  | Resume_operation_checkpoint of
      { operation_id : Keeper_operation_id.t
      ; start : operation_start
      }
  | Restart_cycle

type runtime_retry_deferral =
  { continuation : failure_continuation
  ; on_deferred : deferred_runtime_lane -> unit
  }

(* Both lanes with a continuation roll over at the active binding's declared
   input limit (#58097, updating RFC
   turn-rolls-over-when-one-turn-overflows-the-window D8):
   - [Restart_cycle] (heartbeat): the next cycle opens a new turn.
   - [Resume_operation_checkpoint] (message operation): [Rolled_over] maps to
     [Continuation_checkpoint], retains the checkpoint with the last round open
     and empty receipt obligations, and requeues the same [operation_id] while
     the SSE/TUI stream stays open until the continuation turn answers.
   A run with no lane continuation ([None]) has no next turn and runs to a
   provider size refusal. *)
let past_input_limit_of_deferral = function
  | Some
      { continuation = Restart_cycle | Resume_operation_checkpoint _
      ; on_deferred = _
      } -> Keeper_turn_driver_try_provider.Rolls_over
  | None -> Keeper_turn_driver_try_provider.Runs_to_size_refusal
;;

(* Why a chat operation goes back to the candidate it failed on: its turn
   saved a checkpoint, or its turn resumed a runtime retry and the request was
   not sent. *)
type same_path_basis =
  | Checkpoint_saved
  | Request_not_sent

let same_path_basis_label = function
  | Checkpoint_saved -> "checkpoint_saved"
  | Request_not_sent -> "request_not_sent"

(* The request a candidate composed last in one walk attempt, counted as the
   carried range line counts it (RFC-0521 §4.3). An official client sends its
   own request and a candidate refused before its projection ran composed
   none: both are [Not_composed]. *)
type composed_request =
  | Composed of { transmitted_bytes : int }
  | Scope_probe_only
  | Not_composed

let composed_request_to_string = function
  | Composed { transmitted_bytes } -> string_of_int transmitted_bytes
  | Scope_probe_only | Not_composed -> "not_composed"
;;

(* The candidate error a runtime walk returns as the lane's error, together
   with the candidate that produced it. The walk may return an error observed
   on an earlier candidate than the one it ended on (a typed context overflow
   outranks a later recoverable error on an exhausted lane), so the candidate
   the walk ended on and the candidate whose error it returned are two
   facts. *)
type lane_terminal_error =
  { origin_runtime_id : string
  ; origin_attempt : int
  ; lane_error : Agent_core.Error.t
  ; failure_release_at : float option
  ; checkpoint_after : Agent_core.Checkpoint.t option
  ; last_composed_request : composed_request
  ; held : Keeper_runtime_walk_evidence.held list
  ; stated_paths : Runtime_candidate_standing.stated_path list
  ; checked_waits : Keeper_runtime_walk_evidence.held list
  }

(* Quota demotion must never promote a candidate the runtime table cannot
   resolve (for example one removed by a runtime.toml reload while a deferred
   suffix was frozen): a missing id at the head fails the attempt with a
   non-rotating error before resolvable alternatives are tried. Order is
   therefore resolvable-active, then resolvable-exhausted, then unresolvable —
   declared relative order preserved within each class (PR #28219 review). *)
(* Who a walk runs for. A fleet Keeper's turn comes back every cycle, so the
   failures it sees name the Keeper as their recorder. A one-shot walk (a
   completion review) never walks again: a mark naming it would have no one to
   retry it, so it records no failed-attempt mark (timeout, 5xx, 529, network).
   Its 429 and 402 evidence is recorded as any walk's, and an answer it
   receives clears the candidate's evidence (RFC-0458 §3.4 rule 5). An
   official CLI starts for a fleet turn as a turn of that operator Keeper,
   and for a one-shot walk as an operator call (plan D2-5). *)
type fleet_turn = { keeper_name : string }

type person_turn =
  { owner : Authz_types.User_id.t
  ; keeper_id : Authz_types.Keeper_id.t
  ; engine_name : string
  ; channel : Authz_types.Channel.t
  ; stored_scope : Authz_types.Authorization_scope.t
  ; pat : Authz_types.Pat_binding.t
  }

(* A person's Keeper turn that a Slack guest of its owner opened (RFC
   a-slack-guest-speaks-in-the-keepers-chat-queue §3.4). It is that Keeper's
   turn in every way but three: it asks for its accounts as the guest's turn,
   a reading it makes asks the same way, and its principal is nobody. *)
type person_guest_turn =
  { owner : Authz_types.User_id.t
  ; keeper_id : Authz_types.Keeper_id.t
  ; engine_name : string
  }

(* The Keeper a guest walk borrows its persona and its Runtime from. The walk
   asks for its accounts as this Keeper, never by the throwaway name the
   walk runs under. *)
type guest_host =
  | Person_host of
      { owner : Authz_types.User_id.t
      ; keeper_id : Authz_types.Keeper_id.t
      ; engine_name : string
      }
  | Operator_host of { keeper_name : string }

type fork_owner = fleet_turn

(* The walk a patch declares, run once for one event. [host] is the
   operator Keeper whose persona, lane and accounts the walk borrows; the
   walk itself runs under a throwaway name. *)
type patch_walk_owner =
  { patch_id : string
  ; walk_id : Patchbay_first_class.slug
  ; host : string
  }

type walk_owner =
  | Fleet_keeper_turn of fleet_turn
  | Person_keeper_turn of person_turn
  | Person_keeper_guest_turn of person_guest_turn
  | Fork_walk of fork_owner
  | Patch_walk of patch_walk_owner
  | Guest_walk of guest_host
  | One_shot_walk

let account_refused = Keeper_turn_account.account_refused

(* Whose walk is ordering the lane. A failed attempt holds until its candidate
   answers, and while a sibling answers the candidate is never dispatched to
   answer; the lane stayed on its fallback until restart (#38174). So in the
   fresh walk of the Keeper that recorded a failure, its own marks keep their
   declared place: its next cycle dispatches the first of them again (normally
   the head), which renews or clears the mark. In every other walk -- another
   Keeper's, a one-shot walk, the retry of the failed turn, a rotation inside
   a walk -- every mark sends its candidate back (RFC-0458 §3.4, 2026-09-23). *)
type walk_start = Runtime_candidate_standing.walk_start =
  | Fresh_walk_by of Runtime_candidate_backpressure.recorder
  | Every_mark_demotes

let fresh_walk_of = function
  | Fleet_keeper_turn { keeper_name } ->
    Fresh_walk_by (Runtime_candidate_backpressure.keeper_recorder ~keeper_name)
  | Person_keeper_turn { engine_name; _ }
  | Person_keeper_guest_turn { engine_name; owner = _; keeper_id = _ } ->
    Fresh_walk_by (Runtime_candidate_backpressure.keeper_recorder ~keeper_name:engine_name)
  (* A guest walk is no cycle of its host Keeper: it records no failed
     attempt, so no mark of its own waits for it to come back. *)
  | Fork_walk _ | Patch_walk _ | Guest_walk (Person_host _ | Operator_host _) | One_shot_walk ->
    Every_mark_demotes

let keeper_name_of_walk_start = function
  | Fresh_walk_by recorder ->
    Some (Runtime_candidate_backpressure.recorder_keeper_name recorder)
  | Every_mark_demotes -> None

let keeper_name_of_walk_owner = function
  | Fleet_keeper_turn { keeper_name } -> Some keeper_name
  | Person_keeper_turn { engine_name; _ }
  | Person_keeper_guest_turn { engine_name; owner = _; keeper_id = _ } -> Some engine_name
  | Guest_walk (Person_host { engine_name; owner = _; keeper_id = _ }) -> Some engine_name
  | Fork_walk { keeper_name } | Guest_walk (Operator_host { keeper_name }) -> Some keeper_name
  | Patch_walk { host; patch_id = _; walk_id = _ } -> Some host
  | One_shot_walk -> None

let delivers_masc_tools walk_owner masc_tools =
  match walk_owner with
  (* A guest walk has no tools: this gate empties both [tools] and
     [agent_core_tools]. Tools for the guests of an operator Keeper come
     with a patch's walk, which runs as a [Patch_walk] (RFC guest walk
     §3.7). *)
  | Fork_walk _ | Guest_walk (Person_host _ | Operator_host _) -> false
  (* A person's Keeper reads the Board, and only for a request that may read
     state itself: a token without [read_state] cannot read it through the
     Keeper. Tools built from any wider set are dropped whole. *)
  | Person_keeper_turn { stored_scope; _ } ->
    (match masc_tools with
     | Keeper_masc_tools.Board_reads ->
       Authz_types.Effect_scope.mem
         Authz_types.Effect.Read_state
         stored_scope.Authz_types.Authorization_scope.allowed_effects
     | Keeper_masc_tools.Full | Keeper_masc_tools.No_tools -> false)
  (* A guest brings no scope that could hold [read_state], so the owner's
     Board is not read for them. *)
  | Person_keeper_guest_turn _ -> false
  (* A patch walk's tools are the closures [run_patch_walk] builds from its
     walk's declaration, the only way a [Patch_walk] owner is made. *)
  | Fleet_keeper_turn _ | Patch_walk _ | One_shot_walk -> Keeper_masc_tools.any masc_tools
;;

let account_request walk_owner ~runtime_id =
  match walk_owner with
  | Fleet_keeper_turn { keeper_name } ->
    (* A lane runs the Keepers that the TOMLs of the installation name: the
       operator's, not a person's of the authorization log. *)
    Runtime_account_access.Operator_keeper_turn { keeper_name; runtime_id = Some runtime_id }
  | Person_keeper_turn { owner; keeper_id; channel; stored_scope; pat; engine_name = _ } ->
    Runtime_account_access.Keeper_turn
      { owner; keeper_id; channel; stored_scope; pat; runtime_id }
  | Person_keeper_guest_turn { owner; keeper_id; engine_name = _ }
  | Guest_walk (Person_host { owner; keeper_id; engine_name = _ }) ->
    Runtime_account_access.Guest_turn { owner; keeper_id; runtime_id }
  | Fork_walk { keeper_name } | Guest_walk (Operator_host { keeper_name }) ->
    Runtime_account_access.Operator_keeper_turn { keeper_name; runtime_id = Some runtime_id }
  (* A patch walk asks for its accounts as its host's turn would, never by
     the throwaway name it runs under. *)
  | Patch_walk { host; patch_id = _; walk_id = _ } ->
    Runtime_account_access.Operator_keeper_turn { keeper_name = host; runtime_id = Some runtime_id }
  | One_shot_walk -> Runtime_account_access.Operator_call

(* A fork's client process takes a seat of its account, as an exact lane's
   client does, so the account's declared number bounds how many forks run
   at once. Turns and other walks do not take one. *)
let with_walk_seat walk_owner ~runtime ~has_remaining_candidates ~on_busy f =
  match walk_owner with
  | Fork_walk _ ->
    Keeper_turn_account.with_account_seat ~has_remaining_candidates ~runtime ~on_busy f
  | Fleet_keeper_turn _ | Person_keeper_turn _ | Person_keeper_guest_turn _ | Patch_walk _
  | Guest_walk _ | One_shot_walk -> f ()

(* Only an operator Keeper's own turn goes on into the spare lane. A person's
   Keeper runs only on its owner's runtimes, a fork walk, a patch walk and a
   guest walk are walks of their own that record no failed attempt, and a
   one-shot walk
   belongs to no Keeper
   (RFC a-stuck-keeper-spills-to-a-spare-lane-and-the-operator-is-told). *)
let spill_of_walk_owner = function
  | Fleet_keeper_turn _ -> Runtime.Operator_keeper_spill
  | Person_keeper_turn _ | Person_keeper_guest_turn _ | Fork_walk _ | Patch_walk _
  | Guest_walk (Person_host _ | Operator_host _) | One_shot_walk ->
    Runtime.Own_assignment_only

(* Why a walk reached a spare candidate, written in the one log line the walk
   writes when it calls one. The line is for measuring the spare lane; nothing
   stores it. *)
type spare_entry =
  | Own_candidates_behind
  | Own_candidates_did_not_answer

let spare_entry_to_string = function
  | Own_candidates_behind ->
    "the walk put every own candidate after it (resting, failed earlier, or \
     inside a time its provider stated)"
  | Own_candidates_did_not_answer -> "the own candidates this walk called did not answer"

(* The request of a reading the walk makes on no Runtime, such as an
   attachment it transcribes: a Keeper's turn asks as that Keeper, a guest
   walk as its host, and a one-shot walk as the operator, as the walk itself
   does. A guest's turn of a person's Keeper, and a guest walk of one, names
   the turn's Runtime; the access refuses it every client of the host,
   whichever Runtime it names. *)
let reading_account_request walk_owner ~keeper_name ~runtime_id =
  match walk_owner with
  | Fleet_keeper_turn _ | Person_keeper_turn _ ->
    Runtime_account_access.keeper_tool_request ~keeper_name
  | Person_keeper_guest_turn { owner; keeper_id; engine_name = _ }
  | Guest_walk (Person_host { owner; keeper_id; engine_name = _ }) ->
    Runtime_account_access.Guest_turn { owner; keeper_id; runtime_id }
  | Fork_walk { keeper_name = host_keeper_name }
  | Guest_walk (Operator_host { keeper_name = host_keeper_name })
  | Patch_walk { host = host_keeper_name; patch_id = _; walk_id = _ } ->
    Runtime_account_access.keeper_tool_request ~keeper_name:host_keeper_name
  | One_shot_walk -> Runtime_account_access.Operator_call

(* A failed turn's retry interval. The path can become callable sooner
   when a subsecond provider deadline expires. The single-path retry
   keeps its minimum until expiry or an actual recovery. *)
let rate_limit_rest_sec = Runtime_candidate_standing.rate_limit_rest_sec

let keeper_walk start =
  Runtime_candidate_standing.Keeper_walk { start; rest_sec = rate_limit_rest_sec }

let quota_ordered_runtime_ids ~now ~walk runtime_ids =
  (* Resolve once so both kinds of ordering evidence use the same catalog row. *)
  let resolved = List.map (fun id -> id, Runtime.get_runtime_by_id id) runtime_ids in
  let resolvable, unresolvable = List.partition (fun (_, rt) -> Option.is_some rt) resolved in
  let ordered = Runtime_candidate_standing.order ~now
    ~policy:(keeper_walk walk)
    ~quota_scope_of:(fun (_, rt) -> Option.map Runtime_instance.quota_scope_of_runtime rt)
    ~candidate_backpressure_of:(fun (_, rt) ->
      Option.map (fun (rt : Runtime_instance.t) -> rt.candidate_backpressure) rt)
    resolvable in
  List.map fst (ordered @ unresolvable)
;;

(* The candidates a turn resuming [hint] walks, before ordering. The hint only
   says where the walk starts, so its [Untried] candidates come first, in the
   hint's order. The other candidates the assignment's current lane declares
   follow in declared order, and the runtime that failed goes after all of
   them: the input is not handed straight back to it, and the walk still
   reaches it. An assignment that resolves to no lane adds nothing to the
   hint. A Gate can keep a hint across a spare edit. Keep the recorded
   suffix intact, but only let it order candidates the operator Keeper's
   walk still admits, even when a removed spare is still a live binding. *)
let resumed_walk_order ?keeper_name ~spill hint =
  let saved = deferred_runtime_ids hint in
  let candidates =
    match Runtime.resolve_assignment hint.assignment_id with
    | `Missing | `Unavailable _ -> saved
    | `Lane lane ->
      let current = Runtime_lane.walk_ids (Runtime.lane_walk ?keeper_name ~spill lane) in
      let suffix =
        match spill with
        | Runtime.Own_assignment_only -> saved
        | Runtime.Operator_keeper_spill ->
          List.filter (fun id -> List.exists (String.equal id) current) saved
      in
      suffix @ current
  in
  let named =
    List.fold_left
      (fun named id -> if List.exists (String.equal id) named then named else id :: named)
      []
      candidates
    |> List.rev
  in
  let placed wanted =
    List.filter
      (fun id ->
         match wanted, resumed_member hint id with
         | Untried, Untried | Retry_of_tried, Retry_of_tried | Failed_last, Failed_last -> true
         | Untried, (Retry_of_tried | Failed_last)
         | Retry_of_tried, (Untried | Failed_last)
         | Failed_last, (Untried | Retry_of_tried) -> false)
      named
  in
  placed Untried @ placed Retry_of_tried @ placed Failed_last
;;

(* The resumed walk in the order the next turn dispatches it:
   [resumed_walk_order] under the quota and backpressure demotion that orders
   the rest of every walk. The hint itself is kept, so a lane already resumed
   is resumed again from its hint. *)
let resumed_runtime_lane ?keeper_name ~spill ~now hint =
  match
    quota_ordered_runtime_ids ~now ~walk:Every_mark_demotes
      (resumed_walk_order ?keeper_name ~spill hint)
  with
  | head :: rest -> { hint with resumed = Resumed { head; rest } }
  | [] -> hint
;;

(* A hint no walk has resumed is read as it was recorded: the ids it names and
   its assignment's declared lane. Spare candidates join when
   [resumed_runtime_lane] fixes the order, which every turn resuming a hint
   does before it dispatches. *)
let resumed_walk_ids lane =
  match lane.resumed with
  | Resumed { head; rest } -> head :: rest
  | Not_resumed -> resumed_walk_order ~spill:Runtime.Own_assignment_only lane
;;

let resumed_head lane =
  match lane.resumed with
  | Resumed { head; rest = _ } -> head
  | Not_resumed -> lane.next_runtime_id
;;

type release_basis =
  | Stated_by_provider
  | Bounded_by_masc

let release_basis_of_owner = function
  | Runtime_standing_laws.By_provider -> Stated_by_provider
  | Runtime_standing_laws.By_masc -> Bounded_by_masc
;;

let release_bases = List.map release_basis_of_owner Runtime_standing_laws.all_until_bys

let release_basis_to_wire = function
  | Stated_by_provider -> "stated_by_provider"
  | Bounded_by_masc -> "bounded_by_masc"
;;

(* Read back through the spellings [release_basis_to_wire] writes, so the
   two cannot disagree on one. *)
let release_basis_of_wire wire =
  List.find_opt (fun basis -> String.equal (release_basis_to_wire basis) wire) release_bases
;;

let walk_rest_serving_wire = "serving"
let walk_rest_resting_wire = "resting"

type path_rest =
  | Path_serving
  | Path_resting of
      { release_at : float
      ; release_basis : release_basis
      }

type walk_rest =
  | Walk_head_serving of { runtime_id : string }
  | Walk_waits_until of
      { release_at : float
      ; release_basis : release_basis
      ; resting_runtime_id : string
      }

type wait_basis =
  | Failure_response
  | Observed_path_rest
  | Retry_floor of
      { candidate : Runtime_candidate_backpressure.candidate
      ; noted_at : float
      ; floor : float
      }
  | Stated_walk_wait of Runtime_candidate_standing.stated_path list

type next_dispatch =
  | Dispatch_now of { runtime_id : string }
  | Wait_until of
      { release_at : float
      ; waiting_on : string
      ; basis : wait_basis
      }

(* The same extracted deferral as Quotas owns both the release and
   its basis. A failed attempt alone only demotes a candidate. *)
let runtime_path_rest ~now (runtime : Runtime_instance.t) =
  match Runtime_candidate_standing.path_release ~now
      ~scope:(Runtime_instance.quota_scope_of_runtime runtime)
      ~candidate:runtime.candidate_backpressure with
  | Some (release_at, owner) ->
    Path_resting { release_at; release_basis = release_basis_of_owner owner }
  | None -> Path_serving
;;

let model_retry_same_account (current : Runtime_instance.t) (candidate : Runtime_instance.t) =
  String.equal current.provider.id candidate.provider.id
  && Runtime_execution.provider_account_id current.execution
     = Runtime_execution.provider_account_id candidate.execution
  && Runtime_quota_window.scope_equal
       (Runtime_instance.quota_scope_of_runtime current)
       (Runtime_instance.quota_scope_of_runtime candidate)
;;

let model_retry_same_endpoint
    ~(current : Llm_provider.Provider_config.t)
    (candidate : Llm_provider.Provider_config.t) =
  candidate.kind = current.kind
  && String.equal candidate.base_url current.base_url
  && String.equal candidate.request_path current.request_path
;;

let model_retry_candidate_admitted ~tool_requirement (candidate : Runtime_instance.t) config =
  match Runtime_instance.validate_dispatch_credential ~provider_config:config candidate,
        Keeper_required_tools.check_provider tool_requirement ~runtime_id:candidate.id config with
  | Ok (), Ok () -> true
  | Error _, _ | _, Error _ -> false
;;

(* [runtime_path_rest] of the runtime the table resolves [runtime_id] to. An
   id the table cannot resolve is no evidence of a rest. *)
let path_rest ~now runtime_id =
  match Runtime.get_runtime_by_id runtime_id with
  | None -> Path_serving
  | Some runtime -> runtime_path_rest ~now runtime
;;

(* A walk dispatches its head first, so the head decides: a serving head takes
   the input now. A resting head waits for the first moment the walk's head can
   serve: the head's own release, or an earlier release of a later path, which
   the walk order promotes at that moment. *)
let walk_rest ~now ~head ~later =
  match path_rest ~now head with
  | Path_serving -> Walk_head_serving { runtime_id = head }
  | Path_resting { release_at = head_release_at; release_basis = head_basis } ->
    let release_at, release_basis, resting_runtime_id =
      List.fold_left
        (fun ((earliest, _, _) as found) runtime_id ->
           match path_rest ~now runtime_id with
           | Path_resting { release_at; release_basis }
             when Float.compare release_at earliest < 0 ->
             release_at, release_basis, runtime_id
           | Path_resting { release_at = _; release_basis = _ } | Path_serving -> found)
        (head_release_at, head_basis, head)
        later
    in
    Walk_waits_until { release_at; release_basis; resting_runtime_id }
;;

(* The walk a turn resuming the deferred suffix dispatches
   ([resumed_runtime_lane]), so a resting suffix path does not hold the turn
   while a lane candidate that was not told to rest can take it. *)
let deferred_lane_rest ?keeper_name ~spill ~now hint =
  match resumed_walk_ids (resumed_runtime_lane ?keeper_name ~spill ~now hint) with
  | head :: later -> walk_rest ~now ~head ~later
  | [] -> walk_rest ~now ~head:hint.next_runtime_id ~later:hint.later_runtime_ids
;;

(* A fresh walk of an assignment, ordered as [run_named] orders a turn without
   a deferred suffix: the lane's declared candidates (cyclically rotated per
   Keeper on [spread_by_keeper] lanes) and, for an operator Keeper's walk, the
   spare candidates after them, then quota and backpressure demotion. *)
type walk_order =
  { lane_id : string
  ; declared : string list
  ; order : string list
  }

type assignment_refusal =
  | Assignment_missing
  | Catalog_unavailable of Runtime.missing_catalog_model

let assignment_refusal_to_string = function
  | Assignment_missing -> "the assignment names no configured lane or runtime"
  | Catalog_unavailable missing ->
    "capability catalog entry unavailable: " ^ Runtime.missing_catalog_model_to_string missing
;;

let ordered_visits ~now ~walk ~spill lane =
  let keeper_name = keeper_name_of_walk_start walk in
  Runtime.lane_walk ?keeper_name ~spill lane
  |> Runtime_lane.walk_ids
  |> quota_ordered_runtime_ids ~now ~walk
;;

let assignment_walk_order ~now ~walk ~spill assignment_id =
  match Runtime.resolve_assignment assignment_id with
  | `Lane lane ->
    let lane_id = Runtime_lane.id lane in
    let declared = Runtime_lane.walk_ids (Runtime.lane_walk ~spill lane) in
    Ok { lane_id; declared; order = ordered_visits ~now ~walk ~spill lane }
  | `Unavailable missing -> Error (Catalog_unavailable missing)
  | `Missing -> Error Assignment_missing
;;

let first_request_head ~now ~walk ~spill ~model_choice assignment_id =
  match Runtime.resolve_assignment assignment_id with
  | `Missing | `Unavailable _ -> None
  | `Lane lane ->
    let keeper_name = keeper_name_of_walk_start walk in
    match Keeper_model_choice.for_request ~keeper_name model_choice lane with
    | Error _ -> None
    | Ok lane ->
      match ordered_visits ~now ~walk ~spill lane with
      | [] -> None
      | head :: _ -> Some head
;;

let resolved_lane_walk_rest ?keeper_name ~spill ~now lane =
  (* Whose walk it is only moves a failed attempt, and a failed attempt never
     rests (RFC-0458 §3.4), so [Every_mark_demotes] keeps rest semantics intact
     while [ordered_candidates_for] aligns the reported serving head with the
     Keeper's rotated entry candidate on a [spread_by_keeper] lane. The walk
     the turn dispatches decides, so an operator Keeper's rest also reads the
     spare candidates. *)
  let starting_order =
    Runtime_lane.walk_ids (Runtime.lane_walk ?keeper_name ~spill lane)
  in
  match quota_ordered_runtime_ids ~now ~walk:Every_mark_demotes starting_order with
  | head :: later -> Some (walk_rest ~now ~head ~later)
  | [] -> None
;;

(* An assignment the walk would refuse still names a path whose rest the
   failure wait reads; it rests as its own single candidate. *)
let assignment_walk_rest ?keeper_name ~spill ~now assignment_id =
  match Runtime.resolve_assignment assignment_id with
  | `Lane lane ->
    Option.value (resolved_lane_walk_rest ?keeper_name ~spill ~now lane)
      ~default:(Walk_head_serving { runtime_id = assignment_id })
  | `Unavailable _ | `Missing ->
    Walk_head_serving { runtime_id = assignment_id }
;;

(* The earliest moment after [now] at which a rest on this assignment's walk
   ends. The walk's shown rest can move at that moment without any write. *)
let assignment_next_dated_release ~now ~spill assignment_id =
  match assignment_walk_order ~now ~walk:Every_mark_demotes ~spill assignment_id with
  | Error (Assignment_missing | Catalog_unavailable _) -> None
  | Ok { order; _ } ->
    List.fold_left
      (fun earliest runtime_id ->
         match Runtime.get_runtime_by_id runtime_id with
         | None -> earliest
         | Some runtime ->
           let next =
             Runtime_candidate_standing.next_path_change ~now
               ~scope:(Runtime_instance.quota_scope_of_runtime runtime)
               ~candidate:runtime.candidate_backpressure
           in
           Runtime_standing_laws.earlier (fun a b -> Float.compare a b < 0) earliest next)
      None order
;;

let response_deadline ~observed_at ~retry_class ~retry_after =
  let cap_sec = Env_config_keeper.KeeperKeepalive.rate_limit_backoff_cap_sec () in
  observed_at +. Keeper_runtime_failure_route.path_rest_sec
    ~cap_sec ~retry_class ~retry_after_hint:retry_after
;;

let quota_deadline ~observed_at ~quota_reset_at source retry_after =
  let module Route = Keeper_runtime_failure_route in
  let stated = match source with
    | Route.Provider_quota_refused -> quota_reset_at
    | Route.Payment_refused -> None in
  let relative = Option.map (fun delay -> observed_at +. delay)
    (Route.usable_retry_after retry_after) in
  Runtime_standing_laws.Publication.quota_deadline
    (fun a b -> Float.compare a b < 0) observed_at stated relative
;;

let failure_deadline ~observed_at ~quota_reset_at = function
  | Keeper_runtime_failure_route.Retry_after_observed
      { retry_class = Hard_quota source as retry_class; retry_after } ->
    Some (match quota_deadline ~observed_at ~quota_reset_at source retry_after with
      | Some until -> until
      | None -> response_deadline ~observed_at ~retry_class ~retry_after)
  | Retry_after_observed { retry_class = Rate_limited; retry_after } ->
    Some (response_deadline ~observed_at ~retry_class:Rate_limited ~retry_after)
  | Retry_after_observed
      { retry_class = (Provider_capacity | Server_error | Empty_completion _
                       | Network_transient | Connection_not_opened
                       | Provider_timeout | Local_admission_timeout); _ }
  | Wait_for_stated_release _ | Rotate_now _ | Exhausted_visible_alive _ -> None
;;

type provider_rest =
  { release_at : float
  ; waiting_on : string
  ; basis : wait_basis
  }

let stated_walk_rest ?stated_paths ~now ~waiting_on ~release_at deferred =
  let waits =
    match stated_paths, deferred with
    | Some waits, _ -> waits
    | None, Some (lane : deferred_runtime_lane) -> lane.stated_paths
    | None, None -> []
  in
  let waiting_on, release_at =
    Runtime_candidate_standing.walk_release ~now ~waiting_on ~release_at waits
  in
  { waiting_on; release_at; basis = Stated_walk_wait waits }
;;

(* The next dispatch after a failed turn, shared by the heartbeat cycle and
   the chat lane's deferred retry so both answer one failure the same way
   (RFC-provider-path-rest §3.1).

   A deferred suffix names where the resumed walk starts, and that walk
   ([deferred_lane_rest]) decides. Without a suffix a multi-candidate
   assignment follows its fresh walk's rest. A final candidate's quota does
   not rest siblings that failed for unrelated reasons; a serving head returns
   to ordinary cadence, not an immediate replay. A single/unresolved
   assignment also retains the failed response's rest. Every other failure
   without a suffix follows the fresh walk's observed rest the same way: the
   turn's route need not name what its attempts were told. An effect fence
   ends a turn as [Exhausted_visible_alive] even when the fenced attempt was a
   provider-stated quota, and that attempt has already rested its path. *)
let next_dispatch_after_failure ?stated_paths ?keeper_name ?failure_release_at ~spill ~now ~route ~assignment_id deferred =
  let module Route = Keeper_runtime_failure_route in
  let observed_walk_rest () =
    match assignment_walk_rest ?keeper_name ~spill ~now assignment_id with
    | Walk_head_serving _ -> None
    | Walk_waits_until { release_at; release_basis = _; resting_runtime_id } ->
      Some (Wait_until { release_at; waiting_on = resting_runtime_id; basis = Observed_path_rest })
  in
  match route, deferred with
  | Route.Wait_for_stated_release { release_at; waiting_on }, _ ->
    let { waiting_on; release_at; basis } =
      stated_walk_rest ?stated_paths ~now ~waiting_on ~release_at deferred
    in
    if Float.compare now release_at < 0 then
      Some (Wait_until { release_at; waiting_on; basis })
    else
      Option.map (fun _ -> Dispatch_now { runtime_id = waiting_on }) deferred
  | ( ( Route.Retry_after_observed
          { retry_class =
              ( Route.Rate_limited | Route.Hard_quota _ | Route.Provider_capacity
              | Route.Server_error | Route.Empty_completion _
              | Route.Network_transient | Route.Connection_not_opened
              | Route.Provider_timeout | Route.Local_admission_timeout )
          ; _
          }
      | Route.Rotate_now _ | Route.Exhausted_visible_alive _ )
    , Some hint ) ->
    Some
      (match deferred_lane_rest ?keeper_name ~spill ~now hint with
       | Walk_head_serving { runtime_id } -> Dispatch_now { runtime_id }
       | Walk_waits_until { release_at; release_basis = _; resting_runtime_id } ->
         Wait_until { release_at; waiting_on = resting_runtime_id; basis = Observed_path_rest })
  | ( Route.Retry_after_observed
        { retry_class = (Route.Rate_limited | Route.Hard_quota _) as retry_class; retry_after }
    , None ) ->
    let walk = assignment_walk_order ~now ~walk:Every_mark_demotes ~spill assignment_id in
    (match walk with
     | Ok { order = _ :: _ :: _; _ } ->
       (* The refusal names the last failed candidate, not every path in the
          lane. Other candidates may already serve again after a transient
          failure. Keep normal cadence when a fresh walk can start; only the
          walk's own observed rest can delay all of its pending inputs. *)
       observed_walk_rest ()
     | Ok { order = [] | [ _ ]; _ }
     | Error (Assignment_missing | Catalog_unavailable _) ->
       let path, waiting_on, basis =
         match assignment_walk_rest ?keeper_name ~spill ~now assignment_id with
         | Walk_waits_until { release_at; release_basis = _; resting_runtime_id } ->
           Some release_at, resting_runtime_id, Observed_path_rest
         | Walk_head_serving _ -> None, assignment_id, Failure_response
       in
       let fallback = match failure_release_at with
         | Some _ -> now
         | None -> response_deadline ~observed_at:now ~retry_class ~retry_after in
       let release_at =
         Runtime_standing_laws.Publication.release (fun a b -> Float.compare a b < 0)
           now fallback failure_release_at path in
       let basis =
         match walk, failure_release_at, retry_class, Route.usable_retry_after retry_after with
         | Ok { order = [id]; _ }, Some floor, Route.Rate_limited, Some hint
           when Float.compare hint 1. < 0 ->
           (match Runtime.get_runtime_by_id id with
            | Some runtime ->
              (* The latest dispatch time is measured from the instant
                 the response arrived, before any reporting delay. *)
              let noted_at = floor -. rate_limit_rest_sec ~retry_after in
              Retry_floor { candidate = runtime.candidate_backpressure; noted_at; floor }
            | None -> basis)
         | (Ok _ | Error _), (Some _ | None),
           (Route.Rate_limited | Route.Hard_quota _ | Route.Provider_capacity
           | Route.Server_error | Route.Empty_completion _ | Route.Network_transient
           | Route.Connection_not_opened | Route.Provider_timeout | Route.Local_admission_timeout),
           (Some _ | None) -> basis
       in
       Some (Wait_until { release_at; waiting_on; basis }))
  | ( ( Route.Retry_after_observed
          { retry_class =
              Route.Provider_capacity | Route.Empty_completion _ | Route.Server_error
              | Route.Network_transient | Route.Connection_not_opened
              | Route.Provider_timeout | Route.Local_admission_timeout
          ; _
          }
      | Route.Rotate_now _ | Route.Exhausted_visible_alive _ )
    , None ) ->
    observed_walk_rest ()
;;

(* The route carries every fact the rest needs. [Hard_quota] comes only from
   the typed [PaymentRequired] and [HardQuota] constructors. An attempt whose
   tool effect was attempted, or could not be observed, is fenced, and a
   fenced attempt routes as [Exhausted_visible_alive] at either boundary. A
   usable [retry_after] is the time the provider stated. The wait is the one
   [next_dispatch_after_failure] gives, so the rest names the time the
   heartbeat sleeps until. *)
let provider_rest_of_failure ?stated_paths ?failure_release_at ~spill ~now ~route ~assignment_id deferred =
  let module Route = Keeper_runtime_failure_route in
  let rest_of_wait () =
    match next_dispatch_after_failure ?stated_paths ?failure_release_at ~spill ~now ~route ~assignment_id deferred with
    | Some (Wait_until { release_at; waiting_on; basis }) ->
      Some { release_at; waiting_on; basis }
    | Some (Dispatch_now _) | None -> None
  in
  match route with
  | Route.Wait_for_stated_release _ -> rest_of_wait ()
  | Route.Retry_after_observed { retry_class = Route.Hard_quota _; retry_after } ->
    (match Route.usable_retry_after retry_after with
     | Some _ -> rest_of_wait ()
     | None -> None)
  | Route.Retry_after_observed
      { retry_class =
          ( Route.Rate_limited | Route.Provider_capacity | Route.Empty_completion _
          | Route.Server_error | Route.Network_transient | Route.Connection_not_opened
          | Route.Provider_timeout | Route.Local_admission_timeout )
      ; retry_after = _
      }
  | Route.Rotate_now
      { rotate =
          ( Route.Auth_failed | Route.Authorization_refused | Route.Model_unavailable
          | Route.Resumable_cli_session | Route.Candidates_filtered
          | Route.Runtime_exhausted | Route.No_progress_empty
          | Route.No_progress_thinking_only | Route.No_progress_truncated
          | Route.Refusal_body_not_received | Route.Admission
          | Route.Provider_reported_failure | Route.Request_refused
          | Route.Provider_wire_defect | Route.Server_error_not_transient
          | Route.Context_window_exceeded )
      }
  | Route.Exhausted_visible_alive
      { terminal =
          ( Route.Deterministic_request | Route.Session_claim_refused
          | Route.Transcript_refused | Route.Contract_violation | Route.Protocol_error
          | Route.Config_mismatch | Route.Provider_integration
          | Route.Unmodeled_empty_completion
          | Route.Terminal_effect_dependency_unavailable
          | Route.Terminal_effect_policy_rejection
          | Route.Terminal_effect_runtime_failure
          | Route.Terminal_effect_workflow_rejection
          | Route.Terminal_effect_operator_cancelled
          | Route.Provider_attempt_effect_fenced
              (Route.Fenced_effect_attempted | Route.Fenced_observation_unavailable)
          | Route.Tool_correction_lost
              (Route.Fenced_effect_attempted | Route.Fenced_observation_unavailable)
          | Route.Internal_opaque )
      } -> None
;;

(* Short non-fault backoff when autonomous keepalive exhausts its final
   candidate on pure single-seat contention ([Account_busy]) after bounded FIFO
   admission timed out. Keeps healthy Keepers sharing one seat out of
   turn-failure and crash streaks while letting them re-attempt promptly. *)
let seat_contention_backoff_sec = 10.0

let seat_contention_rest_of_failure ~now ~error ~assignment_id deferred =
  match deferred, Keeper_provider_refusal.of_core_error error with
  | None, Some (Keeper_provider_refusal.Account_busy { account_id; _ }) ->
    let waiting_on =
      if String.equal (String.trim account_id) "" then assignment_id else account_id
    in
    Some
      { release_at = now +. seat_contention_backoff_sec
      ; waiting_on
      ; basis = Failure_response
      }
  | Some _, _
  | None, Some (Keeper_provider_refusal.Key_refused _ | Keeper_provider_refusal.Spawn_refused _)
  | None, None -> None
;;

(* Two lanes name the same hint. The order a resumed lane fixed is not part of
   the hint. *)
let equal_deferred_runtime_lane left right =
  String.equal left.assignment_id right.assignment_id
  && String.equal left.failed_runtime_id right.failed_runtime_id
  && String.equal left.next_runtime_id right.next_runtime_id
  && left.later_runtime_ids = right.later_runtime_ids

let restore_deferred_runtime_lane ~assignment_id ~failed_runtime_id
      ~next_runtime_id ~later_runtime_ids ~failure =
  { assignment_id
  ; failed_runtime_id
  ; next_runtime_id
  ; later_runtime_ids
  ; failure
  ; resumed = Not_resumed
  ; stated_paths = []
  }
;;

let runtime_attempt_decision ~idx ~runtime_id =
  `Assoc [ ("idx", `Int idx); ("runtime_id", `String runtime_id) ]

let runtime_failed_decision ~idx ~runtime_id error =
  `Assoc
    [
      ("idx", `Int idx);
      ("runtime_id", `String runtime_id);
      ("attempt_total_usage", `Null);
      ("attempt_usage_status", `String "unresolved");
      ( "error_kind"
      , `String Agent_core.Error.(category error |> category_label) );
    ]

(* An official-client Gate or checkpoint continuation resumes the vendor
   session of one runtime. Check the resolved execution again at the adapter
   boundary even after selecting its retained id from the lane (#38402). The
   continuation's runtime id resolving to a non-official execution is a
   changed definition of that runtime, which no other candidate repairs. *)
let official_continuation_admission ~continuation_runtime_id ~attempt_runtime_id
    ~checkpoint_owner =
  match continuation_runtime_id with
  | None -> Ok ()
  | Some expected_runtime_id when not (String.equal expected_runtime_id attempt_runtime_id) ->
    Error
      (Keeper_official_client_session_refusal.core_error
         Keeper_official_client_session_refusal.Continuation_on_other_runtime)
  | Some (_ : string) ->
    (match checkpoint_owner with
     | Runtime_execution.Official_client -> Ok ()
     | Runtime_execution.Masc_agent_core ->
       Error
         (Agent_core.Error.Internal
            "official-client continuation runtime no longer runs an official client"))
;;

let lane_should_retry
    ~dispatch
    ~is_last
    ~allow_retry
    ~allow_accept_no_progress_retry
    error =
  if is_last || not allow_retry then
    false
  else if dispatch = Keeper_attempt_dispatch.Rejected_before_dispatch
          && Option.exists Keeper_account_refusal.candidate_local
               (Keeper_account_refusal.of_core_error error)
  then
    (* The next candidate must earn its own account and tool admission.
       A later rejection cannot retract an earlier send in this attempt. *)
    true
  else if Keeper_required_tools.should_try_next error then
    true
  else if Keeper_official_client_session_refusal.should_try_next error then
    (* A task reference this candidate's client cannot carry, a
       continuation bound to another candidate's runtime, or a guest walk on
       a client that saves sessions in the server's home; the next candidate
       may take it. Every other session refusal stops the lane,
       and [core_error_to_http_error] below already answers [None] for its
       [Internal_carried] (#38402). *)
    true
  else if Keeper_turn_driver_try_runtime.accept_no_progress_should_try_next error
  then
    allow_accept_no_progress_retry
  else if Keeper_turn_driver_try_runtime.context_overflow_should_try_next error
  then
    (* A typed ContextOverflow is a per-candidate capacity bound, not a request
       defect: a later lane candidate with a larger context window can still
       serve the same turn. [core_error_to_http_error] folds it into a generic
       HTTP 400 which [Runtime_attempt_fsm.should_try_next] treats as terminal,
       so the typed error must be read before that mapping. Overflow on the
       last candidate still returns the typed error, keeping the typed
       overflow observation (blocker label, failure route) intact. *)
    true
  else if Keeper_turn_driver_try_runtime.attempt_rejected_should_try_next error
  then
    true
  else if Keeper_turn_driver_try_runtime.candidate_access_should_try_next error
  then
    true
  else
    match Keeper_turn_driver_try_runtime.core_error_to_http_error error with
    | Some http_err -> Runtime_attempt_fsm.should_try_next http_err
    | None -> false

(* Whether a walk has attempted a candidate its hint left untried. A walk
   that resumes no hint has: every candidate of it is [Untried]. *)
type untried_progress =
  | No_untried_attempted
  | Untried_attempted

(* The usage read after an account refusal, for a runtime whose provider
   declares one; a provider that declares none has nothing to ask. The outcome
   is logged where it is read; the walk reads only the quota window it may
   have written. *)
let read_runtime_usage_after_account_refusal runtime =
  if Runtime_execution.is_person_execution runtime.Runtime_instance.execution
  then ()
  else
    match Runtime_provider_usage_read.http_read_of_runtime runtime with
  | None -> ()
  | Some http ->
    let (_ : Runtime_provider_usage_read.account_refusal_outcome) =
      Runtime_provider_usage_read.read_runtime_after_account_refusal runtime http
    in
    ()
;;

(* Only a walk which never sent the input can resume from its original
   checkpoint after a scope check. Checking another candidate can still
   reveal a wait after dispatch. Retain the last attempt that could have
   transmitted the input, separately from those later checks. *)
type delivery_failure =
  { failed : lane_terminal_error
  ; recover : unit -> unit
  }

type turn_dispatch =
  | Turn_not_sent
  | Connection_not_opened of delivery_failure
  | Turn_may_have_been_sent of delivery_failure

type 'candidate attempt_owner =
  { attempted : 'candidate
  ; attempt_runtime_id : string
  ; attempt_quota_scope : Runtime_quota_window.scope option
  ; attempt_candidate_backpressure : Runtime_candidate_backpressure.candidate option
  ; started_at : float
  }

let attempt_runtime_candidates
    ?(pre_tool_rejects = ref [])
    ?(allow_retry = fun ~runtime_id:_ ~attempt:_ _error -> true)
    ?(allow_accept_no_progress_retry = fun ~runtime_id:_ ~attempt:_ _error ->
      true)
    ?retry_deferral
    ?(tool_results_saved = fun () -> false)
    ?(attempt_continuation = fun ~dispatch:_ _ -> Runtime_attempt_dispatch.Next_may_dispatch)
    ?(on_attempt_error = fun ~runtime_id:_ ~attempt:_ ~dispatch:_ _error -> ())
    ?(on_lane_terminal_error = fun (_ : lane_terminal_error) -> ())
    ?(composed_request_of = fun ~attempt:(_ : int) -> Not_composed)
    ?(provider_answered = fun _ -> true)
    ?quota_scope_of
    ?candidate_backpressure_of
    ?candidate_dispatchable
    ?read_usage_after_account_refusal
    ?(member_of = fun _ -> Untried)
    ?(on_attempt_context = fun ~has_remaining_candidates:_ -> ())
    ?(on_callable_fallback = fun ~has_callable_fallback:_ -> ())
    ~walk_owner
    ~runtime_id ~runtime_id_of
    ~(emit_runtime_manifest :
       ?status:string ->
       ?decision:Yojson.Safe.t ->
       Keeper_runtime_manifest.event_kind ->
       unit) ~run_attempt candidates =
  (* A typed overflow observed on any candidate is a fact about this turn's
     input, not about whichever candidate happened to fail last. When the
     lane ends on a different recoverable error (for example a rate-limited
     fallback), returning that last error would hide the overflow from the
     lane classifier: the failure route would misreport a transient error
     instead of the deterministic capacity bound, and the operator-facing
     blocker would name the wrong cause (#26530). Remember the first typed
     overflow and let it represent a naturally exhausted lane. A lane that
     stops on a non-recoverable error keeps that error: it is the immediate
     operator signal, and the overflow will be observed again on the next
     cycle. *)
  let quota_scope_of =
    match quota_scope_of with
    | Some quota_scope_of -> quota_scope_of
    | None ->
      fun candidate ->
        Runtime.quota_scope_of_runtime_id (runtime_id_of candidate)
  in
  let read_usage_after_account_refusal =
    match read_usage_after_account_refusal with
    | Some read -> read
    | None ->
      fun candidate ->
        Option.iter
          read_runtime_usage_after_account_refusal
          (Runtime.get_runtime_by_id (runtime_id_of candidate))
  in
  let candidate_backpressure_of =
    match candidate_backpressure_of with
    | Some candidate_backpressure_of -> candidate_backpressure_of
    | None -> fun candidate ->
        Runtime.get_runtime_by_id (runtime_id_of candidate)
        |> Option.map (fun (runtime : Runtime_instance.t) -> runtime.candidate_backpressure)
  in
  (* Mid-walk demotion shares the pre-walk rule: never move an
     exhausted-but-dispatchable candidate behind one that cannot dispatch, or
     the walk fails on the dead head with a non-rotating error before real
     alternatives are tried (PR #28219 review). Dispatchability is judged on
     the candidate value itself — production candidates are materialized
     snapshots that stay dispatchable across a runtime.toml reload, so a
     global-registry re-read here would wrongly sink a frozen [Resolved_runtime]
     and promote a known-exhausted sibling ahead of it (PR #28219 review,
     frozen-candidates thread). Callers with richer candidate types inject the
     judgment; the id-table default serves plain-id callers, and a fixture-less
     table judges everything undispatchable, which leaves order unchanged. *)
  let candidate_dispatchable =
    match candidate_dispatchable with
    | Some candidate_dispatchable -> candidate_dispatchable
    | None ->
      fun candidate ->
        Option.is_some (Runtime.get_runtime_by_id (runtime_id_of candidate))
  in
  let demote_rest rest =
    let dispatchable, undispatchable =
      List.partition candidate_dispatchable rest
    in
    Runtime_candidate_standing.order
      ~now:(Unix.gettimeofday ())
      ~policy:(keeper_walk Every_mark_demotes)
      ~quota_scope_of ~candidate_backpressure_of
      dispatchable
    @ undispatchable
  in
  (* RFC-provider-path-rest 6.1 (K1): the walk does not call a candidate
     before the time its provider stated. The stores are read when the walk
     decides whom to call next, because a failure of this walk may have just
     dated a scope a later candidate shares. A rest MASC chose states no
     time and only orders (K4). Left: callable now. Right: waiting, with the
     stated time. Both keep the order they came in. *)
  let split_by_stated_wait candidates =
    let now = Unix.gettimeofday () in
    List.partition_map
      (fun candidate ->
         match
           Runtime_candidate_standing.stated_wait ~runtime_id:(runtime_id_of candidate)
             ~now ~quota_scope_of ~candidate_backpressure_of candidate
         with
         | None -> Either.Left candidate
         | Some until -> Either.Right (candidate, until))
      candidates
  in
  let provider_wait (candidate, (until, _)) =
    { Keeper_runtime_walk_evidence.runtime_id = runtime_id_of candidate; until }
  in
  let stated_paths checked_rev waiting =
    let held = List.map (fun (_, (_, path)) -> path) waiting in
    List.fold_left (fun acc (_, path) -> path :: acc) held checked_rev
  in
  (* The checked paths precede the uncalled suffix. On equal dates the
     standing law retains the first path. Keep both lists with that choice
     so scheduling and the terminal observation cannot disagree. *)
  let release_wait ~checked_waits ~held =
    let before (a : Keeper_runtime_walk_evidence.held) (b : Keeper_runtime_walk_evidence.held) =
      Float.compare a.until b.until < 0
    in
    let choose best path = Runtime_standing_laws.earlier before best (Some path) in
    let checked = List.fold_left choose None checked_waits in
    Option.map (fun first -> first, checked_waits, held) (List.fold_left choose checked held)
  in
  (* Every error the walk returns from a candidate passes through here, so
     the caller learns which candidate produced the lane's error. *)
  let dispatched_seen = ref false in
  let lane_terminal (terminal : lane_terminal_error) =
    let terminal = if !dispatched_seen then
      {terminal with lane_error=Keeper_internal_error.without_guidance_preparation_authority terminal.lane_error}
      else terminal in
    on_lane_terminal_error terminal;
    Error terminal.lane_error
  in
  let rec loop
      ~(observed_overflow : lane_terminal_error option)
      ~(untried : untried_progress)
      ~turn_dispatch
      ~checked_waits_rev
      idx
    = function
    | [] ->
      (match observed_overflow with
       | Some overflow -> lane_terminal { overflow with checked_waits = List.rev_map fst checked_waits_rev }
       | None ->
         Error
           (Agent_core.Error.Internal
              (Printf.sprintf
                 "runtime lane %S exhausted all candidates"
                 runtime_id)))
    | candidate :: rest ->
      attempt ~observed_overflow ~untried ~turn_dispatch ~checked_waits_rev idx candidate rest
  and attempt ~observed_overflow ~untried ~turn_dispatch ~checked_waits_rev idx candidate rest =
    (* A candidate inside a stated wait is not one the walk can go on to
       (K2): counted as remaining, it would make this attempt give up a busy
       account at once for a sibling the walk then does not call. *)
    let callable_rest, _ = split_by_stated_wait rest in
    let has_remaining_candidates =
      List.exists
        (fun remaining ->
           candidate_dispatchable remaining
           &&
           match member_of remaining with
           | Untried -> true
           | Retry_of_tried | Failed_last -> false)
        callable_rest
    in
    let has_callable_fallback =
      List.exists candidate_dispatchable callable_rest
    in
    on_attempt_context ~has_remaining_candidates;
    on_callable_fallback ~has_callable_fallback;
    let mark_attempted untried candidate =
      match untried, member_of candidate with
      | Untried_attempted, (Untried | Retry_of_tried | Failed_last)
      | No_untried_attempted, Untried -> Untried_attempted
      | No_untried_attempted, (Retry_of_tried | Failed_last) -> No_untried_attempted
    in
    (* One saved-tool round may open a second model on this lane attempt.
       Capture each owner before its I/O, including across a catalog reload.
       Offering the model or declining a replay does not open an attempt. *)
    let open_attempt attempted =
      let attempt_runtime_id = runtime_id_of attempted in
      let attempt_quota_scope = quota_scope_of attempted in
      let attempt_candidate_backpressure = candidate_backpressure_of attempted in
      emit_runtime_manifest
        ~status:"attempt"
        ~decision:(runtime_attempt_decision ~idx ~runtime_id:attempt_runtime_id)
        Keeper_runtime_manifest.Runtime_routed;
      let started_at = Runtime_candidate_backpressure.mark_attempt_started () in
      { attempted; attempt_runtime_id; attempt_quota_scope; attempt_candidate_backpressure; started_at }
    in
    let original = open_attempt candidate in
    let untried = mark_attempted untried candidate in
    let retry = ref None in
    let on_model_retry next = retry := Some (open_attempt next) in
    let attempt, observed_at, quota_reset_at =
      run_attempt ~on_model_retry ~idx ~runtime_id:original.attempt_runtime_id candidate in
    let owner, untried, rest =
      match !retry with
      | None -> original, untried, rest
      | Some owner ->
        let remaining = List.filter (fun other ->
          not (String.equal owner.attempt_runtime_id (runtime_id_of other))) rest in
        owner, mark_attempted untried owner.attempted, remaining
    in
    let { attempted = candidate; attempt_runtime_id; attempt_quota_scope;
          attempt_candidate_backpressure; started_at } = owner in
    let is_last = rest = [] in
    let observe_standing observation =
      Runtime_candidate_standing.observe_at ~now:observed_at ~candidate:attempt_candidate_backpressure
        ~quota_scope:attempt_quota_scope observation in
    let clear_answered_candidate_evidence () =
      observe_standing (Runtime_candidate_standing.Answered { started_at = Some started_at })
    in
    (match attempt with
     | Ok value, _checkpoint_after, _effect_disposition, _dispatch ->
       emit_runtime_manifest
         ~status:"completed"
         ~decision:(runtime_attempt_decision ~idx ~runtime_id:attempt_runtime_id)
         Keeper_runtime_manifest.Runtime_completed;
       (* An attempt that ended before the candidate answered -- a yield to a
          queued person before the first token -- says nothing about the
          candidate, so it clears no evidence (RFC-0458 §3.4). *)
       if provider_answered value
       then clear_answered_candidate_evidence ();
       Ok value
     | Error error, checkpoint_after, effect_disposition, dispatch ->
       let last_composed_request = composed_request_of ~attempt:idx in
       (* The provider received a scope check, but no turn input. Keep
          the next candidate's preparation failure eligible for recovery. *)
       (match dispatch, last_composed_request with
        | Keeper_attempt_dispatch.Dispatched, (Composed _ | Not_composed) ->
          dispatched_seen := true
        | Keeper_attempt_dispatch.Dispatched, Scope_probe_only
        | Rejected_before_dispatch, (Composed _ | Scope_probe_only | Not_composed) -> ());
       emit_runtime_manifest
         ~status:"failed"
         ~decision:(runtime_failed_decision ~idx ~runtime_id:attempt_runtime_id error)
         Keeper_runtime_manifest.Runtime_failed;
       (* HTTP 429 and coarse Provider.RateLimit do not identify the
          exhausted resource. Keep that unknown scope and the optional
          provider hint as candidate-only ordering evidence. A shared
          credential quota rests on the distinct HardQuota/402 contract, or
          on the provider's usage read after a 429 that states no wait. *)
       let note_quota source retry_after =
         (* A hint the provider did not really state -- zero, negative, NaN --
            named no reset. Planting it as a window would date the quota to a
            moment already past, and that window replaces an observation the
            scope already carried ([Runtime_quota_window]), leaving the scope
            looking available. The rule for reading a hint is the one
            [path_rest_sec] and [route_resumes_on_same_path] read. *)
         let resets_at = quota_deadline ~observed_at ~quota_reset_at source retry_after in
         observe_standing (Runtime_candidate_standing.Hard_quota {source; resets_at})
       in
       let note_rate_limit retry_after =
         observe_standing (Runtime_candidate_standing.Rate_limited {retry_after})
       in
       let note_failed_attempt failure =
         match walk_owner with
         | Fleet_keeper_turn { keeper_name } ->
           Option.iter
             (fun candidate ->
                Runtime_candidate_backpressure.note_failed_attempt_at ~noted_at:observed_at
                  ~candidate ~failure
                  ~recorded_by:(Runtime_candidate_backpressure.keeper_recorder ~keeper_name))
             attempt_candidate_backpressure
         | Person_keeper_turn { engine_name; _ }
         | Person_keeper_guest_turn { engine_name; owner = _; keeper_id = _ } ->
           Option.iter
             (fun candidate ->
                Runtime_candidate_backpressure.note_failed_attempt_at ~noted_at:observed_at
                  ~candidate ~failure
                  ~recorded_by:
                    (Runtime_candidate_backpressure.keeper_recorder ~keeper_name:engine_name))
             attempt_candidate_backpressure
         (* A guest walk never walks again either: a mark naming its host
            would hold the candidate behind the host's turns. *)
         | Fork_walk _ | Patch_walk _ | Guest_walk (Person_host _ | Operator_host _)
         | One_shot_walk -> ()
       in
       (* The evidence follows the failure route, the one classification of
          this error that the keeper's failure handling reads, rather than a
          second reading of the error. That second reading recorded 429, 402
          and HardQuota and dropped everything else, including a closed runtime
          connection the route calls a server error (RFC-0458 §3.4). *)
       let route =
         Keeper_runtime_failure_route.route_of_error
           ~has_backup_candidates:(not is_last)
           ~boundary:Keeper_runtime_failure_route.Agent_core_execution
           error
       in
       (* A scope check can answer while another attempt records a wait.
          This wait refused the turn locally. Both error observers need to
          distinguish it from a refusal sent back by the probe itself. *)
       let dispatch =
         match route, last_composed_request with
         | Keeper_runtime_failure_route.Wait_for_stated_release _, Scope_probe_only ->
           Keeper_attempt_dispatch.Rejected_before_dispatch
         | Wait_for_stated_release _, (Not_composed | Composed _)
         | ( (Retry_after_observed _ | Rotate_now _ | Exhausted_visible_alive _)
           , (Scope_probe_only | Not_composed | Composed _) ) -> dispatch
       in
       let record_route_evidence () =
        match route with
        | Keeper_runtime_failure_route.Retry_after_observed
            { retry_class = Keeper_runtime_failure_route.Rate_limited; retry_after } ->
          note_rate_limit retry_after;
          (* A 429 that states no wait does not say whether a throttle or a
             spent usage window refused the account, and alone it rests the
             path only the throttle floor. Ollama Cloud answers a spent
             session window this way (2026-10-05 and 10-06: 2,185 refusals,
             each keeper on the lane calling again about once a minute for
             62 and then 105 minutes). The declared [usage-read] answers it
             as it answers a 403, below. A 429 that states its wait has
             already said how long the path rests. *)
          (match Keeper_runtime_failure_route.usable_retry_after retry_after with
           | Some _ -> ()
           | None -> read_usage_after_account_refusal candidate)
        | Keeper_runtime_failure_route.Retry_after_observed
            { retry_class = Keeper_runtime_failure_route.Hard_quota source; retry_after } ->
          (* A spent quota that states no reset rests the scope only to the
             fallback cap, a time MASC set: the path comes back then and is
             refused again while the window stays spent. GLM's 1308 states
             its reset only in prose. The provider's declared [usage-read]
             dates the rest, as after a 429 without a wait. The refusal is
             recorded first, so a turn cancelled during the read, and a walk
             that runs meanwhile, still see the path rest; a dated window
             the read finds replaces that observation. A
             failed read leaves the observation, and the next refusal reads
             again. A payment refusal (402) names no usage window and is not
             read. *)
          note_quota source retry_after;
          (match Keeper_runtime_failure_route.usable_retry_after retry_after, source with
           | None, Keeper_runtime_failure_route.Provider_quota_refused ->
             read_usage_after_account_refusal candidate
           | ( Some _
             , ( Keeper_runtime_failure_route.Payment_refused
               | Keeper_runtime_failure_route.Provider_quota_refused ) )
           | None, Keeper_runtime_failure_route.Payment_refused -> ())
        | Keeper_runtime_failure_route.Retry_after_observed
            { retry_class = Keeper_runtime_failure_route.Server_error; retry_after = _ } ->
          note_failed_attempt Runtime_candidate_backpressure.Server_error
        | Keeper_runtime_failure_route.Retry_after_observed
            { retry_class = Keeper_runtime_failure_route.Empty_completion _
            ; retry_after = _
            } ->
          (* The provider answered. It disproves an earlier "failed without
             answering" observation and an undated quota, even though this
             turn still fails for having no usable completion. *)
          clear_answered_candidate_evidence ()
        | Keeper_runtime_failure_route.Retry_after_observed
            { retry_class = Keeper_runtime_failure_route.Network_transient; retry_after = _ } ->
          note_failed_attempt Runtime_candidate_backpressure.Network_transient
        (* The connection did not open, so the request never reached this
           candidate and says nothing about whether it answers. A host that
           lost its network fails every candidate this way at once; a mark on
           each would reorder the lane for every Keeper until each answered
           again (#38403). Standing stays as it was: no mark is added and none
           is cleared. A host name that is wrong for this candidate still
           shows on every attempt, in the turn receipt's walk evidence
           ([provider_connect_failed], [not_sent]), and in the route class
           when it ends the turn (RFC #52028 §3.6). *)
        | Keeper_runtime_failure_route.Retry_after_observed
            { retry_class = Keeper_runtime_failure_route.Connection_not_opened
            ; retry_after = _
            } -> ()
        | Keeper_runtime_failure_route.Retry_after_observed
            { retry_class = Keeper_runtime_failure_route.Provider_timeout; retry_after = _ } ->
          note_failed_attempt Runtime_candidate_backpressure.Provider_timeout
        (* The wait expired in MASC's own admission before anything was sent,
           which says nothing about the candidate. *)
        | Keeper_runtime_failure_route.Retry_after_observed
            { retry_class = Keeper_runtime_failure_route.Local_admission_timeout
            ; retry_after = _
            } -> ()
        (* A 529 or a provider capacity pool refused this candidate without
           an answer. The next candidate is a different pool. *)
        | Keeper_runtime_failure_route.Retry_after_observed
            { retry_class = Keeper_runtime_failure_route.Provider_capacity; retry_after = _ } ->
          note_failed_attempt Runtime_candidate_backpressure.Provider_capacity
        (* A 403 refused the account (e.g. OpenRouter daily key limit, Kimi
           5-hour window, or a missing entitlement). Structured quota/billing
           403s already arrived as [Hard_quota] via [Retry.classify_structured_refusal].
           For an unstructured 403, ask [usage-read] when declared so a spent
           window rests the scope with the provider's stated reset and is
           promoted to [HardQuota] below; a 403 with confirmed headroom or no
           [usage-read] rotates without fabricating a quota rest. *)
        | Keeper_runtime_failure_route.Rotate_now
            { rotate = Keeper_runtime_failure_route.Authorization_refused } ->
          read_usage_after_account_refusal candidate
        (* A credential denial rotates to the next candidate within this
           turn only. Held as ordering evidence it would stay until the head
           itself answered, which it never gets to do while a sibling
           answers, so every new turn starts again from the head. The moment
           goes to [Runtime_credential_refusal], which says who reads it and
           what ends it. *)
        | Keeper_runtime_failure_route.Rotate_now
            { rotate = Keeper_runtime_failure_route.Auth_failed } ->
          observe_standing
            (Runtime_candidate_standing.Credential_refused
               { noted_at = observed_at })
        (* These candidates answered, or the failure says nothing durable
           about their ability to answer a later turn (RFC-0458 §3.4, §6).
           The attempt notes a refusal without a reason on its scope, and
           the scope's next attempt tells it from a scope that refuses every
           request ([Keeper_scope_probe]); the walk keeps nothing for it. *)
        | Keeper_runtime_failure_route.Rotate_now
            { rotate =
                ( Keeper_runtime_failure_route.Model_unavailable
                | Keeper_runtime_failure_route.Resumable_cli_session
                | Keeper_runtime_failure_route.Candidates_filtered
                | Keeper_runtime_failure_route.Runtime_exhausted
                | Keeper_runtime_failure_route.No_progress_empty
                | Keeper_runtime_failure_route.No_progress_thinking_only
                | Keeper_runtime_failure_route.No_progress_truncated
                | Keeper_runtime_failure_route.Refusal_body_not_received
                | Keeper_runtime_failure_route.Admission
                | Keeper_runtime_failure_route.Provider_reported_failure
                | Keeper_runtime_failure_route.Request_refused
                | Keeper_runtime_failure_route.Provider_wire_defect
                (* the input outgrew this window; it says nothing about
                   the candidate answering a smaller turn (#38984). *)
                | Keeper_runtime_failure_route.Context_window_exceeded )
            } ->
          ()
        (* A 5xx the provider called permanent failed this candidate without
           an answer, the same fact a transient 5xx records. *)
        | Keeper_runtime_failure_route.Rotate_now
            { rotate = Keeper_runtime_failure_route.Server_error_not_transient } ->
          note_failed_attempt Runtime_candidate_backpressure.Server_error
        (* The turn's input or MASC itself failed; another candidate would not
           do better, so this is no evidence about this one. Similarly, a walk
           wait carries existing stated waits and adds no new attempt mark. *)
        | Keeper_runtime_failure_route.Exhausted_visible_alive _
        | Keeper_runtime_failure_route.Wait_for_stated_release _ -> ()
       in
       (* When an HTTP 403 refusal was confirmed as a spent quota window by
          [usage-read], promote the error to typed [HardQuota] (carrying the
          provider's reset wait when stated) and recompute [route] BEFORE
          reporting the attempt error or evaluating same-path deferral. *)
       let promote_usage_confirmed_403 () =
         let unchanged () = error, route, failure_deadline ~observed_at ~quota_reset_at route in
         match route with
         | Keeper_runtime_failure_route.Rotate_now { rotate } ->
           (match rotate, attempt_quota_scope with
            | Keeper_runtime_failure_route.Authorization_refused, Some scope ->
              let now = Unix.gettimeofday () in
              let promote release_at retry_after =
                 let promoted =
                   Agent_core.Error.Provider
                     (Llm_provider.Error.HardQuota
                        { provider = attempt_runtime_id
                        ; retry_after
                        ; detail = Agent_core.Error.to_string error
                        })
                 in
                 let promoted_route =
                   Keeper_runtime_failure_route.route_of_error
                     ~boundary:Keeper_runtime_failure_route.Agent_core_execution
                     promoted
                 in
                 promoted, promoted_route, Some release_at
              in
              (* The decision and its absolute time come from one usage
                 observation, even if the scope changes during reporting. *)
              (match Runtime_quota_window.spent ~scope ~now with
               | Some { rest = Reset_stated at; _ } ->
                 promote at (Some (Float.max 1.0 (at -. now)))
               | Some { cause = Usage_read; rest = Observed_until at } ->
                 promote at None
               | Some { cause = Refused _; rest = Observed_until _ } | None -> unchanged ())
            | Keeper_runtime_failure_route.Authorization_refused, None
            | ( ( Keeper_runtime_failure_route.Auth_failed
                | Keeper_runtime_failure_route.Model_unavailable
                | Keeper_runtime_failure_route.Resumable_cli_session
                | Keeper_runtime_failure_route.Candidates_filtered
                | Keeper_runtime_failure_route.Runtime_exhausted
                | Keeper_runtime_failure_route.No_progress_empty
                | Keeper_runtime_failure_route.No_progress_thinking_only
                | Keeper_runtime_failure_route.No_progress_truncated
                | Keeper_runtime_failure_route.Refusal_body_not_received
                | Keeper_runtime_failure_route.Admission
                | Keeper_runtime_failure_route.Provider_reported_failure
                | Keeper_runtime_failure_route.Request_refused
                | Keeper_runtime_failure_route.Provider_wire_defect
                | Keeper_runtime_failure_route.Server_error_not_transient
                | Keeper_runtime_failure_route.Context_window_exceeded )
              , (Some _ | None) ) -> unchanged ())
         | Keeper_runtime_failure_route.Retry_after_observed _
         | Keeper_runtime_failure_route.Exhausted_visible_alive _
         | Keeper_runtime_failure_route.Wait_for_stated_release _ -> unchanged ()
       in
       let report_attempt_error reported_error () =
         on_attempt_error
           ~runtime_id:attempt_runtime_id
           ~attempt:idx
           ~dispatch
           reported_error
       in
       (* Let observers retain this failure's stated rest before a later
          candidate outlives it. The quota/usage read above owns that evidence;
          a callback before it cannot observe the refusal's newly stated end.
          A turn cancelled during that read still reports the failure, with
          the rest recorded before the read, and then ends as cancelled. In
          a fiber the report runs shielded from that cancellation, so a report
          that suspends cannot raise a new [Cancelled] over the original. *)
       (* Use the return time even if reporting outlives a short wait.
          A past release makes the retry claimable immediately. *)
       let check_release error route =
         let module Route = Keeper_runtime_failure_route in
         (* A sibling can learn a reset while the probe is in flight.
            Its refusal may carry no date. Only a provider-stated time
            holds the unsent turn, never the local observation's expiry. *)
         let probe_release retry_after =
           match
             Runtime_candidate_standing.stated_until ~now:observed_at
               ~quota_scope_of:(fun _ -> attempt_quota_scope)
               ~candidate_backpressure_of:(fun _ -> attempt_candidate_backpressure)
               candidate
           with
           | Some _ as until -> until
           | None -> Option.map (fun delay -> observed_at +. delay) retry_after
         in
         match route, last_composed_request with
         | ( Route.Wait_for_stated_release { release_at; _ }
           , (Scope_probe_only | Composed _ | Not_composed) ) ->
           Some release_at
         | ( Route.Retry_after_observed
               { retry_class =
                   ( Route.Rate_limited
                   | Route.Hard_quota (Route.Payment_refused | Route.Provider_quota_refused) )
               ; retry_after
               }
           , Scope_probe_only ) ->
           probe_release retry_after
         | ( Route.Retry_after_observed
               { retry_class = Route.Rate_limited; retry_after = Some delay }
           , Not_composed )
           when dispatch = Keeper_attempt_dispatch.Rejected_before_dispatch ->
           (* A dated preflight refusal left the pending input unsent.
              Not_composed alone does not prove that the host was never called. *)
           Option.bind (Route.usable_retry_after (Some delay))
             (fun seconds -> probe_release (Some seconds))
         | Route.Rotate_now _, Scope_probe_only
           when Keeper_scope_probe.refused_without_reason error ->
           probe_release None
         | ( Route.Retry_after_observed
               { retry_class =
                   ( Route.Rate_limited
                   | Route.Hard_quota (Route.Payment_refused | Route.Provider_quota_refused) )
               ; retry_after = Some _ | None
               }
           , (Composed _ | Not_composed) )
         | ( Route.Retry_after_observed
               { retry_class =
                   ( Route.Provider_capacity
                   | Route.Empty_completion _
                   | Route.Server_error
                   | Route.Network_transient
                   | Route.Connection_not_opened
                   | Route.Provider_timeout
                   | Route.Local_admission_timeout )
               ; retry_after = Some _ | None
               }
           , (Scope_probe_only | Composed _ | Not_composed) )
         | ( (Route.Rotate_now _ | Route.Exhausted_visible_alive _)
           , (Scope_probe_only | Composed _ | Not_composed) ) ->
           None
       in
       let error, route, failure_release_at, check_wait =
         match record_route_evidence () with
         | () ->
           let error, route, release_at = promote_usage_confirmed_403 () in
           let release = check_release error route in
           report_attempt_error error ();
           error, route, release_at, release
         | exception (Eio.Cancel.Cancelled _ as cancelled) ->
           let backtrace = Printexc.get_raw_backtrace () in
           (match Fs_compat.execution_context () with
            | Fs_compat.Eio_fiber -> Eio.Cancel.protect (report_attempt_error error)
            | Fs_compat.Non_eio -> report_attempt_error error ());
           Printexc.raise_with_backtrace cancelled backtrace
       in
       (* Stable demotion retains every declared candidate, including when
          all are observed unavailable; a rest MASC chose only orders. A
          candidate still inside the time its provider stated also stays in
          the walk, behind the ones that can be called, so a suffix can
          still be handed to it, but the walk does not call it (K1). The
          split is read here, after this failure was recorded. *)
       let callable_rest, waiting_rest = split_by_stated_wait (demote_rest rest) in
       let rest = callable_rest @ List.map fst waiting_rest in
       let continuation = attempt_continuation ~dispatch error in
       let request_retry_admitted = match continuation with
         | Runtime_attempt_dispatch.Next_may_dispatch -> true
         | Original_must_resolve -> false in
       let retry_admitted =
         allow_retry ~runtime_id:attempt_runtime_id ~attempt:idx error
         && request_retry_admitted
       in
       let effect_retry_admitted =
         Keeper_provider_attempt_effect.allows_same_turn_retry
           effect_disposition
       in
       let terminal_error =
         match effect_disposition with
         | Keeper_provider_attempt_effect.No_effect_observed -> error
         | Keeper_provider_attempt_effect.Effect_attempted
         | Keeper_provider_attempt_effect.Observation_unavailable ->
           (* masc#28885: a fence on a turn that also recorded typed
              pre_tool_use rejections gets its own terminal label — the
              model's correction round-trip was the visible casualty.
              Disposition is identical to the plain fence. *)
           (* RFC-0454 D1: the fenced attempt's cause is the value that failed
              it. A MASC error arrives on the carrier and is kept whole;
              anything else is agent-core's typed projection. Rendering the
              error here put its own prefixed JSON inside this envelope's
              JSON, one layer of escaping per wrap. *)
           let cause =
             match classify_masc_internal_error error with
             | Some masc -> Fenced_masc masc
             | None ->
               Fenced_core (Keeper_request_failure_core.of_core_error error)
           in
           (match !pre_tool_rejects with
            | [] ->
              core_error_of_masc_internal_error
                (Provider_attempt_effect_fenced
                   { runtime_id = attempt_runtime_id
                   ; effect_disposition
                   ; cause
                   })
            | rejects ->
              core_error_of_masc_internal_error
                (Tool_correction_lost
                   { runtime_id = attempt_runtime_id
                   ; effect_disposition
                   ; reject_count = List.length rejects
                   ; cause
                   }))
       in
       let allow_accept_no_progress_retry =
         if
           Keeper_turn_driver_try_runtime.accept_no_progress_should_try_next
             error
         then
           allow_accept_no_progress_retry
             ~runtime_id:attempt_runtime_id
             ~attempt:idx
             error
         else true
       in
       let error_is_retryable =
         match route with
         | Keeper_runtime_failure_route.Wait_for_stated_release _ ->
           (* This candidate came under a wait during its scope check.
              The rest of the walk still has its own eligibility. *)
           not is_last
         | Keeper_runtime_failure_route.Retry_after_observed _
         | Keeper_runtime_failure_route.Rotate_now _
         | Keeper_runtime_failure_route.Exhausted_visible_alive _ ->
           lane_should_retry
             ~dispatch
             ~is_last
             ~allow_retry:true
             ~allow_accept_no_progress_retry
             error
       in
       let observed_overflow =
         match observed_overflow with
         | Some _ -> observed_overflow
         | None ->
           if
             Keeper_turn_driver_try_runtime.context_overflow_should_try_next
               error
           then
             Some
               { origin_runtime_id = attempt_runtime_id
               ; origin_attempt = idx
               ; lane_error = error
               ; failure_release_at = None
               ; checkpoint_after
               ; last_composed_request
               ; held = []
               ; checked_waits = []
               ; stated_paths = []
               }
           else None
       in
       let checked_waits_rev =
         match check_wait with
         | None -> checked_waits_rev
         | Some until ->
           let source =
             match route with
             | Keeper_runtime_failure_route.Wait_for_stated_release _ ->
               Runtime_candidate_standing.Model_report
             | Retry_after_observed _ | Rotate_now _ | Exhausted_visible_alive _ ->
               Runtime_candidate_standing.Provider_date
           in
           let path =
             Runtime_candidate_standing.checked_path ~now:observed_at
               ~runtime_id:attempt_runtime_id ~until ~source ~scope:attempt_quota_scope
               ~candidate:attempt_candidate_backpressure
           in
           ({ Keeper_runtime_walk_evidence.runtime_id = attempt_runtime_id; until }, path)
           :: checked_waits_rev
       in
       let from_attempt ~held ~checked_waits lane_error =
         { origin_runtime_id = attempt_runtime_id
         ; origin_attempt = idx
         ; lane_error
         ; failure_release_at = (if effect_retry_admitted then failure_release_at else None)
         ; checkpoint_after
         ; last_composed_request
         ; held
         ; checked_waits
         ; stated_paths = []
         }
       in
       let this_candidate ?(held = []) lane_error =
         from_attempt ~held ~checked_waits:(List.rev_map fst checked_waits_rev) lane_error
       in
       (* A chat operation whose last callable candidate failed goes back to
          that candidate. A turn that saved a checkpoint resumes from it when
          the failure passes with time. Each such resume needs a checkpoint
          saved after the previous one, so resumes cannot outnumber the tool
          rounds the operation ran. A turn that saved none goes back to where
          it started. One that resumed a runtime retry and whose request was
          not sent waits on that same checkpoint: the provider received
          nothing, so the attempt is no evidence about the operation. One
          that ran the admitted input and stalled runs it again. A
          cycle-restarting lane starts a new turn that regains progress with
          its first tool, so it never resumes here. *)
       let defer_same_path ~operation_id ~on_deferred basis =
         Log.Keeper.info
           "deferred operation %s to the path it failed on \
            (runtime_id=%s assignment=%s route=%s:%s basis=%s)"
           (Keeper_operation_id.to_string operation_id)
           attempt_runtime_id
           runtime_id
           (Keeper_runtime_failure_route.route_kind_label route)
           (Keeper_runtime_failure_route.route_class_label route)
           (same_path_basis_label basis);
         (* The row a reader counts this decision by. Only a lane that
            named an operation reaches it, so a lane that must not resume
            is the lane whose walks never carry this status. *)
         emit_runtime_manifest
           ~status:"deferred_same_path"
           ~decision:
             (`Assoc
               [ "idx", `Int idx
               ; "runtime_id", `String attempt_runtime_id
               ; "operation_id", `String (Keeper_operation_id.to_string operation_id)
               ; ( "route"
                 , `String
                     (Keeper_runtime_failure_route.route_kind_label route
                      ^ ":"
                      ^ Keeper_runtime_failure_route.route_class_label route) )
               ; "basis", `String (same_path_basis_label basis)
               ])
           Keeper_runtime_manifest.Runtime_routed;
         on_deferred
           { assignment_id = runtime_id
           ; failed_runtime_id = attempt_runtime_id
           ; next_runtime_id = attempt_runtime_id
           ; later_runtime_ids = []
           ; failure = error
           ; resumed = Not_resumed
           ; stated_paths = []
           }
       in
       let earlier_send =
         match turn_dispatch with
         | Turn_may_have_been_sent _ -> true
         | Turn_not_sent | Connection_not_opened _ -> false
       in
       let defer_to_the_failed_path () =
         match retry_deferral with
         | Some
             { continuation = Resume_operation_checkpoint { operation_id; start = _ }
             ; on_deferred
             }
           when tool_results_saved ()
                && Keeper_runtime_failure_route.route_resumes_on_same_path route ->
           defer_same_path ~operation_id ~on_deferred Checkpoint_saved
         | Some
             { continuation =
                 Resume_operation_checkpoint { operation_id; start = From_runtime_retry }
             ; on_deferred
             }
           when not earlier_send && not (tool_results_saved ())
                && Keeper_runtime_failure_route.route_connection_not_opened route ->
           defer_same_path ~operation_id ~on_deferred Request_not_sent
         | Some
             { continuation =
                 Resume_operation_checkpoint
                   { operation_id; start = From_admitted_input { on_input_restart } }
             ; on_deferred = _
             }
           when (not (tool_results_saved ()))
                && Keeper_runtime_failure_route.route_is_stall route ->
           (* Nothing saved and nothing resumed means nothing to resume
              from: the operation runs again from its admitted input.
              Whether tool results were saved decides which way a stalled
              chat turn takes, so a turn never resumes and restarts at
              once. *)
           if on_input_restart ()
           then begin
             Log.Keeper.info
               "restarting operation %s from its input after a stall \
                (runtime_id=%s assignment=%s route=%s:%s)"
               (Keeper_operation_id.to_string operation_id)
               attempt_runtime_id
               runtime_id
               (Keeper_runtime_failure_route.route_kind_label route)
               (Keeper_runtime_failure_route.route_class_label route);
             emit_runtime_manifest
               ~status:"restart_from_input"
               ~decision:
                 (`Assoc
                   [ "idx", `Int idx
                   ; "runtime_id", `String attempt_runtime_id
                   ; "operation_id", `String (Keeper_operation_id.to_string operation_id)
                   ; ( "route"
                     , `String
                         (Keeper_runtime_failure_route.route_kind_label route
                          ^ ":"
                          ^ Keeper_runtime_failure_route.route_class_label route) )
                   ])
               Keeper_runtime_manifest.Runtime_routed
           end
         | Some
             { continuation =
                 ( Resume_operation_checkpoint
                     { operation_id = _
                     ; start = From_admitted_input _ | From_runtime_retry | From_other_continuation
                     }
                 | Restart_cycle )
             ; on_deferred = _
             }
         | None -> ()
       in
       let next_turn_dispatch =
         match check_wait, last_composed_request, dispatch with
         | Some _, _, _
         | None, Scope_probe_only, _
         | None, (Not_composed | Composed _), Keeper_attempt_dispatch.Rejected_before_dispatch ->
           turn_dispatch
         | None, (Not_composed | Composed _), Keeper_attempt_dispatch.Dispatched ->
           let delivery =
             { failed = from_attempt ~held:[] ~checked_waits:[] error
             ; recover = defer_to_the_failed_path }
           in
           if Keeper_runtime_failure_route.route_connection_not_opened route
           then (if earlier_send then turn_dispatch else Connection_not_opened delivery)
           else Turn_may_have_been_sent delivery
       in
       (* The lane has no candidate left to call: an overflow seen anywhere
          in the rotation outranks this candidate's error so the failure
          route and blocker report the deterministic capacity bound. Cascade
          telemetry already published each candidate's own error. *)
       let end_on_this_candidate ~held =
         let finish attempt =
           lane_terminal { attempt with held; checked_waits = List.rev_map fst checked_waits_rev }
         in
         match observed_overflow, turn_dispatch, check_wait with
         | Some overflow, _, _ -> finish overflow
         | None, (Turn_may_have_been_sent delivery | Connection_not_opened delivery), Some _ ->
           (* The check learned about this path alone. Recover once using
              the earlier attempt's own route, checkpoint and identity. *)
           delivery.recover ();
           finish delivery.failed
         | None, Turn_not_sent, _
         | None, (Turn_may_have_been_sent _ | Connection_not_opened _), None ->
           let terminal = this_candidate ~held error in
           let release =
             match next_turn_dispatch, callable_rest with
             | (Turn_not_sent | Connection_not_opened _), []
               when not (tool_results_saved ())
                    && not (Keeper_runtime_failure_route.route_connection_not_opened route) ->
               release_wait ~checked_waits:terminal.checked_waits ~held
             | Turn_not_sent, ([] | _ :: _)
             | (Connection_not_opened _ | Turn_may_have_been_sent _), ([] | _ :: _) -> None
           in
           (match release with
            | Some wait ->
              let probe_failure =
                match route with
                | Keeper_runtime_failure_route.Wait_for_stated_release _ -> None
                | Retry_after_observed _ | Rotate_now _ | Exhausted_visible_alive _ -> Some terminal
              in
              let stated_paths = stated_paths checked_waits_rev waiting_rest in
              wait_for_release ~stated_paths ?probe_failure ~idx wait
            | None ->
              defer_to_the_failed_path ();
              lane_terminal terminal)
       in
       if not request_retry_admitted
       then lane_terminal (this_candidate error)
       else if not effect_retry_admitted
       then (
         (* A fence on an unobserved effect forbids handing the input to
            another candidate, but not resuming this chat operation from
            its checkpoint: the saved tool results are not run again, and
            only the step that failed is asked again. A stalled stream
            whose attempt had already shown text to the user reaches this
            branch with a route that passes with time, so without this
            call the operation ended where the unfenced branches resume.
            [Effect_attempted] stays terminal: a tool handler was entered
            and its result may not be saved. *)
         (match effect_disposition with
          | Keeper_provider_attempt_effect.Observation_unavailable ->
            defer_to_the_failed_path ()
          | Keeper_provider_attempt_effect.No_effect_observed
          | Keeper_provider_attempt_effect.Effect_attempted -> ());
         lane_terminal (this_candidate terminal_error))
       else if retry_admitted && error_is_retryable
       then (
         match callable_rest, waiting_rest with
         | _ :: _, _ | [], [] ->
           loop ~observed_overflow ~untried ~turn_dispatch:next_turn_dispatch
             ~checked_waits_rev (idx + 1) rest
         | [], (_ :: _ as waiting) ->
           (* K5: every candidate left is inside a stated wait, so this
              candidate ends the walk as its last candidate would. [is_last]
              keeps meaning that the walk has no candidate after this one;
              widening it would take this branch ahead of the suffix
              hand-over below. *)
           let earliest =
             List.fold_left
               (fun earliest (_, (until, _)) -> Float.min earliest until)
               Float.infinity
               waiting
           in
           Log.Keeper.info
             ?keeper_name:(keeper_name_of_walk_owner walk_owner)
             "runtime lane %S ends on %s: the %d candidate(s) left wait for the \
              time their provider stated (earliest %.0f): %s"
             runtime_id
             attempt_runtime_id
             (List.length waiting)
             earliest
             (String.concat
                ","
                (List.map (fun (candidate, _) -> runtime_id_of candidate) waiting));
           end_on_this_candidate ~held:(List.map provider_wait waiting))
       else if is_last
       then end_on_this_candidate ~held:[]
       else (
         (* The walk stops before the end of its lane. It hands the input to
            the candidates its hint left untried that it has not reached, in
            walk order. Candidates the chain already tried are not handed the
            input again: a resumed walk covers the whole lane, and a hint that
            named them would never shrink, so turns that each stop after a
            checkpoint would follow one another without end. A walk that
            reached none of its untried candidates hands no suffix on, because
            it would name the same untried candidates again. Each suffix of a
            chain therefore names fewer candidates than the one before, and
            the chain ends when none is left. With no suffix to hand on, a chat
            operation may still continue on the path it failed on, above. *)
         let untried_rest =
           List.filter
             (fun candidate ->
                match member_of candidate with
                | Untried -> true
                | Retry_of_tried | Failed_last -> false)
             rest
         in
         (match error_is_retryable, untried, untried_rest with
          | true, Untried_attempted, next :: later ->
            Option.iter
              (fun { continuation = _; on_deferred } ->
                 on_deferred
                   { assignment_id = runtime_id
                   ; failed_runtime_id = attempt_runtime_id
                   ; next_runtime_id = runtime_id_of next
                   ; later_runtime_ids = List.map runtime_id_of later
                   ; failure = error
                   ; resumed = Not_resumed
                   ; stated_paths = []
                   })
              retry_deferral
          | true, Untried_attempted, [] | true, No_untried_attempted, _ ->
            defer_to_the_failed_path ()
          | false, (Untried_attempted | No_untried_attempted), _ -> ());
         lane_terminal (this_candidate terminal_error)))
  and wait_for_release ~stated_paths ?probe_failure ~idx
        ((first : Keeper_runtime_walk_evidence.held), checked_waits, held) =
    let waiting_on = first.runtime_id and earliest = first.until in
    let waiting_ids = lazy (
      let id (wait : Keeper_runtime_walk_evidence.held) = wait.runtime_id in
      List.map id (checked_waits @ held))
    in
    let k3_error =
      core_error_of_masc_internal_error
        (Provider_paths_waiting { runtime_id = waiting_on; release_at = earliest })
    in
    (* Neither an entry wait nor a wait learned during a scope check sent
       the turn. Preserve a resumed checkpoint until the earliest release. *)
    (match retry_deferral with
     | Some
         { continuation =
             Resume_operation_checkpoint { operation_id; start = From_runtime_retry }
         ; on_deferred
         } ->
       let later_runtime_ids =
         List.filter (fun id -> not (String.equal id waiting_on)) (Lazy.force waiting_ids)
       in
       Log.Keeper.info
         "deferred operation %s to stated release wait \
          (waiting_on=%s assignment=%s release_at=%.0f)"
         (Keeper_operation_id.to_string operation_id)
         waiting_on
         runtime_id
         earliest;
       emit_runtime_manifest
         ~status:"deferred_same_path"
         ~decision:
           (`Assoc
             [ "idx", `Int idx
             ; "runtime_id", `String waiting_on
             ; "operation_id", `String (Keeper_operation_id.to_string operation_id)
             ; "route", `String "wait_for_stated_release:provider_paths_waiting"
             ; "basis", `String (same_path_basis_label Request_not_sent)
             ])
         Keeper_runtime_manifest.Runtime_routed;
       on_deferred
         { assignment_id = runtime_id
         ; failed_runtime_id = waiting_on
         ; next_runtime_id = waiting_on
         ; later_runtime_ids
         ; failure = k3_error
         ; resumed = Not_resumed
         ; stated_paths
         }
     | Some
         { continuation =
             ( Resume_operation_checkpoint
                 { operation_id = _
                 ; start = From_admitted_input _ | From_other_continuation
                 }
             | Restart_cycle )
         ; on_deferred = _
         }
     | None -> ());
    match probe_failure with
    | Some terminal -> lane_terminal terminal
    | None ->
      let waiting = Lazy.force waiting_ids in
      Log.Keeper.info
        ?keeper_name:(keeper_name_of_walk_owner walk_owner)
        "runtime lane %S holds the turn: all %d remaining candidate(s) \
         wait for the time their provider stated (earliest %.0f on %s): %s"
        runtime_id
        (List.length waiting)
        earliest
        waiting_on
        (String.concat "," waiting);
      emit_runtime_manifest
        ~status:"provider_paths_waiting"
        ~decision:
          (`Assoc
            [ "waiting_on", `String waiting_on
            ; "release_at", `Float earliest
            ; "held_count", `Int (List.length held)
            ; "checked_wait_count", `Int (List.length checked_waits)
            ])
        Keeper_runtime_manifest.Runtime_routed;
      lane_terminal
        { origin_runtime_id = waiting_on
        ; origin_attempt = idx
        ; lane_error = k3_error
        ; failure_release_at = None
        ; checkpoint_after = None
        ; last_composed_request = Not_composed
        ; held
        ; checked_waits
        ; stated_paths
        }
  in
  (* RFC-provider-path-rest §6.1 (K1, K3). At entry a lane with no callable
     candidate waits for the earliest stated release without making a call. *)
  let start = loop ~observed_overflow:None ~untried:No_untried_attempted
      ~turn_dispatch:Turn_not_sent ~checked_waits_rev:[] 0 in
  match split_by_stated_wait candidates with
  | [], waiting ->
    (match release_wait ~checked_waits:[] ~held:(List.map provider_wait waiting) with
     | Some wait -> wait_for_release ~stated_paths:(stated_paths [] waiting) ~idx:0 wait
     | None -> start [])
  | (_ :: _ as callable), [] -> start callable
  | (_ :: _ as callable), (_ :: _ as waiting) ->
    start (callable @ List.map fst waiting)

(* A candidate a reload removed is a binding that cannot serve, not an
   internal defect: typed as the provider's own NotFound, the lane walk
   rotates past it ([candidate_access_should_try_next]) and the failure
   route reads it as a rotation ([Model_unavailable]). As [Internal] the
   same error stopped the walk at the missing candidate with live
   candidates still untried. *)
let runtime_candidate_missing_error id =
  Agent_core.Error.Provider
    (Llm_provider.Error.NotFound
       { provider = id
       ; detail =
           Printf.sprintf
             "keeper_turn_driver: lane candidate %S disappeared from runtimes"
             id
       })

let resolve_runtime_candidate id =
  match Runtime.get_runtime_by_id id with
  | Some runtime -> Ok runtime
  | None ->
    (match Runtime.resolve_assignment id with
     | `Unavailable missing ->
       Error (Runtime_agent_core_runner.runtime_catalog_error_to_core_error
         ("Capability catalog entry unavailable: " ^ Runtime.missing_catalog_model_to_string missing))
     | `Missing | `Lane _ -> Error (runtime_candidate_missing_error id))

let resolve_runtime_candidate_for_attempt ?on_missing id =
  match resolve_runtime_candidate id with
  | Ok _ as resolved -> resolved
  | Error _ as missing ->
    Option.iter (fun consume -> consume ()) on_missing;
    missing

let resolve_runtime_candidates ids =
  let rec loop acc = function
    | [] -> Ok (List.rev acc)
    | id :: rest ->
      let* runtime = resolve_runtime_candidate id in
      loop (runtime :: acc) rest
  in
  loop [] ids

let dedupe_runtimes_preserve_order runtimes =
  let rec loop seen acc = function
    | [] -> List.rev acc
    | runtime :: rest ->
      let runtime_id = runtime.Runtime_instance.id in
      if List.exists (String.equal runtime_id) seen then
        loop seen acc rest
      else
        loop (runtime_id :: seen) (runtime :: acc) rest
  in
  loop [] [] runtimes

(* A live lane reroutes an image turn over its own candidates only. The lane is
   the whole list of runtimes this keeper may call; standalone vision-reader
   candidates are the vision tool's fleet and never a turn's dispatch target. When no lane
   candidate takes the image, the decision is [No_capable_runtime] and the
   per-attempt projection turns the image into a reading for the runtime that
   runs the turn. The set is held in the same quota and backpressure order the
   lane itself uses ([Runtime_candidate_standing.order]), and a candidate whose
   path rests until a known time ([runtime_path_rest]: a rate limit, or a quota
   window its provider or usage read dated) is left out until that time: the
   reroute and the image walk lead with a serving candidate, and when no
   serving candidate takes the image the decision is [No_capable_runtime], so
   the turn degrades on the serving lane head instead of dispatching to a path
   that cannot answer yet. The resting candidate keeps its place in the lane,
   behind the serving ones, so a walk whose serving candidates all fail still
   reaches it, and at its release it leads image turns again. A quota
   observation rests until the fallback cap after it was noted, the same way.
   A deferred lane offers no candidates: it dispatches the resumed walk
   ordered before pre-dispatch ([lane_candidate_ids] in [run_agent_turn]), so a
   decision that moved the head would be recorded as a reroute the walk never
   performs. *)
let modality_reroute_candidates ~now ~walk ~deferred_runtime_lane ~first_candidate
    ~remaining_runtimes =
  match deferred_runtime_lane with
  | Some _ -> []
  | None ->
    dedupe_runtimes_preserve_order (first_candidate :: remaining_runtimes)
    |> Runtime_candidate_standing.order
         ~now
         ~policy:(keeper_walk walk)
         ~quota_scope_of:(fun (runtime : Runtime_instance.t) ->
           Some (Runtime_instance.quota_scope_of_runtime runtime))
         ~candidate_backpressure_of:(fun (runtime : Runtime_instance.t) ->
           Some runtime.Runtime_instance.candidate_backpressure)
    |> List.filter (fun runtime ->
      match runtime_path_rest ~now runtime with
      | Path_serving -> true
      | Path_resting _ -> false)

(* The media walk (every serving lane candidate that takes the media, live ones
   first), then the rest of the lane in its given order as the degrade tail,
   where per-attempt projection turns the image into a reading. A text turn has
   an empty media walk and walks the lane as given.

   The walk leads, not the lane head. When the head takes the media itself,
   [decide_modality_reroute_for_runtime_candidates] answers [No_reroute_needed]
   on capability alone and never looks at the account, so a head exhausted by a
   402/429 would stay in front of a live capable candidate. A reroute target is
   the walk's head for the same reason. *)
let attempt_runtimes_for_turn ~media_walk ~lane =
  dedupe_runtimes_preserve_order (media_walk @ lane)

let lane_modality_reroute_decision ~checkpoint_messages ~initial_messages
    ~goal_blocks ~first_candidate ~candidates =
  Runtime_agent.decide_modality_reroute_for_runtime_candidates
    ~assigned:first_candidate
    ~candidates
    ~checkpoint_messages
    ~initial_messages
    goal_blocks

(* The WARN names the lane head the image turn does not start from and the lane
   candidate it starts from, then the assignment. *)
let log_modality_reroute ~keeper_name ~assignment_id ~first_candidate_id = function
  | Runtime_agent.No_reroute_needed | Runtime_agent.No_capable_runtime _ -> ()
  | Runtime_agent.Reroute { target; reason } ->
    Log.Keeper.warn
      "%s: RFC-0265 modality reroute %s -> %s (assignment %s: %s)"
      keeper_name
      first_candidate_id
      target.Runtime_instance.id
      assignment_id
      reason

type attempt_inference_policy =
  { attempt_enable_thinking : bool option
  ; attempt_preserve_thinking : bool option
  }

let attempt_inference_policy
    ~runtime_id
    ~fallback_enable_thinking
    ()
  =
  let runtime_seed = Runtime_inference.for_runtime ~name:runtime_id in
  let attempt_enable_thinking =
    match runtime_seed.thinking_enabled with
    | Some _ as enabled -> enabled
    | None -> fallback_enable_thinking
  in
  { attempt_enable_thinking; attempt_preserve_thinking = runtime_seed.preserve_thinking }

(* Whether any request of this attempt reached a provider. The pre-dispatch
   serialization observer fires just before a request leaves, after the
   pipeline's own checks, so when it never fired no provider saw the attempt.
   The shape then only says who refused it: the pipeline's route stage refuses
   a request it will not send with [Attempt_rejected] (no output ceiling, an
   invalid prepared request), [InputCapacity] (a serving constraint it can
   judge locally), [ContextOverflow] (a window it counted locally) or
   [InvalidConfig] (no or an invalid declared context limit), and the media
   store refuses one whose history media it cannot read or keep ([Media]: a
   local store, so no provider saw it). A provider gives
   the same capacity shapes only after a request went out, so they pair with a
   fired observer. Any other error with no request out, such as a failed
   token-count round trip, may have reached the provider and stays dispatched.
   One attempt can send several requests, so a refusal after an earlier one
   went out is dispatched too. *)
let provider_attempt_dispatch ~request_serialized result =
  match request_serialized, result with
  | ( false
    , Error
        ( Agent_core.Error.Api
            ( Llm_provider.Retry.InvalidRequest
                { reason = Llm_provider.Retry.Attempt_rejected; _ }
            | Llm_provider.Retry.InputCapacity _
            | Llm_provider.Retry.ContextOverflow _ )
        | Agent_core.Error.Config (Agent_core.Error.InvalidConfig _)
        | Agent_core.Error.Media _ ) ) ->
    Keeper_attempt_dispatch.Rejected_before_dispatch
  | ( (true | false)
    , ( Ok _
      | Error
          (Agent_core.Error.Api
             ( Llm_provider.Retry.RateLimited _
             | Llm_provider.Retry.Overloaded _
             | Llm_provider.Retry.ServerError _
             | Llm_provider.Retry.AuthError _
             | Llm_provider.Retry.AuthorizationError _
             | Llm_provider.Retry.PaymentRequired _
             | Llm_provider.Retry.NotFound _
             | Llm_provider.Retry.NetworkError _ | Llm_provider.Retry.Connect_failed _
             | Llm_provider.Retry.Timeout _ )) ) )
  | ( true
    , Error
        (Agent_core.Error.Api
           ( Llm_provider.Retry.InvalidRequest _
           | Llm_provider.Retry.InputCapacity _
           | Llm_provider.Retry.ContextOverflow _ )) )
  | ( false
    , Error
        (Agent_core.Error.Api
           (Llm_provider.Retry.InvalidRequest
              { reason =
                  ( Llm_provider.Retry.Json_parse_error
                  | Llm_provider.Retry.Request_body_refused_by_provider _
                  | Llm_provider.Retry.Refusal_body_not_received
                  | Llm_provider.Retry.Unknown_invalid_request
                  | Llm_provider.Retry.Unclassified_status _ )
              ; _
              })) )
  | ((true | false), Error (Agent_core.Error.Provider _))
  | ((true | false), Error (Agent_core.Error.Agent _))
  | ((true | false), Error (Agent_core.Error.Mcp _))
  | ( (true | false)
    , Error
        (Agent_core.Error.Config
           ( Agent_core.Error.MissingEnvVar _
           | Agent_core.Error.UnsupportedProvider _
           | Agent_core.Error.CredentialUnavailable _
           | Agent_core.Error.SensitiveValueInConfig _ )) )
  | (true, Error (Agent_core.Error.Config (Agent_core.Error.InvalidConfig _)))
  | ((true | false), Error (Agent_core.Error.Serialization _))
  | ((true | false), Error (Agent_core.Error.Io _))
  | ((true | false), Error (Agent_core.Error.Orchestration _))
  | (true, Error (Agent_core.Error.Media _))
  | ((true | false), Error (Agent_core.Error.Internal _))
  | ((true | false), Error (Agent_core.Error.Internal_carried _)) -> Keeper_attempt_dispatch.Dispatched

(* Where an official client's carried range begins when no seed or
   Librarian position is later (RFC keeper-context-window-in-tokens §13.4).
   Only a session trace names the last completed turn on this history, so a
   turn without one does not know where it began, and the carried-front
   model sends the newest atom alone for that
   ([Keeper_carried_front.Turn_boundary_unknown]) rather than everything: a
   short range costs one turn of context, the whole history costs the turn.
   [Turn_boundary { end_atom = 0 }] means a history with no completed turn,
   which is not what these turns know. *)
let official_client_turn_start ~session_id ~read_boundary =
  match session_id with
  | Some _ -> read_boundary ()
  | None ->
    Keeper_carried_front.Turn_boundary_unknown
      { reason = "no session trace names the last completed turn" }
;;

(* Native recovery evidence can close the retry boundary, but cannot erase an
   effect already observed by the selected runtime adapter. *)
let observe_native_attempt ?on_request_observation binding run ~on_model_retry ~idx ~runtime_id candidate =
  let observed = ref false in
  (* A single invocation journal includes all of its primary and retry
     requests. Keep its original owner and attribute each wire observation
     and ledger sample to the model active for that particular request. *)
  let active = ref runtime_id in
  let on_retry_runtime (runtime : Runtime_instance.t) =
    active := runtime.id;
    on_model_retry (Resolved_runtime runtime)
  in
  let active_id () = !active in
  let on_request_evidence = Option.map (fun observe evidence ->
    observed := true;
    observe {Request_observation.runtime_profile=runtime_id;attempt=idx;evidence})
    on_request_observation in
  let provider_returned_at = ref None in
  let quota_reset_at = ref None in
  let result, checkpoint, effect_disposition, dispatch =
    run ?on_request_evidence ~provider_returned_at ~quota_reset_at ~on_retry_runtime ~active_id ~idx ~runtime_id candidate in
  (* NDT-OK: local paths with no provider return are timed here before
     synthesizing missing request evidence or emitting a manifest. *)
  let observed_at = match !provider_returned_at with
    | Some at -> at
    | None -> Unix.gettimeofday () in
  if not !observed then Option.iter (fun observe ->
    let checkpoint_owner = match candidate with
      | Resolved_runtime runtime ->
        Some (Runtime_execution.checkpoint_owner runtime.Runtime_instance.execution)
      | Missing_runtime _ -> None in
    observe (Keeper_direct_native_continuation.unreported_request_evidence
      ~binding ~dispatch ~checkpoint_owner)) on_request_evidence;
  let effect_disposition = match binding, effect_disposition with
    | Some binding, Keeper_provider_attempt_effect.No_effect_observed ->
      Keeper_direct_native_continuation.binding_effect_observation ~binding
    | None, _
    | Some _, (Keeper_provider_attempt_effect.Effect_attempted
              | Keeper_provider_attempt_effect.Observation_unavailable) -> effect_disposition in
  (result, checkpoint, effect_disposition, dispatch), observed_at, !quota_reset_at
;;

let read_provider_progress ~base_path ~keeper_name () =
  try
    match Keeper_registry.get ~base_path keeper_name with
    | Some { current_turn_observation = Some obs; _ } ->
      Some
        { Keeper_turn_driver_try_provider.last_progress_at = obs.last_progress_at
        ; active_tool_count = obs.active_tool_count
          (* The approval registry owns this fact. Read it in the same probe
             call instead of maintaining another copy on the observation. *)
        ; awaiting_approval =
            List.exists
              (fun (p : Keeper_tool_approval_registry.pending) ->
                 String.equal p.keeper_name keeper_name)
              (Keeper_tool_approval_registry.pending
                 (Keeper_tool_approval_registry.shared ()))
        }
    | Some _ | None -> None
  with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | exn ->
    Log.Keeper.warn
      "progress probe read failed for %s: %s (deadline falls back to elapsed)"
      keeper_name
      (Printexc.to_string exn);
    None
;;

(* The speaker the turn's input message carries, kept with the canonical row
   a runtime that writes its own history records. A message without a
   readable speaker records none rather than a guessed one. *)
let canonical_input_speaker goal_metadata =
  match Keeper_input_speaker.classify goal_metadata with
  | Keeper_input_speaker.Present speaker -> Some speaker
  | Keeper_input_speaker.Absent | Keeper_input_speaker.Invalid _
  | Keeper_input_speaker.Duplicate -> None
;;

(* An isolated walk never joins a Keeper's request history or borrows an
   unrelated account. Conversely, a snapshot or a patch walk's event cannot
   select a tool-bearing Keeper turn or a completion review. The patch walk's
   input is written qualified: [Patch_walk] alone names the walk owner. *)
let walk_input_pairing walk_owner (input_source : Keeper_request_source.t) =
  let refused detail =
    Error
      (Agent_core.Error.Config
         (Agent_core.Error.InvalidConfig { field = "input_source"; detail }))
  in
  match walk_owner, input_source with
  | Fork_walk _, Sessionless Fork_snapshot
  | Guest_walk _, Sessionless Slack_guest
  | Patch_walk _, Keeper_request_source.(Sessionless Patch_walk) -> Ok ()
  | Fork_walk _,
    Keeper_request_source.(Keeper_history _ | Sessionless (Slack_guest | Completion_review | Patch_walk)) ->
    refused "A fork takes only its private snapshot"
  | Guest_walk _,
    Keeper_request_source.(Keeper_history _ | Sessionless (Fork_snapshot | Completion_review | Patch_walk)) ->
    refused "A guest walk takes only the Slack guest input"
  | Patch_walk _,
    Keeper_request_source.(Keeper_history _ | Sessionless (Fork_snapshot | Completion_review | Slack_guest)) ->
    refused "A patch walk takes only the event its cable plugged in"
  | (Fleet_keeper_turn _ | Person_keeper_turn _ | Person_keeper_guest_turn _ | One_shot_walk),
    Sessionless Slack_guest ->
    refused "Only a guest walk takes the Slack guest input"
  | (Fleet_keeper_turn _ | Person_keeper_turn _ | Person_keeper_guest_turn _ | One_shot_walk),
    Sessionless Fork_snapshot ->
    refused "Only a fork takes its private snapshot"
  | (Fleet_keeper_turn _ | Person_keeper_turn _ | Person_keeper_guest_turn _ | One_shot_walk),
    Keeper_request_source.(Sessionless Patch_walk) ->
    refused "Only a patch walk takes a patch walk's event"
  | (Fleet_keeper_turn _ | Person_keeper_turn _ | Person_keeper_guest_turn _ | One_shot_walk),
    (Keeper_history _ | Sessionless Completion_review) -> Ok ()
;;

let run_named
    ?continuation_channel
    ~runtime_id
    ?(keeper_name = "")
    ~walk_owner
    ?pre_tool_rejects
    ~base_path
    ~media_store
    ?media_readers
    ~goal
    ?goal_blocks
    ?(goal_metadata = [])
    ~input_source
    ?keeper_turn_ref
    (* Required, not defaulted to "". Three of the runtimes this dispatches to
       -- Codex, Claude Code, Antigravity -- refuse a blank composition in
       [Keeper_official_client_host.prepare_turn], because a blank one runs the
       turn under the vendor's built-in instructions with masc's tool surface
       still attached (#33165). A default that part of the domain rejects is not
       a default: it left 34 cases red across the three official-client suites
       and #33165 fixed one of the five call sites, because an optional
       argument asks nobody. Callers that mean "no system prompt" now say so
       (#33862). *)
    ~system_prompt
    ?(masc_tools = Keeper_masc_tools.Full)
    ?(tools = [])
    ?(loading_plan = Keeper_official_client_host.All_on_demand)
    ~agent_core_tools
    ?project_for_runtime
    ?(tool_requirement = Keeper_required_tools.Optional)
    ?required_native_posture
    ?(initial_messages = [])
    ?(history_front = Keeper_turn_history.starts_whole)
    ?argument_demotion_seed
    ?(this_turn_opening = Keeper_turn_driver_try_provider.Opened_after_its_input)
    ?model_input_projection
    ?temperature
    ?(accept = fun (_ : Agent_core.Types.api_response) -> true)
    ?hooks
    ?approval_gate
    ~raw_trace
    ?live_stream_consumer
    ?on_event
    ?on_yield
    ?on_resume
    ?agent_ref
    ?checkpoint_sidecar
    ?(cache_system_prompt = false)
    ?checkpoint_sink
    ?saved_tool_boundary_is_current
    ?context_injector
    ?context
    ?(terminal_effect_state = fun () -> Keeper_tools_agent_core.Terminal_effect_open)
    ?enable_thinking
    ?cooperative_yield_probe
    ?agent_core_checkpoint
    ?native_binding
    ?(continue_from_checkpoint = false)
    ?trace_link
    ?event_bus
    ?on_runtime_observation
    ?on_request_wire_observation
    ?on_reply_request
    ?on_request_attribution
    ?official_client_continuation
    ?on_checkpoint_prepared
    ?official_task_reference
    ?direct_scope
    ?official_client_composed_context
    ?on_official_client_tool_boundary
    ?on_child_content_observation
    ?on_native_task_observation
    ?on_provider_retry
    ?on_native_tool_progress
    ?on_native_tool_completion
    ?on_tool_execution
    ?on_official_client_result_handoff
    ?on_official_client_native_action
    ?on_official_client_usage_report
    ?on_model_input_window_observation
    ?on_response_observed_model_input
    ?on_refused_model_input
    ?carried_front_seed
    ?runtime_manifest_context
    ?runtime_manifest_append
    ?model_choice
    ?deferred_runtime_lane
    ?on_memory_capacity_refusal
    ?fork_history
    ?on_runtime_attempt
    ?on_request_observation
    ?on_request_execution_ready
    ?runtime_retry_deferral
    ?checkpoint_progress
    ?attempt_continuation
    ?on_runtime_attempt_error
    ?on_runtime_lane_terminal_error
    ?on_deferred_runtime_consumed
    ?(output_contract = Provider_default)
    ?provider_config_transform
    ?sw
    ?net
    ()
  : (named_run_result, Agent_core.Error.t) result =
  match walk_input_pairing walk_owner input_source with
  | Error e -> Error e
  | Ok () ->
  Runtime_response_identity_scope.without_identity (fun () ->
  (* [initial_messages] starts at this message of the stored history. *)
  let first_message = Keeper_turn_history.front_first_message history_front in
  let live_stream_consumer =
    match live_stream_consumer with
    | Some flag -> flag
    | None -> Option.is_some on_event
  in
  let required_native_posture =
    match walk_owner with
    | Fork_walk _ | Patch_walk _ -> Some Runtime_native_tools.Native_none
    | Fleet_keeper_turn _ | Person_keeper_turn _ | Person_keeper_guest_turn _ | Guest_walk _
    | One_shot_walk ->
      required_native_posture
  in
  let masc_tools_enabled = delivers_masc_tools walk_owner masc_tools in
  let tools = if masc_tools_enabled then tools else [] in
  let agent_core_tools = if masc_tools_enabled then agent_core_tools else [] in
  let loading_plan =
    if masc_tools_enabled
    then loading_plan
    else Keeper_official_client_host.All_on_demand
  in
  let session_id = Keeper_request_source.trace_id input_source in
  (* A run that serves no chat execution has no owner among the receipts. *)
  let outbox_viewer = match direct_scope with
    | None -> Keeper_client_tool_outbox.Unowned_only
    | Some scope -> Keeper_client_tool_outbox.Owner_and_unowned scope in
  let tool_requirement = match output_contract with
    | Tool_verdict -> Keeper_required_tools.Required
    | Provider_default -> tool_requirement in
  if output_contract = Tool_verdict
     && (Option.is_none (Runtime.get_runtime_by_id runtime_id)
         || Option.is_some deferred_runtime_lane) then
    Error
      (Keeper_review_admission_error.core_error
         (Verifier_runtime_unsuitable
            { detail = "A verifier slot requires a direct runtime binding without a deferred lane" }))
  else
  if continue_from_checkpoint && Option.is_none agent_core_checkpoint then
    Error
      (Agent_core.Error.Config
         (Agent_core.Error.InvalidConfig
            { field = "continuation_checkpoint"
            ; detail = "An admitted-input continuation requires its persisted checkpoint"
            }))
  else
  match require_eio ?sw ?net () with
  | Error e -> Error (eio_context_error_to_core_error e)
  | Ok (sw, net) ->
	  (* Lane-aware dispatch: resolve a runtime id or ordered failover lane, then
	     attempt candidates sequentially with manifest evidence per attempt. *)
	  let runtime_id = String.trim runtime_id in
	  (* A front moved after a refusal is a position in this history, so it
	     holds for every Agent Core candidate of this turn. Kept here, at the
	     turn, because the lane walks candidates one by one: held inside a
	     candidate's own run it was lost at the walk's next step, and the
	     next candidate composed the whole history again (2026-09-18:
	     one Keeper shrank 16 MB to 3.7 MB on one candidate and sent 16 MB
	     to the next). *)
      (* Freeze the pair for the whole dispatch, including provider failover.
         The checkpoint remains the source of every atom index. *)
      (* The turn log and the Memory read end both count messages of the
         history the turn was seeded with; one set of openings turns either
         count into an atom. *)
      let initial_openings = Eio.Lazy.from_fun ~cancel:`Restart (fun () ->
        Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
          Runtime_model_input_tail_window.openings_from ~first_message initial_messages)) in
      (* The end of the last completed turn on this history: where a request
         with no absorbed point starts (RFC keeper-context-window-in-tokens
         §13.4) and the boundary before which completed arguments bind. With
         it, where this turn began, which rules 7 and 8 read (RFC
         librarian-lifecycle §4.10). Both come from one read of the turn log,
         once per turn for every lane. *)
      let turn_starts = Eio.Lazy.from_fun ~cancel:`Restart (fun () ->
        match session_id with
        | Some trace_id ->
          let openings = Eio.Lazy.force initial_openings in
          Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
            Keeper_turn_driver_try_provider.turn_starts
              ~config:(Workspace.default_config base_path) ~keeper_name ~trace_id
              ~openings)
        | None ->
          { Keeper_turn_driver_try_provider.boundary = Keeper_carried_front.Turn_boundary { end_atom = 0 }
          ; boundary_before_history = None
          ; this_turn = None
          ; continues = Keeper_turn_log_store.No_rolled_over_turn
          }) in
      let turn_boundary = Eio.Lazy.from_fun ~cancel:`Restart (fun () ->
        (Eio.Lazy.force turn_starts).Keeper_turn_driver_try_provider.boundary) in
      let official_client_turn_boundary = Eio.Lazy.from_fun ~cancel:`Restart (fun () ->
        official_client_turn_start ~session_id
          ~read_boundary:(fun () -> Eio.Lazy.force turn_boundary)) in
      let continuity = Eio.Lazy.from_fun ~cancel:`Restart (fun () ->
        match input_source with
        | Keeper_request_source.Sessionless sessionless -> Keeper_turn_driver_try_provider.Sessionless sessionless
        | Keeper_request_source.Keeper_history { trace_id } ->
          (match walk_owner with
           | Person_keeper_turn _ | Person_keeper_guest_turn _ | Fork_walk _ | Patch_walk _
           | Guest_walk (Person_host _ | Operator_host _) ->
             Keeper_turn_driver_try_provider.Keeper_history
               { trace_id; continuity = No_read_end }
           | Fleet_keeper_turn _ | One_shot_walk ->
             let openings = Eio.Lazy.force initial_openings in
             Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
               let continuity, note =
                 Keeper_turn_driver_try_provider.read_keeper_continuity
                   ~config:(Workspace.default_config base_path)
                   ~keeper_name ~trace_id ~openings
               in
               Option.iter
                 (Keeper_turn_driver_try_provider.log_continuity_note ~keeper_name)
                 note;
               Keeper_turn_driver_try_provider.Keeper_history { trace_id; continuity })))
      in
	  let refused_carried_front = ref None in
	  (* The same front the Agent Core branch reads, for the official-client
	     branches: they cut their start seed from this very history
	     ([Keeper_carried_front.Hands_over_its_own_list]), so a range the last
	     completed turn measured names the same atoms there. A front a refusal
	     moved is the turn's, not one candidate's, so it stands for these
	     candidates too. The ACP lane moves this seed further by its own
	     ledger's size signal; the other official lanes hold no ledger, so
	     this is their whole answer. *)
	  let official_client_carried_front_seed ~runtime_id ~openings : Keeper_carried_front.seed_read =
	    match !refused_carried_front with
	    | Some seed ->
	      (* The front this turn moved replaces the stored seed. A runtime's
	         own stored refusal still stands beside it: the moved front can
	         sit exactly where that runtime was refused. *)
	      let refused_start, dropped =
	        match carried_front_seed with
	        | Some read ->
	          let stored = read ~runtime_id ~openings in
	          ( stored.Keeper_carried_front.refused_start
	          , List.filter
	              (function
	                | Keeper_carried_front.Dropped_refused_start _ -> true
	                | Keeper_carried_front.Dropped_seed _ -> false)
	              stored.dropped )
	        | None -> None, []
	      in
	      { Keeper_carried_front.no_seed_read with seed = Some seed; refused_start; dropped }
	    | None ->
	      (match carried_front_seed with
	       | Some read -> read ~runtime_id ~openings
	       | None -> Keeper_carried_front.no_seed_read)
	  in
	  (* The official-client branches take the continuity the Agent Core branch
	     takes ([continuity] above): one read per turn for every lane, so the
	     writer's read end is the same point on both. What each lane weighs it
	     against differs: the Agent Core branch composes from the read end, or
	     from a later start the provider accepted past it ([choose_range_start]),
	     while these lanes cut their start seed themselves and keep a seed or a
	     lane cut that sits past it
	     ([Keeper_official_client_host.carried_start_range]). *)
	  let official_client_continuity () =
	    match Eio.Lazy.force continuity with
	    | Keeper_turn_driver_try_provider.Sessionless _ ->
	      Keeper_turn_driver_try_provider.No_read_end
	    | Keeper_turn_driver_try_provider.Keeper_history { continuity; trace_id = _ } ->
	      continuity
	  in
	  (* The same records the Agent Core branch writes before each request
	     ([pre_dispatch_serialization_observer] in
	     [Keeper_turn_driver_try_provider]), so the Memory screen shows what an
	     official-client request started from too, and where it starts in the
	     history (RFC librarian-call-only-proposes §11.3). The bytes are the
	     carried range in the canonical encoding, which is what these lanes
	     measure; the Agent Core record holds its serialized body. *)
	  let record_official_client_start front ~transmitted_bytes:_ ~sends_from =
	    (* Reached only for a range the lane sent: a Claude Code resume reports
	       no front, and composing a range logs nothing. *)
	    Keeper_official_client_host.warn_if_sent_on_unknown_start ~keeper_name front;
	    match session_id with
	    | None -> ()
	    | Some trace_id ->
	      let config = Workspace.default_config base_path in
	      Keeper_request_start.record ~config ~keeper_name
	        (Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
	           Keeper_request_start.of_request ~config ~keeper_name ~trace_id ~sends_from))
	  in
	  (* Audit F8: removed dead routing knobs from the signature so callers cannot
	     pass values that would be silently ignored. *)
  let routing_run_id = Random_id.hex ~bytes:16 in
  let turn_start = Mtime_clock.now () in
  let seq_ref = ref 0 in
  (* What this dispatch's checkpoints recorded. The caller passes the value it
     marks from its own sink: only that sink knows whether a write reached the
     canonical checkpoint or was skipped as stale, and its [Ok ()] does not say
     which ([Keeper_agent_run], [Keeper_checkpoint_store.Stale_noop]). A caller
     that marks nothing gets no evidence of a saved tool/context checkpoint,
     so its lane ends a failed last candidate instead of resuming on it. *)
  let checkpoint_progress =
    match checkpoint_progress with
    | Some progress -> progress
    | None -> Keeper_checkpoint_progress.create ()
  in
  let emit_runtime_manifest ?status ?decision event =
    match runtime_manifest_context, runtime_manifest_append with
    | Some manifest_ctx, Some append ->
      let decision =
        match decision with
        | None -> Some (`Assoc [ "routing_run_id", `String routing_run_id ])
        | Some (`Assoc fields) ->
          Some (`Assoc (("routing_run_id", `String routing_run_id) :: fields))
        | Some other ->
          Some (`Assoc [ ("routing_run_id", `String routing_run_id); ("decision", other) ])
      in
      seq_ref := !seq_ref + 1;
      let elapsed_ms =
        let ns =
          Mtime.Span.to_uint64_ns
            (Mtime.span turn_start (Mtime_clock.now ()))
        in
        Some (Int64.to_int (Int64.div ns 1_000_000L))
      in
      let decision =
        let decision =
          match decision with
          | Some value -> value
          | None -> `Assoc []
        in
        Some
          (Keeper_runtime_manifest.with_clock_refs
             ~clock_refs:
               (Keeper_runtime_manifest.clock_refs_for_context manifest_ctx
                  ~event ?elapsed_ms ~logical_seq:!seq_ref ())
             decision)
      in
      Keeper_runtime_manifest.make_for_context manifest_ctx ~event
        ~runtime_id ?logical_seq:(Some !seq_ref) ?status ?decision ()
      |> append
    | _ -> ()
  in
  (* Lanes shadow runtimes: a lane id takes precedence over a runtime id so
     operators can route through explicit failover groups. The order is the
     declaration's; a resting or exhausted candidate is demoted behind its
     siblings, never remembered as a preference. *)
  (* Quota/backpressure demotion is ordering only — a candidate demoted by a
     rest MASC chose is still attempted when the lane has nothing else
     (RFC-0370 §3.3). Apply it while selecting a fresh lane walk. A resumed
     walk was already ordered before pre-dispatch shaping
     ([resumed_runtime_lane]), so re-ordering it here by wall-clock quota
     state could make the actual provider differ from the runtime used to
     shape the request. The walk itself still leaves a candidate uncalled
     before the time its provider stated ([attempt_runtime_candidates], K1):
     a time stated after the order was fixed moves the first call to the next
     candidate, as that candidate's refusal would have. *)
  let pre_tool_rejects =
    match pre_tool_rejects with
    | Some rejects -> rejects
    | None -> ref []
  in
  let fresh_walk = fresh_walk_of walk_owner in
  let demote_quota_exhausted candidates =
    quota_ordered_runtime_ids
      (* NDT-OK: scheduling intentionally compares the stored expiry with
         wall clock; the ordering read receives one explicit [now]. *)
      ~now:(Unix.gettimeofday ())
      ~walk:fresh_walk
      candidates
  in
  let* native_runtime = match native_binding with
    | None -> Ok None
    | Some binding ->
      let* admission = Keeper_direct_native_continuation.load ~binding
        |> Result.map_error (fun detail -> Agent_core.Error.Internal detail) in
      (match admission with
       | Keeper_direct_native_continuation.No_pending -> Ok None
       | Resume resumed -> Ok (Some (Keeper_direct_native_continuation.runtime_id resumed))
       | Terminal_pending _ -> Error (Agent_core.Error.Internal
           "native terminal disposition awaits Owner settlement")) in
  let walk_keeper_name = keeper_name_of_walk_owner walk_owner in
  let lane_walk lane =
    Runtime.lane_walk ?keeper_name:walk_keeper_name ~spill:(spill_of_walk_owner walk_owner) lane
  in
  let assignment_walk assignment_id =
    match Runtime.resolve_assignment assignment_id with
    | `Lane lane -> Some (lane_walk lane)
    | `Missing | `Unavailable _ -> None
  in
  (* [walk_parts] tells own candidates from spare ones; an exact walk calls
     its one runtime and has neither. *)
  let* walk_parts, lane_candidate_ids =
    match native_runtime with
    | Some saved_runtime ->
      let walk_parts = assignment_walk runtime_id in
      let fallback = match walk_parts with
        | Some walk -> Runtime_lane.walk_ids walk |> demote_quota_exhausted
        | None -> [] in
      Ok
        ( walk_parts
        , saved_runtime :: List.filter (fun id -> not (String.equal id saved_runtime)) fallback )
    | None -> (match output_contract, deferred_runtime_lane with
    | Tool_verdict, _ -> Ok (None, [runtime_id])
    | Provider_default, Some hint -> Ok (assignment_walk hint.assignment_id, resumed_walk_ids hint)
    | Provider_default, None ->
      (match Runtime.resolve_assignment runtime_id with
       | `Missing -> Ok (None, [])
       | `Unavailable missing ->
         Error (Runtime_agent_core_runner.runtime_catalog_error_to_core_error
           ("Capability catalog entry unavailable: " ^ Runtime.missing_catalog_model_to_string missing))
       | `Lane lane ->
         let* lane = Keeper_model_choice.for_request ~keeper_name:walk_keeper_name model_choice lane in
         let walk = lane_walk lane in
         Ok (Some walk, Runtime_lane.walk_ids walk |> demote_quota_exhausted)))
  in
  (* A Gate or checkpoint can resume only its retained client. Intersect
     with the admitted lane before media routing, provider waits, and suffix
     deferral. A spare cannot take that session, and its own refusal would
     overwrite the failure of the one client that can. *)
  let continuation_runtime_id =
    Option.map
      (fun (checkpoint : Keeper_semantic_execution.official_client_checkpoint) ->
         checkpoint.runtime_id)
      official_client_continuation
  in
  let* lane_candidate_ids =
    match continuation_runtime_id with
    | None -> Ok lane_candidate_ids
    | Some id ->
      (match List.find_opt (String.equal id) lane_candidate_ids with
       | Some admitted -> Ok [admitted]
       | None ->
         Option.iter (fun consume -> consume ()) on_deferred_runtime_consumed;
         Error (Keeper_official_client_session_refusal.core_error
                  Keeper_official_client_session_refusal.Continuation_on_other_runtime))
  in
  if lane_candidate_ids = []
  then
    Error
      (Agent_core.Error.Internal
         (Printf.sprintf
            "requested runtime or lane %S not found among configured runtimes"
            runtime_id))
  else
  (* RFC-0265: reroute when active input modality exceeds the first candidate's
     capabilities; later lane candidates remain in declared order. *)
  let current_goal_blocks =
    match goal_blocks with
    | Some blocks -> blocks
    | None ->
      []
  in
  let checkpoint_messages =
    match agent_core_checkpoint with
    | None -> []
    | Some (checkpoint : Agent_core.Checkpoint.t) -> checkpoint.messages
  in
  let first_candidate_id =
    match lane_candidate_ids with
    | first :: _ -> first
    | [] -> runtime_id
  in
  (* A reload between cycles can remove an id the resumed walk (or the
     fresh order) still names. Missing ids drop out of the walk instead of
     failing it: the walk rotates past them. Only when nothing resolves
     does the turn fail, with the head's own error. *)
  let resolve_opt id =
    match resolve_runtime_candidate id with Ok r -> Some r | Error _ -> None
  in
  let resolved_lane = List.filter_map resolve_opt lane_candidate_ids in
  let* first_candidate =
    match resolved_lane with
    | first :: _ ->
      (match deferred_runtime_lane, lane_candidate_ids with
       | Some _, head_id :: _
         when not (String.equal first.Runtime_instance.id head_id) ->
         (* The head rotated past ids a reload removed; the hint is spent
            the way a missing head spent it. Consume is idempotent. *)
         Option.iter (fun consume -> consume ()) on_deferred_runtime_consumed
       | _ -> ());
      Ok first
    | [] -> (
      match resolve_runtime_candidate first_candidate_id with
      | Ok r -> Ok r
      | Error e ->
        (match deferred_runtime_lane with
         | Some _ ->
           Option.iter (fun consume -> consume ()) on_deferred_runtime_consumed
         | None -> ());
        Error e)
  in
  let remaining_runtimes =
    match deferred_runtime_lane, resolved_lane with
    | Some _, _ -> []
    | None, _ :: rest -> rest
    | None, [] -> []
  in
  (* This decision is reported, not applied: the image walk already leads with
     the capable candidate a [Reroute] names. On a deferred lane the walk order
     was frozen before pre-dispatch shaping, so [modality_reroute_candidates]
     is [[]] and the decision can only be [No_reroute_needed] or
     [No_capable_runtime], and the image walk is empty. The media degrade
     itself is not decided here for any lane: every attempt projects the input
     against the runtime it dispatches to ([Keeper_turn_media.admit] inside
     [run_attempt] below), because the walk crosses runtimes with different
     input capabilities and one strip bound here was right for the head only
     (#33034 fixed the deferred head; the tail still received the head's view). *)
  let reroute_candidates =
    if Option.is_some native_runtime then [] else
    match output_contract with
    | Tool_verdict -> []
    | Provider_default -> modality_reroute_candidates
      (* NDT-OK: quota windows compare a stored expiry with wall clock; the
         ordering read receives one explicit [now], as the lane's does above. *)
      ~now:(Unix.gettimeofday ())
      ~walk:fresh_walk
      ~deferred_runtime_lane
      ~first_candidate
      ~remaining_runtimes
      (* While an own candidate stands ahead of the spare ones, an image turn
         does not go to a spare candidate first. *)
      |> List.filter (fun (runtime : Runtime_instance.t) ->
        match walk_parts with
        | Some walk ->
          Runtime_lane.may_lead_media_walk walk ~ordered:lane_candidate_ids runtime.id
        | None -> true)
  in
  let reroute_decision =
    lane_modality_reroute_decision
      ~checkpoint_messages
      ~initial_messages
      ~goal_blocks:current_goal_blocks
      ~first_candidate
      ~candidates:reroute_candidates
  in
  log_modality_reroute ~keeper_name ~assignment_id:runtime_id ~first_candidate_id
    reroute_decision;
  let attempt_runtimes =
    attempt_runtimes_for_turn
      ~media_walk:
        (Runtime_agent.media_walk
           ~candidates:reroute_candidates
           ~checkpoint_messages
           ~initial_messages
           current_goal_blocks)
      ~lane:(first_candidate :: remaining_runtimes)
  in
  let attempt_candidates =
    match deferred_runtime_lane with
    | None -> List.map (fun runtime -> Resolved_runtime runtime) attempt_runtimes
    | Some hint ->
      List.map
        (fun runtime_id ->
           match Runtime.get_runtime_by_id runtime_id with
           | Some runtime -> Resolved_runtime runtime
           | None -> Missing_runtime runtime_id)
        lane_candidate_ids
  in
  (* What each candidate of the walk that resumes a hint is to the chain of
     turns the hint belongs to. Every candidate of any other walk is
     untried. *)
  let walk_member =
    match native_runtime, output_contract, deferred_runtime_lane with
    | None, Provider_default, Some hint -> resumed_member hint
    | Some _, (Provider_default | Tool_verdict), (Some _ | None)
    | None, Tool_verdict, (Some _ | None)
    | None, Provider_default, None -> fun (_ : string) -> Untried
  in
  (match reroute_decision with
   | Runtime_agent.Reroute { reason; _ } ->
     emit_runtime_manifest
       ~status:"rerouted"
       ~decision:
         (Keeper_runtime_manifest.with_payload_role
            ~payload_role:Keeper_runtime_manifest.Operator_evidence
            (`Assoc
              [
                ("routing_action", `String "modality_rerouted");
                ("routing_reason", `String reason);
              ]))
       Keeper_runtime_manifest.Runtime_routed
   | Runtime_agent.No_reroute_needed | Runtime_agent.No_capable_runtime _ -> ());
  (* The vision delegation must not spend candidates this walk has already
     tried (or the non-vision candidate currently executing). Excluding every
     declared lane candidate up front wrongly suppressed unattempted vision
     candidates sitting later in the lane tail when a non-vision head needed
     mid-turn vision delegation. Track only actually attempted runtime IDs (plus
     the current candidate) and build the attempt's projector against that
     prefix. *)
  let attempted_runtime_ids = ref [] in
  let make_attempt_project_images ~exclude_runtime_ids =
    let project =
      Keeper_vision_ingest.fallback_projector
        ~base_path
        ~media_store
        ~exclude_runtime_ids
        ~keeper_name
        ()
    in
    fun ~mode blocks ->
      (* Exact-lane admission also owns provider selection for image evidence:
         retain unread artifacts, but never dispatch an out-of-lane vision call. *)
      let mode =
        match output_contract with
        | Provider_default -> mode
        | Tool_verdict -> Keeper_vision_ingest.Store_only
      in
      project ~mode blocks
  in
  (* H5 readings belong to the walk. History projections and retained Text
     carriers share raw results, even when the
     selected runtime accepts native documents in other input positions. *)
  let media_projector =
    Keeper_media_reading.projector
      ~base_path
      ?source_reader:(Option.map
        (fun (readers : Keeper_media_reading.source_readers) -> readers.observe) media_readers)
      ~media_store
      ~keeper_name
      ~resolve:
        (Keeper_media_reading.production_readers
           ~base_path
           ~account_request:(reading_account_request walk_owner ~keeper_name ~runtime_id))
      ()
  in
  let read_retained_media = Keeper_turn_media.retained_media_reader
      ?source_reader:(Option.map
        (fun (readers : Keeper_media_reading.source_readers) -> readers.read) media_readers)
      ~input_source media_projector in
  let current_has_remaining_candidates = ref false in
  let current_has_callable_fallback = ref false in
  (* Each walk attempt's last Keeper composition, by walk attempt index: the
     lane's terminal error names the request its candidate composed last
     (RFC-0521 §4.3). Only the Agent Core attempt below writes it. *)
  let composition_by_attempt : (int, composed_request) Hashtbl.t = Hashtbl.create 4 in
  (* Sequential candidate attempt loop. On failure we record a manifest row and
     move to the next candidate; on success we record completion and return. *)
  attempt_runtime_candidates
    ~pre_tool_rejects
    ~walk_owner
    ?retry_deferral:runtime_retry_deferral
    ~tool_results_saved:(fun () ->
      Keeper_checkpoint_progress.can_resume_after_tools checkpoint_progress)
    ?attempt_continuation
    ?on_attempt_error:on_runtime_attempt_error
    ?on_lane_terminal_error:on_runtime_lane_terminal_error
    ~composed_request_of:(fun ~attempt ->
      Option.value (Hashtbl.find_opt composition_by_attempt attempt) ~default:Not_composed)
    ~on_attempt_context:(fun ~has_remaining_candidates ->
      current_has_remaining_candidates := has_remaining_candidates)
    ~on_callable_fallback:(fun ~has_callable_fallback ->
      current_has_callable_fallback := has_callable_fallback)
    ~allow_retry:(fun ~runtime_id:attempt_runtime_id ~attempt error ->
      let allowed =
        Keeper_checkpoint_progress.same_run_retry_allowed
          checkpoint_progress
      in
      if not allowed
      then
        Log.Keeper.info
          ~keeper_name:keeper_name
          "%s: runtime lane retry deferred after typed AGENT_CORE checkpoint stage \
           (runtime_id=%s attempt=%d error_kind=%s); the next keeper cycle \
           remains eligible"
          keeper_name
          attempt_runtime_id
          attempt
          Agent_core.Error.(category error |> category_label);
      allowed)
    ~runtime_id:
      (match deferred_runtime_lane with
       | Some hint -> hint.assignment_id
       | None -> runtime_id)
    ~runtime_id_of:(function
      | Resolved_runtime runtime -> runtime.Runtime_instance.id
      | Missing_runtime runtime_id -> runtime_id)
    ~quota_scope_of:(function
      | Resolved_runtime runtime -> Some (Runtime_instance.quota_scope_of_runtime runtime)
      | Missing_runtime _ -> None)
    ~candidate_backpressure_of:(function
      | Resolved_runtime runtime -> Some runtime.Runtime_instance.candidate_backpressure
      | Missing_runtime _ -> None)
    ~read_usage_after_account_refusal:(function
      | Resolved_runtime runtime -> read_runtime_usage_after_account_refusal runtime
      | Missing_runtime _ -> ())
    ~candidate_dispatchable:(function
      (* A materialized snapshot stays dispatchable even if a runtime.toml
         reload removed its id from the current table; only a candidate that
         never resolved is a dead head. *)
      | Resolved_runtime _ -> true
      | Missing_runtime _ -> false)
    ~member_of:(function
      | Resolved_runtime runtime -> walk_member runtime.Runtime_instance.id
      | Missing_runtime runtime_id -> walk_member runtime_id)
    ~provider_answered:(fun (named : named_run_result) -> run_result_answered named.run_result)
    ~emit_runtime_manifest
    ~run_attempt:(observe_native_attempt ?on_request_observation native_binding
      (fun ?on_request_evidence ~provider_returned_at ~quota_reset_at ~on_retry_runtime ~active_id ~idx
           ~runtime_id:attempt_runtime_id candidate ->
      (match walk_parts with
       | Some walk when List.exists (String.equal attempt_runtime_id) walk.Runtime_lane.spare ->
         let entry =
           if List.exists (Runtime_lane.is_own walk) !attempted_runtime_ids
           then Own_candidates_did_not_answer
           else Own_candidates_behind
         in
         Log.Keeper.info ~keeper_name
           "%s: the walk calls spare candidate %s for assignment %s: %s"
           keeper_name attempt_runtime_id
           (match deferred_runtime_lane with
            | Some hint -> hint.assignment_id
            | None -> runtime_id)
           (spare_entry_to_string entry)
       | Some _ | None -> ());
      if not (List.exists (String.equal attempt_runtime_id) !attempted_runtime_ids)
      then attempted_runtime_ids := attempt_runtime_id :: !attempted_runtime_ids;
      let project_images =
        make_attempt_project_images ~exclude_runtime_ids:!attempted_runtime_ids
      in
      let streamed_user_text = ref false in
      let attempt_on_event =
        match on_event with
        | None -> None
        | Some forward ->
          Some
            (fun (event : Agent_core.Types.sse_event) ->
               (if live_stream_consumer
                then
                  match event with
                  | Agent_core.Types.ContentBlockDelta
                      { delta =
                          ( Agent_core.Types.TextDelta text
                          | Agent_core.Types.TextSnapshot text )
                      ; _
                      } ->
                    if not (String.equal text "") then streamed_user_text := true
                  | Agent_core.Types.ContentBlockDelta
                      { delta =
                          ( Agent_core.Types.ThinkingDelta _
                          | Agent_core.Types.ThinkingSnapshot _
                          | Agent_core.Types.ThinkingSignatureDelta _
                          | Agent_core.Types.RedactedThinkingSnapshot _
                          | Agent_core.Types.ReasoningDetailsDelta _
                          | Agent_core.Types.InputJsonDelta _
                          | Agent_core.Types.InputJsonSnapshot _
                          | Agent_core.Types.MediaDelta _ )
                      ; _
                      }
                  | Agent_core.Types.MessageStart _
                  | Agent_core.Types.ContentBlockStart _
                  | Agent_core.Types.ContentBlockStop _
                  | Agent_core.Types.MessageDelta _
                  | Agent_core.Types.MessageStop
                  | Agent_core.Types.InlineContentReplay _
                  | Agent_core.Types.ResponsesOutputItems _ | Agent_core.Types.PromptProgress _
                  | Agent_core.Types.Ping
                  | Agent_core.Types.Connected
                  | Agent_core.Types.SSEError _
                  | Agent_core.Types.NDJSONError _
                  | Agent_core.Types.SSEParseFailed _
                  | Agent_core.Types.SSEUndeclaredReasoningMember _
                  | Agent_core.Types.NDJSONParseFailed _
                  | Agent_core.Types.SSEUnknownEventType _
                  | Agent_core.Types.SSEUnsupportedPart _
                  | Agent_core.Types.SSEUnsupportedResponse _
                  | Agent_core.Types.Timeout _
                  | Agent_core.Types.StreamIncomplete _ -> ());
               forward event)
      in
      let fence_if_streamed_user_text effect_disposition =
        if !streamed_user_text
        then
          match effect_disposition with
          | Keeper_provider_attempt_effect.No_effect_observed ->
            Keeper_provider_attempt_effect.Observation_unavailable
          | Keeper_provider_attempt_effect.Observation_unavailable
          | Keeper_provider_attempt_effect.Effect_attempted ->
            effect_disposition
        else effect_disposition
      in
      let native_admission = match native_binding with
        | None -> Ok None
        | Some binding ->
          let* admission = Keeper_direct_native_continuation.load ~binding
            |> Result.map_error (fun detail -> Agent_core.Error.Internal detail) in
          (match admission with
           | Keeper_direct_native_continuation.No_pending -> Ok None
           | Resume resumed -> Ok (Some (Keeper_direct_native_continuation.runtime_id resumed))
           | Terminal_pending (_, {Agent_core.Agent.recovery=Retire; _}) -> Ok None
           | Terminal_pending (_, {Agent_core.Agent.recovery=Operator_repair_required Effect_outcome_unknown; _}) ->
             Error (Agent_core.Error.Internal "native effect outcome requires reconciliation")) in
      match native_admission with
      | Error error -> Error error, None, Keeper_provider_attempt_effect.Observation_unavailable,
          Keeper_attempt_dispatch.Rejected_before_dispatch
      | Ok native_runtime ->
      match candidate with
      | Missing_runtime runtime_id ->
        Option.iter (fun consume -> consume ()) on_deferred_runtime_consumed;
        ( Error (runtime_candidate_missing_error runtime_id)
        , None
        , Keeper_provider_attempt_effect.No_effect_observed
        , Keeper_attempt_dispatch.Rejected_before_dispatch )
      | Resolved_runtime runtime ->
      let accepts_image_input, tools, agent_core_tools, loading_plan, native_loader_present =
        match project_for_runtime with
        | Some (_ : Keeper_tools_agent_core.model_tool_projection)
          when not masc_tools_enabled ->
          ( Runtime_agent.runtime_accepts_image_input ~runtime
          , []
          , []
          , Keeper_official_client_host.All_on_demand
          , false )
        | Some (project : Keeper_tools_agent_core.model_tool_projection) ->
          let carried = match agent_ref with
            | None -> []
            | Some cell -> (match !cell with
                | None -> []
                | Some agent -> Agent_core.Tool_set.to_list (Agent_core.Agent.tools agent)) in
          let view = project ~runtime ~carried in
          let accepts_image_input = match view.image_admission with
            | Keeper_tools_agent_core.Image_input_admitted -> true
            | Image_input_unavailable -> false in
          let loader_present =
            match view.Keeper_tools_agent_core.listing with
            | Keeper_tools_agent_core.Listing _ -> true
            | Keeper_tools_agent_core.No_listing -> false
          in
          accepts_image_input, view.tools, view.agent_core_tools,
          Keeper_official_client_host.Declared {
            on_demand=view.on_demand_tool_names;result_bounds=view.result_bounds},
          loader_present
        | None ->
          let tools_on_wire = match runtime.Runtime_instance.execution, agent_ref with
            | Runtime_execution.Agent_core _, Some agent_cell ->
              Keeper_agent_tool_surface.on_the_wire ~agent_cell ~built:agent_core_tools
            | (Runtime_execution.Agent_core _, None)
            | ((Runtime_execution.Codex_app_server _
                | Claude_code _ | Acp _), _) -> agent_core_tools in
          Runtime_agent.runtime_accepts_image_input ~runtime, tools, tools_on_wire, loading_plan, false
      in
      (* Freeze admission with this selected candidate, including tools loaded
         later in the loop. A text-only attempt can recover through the explicit
         analysis tool without a provider error or a second implicit inference. *)
      let image_hooks =
        { Agent_core.Hooks.empty with pre_tool_use = Some
            (Keeper_image_read.admission_hook
               ~accepts_image_input) }
      in
      let hooks = Some (match hooks with
        | None -> image_hooks
        | Some hooks -> Agent_core.Hooks.compose ~outer:image_hooks ~inner:hooks)
      in
      let source_reader_ready =
        let native_ready = match native_runtime, runtime.Runtime_instance.execution with
          | None, _ -> true
          | Some saved, Runtime_execution.Agent_core _ -> String.equal saved attempt_runtime_id
          | Some _, (Runtime_execution.Codex_app_server _
                    | Claude_code _ | Acp _) -> false in
        let execution_owner_ready = match on_request_execution_ready,native_binding with
          | Some _, Some _ -> false
          | None, _ | Some _, None -> true in
        if not execution_owner_ready then Error (Agent_core.Error.Config
          (Agent_core.Error.InvalidConfig {field="on_request_execution_ready";
            detail="original-owned execution cannot replace a direct-native binding"}))
        else if not native_ready then Error (Agent_core.Error.Internal
          "native recovery requires its saved Agent Core runtime")
        else
          let open Result.Syntax in
          let* () =
            Keeper_native_posture.check_candidate
              ~allow_fallback:!current_has_callable_fallback
              ~base_path ~keeper_name
              ~request:(account_request walk_owner ~runtime_id:attempt_runtime_id)
              ~required:required_native_posture ~runtime_id:attempt_runtime_id runtime.execution
          in
          if Keeper_isolated_runtime.sessions_stay_in_server_home input_source runtime.Runtime_instance.execution
          then
            Error (Keeper_official_client_session_refusal.core_error
              Keeper_official_client_session_refusal.Guest_sessions_in_server_home)
          else
            official_continuation_admission
              ~continuation_runtime_id
              ~attempt_runtime_id
              ~checkpoint_owner:(Runtime_execution.checkpoint_owner runtime.Runtime_instance.execution) in
      let has_tools, surface_enabled = match runtime.Runtime_instance.execution with
        | Runtime_execution.Agent_core _ -> agent_core_tools <> [], true
        | Runtime_execution.Codex_app_server _ -> tools <> [], true
        | Runtime_execution.Claude_code _
        | Runtime_execution.Acp _ -> tools <> [], runtime.model.tools_support in
      let complete_media () =
        match Runtime_agent.decide_modality_reroute_for_runtime_candidates
          ~assigned:runtime ~candidates:[] ~checkpoint_messages ~initial_messages
          current_goal_blocks with
        | Runtime_agent.No_reroute_needed -> Ok ()
        | Runtime_agent.Reroute _ | Runtime_agent.No_capable_runtime _ ->
          Error "The admitted verifier slot cannot consume the submitted media; use another admitted slot"
      in
      let verifier_ready =
        let admission = match input_source, output_contract with
          | Keeper_request_source.(Keeper_history _ | Sessionless (Slack_guest | Fork_snapshot | Patch_walk)), Provider_default -> Ok ()
          | Keeper_request_source.(Sessionless Completion_review), Provider_default -> complete_media ()
          | Keeper_request_source.(Keeper_history _ | Sessionless (Completion_review | Slack_guest | Fork_snapshot | Patch_walk)), Tool_verdict ->
            Result.bind (Runtime.verifier_runtime_admission runtime) complete_media
        in
        admission
        |> Result.map_error (fun detail ->
          Keeper_review_admission_error.core_error
            (Verifier_runtime_unsuitable { detail }))
      in
      let official_owner_bound = ref false in
      let bind_official_owner () =
        if !official_owner_bound
        then Ok ()
        else
          match runtime.Runtime_instance.execution, on_request_execution_ready with
          | Runtime_execution.Agent_core _, _
          | (Codex_app_server _ | Claude_code _ | Acp _), None ->
            official_owner_bound := true;
            Ok ()
          | (Codex_app_server _ | Claude_code _ | Acp _), Some ready ->
            ready ~runtime_id:attempt_runtime_id ~execution:Types_core.Official_session
            |> Result.map (fun () -> official_owner_bound := true)
            |> Result.map_error (fun detail ->
              Keeper_review_admission_error.core_error
                (Review_execution_owner_unavailable { detail }))
      in
      let admission =
        Result.bind verifier_ready (fun () ->
        Result.bind source_reader_ready (fun () ->
          Keeper_required_tools.check_surface tool_requirement
            ~runtime_id:attempt_runtime_id ~surface_enabled ~has_tools
            |> Result.map_error Keeper_required_tools.to_core_error)) in
      (match admission with
       | Error failure ->
         Option.iter (fun consume -> consume ()) on_deferred_runtime_consumed;
         Error failure, None,
         Keeper_provider_attempt_effect.No_effect_observed,
         Keeper_attempt_dispatch.Rejected_before_dispatch
       | Ok () ->
      with_walk_seat walk_owner ~runtime
        ~has_remaining_candidates:!current_has_remaining_candidates
        ~on_busy:(fun failure ->
          Option.iter (fun consume -> consume ()) on_deferred_runtime_consumed;
          Error failure, None,
          Keeper_provider_attempt_effect.No_effect_observed,
          Keeper_attempt_dispatch.Rejected_before_dispatch)
      @@ fun () ->
      (* Native continuation already owns its input in the checkpoint. Official
         clients still need the explicit goal, including any media blocks. *)
      let goal_blocks =
        match continue_from_checkpoint, runtime.Runtime_instance.execution with
        | true, Runtime_execution.Agent_core _ -> None
        | (true, (Runtime_execution.Codex_app_server _ | Runtime_execution.Claude_code _ | Runtime_execution.Acp _))
        | (false, _) -> goal_blocks
      in
      (* Current-goal image identities remain eligible for an eager reading
         after selection. Other history images stay store-only; a native
         continuation resumes without admitting an eager current goal. *)
      let eager_request_images = match native_runtime, goal_blocks with
        | None, Some blocks -> blocks
        | None, None | Some _, (Some _ | None) -> [] in
      (* Official clients admit their own view at entry. An API attempt
         must first learn whether it will send the full turn at all. *)
      let admit_input () =
        match native_runtime with
        | Some _ ->
          Keeper_turn_media.canonical ~goal_blocks ~initial_messages ~agent_core_checkpoint
        | None -> Keeper_turn_media.admit
          ~input_source
          ~project_media:(Keeper_media_reading.project media_projector)
          ~media_store
          ~project_images
          ~keeper_name
          ~emit_runtime_manifest
          ~goal_blocks
          ~goal_metadata
          ~initial_messages
          ~agent_core_checkpoint
          ~runtime_id:attempt_runtime_id
          runtime
      in
      Schema_observation.with_attempt
        ~routing_run_id ~lane_attempt_index:idx ~runtime_id:attempt_runtime_id
      @@ fun () ->
      Option.iter
        (fun observe ->
           observe
             { routing_run_id
             ; runtime_id = attempt_runtime_id
             ; lane_attempt_index = idx
             ; checkpoint_owner =
                 Runtime_execution.checkpoint_owner runtime.Runtime_instance.execution
             ; supports_request_only_context =
                 Runtime_execution.supports_request_only_context runtime.Runtime_instance.execution
             ; retains_outside_in_history =
                 Runtime_execution.retains_outside_in_history runtime.Runtime_instance.execution
             ; tool_result_inline_ceiling_bytes =
                 Runtime_execution.tool_result_inline_ceiling_bytes runtime.Runtime_instance.execution
             ; tool_surface_enabled = surface_enabled
             ; usage_report = Runtime_execution.usage_report runtime.Runtime_instance.execution
             })
        on_runtime_attempt;
      let error_runtime_id = attempt_runtime_id in
      let official_prompt_sent_at = ref None in
      let keeper_turn_id =
        Option.bind runtime_manifest_context (fun context ->
          context.Keeper_runtime_manifest.manifest_keeper_turn_id)
      in
      let observe_official_result (attempt : Keeper_official_client_attempt.outcome) result =
        let observation = official_client_observation
          ~keeper_name
          ?turn_id:keeper_turn_id
          ~runtime_id:attempt_runtime_id
          ~prompt_sent_at:!official_prompt_sent_at ?failed_execution:attempt.failed_execution
          ~execution_result:attempt.result result in
        Option.iter (fun observe -> Option.iter observe observation) on_runtime_observation;
        Result.map (fun (run_result : Runtime_agent.run_result) ->
          { run_result with runtime_observation = observation }) result
      in
      let official_model_input_observation hooks =
        let attempted = ref None in
        let transmitted_observation = ref None in
        let on_observation =
          match
            on_model_input_window_observation,
            on_response_observed_model_input,
            on_refused_model_input
          with
          | None, None, None -> None
          | _ ->
            Some
              (fun observation ->
                 attempted := Some observation;
                 Option.iter
                   (fun observe ->
                      observe
                        ~measurement:Turn_record.Durable_shape
                        observation)
                   on_model_input_window_observation)
        in
        let on_transmitted_model_input transmitted =
          official_prompt_sent_at := Some (Time_compat.now ());
          match transmitted with
          | Keeper_official_client_host.Whole_input_transmitted _ ->
            transmitted_observation := !attempted
          | Keeper_official_client_host.Held_by_client_session ->
            transmitted_observation := None
        in
        (* A typed refusal answers the seed this attempt handed over. A
           resumed session sent none, so its refusal names no range
           (RFC-librarian-lifecycle §4.10). *)
        let record_refused_model_input refusal =
          let refused = !transmitted_observation in
          transmitted_observation := None;
          match on_refused_model_input, refused with
          | ( Some observe
            , Some (window : Runtime_model_input_tail_window.window_observation) ) ->
            observe
              { Turn_record.runtime_profile = attempt_runtime_id
              ; window =
                  { Turn_record.transmitted_atoms = window.transmitted_atoms
                  ; measurement = Turn_record.Durable_shape
                  ; model_input_front = window.model_input_front
                  }
              ; refusal
              }
          | Some _, None ->
            Log.Keeper.info
              ~keeper_name
              "model input refusal names no range runtime=%s: the request carried no \
               observed seed"
              attempt_runtime_id
          | None, (Some _ | None) -> ()
        in
        let hooks =
          match on_response_observed_model_input with
          | None -> hooks
          | Some observe ->
            let response_observation_hook =
              { Agent_core.Hooks.empty with
                after_turn =
                  Some
                    (function
                      | Agent_core.Hooks.AfterTurn _ ->
                        let observed = !transmitted_observation in
                        transmitted_observation := None;
                        Option.iter
                          (fun
                            (window :
                              Runtime_model_input_tail_window.window_observation) ->
                             observe
                               { Turn_record.runtime_profile =
                                   attempt_runtime_id
                               ; window =
                                   { Turn_record.transmitted_atoms =
                                       window.transmitted_atoms
                                   ; measurement = Turn_record.Durable_shape
                                   ; model_input_front = window.model_input_front
                                   }
                               })
                          observed;
                        Agent_core.Hooks.Continue
                      (* A restored turn sent no request, so it has no
                         transmitted model input to observe. *)
                      | Agent_core.Hooks.AfterRestoredTurn _
                      | Agent_core.Hooks.BeforeTurn _
                      | Agent_core.Hooks.BeforeTurnParams _
                      | Agent_core.Hooks.PreToolUse _
                      | Agent_core.Hooks.PostToolUse _
                      | Agent_core.Hooks.PostToolUseFailure _
                      | Agent_core.Hooks.OnStop _
                      | Agent_core.Hooks.OnError _
                      | Agent_core.Hooks.OnToolError _ ->
                        Agent_core.Hooks.Continue)
              }
            in
            Some
              (match hooks with
               | None -> response_observation_hook
               | Some hooks ->
                 Agent_core.Hooks.compose
                   ~outer:response_observation_hook
                   ~inner:hooks)
        in
        ( (fun () ->
            attempted := None;
            transmitted_observation := None;
            official_prompt_sent_at := None)
        , on_observation
        , on_transmitted_model_input
        , record_refused_model_input
        , hooks )
      in
      let inference_policy =
        attempt_inference_policy
          ~runtime_id:attempt_runtime_id
          ~fallback_enable_thinking:enable_thinking
          ()
      in
      let official_input () =
        let input = admit_input () in
        let argument_source =
          Keeper_official_client_host.create_argument_source
            ~base_path ~keeper_name ~seed:argument_demotion_seed
            ~replay_prefix:input.attempt_replay_prefix_projection
            ~turn_start:(Eio.Lazy.force official_client_turn_boundary)
        in
        Log.Keeper.info ~keeper_name
          "model input references runtime=%s context_owner=official_client argument_source_available=%b"
          attempt_runtime_id
          (Option.is_some argument_source);
        input.attempt_goal_blocks, input.attempt_initial_messages,
        input.attempt_agent_core_checkpoint, argument_source
      in
      let guidance_entry = ref false in
      let on_guidance_prepared () =
        let open Result.Syntax in
        let* () = match on_checkpoint_prepared with None -> Ok () | Some enter -> enter () in
        guidance_entry := true;
        Ok () in
      let guidance_result result =
        if !guidance_entry then Result.map_error Keeper_internal_error.without_guidance_preparation_authority result
        else result in
      match runtime.Runtime_instance.execution with
      | Runtime_execution.Codex_app_server config ->
        let goal_blocks, initial_messages, agent_core_checkpoint, official_argument_source =
          official_input ()
        in
        let ( reset_model_input_observation
            , on_model_input_window_observation
            , record_transmitted_model_input
            , record_refused_model_input
            , hooks ) =
          official_model_input_observation hooks
        in
        let run_codex ~initial_messages () =
          Keeper_turn_account.with_call_slot
            ~has_remaining_candidates:!current_has_remaining_candidates
            ~runtime
            ~on_busy:(fun error ->
              { Keeper_codex_runtime.outcome =
                  Keeper_official_client_attempt.refused_before_dispatch error
              ; successful_tool_completion =
                  Keeper_codex_runtime.No_successful_tool_completion
              })
            (fun () ->
          match
            Keeper_turn_account.authorize
              (account_request walk_owner ~runtime_id:attempt_runtime_id) config.account_home
          with
          | Error error ->
            { Keeper_codex_runtime.outcome = Keeper_official_client_attempt.refused_before_dispatch error
            ; successful_tool_completion = Keeper_codex_runtime.No_successful_tool_completion
            }
          | Ok account ->
          reset_model_input_observation ();
          let on_transmitted_model_input transmitted =
            record_transmitted_model_input transmitted;
            Option.iter
              (fun observe ->
                 observe ~runtime_id:attempt_runtime_id ~tools ~transmitted)
              on_request_attribution
          in
          Keeper_codex_runtime.run ?continuation_channel ~on_guidance_prepared ~on_official_execution_ready:bind_official_owner ~input_source ~media_store ?on_native_tool_completion ?on_native_tool_progress
            ?argument_source:official_argument_source
            ?on_memory_capacity_refusal
            ?on_tool_execution
            ~context_window:(Some (Runtime_instance.max_context_of_runtime runtime))
            ~configured_reasoning_effort:runtime.model.reasoning_effort
            ?composed_context:official_client_composed_context
            ~accepts_image_input
            ?required_native_posture
            ~runtime_id:attempt_runtime_id
            ~keeper_name
            ?keeper_turn_id
            ~carried_front_seed:official_client_carried_front_seed
            ~librarian_front:(official_client_continuity ())
            ~on_carried_front:record_official_client_start
            ~turn_start:(Eio.Lazy.force official_client_turn_boundary) ~history_front
            ~pre_tool_rejects
            ~base_path
            ~outbox_viewer ~read_retained_media
            ~goal
            ~goal_blocks
            ~system_prompt
            ~tools
            ~loading_plan
            ~initial_messages
            ~model_input_projection
            ~on_transmitted_model_input
            (* Codex assembles the wire itself, so the shape masc can report
               is the list it handed over. Same reading the Agent Core path
               publishes; without it the turn record has no window. *)
            ?on_model_input_window_observation:
              on_model_input_window_observation
            ~hooks
            ~context_injector
            ~context
            ~terminal_effect_state
            ?official_client_continuation
            ?official_task_reference
            ?on_official_client_tool_boundary
            ~on_official_client_result_handoff:
              (fun ~invocation ~content ->
                 Option.iter
                   (fun observe ->
                      observe ~runtime_id:attempt_runtime_id ~invocation ~content)
                   on_official_client_result_handoff)
            ~on_native_action:
              (fun ~official_turn ~identity ~tool_name ->
                 Option.iter
                   (fun observe -> observe ~runtime_id:attempt_runtime_id ~official_turn ~identity ~tool_name)
                   on_official_client_native_action)
            ?on_usage_report:on_official_client_usage_report
            ~event_bus
            ~raw_trace
            ~on_event:attempt_on_event
            ~account
            ~config
            ())
        in
        let codex_attempt =
          match provider_config_transform, agent_core_checkpoint with
          | Some _, _ ->
            { Keeper_codex_runtime.outcome =
                Keeper_official_client_attempt.refused_before_dispatch
                  (Agent_core.Error.Config
                     (Agent_core.Error.InvalidConfig
                        { field = "provider_config_transform"
                        ; detail =
                            "provider config transforms cannot target a \
                             codex-app-server runtime"
                        }))
            ; successful_tool_completion =
                Keeper_codex_runtime.No_successful_tool_completion
            }
          | None, checkpoint ->
            (* The official-client session store is the start-or-resume
               authority ([Keeper_codex_runtime] reads the durable
               [previous_settlement]); the AGENT_CORE checkpoint payload is never
               replayed on this lane, but the representable canonical history
               is preserved instead of being erased with it (masc#27812). *)
            (match checkpoint with
             | Some _ ->
               Log.Keeper.info ~keeper_name
                 "%s: official-client runtime %s resolves start-or-resume from \
                  its durable session store; the AGENT_CORE checkpoint payload is not \
                  replayed"
                 keeper_name attempt_runtime_id;
               emit_runtime_manifest
                 ~status:"checkpoint_not_replayed"
                 ~decision:
                   (`Assoc
                     [ ( "routing_action"
                       , `String "official_client_checkpoint_not_replayed" )
                     ; ( "routing_reason"
                       , `String "official_client_session_store_owns_resume" )
                     ])
                 Keeper_runtime_manifest.Runtime_routed
             | None -> ());
            run_codex ~initial_messages ()
        in
        provider_returned_at := Some
          (Keeper_official_client_attempt.result_time ~now:Unix.gettimeofday codex_attempt.outcome);
        Option.iter (fun consume -> consume ()) on_deferred_runtime_consumed;
        let codex_result =
          Result.bind codex_attempt.outcome.result (fun run_result ->
            match codex_attempt.successful_tool_completion with
            | Keeper_codex_runtime.Successful_tool_completion ->
              (match
                 run_result.Runtime_agent.stop_reason,
                 run_result.response.content
               with
               | Runtime_agent.Completed _, [ Llm_provider.Types.Text text ]
                 when String.trim text = "" ->
                 Ok run_result
               | ( Runtime_agent.Completed _
                 | Runtime_agent.Yielded_to_durable_stimulus _
                 | Runtime_agent.Rolled_over _
                 | Runtime_agent.InputRequired _ ),
                 ([]
                 | Llm_provider.Types.Text _ :: _
                 | ( Llm_provider.Types.Thinking _
                   | Llm_provider.Types.ReasoningDetails _
                   | Llm_provider.Types.RedactedThinking _
                   | Llm_provider.Types.ToolUse _
                   | Llm_provider.Types.ToolResult _
                   | Llm_provider.Types.ToolReference _
                   | Llm_provider.Types.Image _
                   | Llm_provider.Types.Document _
                   | Llm_provider.Types.Audio _ )
                   :: _) ->
                 apply_official_client_accept
                   ~runtime_id:attempt_runtime_id
                   ~accept
                   ~terminal_effect_state
                   run_result)
            | Keeper_codex_runtime.No_successful_tool_completion ->
              apply_official_client_accept
                ~runtime_id:attempt_runtime_id
                ~accept
                ~terminal_effect_state
                run_result)
        in
        let codex_result = settle_accepted_official_client_results
          ~pending_result_receipts:codex_attempt.outcome.pending_result_receipts codex_result in
        let codex_result = observe_official_result
          codex_attempt.outcome codex_result in
        let codex_result = guidance_result codex_result in
        (match codex_result with
         | Error error when Keeper_context_overflow.is_size_refusal error ->
           record_refused_model_input Turn_record.Model_error_not_retryable
         | Ok _ | Error _ -> ());
        ( selected_runtime_result ?official_client_settlement:codex_attempt.outcome.settled_session runtime ~lane_attempt_index:idx codex_result
        , None
        , fence_if_streamed_user_text codex_attempt.outcome.effect_disposition
        , Keeper_official_client_attempt.dispatch_evidence codex_attempt.outcome ~finalized:codex_result )
      | Runtime_execution.Acp config ->
        let goal_blocks, initial_messages, agent_core_checkpoint, official_argument_source =
          official_input ()
        in
        let pending_history = ref None in
        let ( reset_model_input_observation
            , on_model_input_window_observation
            , record_transmitted_model_input
            , record_refused_model_input
            , hooks ) =
          official_model_input_observation hooks
        in
        let run_acp () =
          let request = account_request walk_owner ~runtime_id:attempt_runtime_id in
          let admission =
            let* host =
              Keeper_turn_account.authorize_host request (Runtime_account_access.Acp_client config.driver)
            in
            let* () =
              Runtime_acp_admission.check_quota ~now:(Time_compat.now ()) runtime
            in
            Ok host
          in
          match
            ( admission
            , Keeper_turn_driver_try_provider.input_limit_of_runtime (Some runtime) )
          with
          | Error error, (Some _ | None) ->
            Keeper_official_client_attempt.refused_before_dispatch error
          | Ok _, None ->
            (* Load rejects an ACP runtime without max-context
               (Runtime_config_validation.validate_runtime_max_context). *)
            Keeper_official_client_attempt.refused_before_dispatch
              (Keeper_official_client_host.config_error
                 ~field:Runtime_number_key.(name Max_context)
                 (Printf.sprintf "ACP runtime %s has no declared max-context" runtime.id))
          | Ok host, Some input_limit ->
            reset_model_input_observation ();
            let tools = if runtime.model.tools_support then tools else [] in
            let on_transmitted_model_input transmitted =
              record_transmitted_model_input transmitted;
              Option.iter
                (fun observe ->
                   observe ~runtime_id:attempt_runtime_id ~tools ~transmitted)
                on_request_attribution
            in
            Keeper_acp_runtime.run ?continuation_channel ~on_guidance_prepared ~on_official_execution_ready:bind_official_owner ~input_limit ~input_source ~media_store
              ~keeper_turn_ref
              ~input_speaker:(canonical_input_speaker goal_metadata)
              ~on_history_ready:(fun update -> pending_history := Some update)
              ?on_native_tool_completion
              ~host
              ~configured_reasoning_effort:runtime.model.reasoning_effort
              ?argument_source:official_argument_source
              ?on_memory_capacity_refusal
              ?fork_history
              ?on_tool_execution
              ?composed_context:official_client_composed_context
              ~accepts_image_input
              ?required_native_posture
              ~runtime_id:attempt_runtime_id
              ~keeper_name
              ?keeper_turn_id
              ~carried_front_seed:official_client_carried_front_seed
              ~librarian_front:(official_client_continuity ())
              ~on_carried_front:record_official_client_start
              ~turn_start:(Eio.Lazy.force official_client_turn_boundary) ~history_front
              ?on_model_input_window_observation
              ~pre_tool_rejects
              ~base_path
              ~outbox_viewer ~read_retained_media
              ~goal
              ~goal_blocks
              ~system_prompt
              ~tools
              ~loading_plan
              ~initial_messages
              ~model_input_projection
              ~on_transmitted_model_input
              ~hooks
              ~context_injector
              ~context
              ~terminal_effect_state
              ?official_client_continuation
              ?official_task_reference
              ?on_official_client_tool_boundary
              ~on_official_client_result_handoff:
                (fun ~invocation ~content ->
                   Option.iter
                     (fun observe ->
                        observe ~runtime_id:attempt_runtime_id ~invocation ~content)
                     on_official_client_result_handoff)
              ~on_native_action:
                (fun ~official_turn ~identity ~tool_name ->
                   Option.iter
                     (fun observe -> observe ~runtime_id:attempt_runtime_id ~official_turn ~identity ~tool_name)
                     on_official_client_native_action)
              ?on_usage_report:on_official_client_usage_report
              ~event_bus
              ~raw_trace
              ~on_event:attempt_on_event
              ~config
              ()
        in
        let acp_attempt =
          match provider_config_transform, agent_core_checkpoint with
          | Some _, _ ->
            Keeper_official_client_attempt.refused_before_dispatch
              (Agent_core.Error.Config
                 (Agent_core.Error.InvalidConfig
                    { field = "provider_config_transform"
                    ; detail = "provider config transforms cannot target an ACP runtime"
                    }))
          | None, Some _ ->
            Log.Keeper.info ~keeper_name
              "%s: official-client runtime %s resolves start-or-resume from \
               its durable session store; the Agent Core checkpoint payload is not \
               replayed"
              keeper_name
              attempt_runtime_id;
            emit_runtime_manifest
              ~status:"checkpoint_not_replayed"
              ~decision:
                (`Assoc
                  [ ( "routing_action"
                    , `String "official_client_checkpoint_not_replayed" )
                  ; ( "routing_reason"
                    , `String "official_client_session_store_owns_resume" )
                  ])
              Keeper_runtime_manifest.Runtime_routed;
            run_acp ()
          | None, None -> run_acp ()
        in
        provider_returned_at := Some
          (Keeper_official_client_attempt.result_time ~now:Unix.gettimeofday acp_attempt);
        Option.iter (fun consume -> consume ()) on_deferred_runtime_consumed;
        let acp_result =
          Result.bind acp_attempt.result (fun run_result ->
            apply_official_client_accept
              ~runtime_id:attempt_runtime_id
              ~accept
              ~terminal_effect_state
              run_result)
        in
        let acp_result = settle_accepted_official_client_results
          ~pending_result_receipts:acp_attempt.pending_result_receipts acp_result in
        let acp_result = observe_official_result
          acp_attempt acp_result in
        let acp_result = guidance_result acp_result in
        Keeper_acp_runtime.publish_accepted_history ~update:!pending_history acp_result;
        (match acp_result with
         | Error error when Keeper_context_overflow.is_size_refusal error ->
           record_refused_model_input Turn_record.Model_error_not_retryable
         | Ok _ | Error _ -> ());
        ( selected_runtime_result ?official_client_settlement:acp_attempt.settled_session runtime ~lane_attempt_index:idx acp_result
        , None
        , fence_if_streamed_user_text acp_attempt.effect_disposition
        , Keeper_official_client_attempt.dispatch_evidence acp_attempt ~finalized:acp_result )
      | Runtime_execution.Claude_code config ->
        let goal_blocks, initial_messages, agent_core_checkpoint, official_argument_source =
          official_input ()
        in
        let ( reset_model_input_observation
            , on_model_input_window_observation
            , record_transmitted_model_input
            , record_refused_model_input
            , hooks ) =
          official_model_input_observation hooks
        in
        let run_claude ~initial_messages () =
          Keeper_turn_account.with_call_slot
            ~has_remaining_candidates:!current_has_remaining_candidates
            ~runtime
            ~on_busy:Keeper_official_client_attempt.refused_before_dispatch
            (fun () ->
          (* Runtime load refuses a declaration the client cannot take
             ([Runtime_config_validation.validate_runtime_max_context]), so an
             [Error] here is a runtime that skipped that load. *)
          match
            Runtime_claude_code.autocompact_window
              (Runtime_instance.max_context_of_runtime runtime)
          with
          | Error detail ->
            Keeper_official_client_attempt.refused_before_dispatch
              (Keeper_official_client_host.internal_error detail)
          | Ok autocompact_window ->
          match
            Keeper_turn_account.authorize
              (account_request walk_owner ~runtime_id:attempt_runtime_id) config.account_home
          with
          | Error error -> Keeper_official_client_attempt.refused_before_dispatch error
          | Ok account ->
          reset_model_input_observation ();
          let tools = if runtime.model.tools_support then tools else [] in
          let on_transmitted_model_input transmitted =
            record_transmitted_model_input transmitted;
            Option.iter
              (fun observe ->
                 observe ~runtime_id:attempt_runtime_id ~tools ~transmitted)
              on_request_attribution
          in
          let native_attempt : Runtime_native_tasks.attempt =
            { routing_run_id; runtime_id = attempt_runtime_id; lane_attempt_index = idx } in
          Keeper_claude_code_runtime.run ?continuation_channel ~on_guidance_prepared ~on_official_execution_ready:bind_official_owner ~input_source ~media_store ?on_native_tool_progress ?on_native_tool_completion
            ~autocompact_window:(Some autocompact_window)
            ~configured_reasoning_effort:runtime.model.reasoning_effort
            ?argument_source:official_argument_source
            ?on_provider_retry:(Option.map
              (fun observe retry -> observe ~attempt:native_attempt retry)
              on_provider_retry)
            ?on_memory_capacity_refusal
            ?on_child_content_observation:(Option.map
              (fun observe observation -> observe ~attempt:native_attempt observation)
              on_child_content_observation)
            ?on_native_task_observation:(Option.map
              (fun observe bound -> observe ~attempt:native_attempt bound)
              on_native_task_observation)
            ?on_tool_execution
            ?composed_context:official_client_composed_context
            ~accepts_image_input
            ?required_native_posture
            ~runtime_id:attempt_runtime_id
            ~keeper_name
            ?keeper_turn_id
            ~carried_front_seed:official_client_carried_front_seed
            ~librarian_front:(official_client_continuity ())
            ~on_carried_front:record_official_client_start
            ~turn_start:(Eio.Lazy.force official_client_turn_boundary) ~history_front
            ~pre_tool_rejects
            ~base_path
            ~outbox_viewer ~read_retained_media
            ~goal
            ~goal_blocks
            ~system_prompt
            ~tools
            ~loading_plan
            ~initial_messages
            ~model_input_projection
            ~on_transmitted_model_input
            (* [Durable_shape] because that is what was measured: the official
               client assembles the wire itself, so masc can only report the
               list it handed over. The Agent Core path reports [Wire_shape]
               when its own serializer produced the bytes and falls back to
               this same shape when it could not. *)
            ?on_model_input_window_observation:
              on_model_input_window_observation
            ~hooks
            ~context_injector
            ~context
            ~terminal_effect_state
            ?official_client_continuation
            ?official_task_reference
            ?on_official_client_tool_boundary
            ~on_official_client_result_handoff:
              (fun ~invocation ~content ->
                 Option.iter
                   (fun observe ->
                      observe ~runtime_id:attempt_runtime_id ~invocation ~content)
                   on_official_client_result_handoff)
            ~on_native_action:
              (fun ~official_turn ~identity ~tool_name ->
                 Option.iter
                   (fun observe -> observe ~runtime_id:attempt_runtime_id ~official_turn ~identity ~tool_name)
                   on_official_client_native_action)
            ?on_usage_report:on_official_client_usage_report
            ~event_bus
            ~raw_trace
            ~live_stream_consumer
            ~on_event:attempt_on_event
            ~account
            ~config
            ())
        in
        let claude_attempt =
          match provider_config_transform, agent_core_checkpoint with
          | Some _, _ ->
            Keeper_official_client_attempt.refused_before_dispatch
              (Agent_core.Error.Config
                 (Agent_core.Error.InvalidConfig
                    { field = "provider_config_transform"
                    ; detail =
                        "provider config transforms cannot target a claude-code runtime"
                    }))
          | None, Some _ ->
            (* The durable official-client session store owns start-or-resume
               (Keeper_claude_code_runtime reads [previous_settlement]), so a
               present Agent Core checkpoint only means its payload is not
               replayed — it does not make the turn a fresh session. Same
               vocabulary as the codex-app-server arm (#27938, masc#27812). *)
            Log.Keeper.info ~keeper_name
              "%s: official-client runtime %s resolves start-or-resume from \
               its durable session store; the Agent Core checkpoint payload is not \
               replayed"
              keeper_name
              attempt_runtime_id;
            emit_runtime_manifest
              ~status:"checkpoint_not_replayed"
              ~decision:
                (`Assoc
                  [ ( "routing_action"
                    , `String "official_client_checkpoint_not_replayed" )
                  ; ( "routing_reason"
                    , `String "official_client_session_store_owns_resume" )
                  ])
              Keeper_runtime_manifest.Runtime_routed;
            run_claude ~initial_messages ()
          | None, None -> run_claude ~initial_messages ()
        in
        provider_returned_at := Some
          (Keeper_official_client_attempt.result_time ~now:Unix.gettimeofday claude_attempt);
        quota_reset_at := claude_attempt.quota_reset_at;
        Option.iter (fun consume -> consume ()) on_deferred_runtime_consumed;
        let claude_result =
          Result.bind claude_attempt.result (fun run_result ->
            apply_official_client_accept
              ~runtime_id:attempt_runtime_id
              ~accept
              ~terminal_effect_state
              run_result)
        in
        let claude_result = settle_accepted_official_client_results
          ~pending_result_receipts:claude_attempt.pending_result_receipts claude_result in
        let claude_result = observe_official_result
          claude_attempt claude_result in
        let claude_result = guidance_result claude_result in
        (match claude_result with
         | Error error when Keeper_context_overflow.is_size_refusal error ->
           record_refused_model_input Turn_record.Model_error_not_retryable
         | Ok _ | Error _ -> ());
        ( selected_runtime_result ?official_client_settlement:claude_attempt.settled_session runtime ~lane_attempt_index:idx claude_result
        , None
        , fence_if_streamed_user_text claude_attempt.effect_disposition
        , Keeper_official_client_attempt.dispatch_evidence claude_attempt ~finalized:claude_result )
      | Runtime_execution.Agent_core sealed ->
       Keeper_turn_account.with_call_slot
         ~has_remaining_candidates:!current_has_remaining_candidates
         ~runtime
         ~on_busy:(fun err ->
           Option.iter (fun consume -> consume ()) on_deferred_runtime_consumed;
           ( Error err
           , None
           , Keeper_provider_attempt_effect.No_effect_observed
           , Keeper_attempt_dispatch.Rejected_before_dispatch ))
         (fun () ->
       (match
          match
            Keeper_turn_account.authorize_api
              (account_request walk_owner ~runtime_id:attempt_runtime_id) sealed
          with
          | Error _ as refused -> refused
          | Ok runtime_provider_config ->
            (match provider_config_transform with
             | None -> Ok runtime_provider_config
             | Some transform -> transform runtime_provider_config)
        with
      | Error err ->
        Option.iter (fun consume -> consume ()) on_deferred_runtime_consumed;
        Error err, None, Keeper_provider_attempt_effect.No_effect_observed,
        Keeper_attempt_dispatch.Rejected_before_dispatch
      | Ok provider_config ->
        let provider_config =
          match provider_config.Llm_provider.Provider_config.output_media with
          | Some _ -> provider_config
          | None ->
            (match (Runtime_instance.effective_media_capabilities runtime).image_output with
             | Llm_provider.Capabilities.In_turn_openai_chat_modalities
             | Llm_provider.Capabilities.In_turn_gemini_modalities ->
               { provider_config with
                 output_media =
                   Some Llm_provider.Provider_config.default_image_generation_options
               }
             | Llm_provider.Capabilities.No_image_output
             | Llm_provider.Capabilities.In_turn_openai_responses_tool
             | Llm_provider.Capabilities.In_turn_codex_item
             | Llm_provider.Capabilities.In_turn_acp_chunk
             | Llm_provider.Capabilities.Endpoint_images_api _ -> provider_config)
        in
        let provider_config =
          match output_contract with
          | Provider_default -> provider_config
          | Tool_verdict ->
            Keeper_structured_output_schema.anti_rationalization_reviewer_provider_config
              provider_config
        in
        (match Keeper_required_tools.check_provider
            tool_requirement
            ~runtime_id:attempt_runtime_id provider_config with
         | Error failure ->
           Option.iter (fun consume -> consume ()) on_deferred_runtime_consumed;
           Error (Keeper_required_tools.to_core_error failure), None,
           Keeper_provider_attempt_effect.No_effect_observed,
           Keeper_attempt_dispatch.Rejected_before_dispatch
         | Ok () ->
        (match
           Runtime_instance.validate_dispatch_credential ~provider_config runtime
         with
         | Error credential_error ->
           Option.iter (fun consume -> consume ()) on_deferred_runtime_consumed;
           ( Error
               (Runtime_instance.dispatch_credential_error_to_core_error credential_error)
           , None
           , Keeper_provider_attempt_effect.No_effect_observed
           , Keeper_attempt_dispatch.Rejected_before_dispatch )
         | Ok () ->
          (
            let candidate = provider_config in
            (* Cached provider health is observation only. Every eligible runtime
               reaches the real provider boundary; only the resulting typed error
               may drive fallback. *)
            let name = Printf.sprintf "agent_core-%s" attempt_runtime_id in
          let request_serialized = ref false in
          let on_request_wire_observation =
            Some
              (fun ~runtime_id ~body_bytes ~serialized ~projected_messages ->
                 request_serialized := true;
                 Option.iter
                   (fun observe -> observe ~runtime_id ~body_bytes ~serialized ~projected_messages)
                   on_request_wire_observation)
          in
          let selected_retry_runtime = ref None in
          let selected_retry_provider = ref None in
          let pending = ref None in
          let on_model_retry_attempt () =
            Option.iter (fun (next : Runtime_instance.t) ->
              attempted_runtime_ids := next.id :: !attempted_runtime_ids;
              on_retry_runtime next) !pending
          in
          let model_retry_failover : Agent_core.Agent.Advanced.model_retry_failover option =
            match saved_tool_boundary_is_current, provider_config_transform, output_contract with
            | Some _, None, Provider_default ->
              let rec portable = function
                | Llm_provider.Types.Text _ | ToolUse _ -> true
                | ToolResult { content_blocks; _ } ->
                  Option.fold ~none:true ~some:(List.for_all portable) content_blocks
                | Thinking _ | ReasoningDetails _ | RedactedThinking _ | ToolReference _
                | Image _ | Audio _ | Document _ -> false
              in
              let next_provider ~(current : Llm_provider.Provider_config.t) ~messages ~tool_names =
                if Option.is_some !pending
                   || not (List.for_all
                       (fun (message : Llm_provider.Types.message) ->
                         List.for_all portable message.content)
                       messages)
                then None
                else
                  List.find_map (function
                    | Missing_runtime _ -> None
                    | Resolved_runtime next ->
                      if List.mem next.id !attempted_runtime_ids
                         || not (model_retry_same_account runtime next)
                      then None
                      else
                        match runtime_path_rest ~now:(Unix.gettimeofday ()) next, next.execution with
                        | Path_serving, Runtime_execution.Agent_core next_sealed ->
                          (match Keeper_turn_account.authorize_api
                              (account_request walk_owner ~runtime_id:next.id) next_sealed with
                           | Ok config when model_retry_same_endpoint ~current config
                                            && (tool_names = []
                                                || Option.fold ~none:false
                                                   ~some:(fun (caps : Llm_provider.Capabilities.capabilities) ->
                                                     caps.supports_tools)
                                                   (Llm_provider.Provider_config.capabilities_for_config_model config))
                                            && model_retry_candidate_admitted ~tool_requirement next config ->
                                pending := Some next;
                                Some { current with
                                  model_id = config.model_id;
                                  max_context = config.max_context;
                                  model_capabilities_override = config.model_capabilities_override;
                                  model_anthropic_thinking_control_override =
                                    config.model_anthropic_thinking_control_override;
                                  api_key = config.api_key;
                                  auth_scheme = config.auth_scheme;
                                  credential_source = config.credential_source;
                                  headers = config.headers;
                                }
                           | Ok _ | Error _ -> None)
                        | Path_resting _, _
                        | Path_serving, (Runtime_execution.Codex_app_server _
                          | Runtime_execution.Claude_code _ | Runtime_execution.Acp _) -> None)
                    attempt_candidates
              in
              Some {
                active_provider = (fun () -> !selected_retry_provider);
                next_provider;
                select_provider = (fun provider ->
                  selected_retry_provider := Some provider;
                  selected_retry_runtime := !pending);
              }
            | (None, _, _ | Some _, Some _, _ | Some _, None, Tool_verdict) -> None
          in
          (* Check an unexplained refusal or an observed 402 without a reset
             before assembling this turn. Respect a provider wait learned
             during the check (RFC-provider-path-rest §6.1 K1). *)
          Keeper_scope_probe.around_attempt
            ~now:Unix.gettimeofday
            ~result_time:(fun () -> match !provider_returned_at with
              | Some at -> at
              | None -> Unix.gettimeofday ())
            ~scope:(Runtime_instance.quota_scope_of_runtime runtime)
            ~candidate:runtime.candidate_backpressure
            ~waiting_error:(fun ~release_at ->
              Keeper_internal_error.core_error_of_masc_internal_error
                (Provider_paths_waiting { runtime_id = attempt_runtime_id; release_at }))
            ~probe:(fun () ->
              let outcome =
                Keeper_scope_probe.probe ~sw ~net ~provider:runtime.provider.id provider_config
              in
              provider_returned_at := Some (Unix.gettimeofday ());
              emit_runtime_manifest ~status:"probed"
                ~decision:
                  (`Assoc
                    [ "routing_action", `String "smallest_request_sent"
                    ; "runtime_id", `String attempt_runtime_id
                    ; "routing_reason", `String (Keeper_scope_probe.outcome_label outcome)
                    ])
                Keeper_runtime_manifest.Runtime_routed;
              outcome)
            ~error_of:(fun (result, _, _, _) ->
              match result with
              | Ok (_ : named_run_result) -> None
              | Error error -> Some error)
            ~skipped:(fun error ->
              Option.iter (fun consume -> consume ()) on_deferred_runtime_consumed;
              (* The provider saw the probe. The native turn never began,
                 so it has no execution journal to read. A wait learned by
                 another attempt during the probe rejects this attempt before
                 dispatching the turn. *)
              Hashtbl.replace composition_by_attempt idx Scope_probe_only;
              Option.iter (fun observe -> observe Request_observation.Not_dispatched)
                on_request_evidence;
              let dispatch =
                match Keeper_internal_error.carried_masc_internal_error error with
                | Some (Keeper_internal_error.Provider_paths_waiting _) ->
                  Keeper_attempt_dispatch.Rejected_before_dispatch
                | Some
                    ( Keeper_internal_error.Official_client_recovery_required _
                    | Runtime_exhausted _
                    | Resumable_cli_session _
                    | Accept_rejected _
                    | Internal_unhandled_exception _
                    | Internal_bridge_exception _
                    | Internal_contract_rejected _
                    | Incomplete_tool_transcript _
                    | Terminal_effect_failed _
                    | Provider_attempt_effect_fenced _
                    | Tool_correction_lost _
                    | Host_stopped_turn _
                    | Runtime_connection_closed _
                    | Receipt_persistence_failed _
                    | Gate_replay_repair_required _ )
                | None -> Keeper_attempt_dispatch.Dispatched
              in
              ( Error error
              , None
              , Keeper_provider_attempt_effect.No_effect_observed
              , dispatch ))
            ~send:(fun () ->
          provider_returned_at := None;
          quota_reset_at := None;
          let { Keeper_turn_media.attempt_goal_blocks = goal_blocks
              ; attempt_initial_messages = initial_messages
              ; attempt_agent_core_checkpoint = agent_core_checkpoint
              ; attempt_replay_prefix_projection = replay_prefix_projection
              } = admit_input () in
          let request_input = Eio.Lazy.force continuity in
          let try_provider_ctx : Keeper_turn_driver_try_provider.try_provider_ctx =
            { runtime_id = attempt_runtime_id
            ; request_runtime_id = active_id
            ; input_runtime = Some runtime
            ; error_runtime_id
            ; turn_boundary = Eio.Lazy.force turn_boundary
            ; this_turn_start =
                (match this_turn_opening with
                 | Keeper_turn_driver_try_provider.Opened_before_its_input ->
                   (Eio.Lazy.force turn_starts).Keeper_turn_driver_try_provider.this_turn
                 | Keeper_turn_driver_try_provider.Opened_after_its_input -> None)
            ; history_front
            ; argument_demotion_seed
            ; argument_replay_prefix = replay_prefix_projection
            ; prepare_request_media =
                Keeper_turn_media.prepare_request
                  ~eager_images:eager_request_images
                  ~on_prepared:(fun ~required ~projected ->
                    emit_runtime_manifest ~status:"prepared"
                      ~decision:(Keeper_runtime_manifest.with_payload_role
                        ~payload_role:Keeper_runtime_manifest.Operator_evidence
                        (`Assoc
                          [ "routing_action", `String "selected_request_media_prepared"
                          ; "runtime_id", `String attempt_runtime_id
                          ; "required_modalities", `List (List.map (fun kind -> `String kind) required) ]))
                      Keeper_runtime_manifest.Runtime_routed;
                    match projected with
                    | [] -> ()
                    | _ :: _ ->
                      emit_runtime_manifest ~status:"degraded"
                        ~decision:(Keeper_turn_media.degradation_decision
                          ~runtime_id:attempt_runtime_id (Keeper_turn_media.Projected projected))
                        Keeper_runtime_manifest.Runtime_routed)
                  ~prepare_media:(Keeper_media_reading.prepare
                    ?source_reader:(Option.map
                      (fun (readers : Keeper_media_reading.source_readers) -> readers.read)
                      media_readers)
                    media_projector)
                  ~project_images runtime
            ; request_input
            ; (* The range the newest response-observed turn record on this
                 history measured, whichever runtime ran it. Without a
                 Librarian point it is read only when the process holds no
                 ledger for this pair, so a restart or a lane's next
                 candidate resumes the range the last turn carried rather
                 than this turn's own boundary. With one it is the accepted
                 start the point yields to when it lies past the point (RFC
                 librarian-lifecycle §4.10). A caller that reads no records
                 leaves the first request to that boundary, or to the
                 point. *)
              carried_front_seed =
                (fun ~runtime_id ~openings ->
                   match carried_front_seed with
                   | Some read -> read ~runtime_id ~openings
                   | None -> Keeper_carried_front.no_seed_read)
            ; carried_front_after_refusal = (fun () -> !refused_carried_front)
            ; hold_carried_front = (fun seed -> refused_carried_front := Some seed)
            ; restore_carried_front = (fun prior -> refused_carried_front := prior)
            ; base_path
            ; outbox_viewer
            ; read_retained_media
            ; media_store
            ; keeper_name
            ; name
            ; goal
            ; goal_blocks
            ; goal_metadata
            ; system_prompt
            ; (* Only this lane can widen a running turn, so only this lane
                 is handed the listing. The official-client branches above
                 take [tools] whole. A caller that named no lane view is not
                 deferring anything, so this lane sends every tool too --
                 which is what every caller did before the listing existed. *)
              tools = agent_core_tools
            ; deferred_tools =
                Keeper_agent_tool_surface.deferred_for_native
                  ~supports:(Llm_provider.Provider_config.supports_deferred_tool_loading provider_config)
                  ~loader_present:native_loader_present
                  ~full_tools:tools
                  ~callable_tools:agent_core_tools
            ; (* Every tool the turn can run: a reader behind the listing is
                 one the model can load and call. *)
              image_reader = Keeper_model_input_image_handle.image_reader_of_tools tools
            ; initial_messages
            ; model_input_projection
            ; (* Keeper policy knobs, injected from the resolved layer like
                 [provider_call_deadline_sec] below rather than threaded through
                 run_named as optionals: every entry point that reaches this
                 closure -- the turn runner, the recovery worker, the metric
                 hooks, the test drivers -- gets the operator's value, or the
                 floor where one exists. [Keeper_turn_driver_try_provider]
                 builds the options AGENT_CORE reads. *)
              stream_idle_timeout_s =
                Keeper_runtime_resolved.stream_idle_timeout_sec ()
            ; first_event_timeout_s =
                Keeper_runtime_resolved.first_event_timeout_sec ()
            ; (* The operator's override, or none: the non-streaming body read
                 has no floor, the attempt watchdog bounds it. *)
              body_timeout_s = Keeper_runtime_resolved.body_timeout_override_sec ()
            ; provider_call_deadline_sec =
                Keeper_runtime_resolved.provider_call_deadline_sec ()
            ; (* #28417: the deadline is measured against the keeper's live
                 progress signal, and this probe is the only thing that
                 reads it. Injected here rather than imported inside
                 [Keeper_turn_driver_try_provider] so the stall decision over
                 there stays pure and unit-testable.

                 Contract: never raises. A failed registry read yields [None],
                 which degrades the deadline to its pre-#28417 elapsed
                 ceiling instead of cancelling the attempt being watched. *)
              provider_progress_probe =
                Some (read_provider_progress ~base_path ~keeper_name)
            ; temperature
            ; accept
            ; hooks
            ; approval_gate
            ; raw_trace
            ; checkpoint_sidecar
            ; cache_system_prompt
            ; checkpoint_sink =
                Option.map
                  (Keeper_attempt_checkpoint.canonical_sink ~projection:replay_prefix_projection)
                  checkpoint_sink
            ; checkpoint_progress
            ; saved_tool_boundary_is_current
            ; model_retry_failover
            ; on_model_retry_attempt
            ; context_injector
            ; context
            ; enable_thinking = inference_policy.attempt_enable_thinking
            ; preserve_thinking = inference_policy.attempt_preserve_thinking
            ; cooperative_yield_probe
            ; past_input_limit = past_input_limit_of_deferral runtime_retry_deferral
            ; continues = (Eio.Lazy.force turn_starts).Keeper_turn_driver_try_provider.continues
            ; agent_core_checkpoint
            ; provider_returned_at
            ; on_request_evidence
            ; on_request_execution_ready
            ; native_binding
            ; native_retired_history_cut = None
            ; trace_link
            ; sw
            ; net
            ; on_event = attempt_on_event
            ; on_yield
            ; on_resume
            ; agent_ref
            ; on_runtime_observation
            ; on_request_wire_observation
            ; on_reply_request =
                Option.map
                  (fun observe ~node_id ~provider_turn ~wire ->
                    observe ~runtime_id:(active_id ()) ~attempt:idx ~node_id ~provider_turn ~wire)
                  on_reply_request
            ; on_model_input_window_observation
            ; on_response_observed_model_input
            ; on_request_composed =
                (fun ~transmitted_bytes ->
                   Hashtbl.replace composition_by_attempt idx (Composed { transmitted_bytes }))
            ; event_bus
            ; runtime_manifest_context
            ; runtime_manifest_append
            ; turn_start
            ; seq_ref
            }
          in
          (match on_guidance_prepared () with
           | Error error -> Error error, None, Keeper_provider_attempt_effect.No_effect_observed,
               Keeper_attempt_dispatch.Rejected_before_dispatch
           | Ok () ->
          Option.iter (fun consume -> consume ()) on_deferred_runtime_consumed;
          let send ?on_reconnect_admission () =
            Keeper_turn_driver_try_provider.run_try_provider_with_truncation_recovery
              ?on_reconnect_admission ?on_memory_capacity_refusal
              ?continuation_checkpoint:
                (if continue_from_checkpoint then agent_core_checkpoint else None)
              try_provider_ctx candidate in
          let provider_result, checkpoint_after, _success_sample =
            match Keeper_request_source.before_fork_write input_source on_guidance_prepared with
            | None -> send ()
            | Some authorize ->
              Llm_provider.Http_client.with_post_guard authorize
                (send ~on_reconnect_admission:on_guidance_prepared)
          in
          let { Keeper_attempt_checkpoint.turn_result; checkpoint_after } =
            Keeper_attempt_checkpoint.project ?checkpoint_after
              ~projection:replay_prefix_projection provider_result in
          let turn_result =
            Keeper_turn_account.translate_api_result
              ~sealed
              ~provider:runtime.provider.id
              turn_result
          in
          let answered_runtime = Option.value !selected_retry_runtime ~default:runtime in
          ( selected_runtime_result answered_runtime ~lane_attempt_index:idx turn_result
          , checkpoint_after
          , fence_if_streamed_user_text Keeper_provider_attempt_effect.No_effect_observed
          , provider_attempt_dispatch ~request_serialized:!request_serialized
              turn_result )))))))
       ))))
    attempt_candidates)


let run_fork ~workspace ~recheck ~owner ~runtime_id ~system_prompt ~goal =
  let module Walk = Keeper_isolated_walk in
  (* Fall through a model outage, never an authority change. No later
     candidate may resurrect a snapshot refused by an earlier check. *)
  let on_checkpoint_prepared =
    Keeper_fork_runner.request_guard (fun () ->
      recheck () |> Result.map_error (fun detail ->
        Agent_core.Error.(Config (InvalidConfig {field="fork.authority";detail})))) in
  let base_path = Walk.canonical_walk_base workspace in
  let keeper_name = Walk.throwaway_keeper_name Fork (Walk.resolved_walk_base workspace) in
  Eio.Switch.run ~name:"keeper-fork" (fun sw ->
    run_named ~runtime_id ~keeper_name ~walk_owner:(Fork_walk {keeper_name=owner}) ~on_checkpoint_prepared
      ~base_path ~media_store:(Tool_blob_media_store.of_base_path ~base_path)
      ~goal ~input_source:Keeper_request_source.(Sessionless Fork_snapshot)
      ~system_prompt ~masc_tools:Keeper_masc_tools.No_tools ~agent_core_tools:[]
      ~required_native_posture:Runtime_native_tools.Native_none
      ~initial_messages:[] ~raw_trace:None ~sw ())
;;

type patch_walk_failure =
  { error : Agent_core.Error.t
  ; attempt_errors : Agent_core.Error.t list
  ; held : Keeper_runtime_walk_evidence.held list
  }

let run_patch_walk ~workspace ~patch_id ~walk_id ~host ~runtime_id ~system_prompt ~goal ~tools =
  let module Walk = Keeper_isolated_walk in
  (* A candidate that cannot carry the declared lookups is passed over: the
     walk never runs with them missing. *)
  let tool_requirement =
    match tools with
    | [] -> Keeper_required_tools.Optional
    | _ :: _ -> Keeper_required_tools.Required
  in
  let attempt_errors = ref [] in
  let held = ref [] in
  let base_path = Walk.canonical_walk_base workspace in
  let keeper_name = Walk.throwaway_keeper_name Patch (Walk.resolved_walk_base workspace) in
  Eio.Switch.run ~name:"patch-walk" (fun sw ->
    run_named ~runtime_id ~keeper_name ~walk_owner:(Patch_walk { patch_id; walk_id; host })
      ~base_path ~media_store:(Tool_blob_media_store.of_base_path ~base_path)
      ~goal ~input_source:Keeper_request_source.(Sessionless Patch_walk)
      ~system_prompt ~cache_system_prompt:true ~tools ~agent_core_tools:tools ~tool_requirement
      ~required_native_posture:Runtime_native_tools.Native_none
      ~on_runtime_attempt_error:(fun ~runtime_id:_ ~attempt:_ ~dispatch:_ error ->
        attempt_errors := error :: !attempt_errors)
      ~on_runtime_lane_terminal_error:(fun (terminal : lane_terminal_error) -> held := terminal.held)
      ~initial_messages:[] ~raw_trace:None ~sw ())
  |> Result.map_error (fun error ->
    { error; attempt_errors = List.rev !attempt_errors; held = !held })
;;

module For_testing = struct
  let model_retry_same_account = model_retry_same_account
  let walk_input_pairing = walk_input_pairing
  let patch_walk_owner ~patch_id ~walk_id ~host = Patch_walk { patch_id; walk_id; host }
  let model_retry_same_endpoint = model_retry_same_endpoint
  let model_retry_candidate_admitted = model_retry_candidate_admitted

  let official_client_turn_start = official_client_turn_start

  let run_result_answered = run_result_answered

  let read_provider_progress = read_provider_progress

  let make_deferred_runtime_lane ~assignment_id ~failed_runtime_id
        ~next_runtime_id ~later_runtime_ids ~failure =
    restore_deferred_runtime_lane ~assignment_id ~failed_runtime_id
      ~next_runtime_id ~later_runtime_ids ~failure
  ;;

  let resumed_member = resumed_member

  let checkpoint_after_attempt = checkpoint_after_attempt
  let apply_accept = Keeper_turn_driver_try_provider.For_testing.apply_accept
  let log_modality_reroute = log_modality_reroute

  let modality_reroute_candidates = modality_reroute_candidates
  let attempt_runtimes_for_turn = attempt_runtimes_for_turn
  let lane_modality_reroute_decision = lane_modality_reroute_decision
  let dedupe_runtimes_preserve_order = dedupe_runtimes_preserve_order
  let resolve_runtime_candidates = resolve_runtime_candidates
  let resolve_runtime_candidate_for_attempt =
    resolve_runtime_candidate_for_attempt

  let selected_runtime_result = selected_runtime_result
  let provider_attempt_dispatch = provider_attempt_dispatch
  let official_client_observation = official_client_observation
  let apply_official_client_accept = apply_official_client_accept

	  let attempt_inference_policy = attempt_inference_policy
  let attempt_runtime_candidates ~run_attempt =
    attempt_runtime_candidates
      ~on_callable_fallback:(fun ~has_callable_fallback:_ -> ())
      ~run_attempt:(fun ~on_model_retry:_ ~idx ~runtime_id candidate ->
        let result = run_attempt ~idx ~runtime_id candidate in
        result, Unix.gettimeofday (), None)

  let accept_no_progress_should_try_next =
    Keeper_turn_driver_try_runtime.accept_no_progress_should_try_next

  let lane_should_retry = lane_should_retry

  let official_continuation_admission = official_continuation_admission
  let past_input_limit_of_deferral = past_input_limit_of_deferral
end
