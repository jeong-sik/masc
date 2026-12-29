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

type boundary = Log_start | Window_limit | Read_error
type running = { running_ref : Ids.Turn_ref.t; started_at : float }
type history = { attempts : attempt list; boundary : boundary; active : running option }

type selection = Skip | Latest | For_event of Agent_core_sha256.t
type latest = Unobserved | Unreadable | Running of running | Finished of attempt
type observation = { latest : latest; history : history option }

let summary latest = { latest; history = None }

type source = Cable | Decision

(* The two identifier spaces can contain the same string. Classify each
   stimulus once so a new kind must choose which lookup, if any, can use it. *)
let id_of source (stimulus : Keeper_turn_log.stimulus) =
  let take kind id = if source = kind then Some id else None in
  match stimulus with
  | Patchbay_event { event } -> take Cable event
  (* A Slack owner mention follows the connector intake. Its passage
     carries the same event id as the attention the Keeper took. *)
  | Connector { attention } -> take Cable attention
  | Schedule { occurrence; schedule = _ } ->
      take Cable (Patchbay_producer.schedule_tick_event_id ~occurrence_id:occurrence)
  | Hitl { approval } -> take Decision approval
  | Board _ | Board_routing_pending _ | Board_attention _ | Bootstrap | Tool_result _
  | Ask _ | Completion_rejected _ | Completion_approved _
  | Task_cancelled _ | Workspace_message _ | Delegate _ | Fork _
  | Check_run _ -> None

(* Scan once per recipient, never once per cable line. A failed turn can
   leave the event in the queue for a later turn. Use the append order,
   since the wall clock can move backwards. *)
let read ~config ~source ~pending ~include_history keeper_name events answers =
  let path = Log_turn.path ~config ~keeper_name in
  let visit (left, wanted, seen) (turn : Log_turn.t) =
    let took matches stimulus =
      match id_of source stimulus with
      | Some event when Events.mem event wanted -> Events.add event matches
      | Some _ | None -> matches
    in
    let matches = List.fold_left took Events.empty turn.stimuli in
    let record event =
      let attempt =
        { turn_ref = turn.turn_ref; opened_at = turn.opened_at;
          closed_at = turn.closed_at; outcome = turn.outcome }
      in
      Rows.update (keeper_name, event)
        (fun attempts -> Some (attempt :: Option.value ~default:[] attempts))
    in
    let remaining = if include_history then wanted else Events.diff wanted matches in
    let next = left - 1, remaining, Events.fold record matches seen in
    if left = 1 || Events.is_empty remaining then Private_jsonl_scan.Stop next
    else Private_jsonl_scan.Continue next
  in
  let (left, _, seen), problem =
    Log_turn.fold ~path ~keeper_name ~init:(Log_turn.page_size, events, Rows.empty) ~f:visit
  in
  let boundary =
    match problem with
    | Some _ -> Read_error
    | None -> if left = 0 then Window_limit else Log_start
  in
  let observe event rows =
    let key = keeper_name, event in
    let attempts = Option.value ~default:[] (Rows.find_opt key seen) in
    let last =
      match List.rev attempts, boundary with
      | attempt :: _, _ -> Finished attempt
      | [], Read_error -> Unreadable
      | [], (Log_start | Window_limit) -> Unobserved
    in
    let latest =
      match Rows.find_opt key pending with
      | Some (Some running) ->
          (* The log can close a turn before the registry clears it.
             A retry at the same time still has its own reference. *)
          if List.exists (fun a -> Ids.Turn_ref.equal a.turn_ref running.running_ref) attempts
          then last
          else Running running
      | Some None -> Unobserved
      | None -> last
    in
    let active =
      match latest with Running turn -> Some turn | Finished _ | Unreadable | Unobserved -> None
    in
    let history = if include_history then Some { attempts; boundary; active } else None in
    Rows.add key { latest; history } rows
  in
  Events.fold observe events answers

let for_lines ~selection ~config ~reads_keeper ~pending lines =
  let include_history, selected =
    match selection with
    | Skip -> false, Fun.const false
    | Latest -> false, Fun.const true
    | For_event digest ->
        let requested = Agent_core_sha256.to_hex digest in
        true, (fun event -> String.equal requested (Agent_core_sha256.hex event))
  in
  let add ((asked, active) as state) line =
    match Passage.delivered_row line with
    | None -> state
    | Some ((name, event) as key) ->
        if not (selected event && Keeper_config.validate_name name && reads_keeper name) then state
        else match Rows.find_opt key pending with
          | Some (Some running) when not include_history ->
              asked, Rows.add key (summary (Running running)) active
          | Some None when not include_history -> state
          | Some _ | None ->
              let add_event prior = Some (Events.add event (Option.value ~default:Events.empty prior)) in
              By_name.update name add_event asked, active
  in
  let asked, active = List.fold_left add (By_name.empty, Rows.empty) lines in
  let observations = By_name.fold (read ~config ~source:Cable ~pending ~include_history) asked active in
  fun line ->
    match Passage.delivered_row line with
    | None -> summary Unobserved
    | Some key -> Option.value ~default:(summary Unobserved) (Rows.find_opt key observations)

let for_approvals ~config ~reads_keeper ~keeper_name ~approval_ids =
  let requested = Events.of_list approval_ids in
  if Events.is_empty requested || not (Keeper_config.validate_name keeper_name && reads_keeper keeper_name)
  then Fun.const None
  else
    let observations =
      read ~config ~source:Decision ~pending:Rows.empty ~include_history:true keeper_name requested Rows.empty
    in
    fun approval ->
      Option.bind (Rows.find_opt (keeper_name, approval) observations) (fun row -> row.history)
