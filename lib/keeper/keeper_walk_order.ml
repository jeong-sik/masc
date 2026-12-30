open Keeper_internal_error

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

type retry_pacing =
  | Follow_standing
  | Stall_before_retry
  | Stalled_handoff

type deferred_runtime_lane =
  { assignment_id : string
  ; failed_runtime_id : string
  ; next_runtime_id : string
  ; later_runtime_ids : string list
  ; failure : Agent_core.Error.t
  ; resumed : resumed_order
  ; retry_pacing : retry_pacing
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

(* Whether the suffix is itself a reason for the next turn. It is when nothing of
   the turn that recorded it could happen twice: that turn's input is then
   unfinished. A fence says that something could. Its suffix only says with whom
   the next turn starts, and that turn needs a reason of its own. *)
let deferred_lane_opens_a_turn (hint : deferred_runtime_lane) =
  match classify_masc_internal_error hint.failure with
  | Some
      ( Provider_attempt_effect_fenced { effect_disposition; _ }
      | Tool_correction_lost { effect_disposition; _ } ) ->
    Runtime_walk_laws.nothing_to_repeat effect_disposition
  | Some
      ( Accept_rejected _
      | Internal_unhandled_exception _
      | Internal_bridge_exception _
      | Incomplete_tool_transcript _
      | Terminal_effect_failed _
      | Host_stopped_turn _
      | Runtime_connection_closed _
      | Receipt_persistence_failed _
      | Gate_replay_repair_required _
      | Provider_paths_waiting _ )
  | None -> true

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
   them, so the walk still reaches it. [resumed_runtime_lane] then reads their
   rests: the runtime that failed leads only when every other candidate rests
   or has just failed. An assignment that resolves to no lane adds nothing to
   the hint. A Gate can keep a hint across a spare edit. Keep the recorded
   suffix intact, but only let it order candidates the operator Keeper's
   walk still admits, even when a removed spare is still a live binding. *)
let resumed_walk_order ?keeper_name ~spill hint =
  let saved = deferred_runtime_ids hint in
  let candidates =
    match Runtime.resolve_assignment hint.assignment_id with
    | `Missing -> saved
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
  let order =
    quota_ordered_runtime_ids ~now ~walk:Keeper_walk_owner.Every_mark_demotes
      (resumed_walk_order ?keeper_name ~spill hint)
  in
  (* A failed count demotes its path. A sibling checked later can then
     appear first, even though the check itself supplied a release date.
     Keep that evidence when looking for a genuinely callable alternative. *)
  let order = match hint.retry_pacing, hint.stated_paths with
    | (Stall_before_retry | Stalled_handoff), (_ :: _ as waits) ->
      let held runtime_id =
        List.exists (Runtime_candidate_standing.holds_runtime ~now ~runtime_id) waits
      in
      let waiting, ready = List.partition held order in
      ready @ waiting
    | Follow_standing, _ | (Stall_before_retry | Stalled_handoff), [] -> order
  in
  match order with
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

let assignment_refusal_to_string = function
  | Assignment_missing -> "the assignment names neither an order nor a person's runtime"
;;

let ordered_visits ~now ~walk ~spill lane =
  let keeper_name = Keeper_walk_owner.keeper_name_of_walk_start walk in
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
  | `Missing -> Error Assignment_missing
;;

let first_request_head ~now ~walk ~spill ~model_choice assignment_id =
  match Runtime.resolve_assignment assignment_id with
  | `Missing -> None
  | `Lane lane ->
    let keeper_name = Keeper_walk_owner.keeper_name_of_walk_start walk in
    match Keeper_model_choice.for_request ~keeper_name model_choice lane with
    | Error _ -> None
    | Ok lane ->
      match ordered_visits ~now ~walk ~spill lane with
      | [] -> None
      | head :: _ -> Some head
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
  ; retry_pacing = Follow_standing
  ; stated_paths = []
  }
;;
