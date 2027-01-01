open Keeper_internal_error
open Result.Syntax

type runtime_attempt_candidate =
  | Resolved_runtime of Runtime_instance.t
  | Missing_runtime of string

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
  ; last_composed_request : Keeper_composed_request.t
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

(* Whether the next candidate may serve the turn that this one failed. *)
let another_may_serve ~dispatch error =
  (* The next candidate must earn its own account and tool admission.
     A later rejection cannot retract an earlier send in this attempt. *)
  (dispatch = Keeper_attempt_dispatch.Rejected_before_dispatch
   && Option.exists
        Keeper_account_refusal.candidate_local
        (Keeper_account_refusal.of_core_error error))
  || Keeper_required_tools.should_try_next error
  (* A continuation bound to another candidate's runtime; the next candidate
     may take it. Every other session refusal stops the lane,
     and [core_error_to_http_error] below already answers [None] for its
     [Internal_carried] (#38402). *)
  || Keeper_official_client_session_refusal.should_try_next error
  || Keeper_turn_driver_try_runtime.accept_no_progress_should_try_next error
  (* A typed ContextOverflow is a per-candidate capacity bound, not a request
     defect: a later lane candidate with a larger context window can still
     serve the same turn. [core_error_to_http_error] folds it into a generic
     HTTP 400 which [Runtime_attempt_fsm.should_try_next] treats as terminal,
     so the typed error must be read before that mapping. Overflow on the
     last candidate still returns the typed error, keeping the typed
     overflow observation (blocker label, failure route) intact. *)
  || Keeper_turn_driver_try_runtime.context_overflow_should_try_next error
  || Keeper_turn_driver_try_runtime.attempt_rejected_should_try_next error
  || Keeper_turn_driver_try_runtime.candidate_access_should_try_next error
  ||
  match Keeper_turn_driver_try_runtime.core_error_to_http_error error with
  | Some http_err -> Runtime_attempt_fsm.should_try_next http_err
  | None -> false
;;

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

type 'value attempted =
  { result : ('value, Agent_core.Error.t) result
  ; checkpoint_after : Agent_core.Checkpoint.t option
  ; effect_disposition : Keeper_provider_attempt_effect.t
  ; contact : Keeper_attempt_dispatch.contact
  ; composed : Keeper_composed_request.t
  ; observed_at : float
  ; quota_reset_at : float option
  }

type ('candidate, 'value) t =
  { lane_id : string
  ; walk_owner : Keeper_walk_owner.walk_owner
  ; standing : 'candidate Keeper_walk_standing.t
  ; read_usage_after_account_refusal : 'candidate -> unit
  ; run_attempt :
      ahead:Keeper_walk_standing.ahead
      -> on_model_retry:('candidate -> unit)
      -> idx:int
      -> runtime_id:string
      -> 'candidate
      -> 'value attempted
  ; provider_answered : 'value -> bool
  ; pre_tool_reject_count : unit -> int
  ; attempt_continuation :
      dispatch:Keeper_attempt_dispatch.t
      -> Agent_core.Error.t
      -> Runtime_attempt_dispatch.continuation
  ; allow_retry : runtime_id:string -> attempt:int -> Agent_core.Error.t -> bool
  ; tool_results_saved : unit -> bool
  ; retry_deferral : Keeper_walk_deferral.t option
  ; on_attempt_error :
      runtime_id:string
      -> attempt:int
      -> dispatch:Keeper_attempt_dispatch.t
      -> input_dispatch:Keeper_attempt_dispatch.t
      -> Agent_core.Error.t
      -> unit
  ; on_lane_terminal_error : lane_terminal_error -> unit
  ; emit_runtime_manifest : Keeper_walk_deferral.emit_manifest
  }

(* A later preflight wait must not hide the path that can be retried.
   A stalled count provides that path without dispatching the turn. *)
type recovery =
  { retry_path : Keeper_walk_deferral.failed_path
  ; retry_terminal : lane_terminal_error
  }

(* What the walk carries from one candidate to the next.

   [observed_overflow] is the first typed overflow observed on any candidate.
   It is a fact about this turn's input, not about whichever candidate happened
   to fail last. When the lane ends on a different recoverable error (for
   example a rate-limited fallback), returning that last error would hide the
   overflow from the lane classifier: the failure route would misreport a
   transient error instead of the deterministic capacity bound, and the
   operator-facing blocker would name the wrong cause (#26530). So it
   represents a naturally exhausted lane. A lane that stops on a
   non-recoverable error keeps that error: it is the immediate operator signal,
   and the overflow will be observed again on the next cycle.

   [untried_asked]: the walk called a candidate its hint left untried. A walk
   that resumes no hint always has, for every candidate of it is [Untried].

   [input_dispatched] records entry into a generation transport. Even a
   failed connection counts here for preparation authority. [may_have_sent]
   excludes a connection that never opened. Neither includes a count. *)
type progress =
  { observed_overflow : lane_terminal_error option
  ; untried_asked : bool
  ; recovery : recovery option
  ; may_have_sent : bool
  ; input_dispatched : bool
  ; checked_waits_rev :
      (Keeper_runtime_walk_evidence.held * Runtime_candidate_standing.stated_path) list
  }

let nothing_asked =
  { observed_overflow = None
  ; untried_asked = false
  ; recovery = None
  ; may_have_sent = false
  ; input_dispatched = false
  ; checked_waits_rev = []
  }
;;

let checked_waits progress = List.rev_map fst progress.checked_waits_rev

(* Every error the walk returns from a candidate passes through here, so the
   caller learns which candidate produced the lane's error. *)
let end_lane walk progress (terminal : lane_terminal_error) =
  let terminal =
    if progress.input_dispatched
    then
      { terminal with
        lane_error = without_guidance_preparation_authority terminal.lane_error
      }
    else terminal
  in
  walk.on_lane_terminal_error terminal;
  Error terminal.lane_error
;;

let is_untried walk candidate =
  match walk.standing.Keeper_walk_standing.member_of candidate with
  | Keeper_walk_order.Untried -> true
  | Keeper_walk_order.Retry_of_tried | Keeper_walk_order.Failed_last -> false
;;

(* Capture the owner before its I/O, including across a catalog reload. *)
let open_attempt walk ~idx candidate =
  let standing : _ Keeper_walk_standing.t = walk.standing in
  let runtime_id = standing.runtime_id_of candidate in
  let quota_scope = standing.quota_scope_of candidate in
  let backpressure = standing.backpressure_of candidate in
  walk.emit_runtime_manifest
    ~status:"attempt"
    ~decision:(runtime_attempt_decision ~idx ~runtime_id)
    Keeper_runtime_manifest.Runtime_routed;
  Keeper_walk_attempt.start ~runtime_id ~quota_scope ~backpressure
;;

(* The candidate that gave the last answer, and the candidates left after it. *)
type ('candidate, 'value) called =
  { candidate : 'candidate
  ; attempt : Keeper_walk_attempt.t
  ; answer : 'value attempted
  ; untried_called : bool
  ; rest : 'candidate list
  }

(* One saved-tool round may open a second model on this lane attempt. That model
   then owns the answer and leaves the rest of the walk. Offering the model or
   declining a replay does not open an attempt. *)
let call walk ~ahead ~idx candidate rest =
  let first = open_attempt walk ~idx candidate in
  let retried = ref None in
  let answer =
    walk.run_attempt
      ~ahead
      ~on_model_retry:(fun next -> retried := Some (next, open_attempt walk ~idx next))
      ~idx
      ~runtime_id:first.runtime_id
      candidate
  in
  let untried_called = is_untried walk candidate in
  match !retried with
  | None -> { candidate; attempt = first; answer; untried_called; rest }
  | Some (owner, attempt) ->
    { candidate = owner
    ; attempt
    ; answer
    ; untried_called = untried_called || is_untried walk owner
    ; rest =
        List.filter
          (fun other ->
             not
               (String.equal
                  attempt.runtime_id
                  (walk.standing.Keeper_walk_standing.runtime_id_of other)))
          rest
    }
;;

(* The lane's error for an attempt after which the turn may not go out again.

   RFC-0454 D1: the fenced attempt's cause is the value that failed it. A MASC
   error arrives on the carrier and is kept whole; anything else is agent-core's
   typed projection. Rendering the error here put its own prefixed JSON inside
   this envelope's JSON, one layer of escaping per wrap.

   masc#28885: a fence on a turn that also recorded typed pre_tool_use
   rejections gets its own terminal label: the model's correction round-trip
   was the visible casualty. Disposition is identical to the plain fence. *)
let fenced_error ~runtime_id ~effect_disposition ~reject_count error =
  let cause =
    match classify_masc_internal_error error with
    | Some masc -> Fenced_masc masc
    | None -> Fenced_core (Keeper_request_failure_core.of_core_error error)
  in
  core_error_of_masc_internal_error
    (if reject_count = 0
     then Provider_attempt_effect_fenced { runtime_id; effect_disposition; cause }
     else Tool_correction_lost { runtime_id; effect_disposition; reject_count; cause })
;;

(* A failed attempt, once what it says is recorded. [terminal] is the lane's
   error if the walk ends on it, and [progress] already counts it. *)
type failed =
  { path : Keeper_walk_deferral.failed_path
  ; input_dispatch : Keeper_attempt_dispatch.t
  ; check_wait : float option
  ; terminal : lane_terminal_error
  ; progress : progress
  }

let settle walk progress ~idx called error =
  let { candidate; attempt; answer; untried_called; rest } = called in
  let failure =
    Keeper_walk_attempt.settle_failure
      attempt
      ~walk_owner:walk.walk_owner
      ~read_usage:(fun () -> walk.read_usage_after_account_refusal candidate)
      ~report:(walk.on_attempt_error ~runtime_id:attempt.runtime_id ~attempt:idx)
      ~is_last:(List.is_empty rest)
      ~contact:answer.contact
      ~observed_at:answer.observed_at
      ~quota_reset_at:answer.quota_reset_at
      error
  in
  let path =
    { Keeper_walk_deferral.assignment_id = walk.lane_id
    ; attempt = idx
    ; runtime_id = attempt.runtime_id
    ; route = failure.route
    ; error = failure.error
    ; contact = answer.contact
    ; sent_before = progress.may_have_sent
    }
  in
  let terminal =
    { origin_runtime_id = attempt.runtime_id
    ; origin_attempt = idx
    ; lane_error = failure.error
    ; failure_release_at =
        (if Keeper_provider_attempt_effect.allows_same_turn_retry answer.effect_disposition
         then failure.release_at
         else None)
    ; checkpoint_after = answer.checkpoint_after
    ; last_composed_request = answer.composed
    ; held = []
    ; checked_waits = []
    ; stated_paths = []
    }
  in
  let turn_went_out =
    failure.input_dispatch = Keeper_attempt_dispatch.Dispatched
  in
  let may_have_sent =
    turn_went_out && not (Keeper_runtime_failure_route.route_connection_not_opened failure.route)
  in
  let recovery =
    if may_have_sent
       || (not progress.may_have_sent && Keeper_walk_deferral.stalled_before_input path)
    then Some { retry_path = path; retry_terminal = terminal }
    else progress.recovery
  in
  let observed_overflow =
    match progress.observed_overflow with
    | Some _ as earlier -> earlier
    | None ->
      if Keeper_turn_driver_try_runtime.context_overflow_should_try_next failure.error
      then Some { terminal with failure_release_at = None }
      else None
  in
  let checked_waits_rev =
    match failure.check_wait with
    | None -> progress.checked_waits_rev
    | Some until ->
      let source =
        match failure.route with
        | Keeper_runtime_failure_route.Wait_for_stated_release _ ->
          Runtime_candidate_standing.Model_report
        | Retry_after_observed _ | Rotate_now _ | Exhausted_visible_alive _ ->
          Runtime_candidate_standing.Provider_date
      in
      let stated_path =
        Runtime_candidate_standing.checked_path
          ~now:answer.observed_at
          ~runtime_id:attempt.runtime_id
          ~until
          ~source
          ~scope:attempt.quota_scope
          ~candidate:attempt.backpressure
      in
      ({ Keeper_runtime_walk_evidence.runtime_id = attempt.runtime_id; until }, stated_path)
      :: progress.checked_waits_rev
  in
  { path
  ; input_dispatch = failure.input_dispatch
  ; check_wait = failure.check_wait
  ; terminal
  ; progress =
      { observed_overflow
      ; untried_asked = progress.untried_asked || untried_called
      ; recovery
      ; may_have_sent = progress.may_have_sent || may_have_sent
      ; input_dispatched = progress.input_dispatched || turn_went_out
      ; checked_waits_rev
      }
  }
;;

let waiting_paths progress waiting =
  List.rev_append
    (List.map snd progress.checked_waits_rev)
    (List.map (fun (wait : _ Keeper_walk_standing.waiting) -> wait.path) waiting)
;;

let go_back walk progress waiting path =
  Keeper_walk_deferral.go_back
    walk.retry_deferral
    ~emit_runtime_manifest:walk.emit_runtime_manifest
    ~tool_results_saved:walk.tool_results_saved
    ~stated_paths:(waiting_paths progress waiting)
    path
;;

(* The walk ends on [first], the wait that ends first. Neither an entry wait nor
   a wait learned during a scope check sent the turn, so a resumed checkpoint is
   kept until then. The checked paths precede the uncalled suffix in every list,
   as they do in the choice of [first], so scheduling and the terminal
   observation cannot disagree. *)
let end_waiting
      walk
      progress
      ~idx
      ~(first : Keeper_runtime_walk_evidence.held)
      ~held
      ~waiting
      ~probe_failure
  =
  let checked_waits = checked_waits progress in
  let waiting_ids =
    List.map
      (fun (wait : Keeper_runtime_walk_evidence.held) -> wait.runtime_id)
      (checked_waits @ held)
  in
  let stated_paths = waiting_paths progress waiting in
  let lane_error =
    core_error_of_masc_internal_error
      (Provider_paths_waiting { runtime_id = first.runtime_id; release_at = first.until })
  in
  Keeper_walk_deferral.wait_for_release
    walk.retry_deferral
    ~emit_runtime_manifest:walk.emit_runtime_manifest
    ~assignment_id:walk.lane_id
    ~attempt:idx
    ~first
    ~others:(List.filter (fun id -> not (String.equal id first.runtime_id)) waiting_ids)
    ~stated_paths
    ~failure:lane_error;
  match probe_failure with
  | Some terminal -> end_lane walk progress terminal
  | None ->
    Log.Keeper.info
      ?keeper_name:(Keeper_walk_owner.keeper_name_of_walk_owner walk.walk_owner)
      "runtime lane %S holds the turn: all %d remaining candidate(s) wait for the time \
       their provider stated (earliest %.0f on %s): %s"
      walk.lane_id
      (List.length waiting_ids)
      first.until
      first.runtime_id
      (String.concat "," waiting_ids);
    walk.emit_runtime_manifest
      ~status:"provider_paths_waiting"
      ~decision:
        (`Assoc
          [ "waiting_on", `String first.runtime_id
          ; "release_at", `Float first.until
          ; "held_count", `Int (List.length held)
          ; "checked_wait_count", `Int (List.length checked_waits)
          ])
      Keeper_runtime_manifest.Runtime_routed;
    end_lane
      walk
      progress
      { origin_runtime_id = first.runtime_id
      ; origin_attempt = idx
      ; lane_error
      ; failure_release_at = None
      ; checkpoint_after = None
      ; last_composed_request = Not_composed
      ; held
      ; checked_waits
      ; stated_paths
      }
;;

(* The lane has no candidate left to call: an overflow seen anywhere in the
   rotation outranks this candidate's error so the failure route and blocker
   report the deterministic capacity bound. Cascade telemetry already published
   each candidate's own error. *)
let end_on_last walk ~(before : progress) (failed : failed) waiting =
  let progress = failed.progress in
  let held = List.map (Keeper_walk_standing.held walk.standing) waiting in
  let with_waits (terminal : lane_terminal_error) =
    { terminal with held; checked_waits = checked_waits progress }
  in
  match progress.observed_overflow, before.recovery, failed.check_wait with
  | Some overflow, _, _ -> end_lane walk progress (with_waits overflow)
  | None, Some recovery, Some _ ->
    (* The check learned about this path alone. Recover once using the earlier
       attempt's own route, checkpoint and identity. *)
    go_back walk progress waiting recovery.retry_path;
    end_lane walk progress (with_waits recovery.retry_terminal)
  | None, None, (Some _ | None)
  | None, Some _, None ->
    let terminal = with_waits failed.terminal in
    let turn_unsent =
      not progress.may_have_sent
      && not (walk.tool_results_saved ())
      && not (Keeper_walk_deferral.stalled_before_input failed.path)
    in
    (match
       if turn_unsent
       then Keeper_walk_standing.first_release ~checked_waits:terminal.checked_waits ~held
       else None
     with
     | None ->
       go_back walk progress waiting failed.path;
       end_lane walk progress terminal
     | Some first ->
       let probe_failure =
         match failed.path.route with
         | Keeper_runtime_failure_route.Wait_for_stated_release _ -> None
         | Retry_after_observed _ | Rotate_now _ | Exhausted_visible_alive _ -> Some terminal
       in
       end_waiting walk progress ~idx:failed.path.attempt ~first ~held ~waiting ~probe_failure)
;;

(* K5: every candidate left is inside a stated wait, so this candidate ends the
   walk as its last candidate would. *)
let log_waiting walk ~runtime_id = function
  | [] -> ()
  | _ :: _ as waiting ->
    let waits = List.map (Keeper_walk_standing.held walk.standing) waiting in
    let earliest =
      List.fold_left
        (fun earliest (wait : Keeper_runtime_walk_evidence.held) -> Float.min earliest wait.until)
        Float.infinity
        waits
    in
    Log.Keeper.info
      ?keeper_name:(Keeper_walk_owner.keeper_name_of_walk_owner walk.walk_owner)
      "runtime lane %S ends on %s: the %d candidate(s) left wait for the time their \
       provider stated (earliest %.0f): %s"
      walk.lane_id
      runtime_id
      (List.length waits)
      earliest
      (String.concat
         ","
         (List.map (fun (wait : Keeper_runtime_walk_evidence.held) -> wait.runtime_id) waits))
;;

(* The rule and its proofs are in proofs/runtime_walk/RuntimeWalkLaws.v. No
   other candidate gets the input in this turn once something of the attempt
   could happen twice. A suffix names only candidates that no turn has tried,
   so each suffix of a chain is shorter than the one before it and the chain
   ends. *)
let next_step walk (failed : failed) ~is_last ~passed ~settled_only_here ~left_behind ~callable ~waiting =
  let { Keeper_walk_deferral.runtime_id; attempt; error; route; _ } = failed.path in
  let progress_saved = not (walk.allow_retry ~runtime_id ~attempt error) in
  let another_may_serve =
    (not is_last)
    &&
    match route with
    | Keeper_runtime_failure_route.Wait_for_stated_release _ ->
      (* This candidate came under a wait during its scope check. The rest of
         the walk still has its own eligibility. *)
      true
    | Retry_after_observed _ | Rotate_now _ | Exhausted_visible_alive _ ->
      another_may_serve ~dispatch:failed.input_dispatch error
  in
  Runtime_walk_laws.next_step
    (fun candidate -> not (passed candidate) && is_untried walk candidate)
    { Runtime_walk_laws.settled_only_here
    ; another_may_serve
    ; progress_saved
    ; new_turn_follows =
        (match walk.retry_deferral with
         | Some { continuation = Restart_cycle; on_deferred = _ } -> true
         | Some { continuation = Resume_operation_checkpoint _; on_deferred = _ } | None -> false)
    ; untried_asked = failed.progress.untried_asked
    ; left_behind
    }
    callable
    (List.map (fun (wait : _ Keeper_walk_standing.waiting) -> wait.candidate) waiting)
;;

module Passed = Set.Make (String)

(* A free seat says nothing about whether a later account accepts this
   request. Keep a full candidate at the end of this walk only. It cannot
   be passed again, put into a handover suffix, or override a stated wait
   or a decision to stop after an effect. *)
let may_wait_in_turn (ahead : Keeper_walk_standing.ahead) (answer : _ attempted) error =
  ahead.has_remaining_candidates
  && Keeper_attempt_dispatch.turn answer.contact = Keeper_attempt_dispatch.Rejected_before_dispatch
  && Keeper_provider_attempt_effect.allows_same_turn_retry answer.effect_disposition
  && match Keeper_provider_refusal.of_core_error error with
     | Some (Account_busy _) -> true
     | None | Some (Key_refused _ | Spawn_refused _) -> false
;;

let rec ask walk progress ~passed_ids ~idx candidate rest =
  let was_passed ids c = Passed.mem (walk.standing.runtime_id_of c) ids in
  let ahead = Keeper_walk_standing.ahead walk.standing ~passed:(was_passed passed_ids) rest in
  let ahead =
    if was_passed passed_ids candidate then { ahead with has_remaining_candidates = false }
    else ahead
  in
  let called = call walk ~ahead ~idx candidate rest in
  let runtime_id = called.attempt.runtime_id in
  match called.answer.result with
  | Ok value ->
    walk.emit_runtime_manifest
      ~status:"completed"
      ~decision:(runtime_attempt_decision ~idx ~runtime_id)
      Keeper_runtime_manifest.Runtime_completed;
    (* An attempt that ended before the candidate answered -- a yield to a
       queued person before the first token -- says nothing about the candidate,
       so it clears no evidence (RFC-0458 §3.4). *)
    if walk.provider_answered value
    then Keeper_walk_attempt.answered called.attempt ~observed_at:called.answer.observed_at;
    Ok value
  | Error error ->
    walk.emit_runtime_manifest
      ~status:"failed"
      ~decision:(runtime_failed_decision ~idx ~runtime_id error)
      Keeper_runtime_manifest.Runtime_failed;
    let passed_ids, called =
      if may_wait_in_turn ahead called.answer error
      then Passed.add runtime_id passed_ids, { called with rest = called.rest @ [called.candidate] }
      else passed_ids, called
    in
    let passed = was_passed passed_ids in
    let failed = settle walk progress ~idx called error in
    (* Stable demotion retains every declared candidate, including when all are
       observed unavailable; a rest MASC chose only orders. A candidate still
       inside the time its provider stated also stays in the walk, behind the
       ones that can be called, so a suffix can still be handed to it, but the
       walk does not call it (K1). The split is read here, after this failure
       was recorded. *)
    let callable, waiting =
      Keeper_walk_standing.split_by_stated_wait
        walk.standing
        (Keeper_walk_standing.demoted walk.standing called.rest)
    in
    let later, fresh = List.partition passed callable in
    let settled_only_here =
      match walk.attempt_continuation ~dispatch:failed.input_dispatch failed.path.error with
      | Runtime_attempt_dispatch.Next_may_dispatch -> false
      | Original_must_resolve -> true
    in
    let effect_disposition = called.answer.effect_disposition in
    let step =
      next_step
        walk
        failed
        ~is_last:(List.is_empty called.rest)
        ~passed
        ~settled_only_here
        ~left_behind:effect_disposition
        ~callable:(fresh @ later)
        ~waiting
    in
    let lane_error =
      match settled_only_here, effect_disposition with
      | true, (No_effect_observed | Effect_attempted | Observation_unavailable)
      | false, No_effect_observed -> failed.path.error
      | false, (Effect_attempted | Observation_unavailable) ->
        fenced_error
          ~runtime_id
          ~effect_disposition
          ~reject_count:(walk.pre_tool_reject_count ())
          failed.path.error
    in
    let end_here () =
      end_lane
        walk
        failed.progress
        { failed.terminal with lane_error; checked_waits = checked_waits failed.progress }
    in
    (match step with
     | Runtime_walk_laws.Ask (next, others) ->
       ask walk failed.progress ~passed_ids ~idx:(idx + 1) next others
     | Nobody_to_ask ->
       log_waiting walk ~runtime_id waiting;
       end_on_last walk ~before:progress failed waiting
     | Hand_over (next, later) ->
       (* The suffix keeps the error that the turn ends on, so a fence stays
          readable in it: [deferred_lane_opens_a_turn]. *)
       let runtime_id_of = walk.standing.runtime_id_of in
       Option.iter
         (fun { Keeper_walk_deferral.continuation = _; on_deferred } ->
            on_deferred
              { Keeper_walk_order.assignment_id = walk.lane_id
              ; failed_runtime_id = runtime_id
              ; next_runtime_id = runtime_id_of next
              ; later_runtime_ids = List.map runtime_id_of later
              ; failure = lane_error
              ; resumed = Keeper_walk_order.Not_resumed
              ; retry_pacing =
                  (if Keeper_walk_deferral.stalled_before_input failed.path
                   then Keeper_walk_order.Stalled_handoff else Follow_standing)
              ; stated_paths = waiting_paths failed.progress waiting
              })
         walk.retry_deferral;
       end_here ()
     | Resume_here ->
       (* Going on from the operation's checkpoint repeats nothing that is
          saved: only the step that failed is asked again. After an attempt that
          nobody could observe, a stalled stream that had shown text for
          example, that is still allowed. After an attempted effect it is not:
          the handler's result may not be saved. *)
       go_back walk failed.progress waiting failed.path;
       end_here ()
     | End_turn -> end_here ())
;;

(* RFC-provider-path-rest §6.1 (K1, K3). At entry a lane with no callable
   candidate waits for the earliest stated release without making a call. *)
let run walk candidates =
  match Keeper_walk_standing.split_by_stated_wait walk.standing candidates with
  | next :: others, waiting ->
    ask
      walk
      nothing_asked
      ~passed_ids:Passed.empty
      ~idx:0
      next
      (others @ List.map (fun (wait : _ Keeper_walk_standing.waiting) -> wait.candidate) waiting)
  | [], waiting ->
    let held = List.map (Keeper_walk_standing.held walk.standing) waiting in
    (match Keeper_walk_standing.first_release ~checked_waits:[] ~held with
     | Some first ->
       end_waiting walk nothing_asked ~idx:0 ~first ~held ~waiting ~probe_failure:None
     | None ->
       Error
         (Agent_core.Error.Internal
            (Printf.sprintf "runtime lane %S exhausted all candidates" walk.lane_id)))
;;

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
  Runtime.get_runtime_by_id id
  |> Option.to_result ~none:(runtime_candidate_missing_error id)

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
