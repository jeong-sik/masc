module Log_turn = Keeper_turn_log_finished
module Passage = Patchbay_passage
module Rows = Passage.Row_map
module By_name = Map.Make (String)
module Events = Set.Make (String)

type attempt = {
  turn_ref : Ids.Turn_ref.t;
  opened_at : float;
  closed_at : float;
  outcome : Keeper_turn_log.outcome;
}

type t =
  | Unobserved
  | Unreadable
  | Running of float
  | Finished of attempt

type boundary = Log_start | Window_limit | Read_error

type history = { attempts : attempt list; boundary : boundary; current : t }

let current = function None -> Unobserved | Some history -> history.current

let event_of : Keeper_turn_log.stimulus -> string option = function
  | Patchbay_event { event } -> Some event
  | Schedule { occurrence; schedule = _ } ->
      Some (Patchbay_producer.schedule_tick_event_id ~occurrence_id:occurrence)
  | Board _ | Board_routing_pending _ | Board_attention _ | Bootstrap | Tool_result _
  | Connector _ | Hitl _ | Ask _ | Completion_rejected _ | Completion_approved _
  | Task_cancelled _ | Workspace_message _ | Delegate _ | Fork _
  | Check_run _ -> None

(* Scan once per recipient, never once per cable line. A failed turn can
   leave the event in the queue for a later turn. Use the append order,
   since the wall clock can move backwards. *)
let read ~config ~pending keeper_name events answers =
  let path = Log_turn.path ~config ~keeper_name in
  let visit (left, found) (turn : Log_turn.t) =
    let took set stimulus =
      match event_of stimulus with
      | Some event when Events.mem event events -> Events.add event set
      | Some _ | None -> set
    in
    let record event rows =
      let attempt = {
        turn_ref = turn.turn_ref; opened_at = turn.opened_at;
        closed_at = turn.closed_at; outcome = turn.outcome;
      } in
      Rows.update (keeper_name, event)
        (fun previous -> Some (attempt :: Option.value ~default:[] previous)) rows
    in
    let matches = List.fold_left took Events.empty turn.stimuli in
    let next = left - 1, Events.fold record matches found in
    if left = 1 then Private_jsonl_scan.Stop next
    else Private_jsonl_scan.Continue next
  in
  let (left, found), problem =
    Log_turn.fold ~path ~keeper_name ~init:(Log_turn.page_size, Rows.empty) ~f:visit
  in
  let boundary =
    match problem with
    | Some _ -> Read_error
    | None -> if left = 0 then Window_limit else Log_start
  in
  let observe event rows =
    let key = keeper_name, event in
    let attempts = Option.value ~default:[] (Rows.find_opt key found) in
    let current =
      match Rows.find_opt key pending with
      | Some (Some at) -> Running at
      | Some None -> Unobserved
      | None ->
          (match List.rev attempts, boundary with
           | latest :: _, _ -> Finished latest
           | [], Read_error -> Unreadable
           | [], (Log_start | Window_limit) -> Unobserved)
    in
    Rows.add key { current; attempts; boundary } rows
  in
  Events.fold observe events answers

let for_lines ~config ~reads_keeper ~pending lines =
  let add asked line =
    match Passage.delivered_row line with
    | None -> asked
    | Some (name, event) ->
        (* Historical recipient names are untrusted path segments. *)
        if not (Keeper_config.validate_name name && reads_keeper name) then asked
        else
          let add_event current = Some (Events.add event (Option.value ~default:Events.empty current)) in
          By_name.update name add_event asked
  in
  let asked = List.fold_left add By_name.empty lines in
  let observations = By_name.fold (read ~config ~pending) asked Rows.empty in
  fun line -> Option.bind (Passage.delivered_row line) (fun key -> Rows.find_opt key observations)
