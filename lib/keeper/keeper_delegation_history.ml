type t =
  | No_receipt
  | Receipt of
      { target : string
      ; operation_id : string
      ; admission : [ `New | `Existing ]
      ; notice_turn : Ids.Turn_ref.t option
      }

let of_row row =
  match Keeper_delegate_receipt.of_ledger row with
  | None -> No_receipt
  | Some { target; operation_id; admission } ->
    let admission = match admission with New -> `New | Existing -> `Existing in
    Receipt { target; operation_id; admission; notice_turn = None }
;;

let to_json = function
  | No_receipt -> None
  | Receipt { target; operation_id; admission; notice_turn } ->
    let notice = match notice_turn with
      | None -> []
      | Some turn -> [ "completion_notice_turn_ref", Ids.Turn_ref.to_yojson turn ]
    in
    Some (`Assoc
      ([ "admission", `String (match admission with `New -> "new" | `Existing -> "existing")
       ; "target", `String target
       ; "operation_id", `String operation_id
       ] @ notice))
;;

module Ref = Ids.Turn_ref
module Traces = Map.Make (String)
module Numbers = Map.Make (Int)
module By_operation = Map.Make (struct
    type t = string * string
    let compare (peer, id) (other, second) =
      match String.compare peer other with
      | 0 -> String.compare id second
      | order -> order
    ;;
  end)

type notices = (Ref.t * Ref.t) By_operation.t

let with_notice notices ~turn = function
  | No_receipt -> No_receipt
  | Receipt { admission = `Existing; _ } as existing -> existing
  | Receipt ({ admission = `New; target; operation_id; _ } as receipt) ->
    let notice_turn =
      match By_operation.find_opt (target, operation_id) notices with
      | Some (source, notice) when Ref.equal source turn -> Some notice
      | Some _ | None -> None
    in
    Receipt { receipt with notice_turn }
;;

(* Opening a turn records the notices offered to it. An interrupted turn
   can leave the very same notice for the next admission. *)
let fold_completed_notices ~outcome ~stimuli ~init ~f =
  match (outcome : Keeper_turn_log.outcome) with
  | Completed ->
    List.fold_left (fun acc (stimulus : Keeper_turn_log.stimulus) ->
        match stimulus with
        | Delegate { keeper; operation } -> f acc ~keeper ~operation
        | Board _ | Board_routing_pending _ | Board_attention _ | Bootstrap | Tool_result _
        | Schedule _ | Connector _ | Hitl _ | Ask _ | Completion_rejected _
        | Completion_approved _ | Task_cancelled _ | Workspace_message _ | Fork _
        | Check_run _ | Patchbay_event _ -> acc)
      init stimuli
  | Errored | Cancelled | Save_failed | Stale_save | Close_missing | Process_exited
  | Rolled_over -> init
;;

let read_notices ~config ~conversation ~keeper_name requests =
  let module Finished = Keeper_turn_log_finished in
  let in_conversation turn =
    Keeper_session_record.holds_row conversation ~turn:(Some turn) ~chat_at:None
  in
  (* Seeing the same pair launched twice is ambiguous. An idempotent
     acknowledgement of an existing request is never another launch. *)
  let origins =
    List.fold_left (fun origins (source, receipt) ->
      match receipt with
      | Receipt { admission = `New; target; operation_id; _ } when in_conversation source ->
        By_operation.update (target, operation_id)
          (function None -> Some (Some source) | Some _ -> Some None) origins
      | Receipt _ | No_receipt -> origins)
      By_operation.empty requests
    |> By_operation.filter_map (fun _ source -> source)
  in
  let turns =
    By_operation.fold (fun key source traces ->
        let add numbers =
          Some (Numbers.update (Ref.absolute_turn source)
                  (fun keys -> Some (key :: Option.value keys ~default:[]))
                  (Option.value numbers ~default:Numbers.empty))
        in
        Traces.update (Ref.trace_id source) add traces)
      origins Traces.empty
  in
  let observe turn seen ~keeper ~operation =
    let key = keeper, operation in
    if By_operation.mem key origins then By_operation.add key turn seen else seen
  in
  (* Reading back to the real launch excludes any earlier reuse of the id.
     Resolve the launch before admitting stimuli from its own turn. *)
  let visit ((left, seen, confirmed) as acc) ~turn_ref ~stimuli ~outcome =
    match outcome with
    | None -> Private_jsonl_scan.Continue acc
    | Some outcome ->
      (* Older numbers of this trace cannot fill a gap we passed. A
         missing trace may still require a read back to the last reset
         or the beginning of the log. *)
      let trace = Ref.trace_id turn_ref in
      let left, here =
        match Traces.find_opt trace left with
        | None -> left, None
        | Some numbers ->
          let earlier, here, _ = Numbers.split (Ref.absolute_turn turn_ref) numbers in
          let left = if Numbers.is_empty earlier then Traces.remove trace left
            else Traces.add trace earlier left in
          left, here
      in
      let confirmed =
        match here with
        | None -> confirmed
        | Some keys ->
          List.fold_left (fun answers key ->
              match By_operation.find_opt key seen with
              | Some notice -> By_operation.add key (turn_ref, notice) answers
              | None -> answers)
            confirmed keys
      in
      if Traces.is_empty left then Private_jsonl_scan.Stop (left, seen, confirmed)
      else
        let seen =
          if in_conversation turn_ref
          then fold_completed_notices ~outcome ~stimuli ~init:seen ~f:(observe turn_ref)
          else seen
        in
        Private_jsonl_scan.Continue (left, seen, confirmed)
  in
  if Traces.is_empty turns then By_operation.empty
  else
    let path = Finished.path ~config ~keeper_name in
    let (_, _, confirmed), error =
      Finished.fold_recent_admissions ~path ~keeper_name
        ~init:(turns, By_operation.empty, By_operation.empty) ~f:visit
    in
    match error with
    | None -> confirmed
    | Some detail ->
      Log.Keeper.warn ~keeper_name "delegation notices unavailable: %s" detail;
      By_operation.empty
;;
