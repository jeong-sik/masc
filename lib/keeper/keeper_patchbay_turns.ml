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
type wait_coverage = Reached_delivery | Earlier_needed | Clock_conflict | Not_measured
type running = { running_ref : Ids.Turn_ref.t; started_at : float }
type wake_source = Direct_request | Cadence | Queued_input
type observed_turn = { run : running; wake_source : wake_source; pending_tools : int }
type queue_state = Waiting of observed_turn option | Receiving of observed_turn
type queue_sample = { observed_at : float; state : queue_state }

let current sample =
  match sample.state with Waiting turn -> turn | Receiving turn -> Some turn

let receiving sample =
  match sample.state with Waiting _ -> None | Receiving turn -> Some turn.run

type activity =
  | Scheduled | Tool_result | Approval | Connector | Patchbay | Collaboration
  | Board | Task | Other | No_stimulus | Mixed
[@@deriving enumerate]

type overlap = { turn : attempt; activity : activity }

type selection =
  | Skip
  | Latest
  | For_event of Agent_core_sha256.t
  | Earlier of { event : Agent_core_sha256.t; keeper : string; before : string }

type history = {
  attempts : attempt list;
  boundary : boundary;
  wait_coverage : wait_coverage;
  before : string option;
  overlaps : overlap list;
  sample : queue_sample option;
  active : running option;
}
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

let activity_of (stimulus : Keeper_turn_log.stimulus) : activity =
  match stimulus with
  | Schedule _ -> Scheduled
  | Tool_result _ -> Tool_result
  | Hitl _ -> Approval
  | Connector _ -> Connector
  | Patchbay_event _ -> Patchbay
  | Workspace_message _ | Delegate _ | Fork _ -> Collaboration
  | Board _ | Board_routing_pending _ | Board_attention _ -> Board
  | Completion_rejected _ | Completion_approved _ | Task_cancelled _ -> Task
  | Bootstrap | Ask _ | Check_run _ -> Other

let activity = function
  | [] -> No_stimulus
  | stimulus :: rest ->
      let first = activity_of stimulus in
      if List.for_all (fun s -> activity_of s = first) rest then first else Mixed

let attempt_of (turn : Log_turn.t) =
  { turn_ref = turn.turn_ref; opened_at = turn.opened_at;
    closed_at = turn.closed_at; outcome = turn.outcome }

let last_start attempts active =
  match active, List.rev attempts with
  | Some turn, _ -> Some turn.started_at
  | None, last :: _ -> Some last.opened_at
  | None, [] -> None

(* Only an event lookup needs other work in the same interval. No task,
   message, stimulus id or argument from that work is projected. *)
let overlapping ~event ~received ~until turns =
  match received with
  | Some since ->
      List.filter_map (fun (turn : Log_turn.t) ->
        if Option.fold ~none:true ~some:(fun stop -> turn.opened_at < stop && stop > since) until
           && turn.closed_at > since
           && turn.closed_at > turn.opened_at
           && not (List.exists (fun s -> id_of Cable s = Some event) turn.stimuli)
        then Some { turn = attempt_of turn; activity = activity turn.stimuli }
        else None) turns
  | None -> []

(* A gap at delivery produces no overlap. The oldest scanned opening
   still tells us whether we reached delivery. Check the original log
   order before filtering out non-positive spans, including the join to
   the next page. An unrelated clock change outside the wait is harmless. *)
let wait_coverage ~boundary ~received ~until ~preceding ~following_start turns =
  match boundary, received with
  | Read_error, _ | _, None -> Not_measured
  | (Log_start | Window_limit), Some since ->
      let reversed later earlier =
        later > earlier && later >= since
        && Option.fold ~none:true ~some:(fun stop -> earlier <= stop) until
      in
      let rec conflict = function
        | [] -> false
        | (turn : Log_turn.t) :: rest ->
            let next =
              match rest with
              | [] -> following_start
              | entry :: _ -> Some entry.opened_at
            in
            reversed turn.opened_at turn.closed_at
            || Option.fold ~none:false ~some:(reversed turn.closed_at) next
            || conflict rest
      in
      if conflict turns then Clock_conflict
      else match turns with
      | oldest :: _ when oldest.opened_at <= since ->
          (match preceding with
           | Log_turn.Uncertain -> Earlier_needed
           | Log_turn.Previous_close at when reversed at oldest.opened_at -> Clock_conflict
           | Log_turn.Previous_close _ | Log_turn.Start_of_log -> Reached_delivery)
      | _ -> if boundary = Log_start then Reached_delivery else Earlier_needed

type window =
  | Recent
  | Selected of { digest : string; before : string option; arrivals : float Rows.t }

(* Scan once per recipient, never once per cable line. A failed turn can
   leave the event in the queue for a later turn. Use the append order,
   since the wall clock can move backwards. *)
let read ~config ~source ~pending ~include_history ~window keeper_name events answers =
  let path = Log_turn.path ~config ~keeper_name in
  let visit (left, wanted, seen) (turn : Log_turn.t) =
    let took matches stimulus =
      match id_of source stimulus with
      | Some event when Events.mem event wanted -> Events.add event matches
      | Some _ | None -> matches
    in
    let matches = List.fold_left took Events.empty turn.stimuli in
    let record event =
      let attempt = attempt_of turn in
      Rows.update (keeper_name, event)
        (fun attempts -> Some (attempt :: Option.value ~default:[] attempts))
    in
    let remaining = if include_history then wanted else Events.diff wanted matches in
    let next = left - 1, remaining, Events.fold record matches seen in
    if left = 1 || Events.is_empty remaining then Private_jsonl_scan.Stop next
    else Private_jsonl_scan.Continue next
  in
  let init = Log_turn.page_size, events, Rows.empty in
  let (left, _, seen), problem, before, turns, preceding, following_start =
    match window with
    | Recent ->
        let result, problem = Log_turn.fold ~path ~keeper_name ~init ~f:visit in
        result, problem, None, [], Log_turn.Uncertain, None
    | Selected { digest; before; arrivals = _ } ->
        let page = Log_turn.page ~path ~keeper_name ~scope:digest ~before in
        let result =
          List.fold_left (fun state turn ->
            match visit state turn with
            | Private_jsonl_scan.Continue next | Private_jsonl_scan.Stop next -> next)
            init (List.rev page.turns)
        in
        result, page.problem, page.before, page.turns, page.preceding, page.following_start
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
    let held = Rows.find_opt key pending in
    let observed =
      match window with
      | Selected { before = None; _ } -> Option.join held
      | Selected { before = Some _; _ } | Recent -> None
    in
    (* A close may have reached the log between reading the queue and
       clearing the registry. Check all closes, even for another turn
       with no cable stimuli. A retry has its own reference. *)
    let closed =
      Option.fold ~none:false ~some:(fun turn ->
        List.exists (fun (t : Log_turn.t) ->
          Ids.Turn_ref.equal t.turn_ref turn.run.running_ref) turns)
        (Option.bind observed current)
    in
    let active = if closed then None else Option.bind observed receiving in
    let sample = if closed || boundary = Read_error then None else observed in
    let latest =
      match active, held with
      | Some turn, _ -> Running turn
      | None, Some _ when not closed -> Unobserved
      | None, _ -> last
    in
    let overlaps, wait_coverage =
      match window with
      | Recent -> [], Not_measured
      | Selected { arrivals; before = resume; digest = _ } ->
          let received = Rows.find_opt key arrivals in
          (* On an earlier page, a later attempt may be on the next
             page. Keep every intersecting turn through the page end,
             even after a prior attempt and on pages with none. The
             selected attempt clips this interval after pages are joined. *)
          let until =
            match resume, sample, active with
            | Some _, _, _ -> None
            | None, Some snapshot, None -> Some snapshot.observed_at
            | None, _, _ -> last_start attempts active
          in
          let overlaps =
            if Option.is_none resume && Option.is_none until then []
            else overlapping ~event ~received ~until turns
          in
          overlaps, wait_coverage ~boundary ~received ~until ~preceding ~following_start turns
    in
    let history =
      if include_history then Some { attempts; boundary; wait_coverage; active; sample; before; overlaps } else None
    in
    Rows.add key { latest; history } rows
  in
  Events.fold observe events answers

let for_lines ~selection ~config ~reads_keeper ~pending lines =
  let selected requested keeper name event =
    Option.fold ~none:true ~some:(String.equal name) keeper
    && String.equal requested (Agent_core_sha256.hex event)
  in
  let include_history, selected, window =
    match selection with
    | Skip -> false, (fun _ _ -> false), Recent
    | Latest -> false, (fun _ _ -> true), Recent
    | (For_event digest | Earlier { event = digest; _ }) as selection ->
        let keeper, before =
          match selection with
          | Earlier { keeper; before; _ } -> Some keeper, Some before
          | For_event _ | Latest | Skip -> None, None
        in
        let digest = Agent_core_sha256.to_hex digest in
        let arrivals =
          List.fold_left (fun rows line ->
            match Passage.delivered_row line with
            | Some key ->
                Rows.update key (fun prior -> Some (Float.min line.at
                    (Option.value ~default:line.at prior))) rows
            | None -> rows) Rows.empty lines
        in
        true, selected digest keeper, Selected { digest; before; arrivals }
  in
  let add ((asked, active) as state) line =
    match Passage.delivered_row line with
    | None -> state
    | Some ((name, event) as key) ->
        if not (selected name event && Keeper_config.validate_name name && reads_keeper name) then state
        else match Rows.find_opt key pending with
          | Some sample when not include_history ->
              (match Option.bind sample receiving with
               | Some running -> asked, Rows.add key (summary (Running running)) active
               | None -> state)
          | Some _ | None ->
              let add_event prior = Some (Events.add event (Option.value ~default:Events.empty prior)) in
              By_name.update name add_event asked, active
  in
  let asked, active = List.fold_left add (By_name.empty, Rows.empty) lines in
  let observations = By_name.fold (read ~config ~source:Cable ~pending ~include_history ~window) asked active in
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
      read ~config ~source:Decision ~window:Recent ~pending:Rows.empty ~include_history:true keeper_name requested Rows.empty
    in
    fun approval ->
      Option.bind (Rows.find_opt (keeper_name, approval) observations) (fun row -> row.history)
