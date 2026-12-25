open Result.Syntax

type t =
  { in_order : Keeper_lane_walk.runtime_attempt_candidate list
  ; walk : Runtime_lane.walk option
  ; member_of : string -> Keeper_walk_order.resumed_member
  ; image_reroute : string option
  }

let spare_entry t ~attempted runtime_id =
  match t.walk with
  | Some walk when List.mem runtime_id walk.spare ->
    Some
      (if List.exists (Runtime_lane.is_own walk) attempted
       then Keeper_lane_walk.Own_candidates_did_not_answer
       else Keeper_lane_walk.Own_candidates_behind)
  | Some _ | None -> None
;;

type order =
  { walk : Runtime_lane.walk option
  ; ids : string list
  }

let lane_walk walk_owner lane =
  Runtime.lane_walk
    ?keeper_name:(Keeper_walk_owner.keeper_name_of_walk_owner walk_owner)
    ~spill:(Keeper_walk_owner.spill_of_walk_owner walk_owner)
    lane
;;

let assigned_walk walk_owner assignment_id =
  match Runtime.resolve_assignment assignment_id with
  | `Lane lane -> Some (lane_walk walk_owner lane)
  | `Missing -> None
;;

(* Ordering only: a candidate that rests is still called when the lane has
   nothing else (RFC-0370 §3.3), and a rest is never remembered as a
   preference. The walk itself waits for a time the provider stated
   ([Keeper_lane_walk.attempt_runtime_candidates], K1). *)
let rested_last ~now walk_owner walk =
  Keeper_walk_order.quota_ordered_runtime_ids
    ~now
    ~walk:(Keeper_walk_owner.fresh_walk_of walk_owner)
    (Runtime_lane.walk_ids walk)
;;

let fresh_order ~now walk_owner ~model_choice runtime_id =
  match Runtime.resolve_assignment runtime_id with
  | `Missing -> Ok { walk = None; ids = [] }
  | `Lane lane ->
    let+ lane =
      Keeper_model_choice.for_request
        ~keeper_name:(Keeper_walk_owner.keeper_name_of_walk_owner walk_owner)
        model_choice
        lane
    in
    let walk = lane_walk walk_owner lane in
    { walk = Some walk; ids = rested_last ~now walk_owner walk }
;;

let native_order ~now walk_owner ~native_runtime runtime_id =
  let walk = assigned_walk walk_owner runtime_id in
  let others =
    Option.fold walk ~none:[] ~some:(rested_last ~now walk_owner)
    |> List.filter (fun id -> not (String.equal id native_runtime))
  in
  { walk; ids = native_runtime :: others }
;;

let order_of
      ~now
      ~walk_owner
      ~(output_contract : Keeper_attempt_admission.output_contract)
      ~native_runtime
      ~(resumed : Keeper_walk_order.deferred_runtime_lane option)
      ~model_choice
      runtime_id
  =
  match native_runtime, output_contract, resumed with
  | Some native_runtime, (Provider_default | Tool_verdict), (Some _ | None) ->
    Ok (native_order ~now walk_owner ~native_runtime runtime_id)
  | None, Tool_verdict, (Some _ | None) -> Ok { walk = None; ids = [ runtime_id ] }
  | None, Provider_default, Some hint ->
    (* It was put in order before the turn's request was shaped for its head.
       Ordering it again by the clock could send that request to another. *)
    Ok
      { walk = assigned_walk walk_owner hint.assignment_id
      ; ids = Keeper_walk_order.resumed_walk_ids hint
      }
  | None, Provider_default, None -> fresh_order ~now walk_owner ~model_choice runtime_id
;;

(* A spare candidate cannot take the client's session, and its own refusal
   would replace the failure of the one client that can. *)
let only_continuation ~continuation_runtime_id order =
  match continuation_runtime_id with
  | None -> Ok order
  | Some id when List.mem id order.ids -> Ok { order with ids = [ id ] }
  | Some _ ->
    Error
      (Keeper_official_client_session_refusal.core_error
         Keeper_official_client_session_refusal.Continuation_on_other_runtime)
;;

let not_found runtime_id =
  Agent_core.Error.Internal
    (Printf.sprintf
       "requested runtime or lane %S not found among configured runtimes"
       runtime_id)
;;

(* A reload between turns can remove a runtime the walk still names. The walk
   goes past it, and only when none is left does the turn fail, with the error
   of its head. *)
let first_and_later ~on_head_gone ~none = function
  | [] -> Error none
  | Ok first :: later -> Ok (first, List.filter_map Result.to_option later)
  | Error missing :: later ->
    on_head_gone ();
    (match List.filter_map Result.to_option later with
     | first :: later -> Ok (first, later)
     | [] -> Error missing)
;;

(* The candidates that read the turn's images go first, and the walk says why
   when that is not its head. While an own candidate stands ahead of the spare
   ones, a spare one does not go first. A candidate that reads no images is
   still called after them: each attempt fits the input to its own runtime
   ([Keeper_turn_media.admit]). *)
let image_readers_first
      ~now
      ~keeper_name
      ~walk_owner
      ~checkpoint_messages
      ~initial_messages
      ~goal_blocks
      ~assignment_id
      ~order
      (first_candidate : Runtime_instance.t)
      remaining_runtimes
  =
  let may_lead (runtime : Runtime_instance.t) =
    match order.walk with
    | Some walk -> Runtime_lane.may_lead_media_walk walk ~ordered:order.ids runtime.id
    | None -> true
  in
  let candidates =
    Keeper_modality_reroute.modality_reroute_candidates
      ~now
      ~walk:(Keeper_walk_owner.fresh_walk_of walk_owner)
      ~first_candidate
      ~remaining_runtimes
    |> List.filter may_lead
  in
  let decision =
    Keeper_modality_reroute.lane_modality_reroute_decision
      ~checkpoint_messages
      ~initial_messages
      ~goal_blocks
      ~first_candidate
      ~candidates
  in
  Keeper_modality_reroute.log_modality_reroute
    ~keeper_name
    ~assignment_id
    ~first_candidate_id:first_candidate.id
    decision;
  let media_walk =
    Runtime_agent.media_walk ~candidates ~checkpoint_messages ~initial_messages goal_blocks
  in
  ( Keeper_modality_reroute.attempt_runtimes_for_turn
      ~media_walk
      ~lane:(first_candidate :: remaining_runtimes)
  , match decision with
    | Runtime_agent.Reroute { reason; target = _ } -> Some reason
    | Runtime_agent.No_reroute_needed | Runtime_agent.No_capable_runtime _ -> None )
;;

let choose
      ~keeper_name
      ~walk_owner
      ~(output_contract : Keeper_attempt_admission.output_contract)
      ~native_runtime
      ~continuation_runtime_id
      ~resumed
      ~consume_resumed
      ~model_choice
      ~checkpoint_messages
      ~initial_messages
      ~goal_blocks
      runtime_id
  =
  (* NDT-OK: a rest is a stored time compared with the wall clock. One reading
     orders the whole walk. *)
  let now = Unix.gettimeofday () in
  let* order =
    order_of ~now ~walk_owner ~output_contract ~native_runtime ~resumed ~model_choice runtime_id
  in
  let* order =
    only_continuation ~continuation_runtime_id order
    |> Result.map_error (fun refused ->
      consume_resumed ();
      refused)
  in
  let present = List.map Keeper_lane_walk.resolve_runtime_candidate order.ids in
  let* first_candidate, remaining_runtimes =
    first_and_later present ~on_head_gone:consume_resumed ~none:(not_found runtime_id)
  in
  let untried (_ : string) = Keeper_walk_order.Untried in
  match resumed with
  | Some hint ->
    (* A runtime that is gone keeps its place, so that the walk can report it. *)
    let candidate id = function
      | Ok runtime -> Keeper_lane_walk.Resolved_runtime runtime
      | Error (_ : Agent_core.Error.t) -> Keeper_lane_walk.Missing_runtime id
    in
    Ok
      { in_order = List.map2 candidate order.ids present
      ; walk = order.walk
      ; member_of =
          (if Option.is_none native_runtime
           then Keeper_walk_order.resumed_member hint
           else untried)
      ; image_reroute = None
      }
  | None ->
    let runtimes, image_reroute =
      match native_runtime, output_contract with
      | None, Provider_default ->
        image_readers_first
          ~now
          ~keeper_name
          ~walk_owner
          ~checkpoint_messages
          ~initial_messages
          ~goal_blocks
          ~assignment_id:runtime_id
          ~order
          first_candidate
          remaining_runtimes
      | Some _, (Provider_default | Tool_verdict) | None, Tool_verdict ->
        ( Keeper_modality_reroute.dedupe_runtimes_preserve_order
            (first_candidate :: remaining_runtimes)
        , None )
    in
    Ok
      { in_order =
          List.map (fun runtime -> Keeper_lane_walk.Resolved_runtime runtime) runtimes
      ; walk = order.walk
      ; member_of = untried
      ; image_reroute
      }
;;
