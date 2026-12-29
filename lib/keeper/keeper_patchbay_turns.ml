module Log_turn = Keeper_turn_log_finished
module Passage = Patchbay_passage
module Rows = Passage.Row_map

type attempt = {
  turn_ref : Ids.Turn_ref.t;
  opened_at : float;
  closed_at : float;
  outcome : Keeper_turn_log.outcome;
}

type boundary = Log_start | Window_limit | Read_error
type running = { running_ref : Ids.Turn_ref.t; started_at : float }
type history = { attempts : attempt list; boundary : boundary; running_since : float option }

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
let read ~config ~pending ((keeper_name, event) as key) =
  let path = Log_turn.path ~config ~keeper_name in
  let took stimulus = Option.exists (String.equal event) (event_of stimulus) in
  let visit (left, attempts) (turn : Log_turn.t) =
    let attempts =
      if List.exists took turn.stimuli then
        { turn_ref = turn.turn_ref; opened_at = turn.opened_at;
          closed_at = turn.closed_at; outcome = turn.outcome } :: attempts
      else attempts
    in
    let next = left - 1, attempts in
    if left = 1 then Private_jsonl_scan.Stop next
    else Private_jsonl_scan.Continue next
  in
  let (left, attempts), problem =
    Log_turn.fold ~path ~keeper_name ~init:(Log_turn.page_size, []) ~f:visit
  in
  let boundary =
    match problem with
    | Some _ -> Read_error
    | None -> if left = 0 then Window_limit else Log_start
  in
  let running_since =
    match Rows.find_opt key pending with
    | Some (Some running) ->
        (* A retry can start at the same wall time. Compare the full turn id. *)
        if List.exists (fun attempt -> Ids.Turn_ref.equal attempt.turn_ref running.running_ref) attempts
        then None
        else Some running.started_at
    | Some None | None -> None
  in
  { attempts; boundary; running_since }

let for_lines ~history_for ~config ~reads_keeper ~pending lines =
  match history_for with
  | None -> Fun.const None
  | Some digest ->
      let requested = Agent_core_sha256.to_hex digest in
      let add found line =
        match Passage.delivered_row line with
        | Some ((name, event) as key)
          when String.equal requested (Agent_core_sha256.hex event)
               && not (Rows.mem key found)
               && Keeper_config.validate_name name && reads_keeper name ->
            Rows.add key (read ~config ~pending key) found
        | None | Some _ -> found
      in
      let found = List.fold_left add Rows.empty lines in
      fun line -> Option.bind (Passage.delivered_row line) (fun key -> Rows.find_opt key found)
