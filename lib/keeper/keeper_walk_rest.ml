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
  match Keeper_walk_order.resumed_walk_ids (Keeper_walk_order.resumed_runtime_lane ?keeper_name ~spill ~now hint) with
  | head :: later -> walk_rest ~now ~head ~later
  | [] -> walk_rest ~now ~head:hint.Keeper_walk_order.next_runtime_id ~later:hint.Keeper_walk_order.later_runtime_ids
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
  match Keeper_walk_order.quota_ordered_runtime_ids ~now ~walk:Keeper_walk_owner.Every_mark_demotes starting_order with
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
  | `Missing -> Walk_head_serving { runtime_id = assignment_id }
;;

(* The earliest moment after [now] at which a rest on this assignment's walk
   ends. The walk's shown rest can move at that moment without any write. *)
let assignment_next_dated_release ~now ~spill assignment_id =
  match Keeper_walk_order.assignment_walk_order ~now ~walk:Keeper_walk_owner.Every_mark_demotes ~spill assignment_id with
  | Error Keeper_walk_order.Assignment_missing -> None
  | Ok { Keeper_walk_order.order; _ } ->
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
    | None, Some (lane : Keeper_walk_order.deferred_runtime_lane) -> lane.Keeper_walk_order.stated_paths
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
   ([deferred_lane_rest]) decides. A suffix that opens no turn of its own
   ([deferred_lane_opens_a_turn]) returns to ordinary cadence when the walk's
   head serves. Without a suffix a multi-candidate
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
    (match deferred_lane_rest ?keeper_name ~spill ~now hint with
     | Walk_head_serving { runtime_id } ->
       if Keeper_walk_order.deferred_lane_opens_a_turn hint then Some (Dispatch_now { runtime_id }) else None
     | Walk_waits_until { release_at; release_basis = _; resting_runtime_id } ->
       Some (Wait_until { release_at; waiting_on = resting_runtime_id; basis = Observed_path_rest }))
  | ( Route.Retry_after_observed
        { retry_class = (Route.Rate_limited | Route.Hard_quota _) as retry_class; retry_after }
    , None ) ->
    let walk = Keeper_walk_order.assignment_walk_order ~now ~walk:Keeper_walk_owner.Every_mark_demotes ~spill assignment_id in
    (match walk with
     | Ok { Keeper_walk_order.order = _ :: _ :: _; _ } ->
       (* The refusal names the last failed candidate, not every path in the
          lane. Other candidates may already serve again after a transient
          failure. Keep normal cadence when a fresh walk can start; only the
          walk's own observed rest can delay all of its pending inputs. *)
       observed_walk_rest ()
     | Ok { Keeper_walk_order.order = [] | [ _ ]; _ }
     | Error Keeper_walk_order.Assignment_missing ->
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
         | Ok { Keeper_walk_order.order = [id]; _ }, Some floor, Route.Rate_limited, Some hint
           when Float.compare hint 1. < 0 ->
           (match Runtime.get_runtime_by_id id with
            | Some runtime ->
              (* The latest dispatch time is measured from the instant
                 the response arrived, before any reporting delay. *)
              let noted_at = floor -. Keeper_walk_order.rate_limit_rest_sec ~retry_after in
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
