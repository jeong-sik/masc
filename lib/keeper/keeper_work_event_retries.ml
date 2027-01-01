module Queue = Keeper_event_queue
module Turn = Keeper_turn_log_finished

module Key = struct
  type t =
    | Patchbay of string
    | Delegation of { operation : string; keeper : string }

  let compare = Stdlib.compare
end
module History = Map.Make (Key)
module Events = Set.Make (Key)

type attempt = { number : int; outcome : Keeper_turn_log.outcome option }
type evidence = { attempts : attempt list; read_incomplete : bool }
type t = evidence History.t

let empty = History.empty
let for_post history ~post_id = History.find_opt (Key.Patchbay post_id) history

(* A queue post id names the operation alone. The turn log records its
   target as well. A different Keeper's answer must not inherit this one. *)
let delegation (answer : Queue.delegate_completion) =
  Key.Delegation { operation = answer.dc_operation_id; keeper = answer.dc_keeper }
;;

let for_delegate history answer = History.find_opt (delegation answer) history

let request events (stimulus : Queue.stimulus) =
  match stimulus.payload with
  | Patchbay_event event when String.equal stimulus.post_id (Queue.patchbay_event_post_id event) ->
    Events.add (Key.Patchbay stimulus.post_id) events
  | Delegate_completed answer
    when String.equal stimulus.post_id (Queue.delegate_completion_post_id answer)
         && String.trim answer.dc_operation_id <> "" && String.trim answer.dc_keeper <> "" ->
    Events.add (delegation answer) events
  | Delegate_completed _ | Patchbay_event _ | Board_signal _ | Board_routing_pending _
  | Board_attention _ | Bootstrap | Tool_result_ready _ | Schedule_due _ | Connector_attention _
  | Hitl_resolved _ | Ask_answered _ | Completion_authority_rejected _ | Task_cancelled _
  | Workspace_message _ | Fork_completed _ | Check_run_finished _ | Task_outcome _ -> events
;;

let matching requested events (stimulus : Keeper_turn_log.stimulus) =
  let include_if_requested key =
    if Events.mem key requested then Events.add key events else events
  in
  match stimulus with
  | Patchbay_event { event } ->
    include_if_requested (Key.Patchbay (Queue.patchbay_post_id ~event_id:event))
  | Delegate { operation; keeper } -> include_if_requested (Key.Delegation { operation; keeper })
  | Board _ | Board_routing_pending _ | Board_attention _ | Bootstrap | Tool_result _
  | Schedule _ | Connector _ | Hitl _ | Ask _ | Completion_rejected _ | Completion_approved _
  | Task_cancelled _ | Workspace_message _ | Fork _ | Check_run _ -> events
;;

let read ~keepers_dir ~keeper_name ~current_turn ~max_turns stimuli =
  let requested = List.fold_left request Events.empty stimuli in
  if max_turns <= 0 || Events.is_empty requested then empty
  else
    let trace = Ids.Turn_ref.trace_id current_turn in
    let visit ((left, seen) as state) ~turn_ref ~stimuli ~outcome =
      if not (String.equal trace (Ids.Turn_ref.trace_id turn_ref))
      then Private_jsonl_scan.Stop state
      else if Ids.Turn_ref.equal turn_ref current_turn
      then Private_jsonl_scan.Continue state
      else
        let matched = List.fold_left (matching requested) Events.empty stimuli in
        let attempt = { number = Ids.Turn_ref.absolute_turn turn_ref; outcome } in
        let record event =
          History.update event
            (fun attempts -> Some (attempt :: Option.value ~default:[] attempts))
        in
        let next = left - 1, Events.fold record matched seen in
        if left = 1 then Private_jsonl_scan.Stop next
        else Private_jsonl_scan.Continue next
    in
    let path = Keeper_turn_log_store.path_for_keepers_dir ~keepers_dir ~keeper_id:keeper_name in
    let (_, seen), problem =
      Turn.fold_recent_admissions ~path ~keeper_name ~init:(max_turns, History.empty) ~f:visit
    in
    let read_incomplete = Option.is_some problem in
    Events.fold
      (fun key history ->
        match History.find_opt key seen with
        | None when not read_incomplete -> history
        | attempts ->
            let attempts = Option.value ~default:[] attempts in
            let read_incomplete = read_incomplete || List.exists (fun a -> Option.is_none a.outcome) attempts in
            History.add key { attempts; read_incomplete } history)
      requested empty
;;
