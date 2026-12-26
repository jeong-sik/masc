module Log_turn = Keeper_turn_log_finished
module Passage = Patchbay_passage
module Rows = Passage.Row_map
module By_name = Map.Make (String)
module Events = Set.Make (String)

type t =
  | Unobserved
  | Unreadable
  | Running of float
  | Finished of {
      turn_ref : Ids.Turn_ref.t;
      opened_at : float;
      closed_at : float;
      outcome : Keeper_turn_log.outcome;
    }

let event_of : Keeper_turn_log.stimulus -> string option = function
  | Patchbay_event { event } -> Some event
  | Schedule { occurrence; schedule = _ } ->
      Some (Patchbay_producer.schedule_tick_event_id ~occurrence_id:occurrence)
  | Board _ | Board_routing_pending _ | Board_attention _ | Bootstrap | Tool_result _
  | Connector _ | Hitl _ | Ask _ | Completion_rejected _ | Completion_approved _
  | Task_cancelled _ | Workspace_message _ | Delegate _ | Composition _ | Fork _
  | Check_run _ -> None

let row (line : Passage.t) =
  match line.receiver, line.outcome with
  | Passage.Keeper { name; wake = _ }, Passage.Delivered _ -> Some (name, line.envelope.event_id)
  | Keeper _, (Already_held _ | Refused _ | Not_delivered _)
  | (Addon_refresh _ | Addon_act _ | Fusion _ | Walk _ | Connector_turn _ | Connector_reply _
     | Tool_run _ | Cable_end _), _ -> None

(* One reverse scan per authorized recipient. Take the newest exact match
   for each event. A single turn may have taken several differently named
   events. The opening row holds the stimuli, the closing row the outcome. *)
let read ~config keeper_name events answers =
  let path = Log_turn.path ~config ~keeper_name in
  let visit acc (turn : Log_turn.t) =
    let take ((wanted, answers) as state) stimulus =
      match event_of stimulus with
      | Some event when Events.mem event wanted ->
          let result = Finished {
            turn_ref = turn.turn_ref; opened_at = turn.opened_at;
            closed_at = turn.closed_at; outcome = turn.outcome;
          } in
          Events.remove event wanted, Rows.add (keeper_name, event) result answers
      | Some _ | None -> state
    in
    let ((remaining, _) as state) = List.fold_left take acc turn.stimuli in
    if Events.is_empty remaining then Private_jsonl_scan.Stop state
    else Private_jsonl_scan.Continue state
  in
  match Log_turn.fold ~path ~keeper_name ~init:(events, answers) ~f:visit with
  | (_, found), None -> found
  | (remaining, found), Some _ ->
      Events.fold (fun event acc -> Rows.add (keeper_name, event) Unreadable acc) remaining found

let for_lines ~config ~reads_keeper ~pending lines =
  let add ((asked, active) as state) line =
    match row line with
    | None -> state
    | Some ((name, event) as key) ->
        (* Check before opening the log, and before exposing even a running
           turn. Names from historical rows are not trusted path segments. *)
        if not (reads_keeper name && Keeper_config.validate_name name) then state
        else match Rows.find_opt key pending with
          | Some (Some at) -> asked, Rows.add key (Running at) active
          | Some None -> state
          | None ->
              let add_event current = Some (Events.add event (Option.value ~default:Events.empty current)) in
              By_name.update name add_event asked, active
  in
  let asked, active = List.fold_left add (By_name.empty, Rows.empty) lines in
  let observations = By_name.fold (read ~config) asked active in
  fun line ->
    match row line with
    | None -> Unobserved
    | Some key -> Option.value ~default:Unobserved (Rows.find_opt key observations)
