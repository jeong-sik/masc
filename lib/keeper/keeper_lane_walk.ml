open Keeper_internal_error
open Result.Syntax

open Keeper_internal_error

type runtime_attempt_candidate =
  | Resolved_runtime of Runtime_instance.t
  | Missing_runtime of string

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
  ; on_deferred : Keeper_walk_order.deferred_runtime_lane -> unit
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
      } -> Keeper_turn_input_limit.Rolls_over
  | None -> Keeper_turn_input_limit.Runs_to_size_refusal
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
       continuation bound to another candidate's runtime; the next candidate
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
    ?(member_of = fun _ -> Keeper_walk_order.Untried)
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
      ~policy:(Keeper_walk_order.keeper_walk Keeper_walk_owner.Every_mark_demotes)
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
           | Keeper_walk_order.Untried -> true
           | Keeper_walk_order.Retry_of_tried | Keeper_walk_order.Failed_last -> false)
        callable_rest
    in
    let has_callable_fallback =
      List.exists candidate_dispatchable callable_rest
    in
    on_attempt_context ~has_remaining_candidates;
    on_callable_fallback ~has_callable_fallback;
    let mark_attempted untried candidate =
      match untried, member_of candidate with
      | Untried_attempted, (Keeper_walk_order.Untried | Keeper_walk_order.Retry_of_tried | Keeper_walk_order.Failed_last)
      | No_untried_attempted, Keeper_walk_order.Untried -> Untried_attempted
      | No_untried_attempted, (Keeper_walk_order.Retry_of_tried | Keeper_walk_order.Failed_last) -> No_untried_attempted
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
         let resets_at = Keeper_walk_rest.quota_deadline ~observed_at ~quota_reset_at source retry_after in
         observe_standing (Runtime_candidate_standing.Hard_quota {source; resets_at})
       in
       let note_rate_limit retry_after =
         observe_standing (Runtime_candidate_standing.Rate_limited {retry_after})
       in
       let note_failed_attempt failure =
         match walk_owner with
         | Keeper_walk_owner.Fleet_keeper_turn { keeper_name } ->
           Option.iter
             (fun candidate ->
                Runtime_candidate_backpressure.note_failed_attempt_at ~noted_at:observed_at
                  ~candidate ~failure
                  ~recorded_by:(Runtime_candidate_backpressure.keeper_recorder ~keeper_name))
             attempt_candidate_backpressure
         | Keeper_walk_owner.Person_keeper_turn { engine_name; _ }
         | Keeper_walk_owner.Person_keeper_guest_turn { engine_name; Keeper_walk_owner.owner = _; Keeper_walk_owner.keeper_id = _ } ->
           Option.iter
             (fun candidate ->
                Runtime_candidate_backpressure.note_failed_attempt_at ~noted_at:observed_at
                  ~candidate ~failure
                  ~recorded_by:
                    (Runtime_candidate_backpressure.keeper_recorder ~keeper_name:engine_name))
             attempt_candidate_backpressure
         | Keeper_walk_owner.Fork_walk _ | Keeper_walk_owner.Patch_walk _ | Keeper_walk_owner.One_shot_walk -> ()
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
         let unchanged () = error, route, Keeper_walk_rest.failure_deadline ~observed_at ~quota_reset_at route in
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
           { Keeper_walk_order.assignment_id = runtime_id
           ; failed_runtime_id = attempt_runtime_id
           ; next_runtime_id = attempt_runtime_id
           ; later_runtime_ids = []
           ; failure = error
           ; resumed = Keeper_walk_order.Not_resumed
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
             ?keeper_name:(Keeper_walk_owner.keeper_name_of_walk_owner walk_owner)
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
                | Keeper_walk_order.Untried -> true
                | Keeper_walk_order.Retry_of_tried | Keeper_walk_order.Failed_last -> false)
             rest
         in
         (match error_is_retryable, untried, untried_rest with
          | true, Untried_attempted, next :: later ->
            Option.iter
              (fun { continuation = _; on_deferred } ->
                 on_deferred
                   { Keeper_walk_order.assignment_id = runtime_id
                   ; failed_runtime_id = attempt_runtime_id
                   ; next_runtime_id = runtime_id_of next
                   ; later_runtime_ids = List.map runtime_id_of later
                   ; failure = error
                   ; resumed = Keeper_walk_order.Not_resumed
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
         { Keeper_walk_order.assignment_id = runtime_id
         ; failed_runtime_id = waiting_on
         ; next_runtime_id = waiting_on
         ; later_runtime_ids
         ; failure = k3_error
         ; resumed = Keeper_walk_order.Not_resumed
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
        ?keeper_name:(Keeper_walk_owner.keeper_name_of_walk_owner walk_owner)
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
